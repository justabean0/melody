package com.melody.music

import android.Manifest
import android.app.Activity
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.OpenableColumns
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.util.Locale
import java.util.concurrent.Executors
import java.util.zip.ZipInputStream

object PlaylistTransferHandler {
    const val CHANNEL_NAME = "com.melody.music/playlist_transfer"
    const val REQUEST_CODE_CREATE_DOCUMENT = 4301
    const val REQUEST_CODE_OPEN_DOCUMENT = 4302

    private const val PREFS_NAME = "melody_playlist_transfer_prefs"
    private const val KEY_AUTO_BACKUP_URI = "auto_backup_mediastore_uri"
    private const val AUTO_BACKUP_FILENAME = "melody_playlists_backup.json"
    private const val MAX_IMPORT_BYTES = 100L * 1024L * 1024L // 100 MB guard
    private const val MAX_EXTRACTED_DB_BYTES = 200L * 1024L * 1024L // 200 MB guard

    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var pendingCreateResult: MethodChannel.Result? = null

    @Volatile
    private var pendingCreateContent: ByteArray? = null

    @Volatile
    private var pendingCreateSuggestedName: String? = null

    @Volatile
    private var pendingOpenResult: MethodChannel.Result? = null

    fun register(
        messenger: BinaryMessenger,
        context: Context,
        activityProvider: () -> Activity?
    ) {
        val appContext = context.applicationContext
        MethodChannel(messenger, CHANNEL_NAME).setMethodCallHandler { call, result ->
            when (call.method) {
                "createDocument" -> {
                    val suggestedName = call.argument<String>("suggestedName")
                        ?.trim()
                        ?.ifEmpty { null }
                        ?: "melody_playlist.txt"
                    val mimeType = call.argument<String>("mimeType")
                        ?.trim()
                        ?.ifEmpty { null }
                        ?: "*/*"
                    val content = call.argument<String>("content")
                    if (content == null) {
                        result.error("INVALID_ARGUMENT", "content must not be null", null)
                        return@setMethodCallHandler
                    }
                    val activity = activityProvider()
                    if (activity == null) {
                        result.error("NO_ACTIVITY", "Foreground activity unavailable for file picker", null)
                        return@setMethodCallHandler
                    }

                    pendingCreateResult?.success(mapOf("saved" to false, "cancelled" to true))
                    pendingCreateResult = result
                    pendingCreateContent = content.toByteArray(Charsets.UTF_8)
                    pendingCreateSuggestedName = suggestedName

                    try {
                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = mimeType
                            putExtra(Intent.EXTRA_TITLE, suggestedName)
                        }
                        activity.startActivityForResult(intent, REQUEST_CODE_CREATE_DOCUMENT)
                    } catch (e: Exception) {
                        pendingCreateResult = null
                        pendingCreateContent = null
                        pendingCreateSuggestedName = null
                        result.error("CREATE_DOCUMENT_ERROR", e.message, null)
                    }
                }

                "openDocument" -> {
                    val activity = activityProvider()
                    if (activity == null) {
                        result.error("NO_ACTIVITY", "Foreground activity unavailable for file picker", null)
                        return@setMethodCallHandler
                    }

                    pendingOpenResult?.success(mapOf("cancelled" to true))
                    pendingOpenResult = result

                    try {
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                        }
                        activity.startActivityForResult(intent, REQUEST_CODE_OPEN_DOCUMENT)
                    } catch (e: Exception) {
                        pendingOpenResult = null
                        result.error("OPEN_DOCUMENT_ERROR", e.message, null)
                    }
                }

                "extractBackupZip" -> {
                    val zipPath = call.argument<String>("zipPath")
                    if (zipPath.isNullOrBlank()) {
                        result.error("INVALID_ARGUMENT", "zipPath must not be blank", null)
                        return@setMethodCallHandler
                    }
                    ioExecutor.execute {
                        try {
                            val extracted = extractSongDbFromZip(appContext, File(zipPath))
                            mainHandler.post { result.success(extracted) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error(
                                    "ZIP_EXTRACT_ERROR",
                                    e.message ?: "Failed to extract backup archive",
                                    null
                                )
                            }
                        }
                    }
                }

                "mirrorBackupToDocuments" -> {
                    val content = call.argument<String>("content")
                    val fileName = call.argument<String>("fileName")
                        ?.trim()
                        ?.ifEmpty { null }
                        ?: AUTO_BACKUP_FILENAME
                    if (content == null) {
                        result.error("INVALID_ARGUMENT", "content must not be null", null)
                        return@setMethodCallHandler
                    }
                    ioExecutor.execute {
                        try {
                            val mirrored = mirrorJsonToPublicDocuments(
                                context = appContext,
                                fileName = fileName,
                                contentBytes = content.toByteArray(Charsets.UTF_8)
                            )
                            mainHandler.post { result.success(mirrored) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error(
                                    "AUTO_BACKUP_ERROR",
                                    e.message ?: "Failed to mirror backup to Documents/Melody",
                                    null
                                )
                            }
                        }
                    }
                }

                else -> result.notImplemented()
            }
        }
    }

    fun onActivityResult(
        requestCode: Int,
        resultCode: Int,
        data: Intent?,
        activity: Activity
    ): Boolean {
        val appContext = activity.applicationContext
        return when (requestCode) {
            REQUEST_CODE_CREATE_DOCUMENT -> {
                val pending = pendingCreateResult ?: return false
                val bytes = pendingCreateContent
                val fallbackName = pendingCreateSuggestedName ?: "melody_playlist.txt"
                pendingCreateResult = null
                pendingCreateContent = null
                pendingCreateSuggestedName = null

                val uri = data?.data
                if (resultCode != Activity.RESULT_OK || uri == null || bytes == null) {
                    pending.success(mapOf("saved" to false, "cancelled" to true))
                    return true
                }

                ioExecutor.execute {
                    try {
                        writeBytesToSafUri(appContext, uri, bytes)
                        val displayName = queryDisplayName(appContext, uri) ?: fallbackName
                        mainHandler.post {
                            pending.success(
                                mapOf(
                                    "saved" to true,
                                    "cancelled" to false,
                                    "uri" to uri.toString(),
                                    "displayName" to displayName
                                )
                            )
                        }
                    } catch (e: Exception) {
                        mainHandler.post {
                            pending.error(
                                "WRITE_DOCUMENT_ERROR",
                                e.message ?: "Unable to write exported file",
                                null
                            )
                        }
                    }
                }
                true
            }

            REQUEST_CODE_OPEN_DOCUMENT -> {
                val pending = pendingOpenResult ?: return false
                pendingOpenResult = null

                val uri = data?.data
                if (resultCode != Activity.RESULT_OK || uri == null) {
                    pending.success(mapOf("cancelled" to true))
                    return true
                }

                ioExecutor.execute {
                    try {
                        val copied = copySafUriToTempCache(appContext, uri)
                        mainHandler.post { pending.success(copied) }
                    } catch (e: Exception) {
                        mainHandler.post {
                            pending.error(
                                "READ_DOCUMENT_ERROR",
                                e.message ?: "Unable to read selected file",
                                null
                            )
                        }
                    }
                }
                true
            }

            else -> false
        }
    }

    private fun writeBytesToSafUri(context: Context, uri: Uri, bytes: ByteArray) {
        val resolver = context.contentResolver
        val stream = try {
            resolver.openOutputStream(uri, "wt")
        } catch (_: Exception) {
            null
        } ?: resolver.openOutputStream(uri)
            ?: throw IllegalStateException("Could not open output stream for destination file")

        stream.use { out ->
            out.write(bytes)
            out.flush()
        }
    }

    private fun copySafUriToTempCache(context: Context, uri: Uri): Map<String, Any?> {
        val resolver = context.contentResolver
        val displayName = queryDisplayName(context, uri) ?: "imported_playlist"
        val importDir = File(context.cacheDir, "playlist_import").apply {
            if (!exists()) mkdirs()
        }
        val safeName = sanitizeFileName(displayName)
        val tempFile = File(importDir, "import_${System.currentTimeMillis()}_$safeName")

        var totalBytes = 0L
        try {
            val input = resolver.openInputStream(uri)
                ?: throw IllegalStateException("Could not open input stream for selected file")
            input.use { src ->
                FileOutputStream(tempFile).use { dst ->
                    val buffer = ByteArray(16 * 1024)
                    while (true) {
                        val read = src.read(buffer)
                        if (read < 0) break
                        totalBytes += read
                        if (totalBytes > MAX_IMPORT_BYTES) {
                            throw IllegalStateException("Selected file exceeds 100 MB import limit")
                        }
                        dst.write(buffer, 0, read)
                    }
                    dst.flush()
                }
            }
        } catch (e: Exception) {
            tempFile.delete()
            throw e
        }

        if (totalBytes <= 0L) {
            tempFile.delete()
            throw IllegalStateException("Selected file is empty")
        }

        return mapOf(
            "cancelled" to false,
            "tempFilePath" to tempFile.absolutePath,
            "displayName" to displayName,
            "uri" to uri.toString(),
            "sizeBytes" to totalBytes
        )
    }

    private fun extractSongDbFromZip(context: Context, zipFile: File): Map<String, Any?> {
        if (!zipFile.exists() || zipFile.length() <= 0L) {
            throw IllegalStateException("Backup archive file is missing or empty")
        }

        val importDir = File(context.cacheDir, "playlist_import").apply {
            if (!exists()) mkdirs()
        }

        var extractedFile: File? = null
        var matchedEntryName: String? = null
        val fallbackDbEntries = mutableListOf<Pair<String, File>>()

        try {
            ZipInputStream(FileInputStream(zipFile).buffered()).use { zis ->
                while (true) {
                    val entry = zis.nextEntry ?: break
                    try {
                        if (entry.isDirectory) continue
                        val rawName = entry.name.replace('\\', '/')
                        if (rawName.contains("..")) {
                            throw SecurityException("Invalid ZIP entry path: $rawName")
                        }
                        val baseName = rawName.substringAfterLast('/').lowercase(Locale.ROOT)
                        val isExactSongDb = baseName == "song.db"
                        val isFallbackDb = baseName.endsWith(".db")

                        if (!isExactSongDb && !isFallbackDb) continue

                        val targetFile = File(
                            importDir,
                            "extracted_${System.currentTimeMillis()}_${sanitizeFileName(baseName)}"
                        )
                        copyBoundedZipEntry(zis, targetFile)

                        if (isExactSongDb) {
                            extractedFile?.delete()
                            extractedFile = targetFile
                            matchedEntryName = rawName
                            break
                        } else {
                            fallbackDbEntries.add(rawName to targetFile)
                        }
                    } finally {
                        zis.closeEntry()
                    }
                }
            }

            if (extractedFile != null) {
                for ((_, file) in fallbackDbEntries) {
                    file.delete()
                }
                return mapOf(
                    "extractedDbPath" to extractedFile!!.absolutePath,
                    "entryName" to matchedEntryName
                )
            }

            if (fallbackDbEntries.isNotEmpty()) {
                val (entryName, chosen) = fallbackDbEntries.first()
                for (i in 1 until fallbackDbEntries.size) {
                    fallbackDbEntries[i].second.delete()
                }
                return mapOf(
                    "extractedDbPath" to chosen.absolutePath,
                    "entryName" to entryName
                )
            }

            throw IllegalStateException("Archive does not contain song.db")
        } catch (e: Exception) {
            extractedFile?.delete()
            for ((_, file) in fallbackDbEntries) {
                file.delete()
            }
            throw e
        }
    }

    private fun copyBoundedZipEntry(zis: ZipInputStream, targetFile: File) {
        var total = 0L
        FileOutputStream(targetFile).use { out ->
            val buffer = ByteArray(16 * 1024)
            while (true) {
                val count = zis.read(buffer)
                if (count < 0) break
                total += count
                if (total > MAX_EXTRACTED_DB_BYTES) {
                    throw IllegalStateException("Extracted database exceeds 200 MB safety limit")
                }
                out.write(buffer, 0, count)
            }
            out.flush()
        }
        if (total <= 0L) {
            targetFile.delete()
            throw IllegalStateException("Extracted database entry is empty")
        }
    }

    private fun mirrorJsonToPublicDocuments(
        context: Context,
        fileName: String,
        contentBytes: ByteArray
    ): Map<String, Any?> {
        val cleanName = sanitizeFileName(fileName).ifEmpty { AUTO_BACKUP_FILENAME }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = context.contentResolver
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val savedUriStr = prefs.getString(KEY_AUTO_BACKUP_URI, null)

            // 1. Try updating previously created owned MediaStore URI in-place
            if (!savedUriStr.isNullOrBlank()) {
                val savedUri = Uri.parse(savedUriStr)
                if (tryOverwriteMediaStoreRow(resolver, savedUri, contentBytes)) {
                    return mapOf(
                        "mirrored" to true,
                        "uri" to savedUri.toString(),
                        "relativePath" to "${Environment.DIRECTORY_DOCUMENTS}/Melody/$cleanName"
                    )
                }
            }

            // 2. Query MediaStore for an existing row owned by this install in Documents/Melody
            val existingOwnedUri = findExistingMediaStoreDocument(resolver, cleanName)
            if (existingOwnedUri != null &&
                tryOverwriteMediaStoreRow(resolver, existingOwnedUri, contentBytes)
            ) {
                prefs.edit().putString(KEY_AUTO_BACKUP_URI, existingOwnedUri.toString()).apply()
                return mapOf(
                    "mirrored" to true,
                    "uri" to existingOwnedUri.toString(),
                    "relativePath" to "${Environment.DIRECTORY_DOCUMENTS}/Melody/$cleanName"
                )
            }

            // 3. Insert a new MediaStore Files row in Documents/Melody/ (zero permissions on API 29+)
            val relativeDir = "${Environment.DIRECTORY_DOCUMENTS}/Melody"
            val collectionUri = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            val insertedUri = insertMediaStoreDocument(
                resolver = resolver,
                collectionUri = collectionUri,
                fileName = cleanName,
                relativeDir = relativeDir
            ) ?: throw IllegalStateException("Failed to create MediaStore row in $relativeDir")

            try {
                val out = resolver.openOutputStream(insertedUri, "wt")
                    ?: resolver.openOutputStream(insertedUri)
                    ?: throw IllegalStateException("Unable to open MediaStore output stream")
                out.use { stream ->
                    stream.write(contentBytes)
                    stream.flush()
                }
                val publish = ContentValues().apply {
                    put(MediaStore.MediaColumns.IS_PENDING, 0)
                }
                resolver.update(insertedUri, publish, null, null)
                prefs.edit().putString(KEY_AUTO_BACKUP_URI, insertedUri.toString()).apply()
                return mapOf(
                    "mirrored" to true,
                    "uri" to insertedUri.toString(),
                    "relativePath" to "$relativeDir/$cleanName"
                )
            } catch (e: Exception) {
                try {
                    resolver.delete(insertedUri, null, null)
                } catch (_: Exception) {}
                throw e
            }
        } else {
            val hasWrite = ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.WRITE_EXTERNAL_STORAGE
            ) == PackageManager.PERMISSION_GRANTED
            if (!hasWrite) {
                return mapOf(
                    "mirrored" to false,
                    "reason" to "storage_permission_required"
                )
            }
            @Suppress("DEPRECATION")
            val docsRoot = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS)
            val melodyDir = File(docsRoot, "Melody")
            if (!melodyDir.exists() && !melodyDir.mkdirs()) {
                throw IllegalStateException("Could not create Documents/Melody directory")
            }
            val target = File(melodyDir, cleanName)
            FileOutputStream(target, false).use { out ->
                out.write(contentBytes)
                out.flush()
            }
            return mapOf(
                "mirrored" to true,
                "filePath" to target.absolutePath,
                "relativePath" to "Documents/Melody/$cleanName"
            )
        }
    }

    private fun tryOverwriteMediaStoreRow(
        resolver: android.content.ContentResolver,
        uri: Uri,
        contentBytes: ByteArray
    ): Boolean {
        return try {
            val out = resolver.openOutputStream(uri, "wt")
                ?: resolver.openOutputStream(uri)
                ?: return false
            out.use { stream ->
                stream.write(contentBytes)
                stream.flush()
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun findExistingMediaStoreDocument(
        resolver: android.content.ContentResolver,
        fileName: String
    ): Uri? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        return try {
            val collectionUri = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            val projection = arrayOf(MediaStore.MediaColumns._ID)
            val selection =
                "${MediaStore.MediaColumns.DISPLAY_NAME} = ? AND " +
                    "(${MediaStore.MediaColumns.RELATIVE_PATH} = ? OR ${MediaStore.MediaColumns.RELATIVE_PATH} = ?)"
            val args = arrayOf(
                fileName,
                "${Environment.DIRECTORY_DOCUMENTS}/Melody/",
                "${Environment.DIRECTORY_DOCUMENTS}/Melody"
            )
            resolver.query(
                collectionUri,
                projection,
                selection,
                args,
                "${MediaStore.MediaColumns.DATE_MODIFIED} DESC"
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val id = cursor.getLong(cursor.getColumnIndexOrThrow(MediaStore.MediaColumns._ID))
                    ContentUris.withAppendedId(collectionUri, id)
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun insertMediaStoreDocument(
        resolver: android.content.ContentResolver,
        collectionUri: Uri,
        fileName: String,
        relativeDir: String
    ): Uri? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        val mimeCandidates = listOf("application/json", "text/plain")
        for (mime in mimeCandidates) {
            try {
                val values = ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
                    put(MediaStore.MediaColumns.MIME_TYPE, mime)
                    put(MediaStore.MediaColumns.RELATIVE_PATH, relativeDir)
                    put(MediaStore.MediaColumns.IS_PENDING, 1)
                }
                val inserted = resolver.insert(collectionUri, values)
                if (inserted != null) return inserted
            } catch (_: IllegalArgumentException) {
                // Retry with fallback MIME if OEM MediaStore rejects application/json
            }
        }
        return null
    }

    private fun queryDisplayName(context: Context, uri: Uri): String? {
        return try {
            context.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) cursor.getString(idx) else null
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun sanitizeFileName(raw: String): String {
        val cleaned = raw
            .replace(Regex("""[/\\:*?"<>|\u0000-\u001F]"""), "_")
            .trim()
        return if (cleaned.isEmpty()) "playlist_file" else cleaned
    }
}
