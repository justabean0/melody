package com.melody.music

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.support.v4.media.MediaMetadataCompat
import android.support.v4.media.session.MediaSessionCompat
import android.support.v4.media.session.PlaybackStateCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.media.app.NotificationCompat.MediaStyle
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong

class MediaNotificationService : Service() {
    companion object {
        const val CHANNEL_ID = "melody_playback_channel"
        const val NOTIFICATION_ID = 1001

        const val PREFS_NAME = "melody_native_prefs"
        const val KEY_BACKGROUND_PLAYBACK_ENABLED = "background_playback_enabled"
        const val IDLE_TEARDOWN_DELAY_MS = 900_000L // 15 minutes
        var idleTeardownDelayMs: Long = IDLE_TEARDOWN_DELAY_MS

        var activeInstance: MediaNotificationService? = null
            private set

        const val ACTION_PLAY = "com.melody.music.ACTION_PLAY"
        const val ACTION_PAUSE = "com.melody.music.ACTION_PAUSE"
        const val ACTION_NEXT = "com.melody.music.ACTION_NEXT"
        const val ACTION_PREV = "com.melody.music.ACTION_PREV"
        const val ACTION_STOP = "com.melody.music.ACTION_STOP"
        const val ACTION_DISMISS = "com.melody.music.ACTION_DISMISS"

        const val EXTRA_TRACK_ID = "extra_track_id"
        const val EXTRA_TITLE = "extra_title"
        const val EXTRA_ARTIST = "extra_artist"
        const val EXTRA_IS_PLAYING = "extra_is_playing"
        const val EXTRA_THUMBNAIL_URL = "extra_thumbnail_url"
        const val EXTRA_LOCAL_URI = "extra_local_uri"
        const val EXTRA_LOCAL_THUMBNAIL_PATH = "extra_local_thumbnail_path"
        const val EXTRA_DURATION_MS = "extra_duration_ms"
        const val EXTRA_POSITION_MS = "extra_position_ms"
    }

    private val artworkGeneration = AtomicLong(0L)
    private val artworkExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var currentTrackId: String? = null
    private var currentTitle: String = "Melody"
    private var currentArtist: String = "Playing music"
    private var currentDurationMs: Long = 0L
    private var currentPositionMs: Long = 0L
    private var lastPositionUpdateTimeMs: Long = 0L
    private var currentIsPlaying: Boolean = false
    private var mediaSession: MediaSessionCompat? = null
    private var currentThumbnailUrl: String? = null
    private var currentLocalUri: String? = null
    private var currentLocalThumbnailPath: String? = null
    private var currentArtUri: String? = null
    private var currentArtwork: Bitmap? = null

    private fun getCurrentLivePositionMs(): Long {
        if (!currentIsPlaying || lastPositionUpdateTimeMs == 0L) {
            return currentPositionMs
        }
        val elapsed = SystemClock.elapsedRealtime() - lastPositionUpdateTimeMs
        val estimated = currentPositionMs + elapsed
        return if (currentDurationMs > 0L) estimated.coerceAtMost(currentDurationMs) else estimated
    }

    private val idleHandler = Handler(Looper.getMainLooper())
    private val idleTeardownRunnable = Runnable {
        android.util.Log.d("MelodyMedia", "15-minute idle teardown triggered (app in background and playback stopped/paused)")
        MelodyApplication.sendPlaybackAction("idleTeardown")
        stopPlaybackService()
        if (!MelodyApplication.isActivityAlive) {
            MelodyApplication.destroyEngineAndExit()
        }
    }
    private var isIdleArmed = false

    fun isBackgroundPlaybackEnabled(): Boolean {
        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        return prefs.getBoolean(KEY_BACKGROUND_PLAYBACK_ENABLED, false)
    }

    fun checkIdleTeardown() {
        val inBackground = !MelodyApplication.isActivityInForeground
        val isPausedOrStopped = !currentIsPlaying
        if (inBackground && isPausedOrStopped) {
            armIdleTeardown()
        } else {
            cancelIdleTeardown()
        }
    }

    fun armIdleTeardown() {
        if (!isIdleArmed) {
            android.util.Log.d("MelodyMedia", "Arming idle teardown timer ($idleTeardownDelayMs ms)")
            idleHandler.removeCallbacks(idleTeardownRunnable)
            idleHandler.postDelayed(idleTeardownRunnable, idleTeardownDelayMs)
            isIdleArmed = true
        }
    }

    fun cancelIdleTeardown() {
        if (isIdleArmed) {
            android.util.Log.d("MelodyMedia", "Canceling idle teardown timer")
            idleHandler.removeCallbacks(idleTeardownRunnable)
            isIdleArmed = false
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        activeInstance = this
        createNotificationChannel()
        initMediaSession()
        checkIdleTeardown()
    }

    override fun onDestroy() {
        artworkGeneration.incrementAndGet()
        artworkExecutor.shutdownNow()
        cancelIdleTeardown()
        if (activeInstance == this) {
            activeInstance = null
        }
        currentTrackId = null
        currentThumbnailUrl = null
        currentLocalUri = null
        currentLocalThumbnailPath = null
        currentArtUri = null
        currentArtwork = null
        mediaSession?.isActive = false
        mediaSession?.release()
        mediaSession = null
        super.onDestroy()
    }

    private fun initMediaSession() {
        android.util.Log.d("MelodyMedia", "initMediaSession called")
        mediaSession = MediaSessionCompat(this, "MelodyMediaSession").apply {
            setCallback(object : MediaSessionCompat.Callback() {
                override fun onPlay() {
                    android.util.Log.d("MelodyMedia", "MediaSessionCompat.Callback.onPlay triggered")
                    currentIsPlaying = true
                    checkIdleTeardown()
                    updatePlaybackState(true, currentPositionMs)
                    val notif = buildNotification(currentTitle, currentArtist, true, currentArtwork)
                    val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                    manager.notify(NOTIFICATION_ID, notif)
                    MelodyApplication.sendPlaybackAction(ACTION_PLAY)
                }

                override fun onPause() {
                    android.util.Log.d("MelodyMedia", "MediaSessionCompat.Callback.onPause triggered")
                    val livePos = getCurrentLivePositionMs()
                    currentPositionMs = livePos
                    currentIsPlaying = false
                    checkIdleTeardown()
                    updatePlaybackState(false, livePos)
                    val notif = buildNotification(currentTitle, currentArtist, false, currentArtwork)
                    val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                    manager.notify(NOTIFICATION_ID, notif)
                    MelodyApplication.sendPlaybackAction(ACTION_PAUSE)
                }

                override fun onSkipToNext() {
                    MelodyApplication.sendPlaybackAction(ACTION_NEXT)
                }

                override fun onSkipToPrevious() {
                    MelodyApplication.sendPlaybackAction(ACTION_PREV)
                }

                override fun onSeekTo(pos: Long) {
                    MelodyApplication.sendPlaybackAction("seek:$pos")
                    currentPositionMs = pos
                    updatePlaybackState(currentIsPlaying, pos)
                }

                override fun onStop() {
                    android.util.Log.d("MelodyMedia", "MediaSessionCompat.Callback.onStop triggered")
                    MelodyApplication.sendPlaybackAction(ACTION_STOP)
                    stopPlaybackService()
                    if (!MelodyApplication.isActivityAlive) {
                        MelodyApplication.destroyEngineAndExit()
                    }
                }
            })
            isActive = true
        }
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        val bgEnabled = isBackgroundPlaybackEnabled()
        android.util.Log.d("MelodyMedia", "onTaskRemoved: bgEnabled=$bgEnabled, currentIsPlaying=$currentIsPlaying")
        if (!bgEnabled || !currentIsPlaying) {
            MelodyApplication.sendPlaybackAction(ACTION_STOP)
            stopPlaybackService()
            if (!MelodyApplication.isActivityAlive) {
                MelodyApplication.destroyEngineAndExit()
            }
        } else {
            checkIdleTeardown()
        }
        super.onTaskRemoved(rootIntent)
    }

    private fun stopPlaybackService() {
        artworkGeneration.incrementAndGet()
        artworkExecutor.shutdownNow()
        cancelIdleTeardown()
        currentTrackId = null
        currentThumbnailUrl = null
        currentLocalUri = null
        currentLocalThumbnailPath = null
        currentArtUri = null
        currentArtwork = null
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.cancel(NOTIFICATION_ID)
            mediaSession?.isActive = false
            mediaSession?.release()
            mediaSession = null
        } catch (_: Exception) {}
        stopSelf()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        android.util.Log.d("MelodyMedia", "onStartCommand: action=${intent?.action}, title=${intent?.getStringExtra(EXTRA_TITLE)}, isPlaying=${intent?.getBooleanExtra(EXTRA_IS_PLAYING, false)}")
        if (intent == null) return START_NOT_STICKY

        val action = intent.action
        if (action != null) {
            when (action) {
                ACTION_STOP -> {
                    android.util.Log.d("MelodyMedia", "ACTION_STOP received (from Dart hideNotification)")
                    stopPlaybackService()
                    return START_NOT_STICKY
                }
                ACTION_DISMISS -> {
                    android.util.Log.d("MelodyMedia", "ACTION_DISMISS received (notification dismissed by user)")
                    MelodyApplication.sendPlaybackAction(ACTION_STOP)
                    stopPlaybackService()
                    if (!MelodyApplication.isActivityAlive) {
                        // User dismissed notification AND app is not in recent apps -> terminate completely
                        MelodyApplication.destroyEngineAndExit()
                    }
                    return START_NOT_STICKY
                }
                ACTION_PLAY -> {
                    currentIsPlaying = true
                    checkIdleTeardown()
                    updatePlaybackState(true, currentPositionMs)
                    val notif = buildNotification(currentTitle, currentArtist, true, currentArtwork)
                    val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                    manager.notify(NOTIFICATION_ID, notif)
                    MelodyApplication.sendPlaybackAction(action)
                    return START_STICKY
                }
                ACTION_PAUSE -> {
                    val livePos = getCurrentLivePositionMs()
                    currentPositionMs = livePos
                    currentIsPlaying = false
                    checkIdleTeardown()
                    updatePlaybackState(false, livePos)
                    val notif = buildNotification(currentTitle, currentArtist, false, currentArtwork)
                    val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                    manager.notify(NOTIFICATION_ID, notif)
                    MelodyApplication.sendPlaybackAction(action)
                    return START_STICKY
                }
                ACTION_NEXT, ACTION_PREV -> {
                    MelodyApplication.sendPlaybackAction(action)
                    return START_STICKY
                }
            }
        }

        val title = intent.getStringExtra(EXTRA_TITLE) ?: currentTitle
        val artist = intent.getStringExtra(EXTRA_ARTIST) ?: currentArtist
        val trackId = intent.getStringExtra(EXTRA_TRACK_ID)?.takeIf { it.isNotBlank() }
            ?: "$title|$artist"
        val isPlaying = intent.getBooleanExtra(EXTRA_IS_PLAYING, currentIsPlaying)
        val thumbnailUrl = intent.getStringExtra(EXTRA_THUMBNAIL_URL)?.takeIf { it.isNotBlank() }
        val localUri = intent.getStringExtra(EXTRA_LOCAL_URI)?.takeIf { it.isNotBlank() }
        val localThumbnailPath = intent.getStringExtra(EXTRA_LOCAL_THUMBNAIL_PATH)?.takeIf { it.isNotBlank() }
        val durationMs = intent.getLongExtra(EXTRA_DURATION_MS, currentDurationMs)
        val positionMs = intent.getLongExtra(EXTRA_POSITION_MS, currentPositionMs)

        val trackChanged = trackId != currentTrackId
        val artworkSourceChanged = thumbnailUrl != currentThumbnailUrl ||
            localUri != currentLocalUri ||
            localThumbnailPath != currentLocalThumbnailPath

        currentTrackId = trackId
        currentTitle = title
        currentArtist = artist
        currentIsPlaying = isPlaying
        currentDurationMs = durationMs
        currentPositionMs = positionMs

        // Ensure MediaSession is initialized and active
        if (mediaSession == null) {
            initMediaSession()
        }

        // Update PlaybackStateCompat with accurate position and elapsed time
        updatePlaybackState(isPlaying, positionMs)

        if (trackChanged || artworkSourceChanged) {
            val generation = artworkGeneration.incrementAndGet()
            currentThumbnailUrl = thumbnailUrl
            currentLocalUri = localUri
            currentLocalThumbnailPath = localThumbnailPath
            currentArtUri = null
            currentArtwork = null

            // Immediately clear stale artwork metadata so previous song poster never lingers
            updateMetadata(trackId, title, artist, null, durationMs, null)

            if (localThumbnailPath != null || thumbnailUrl != null || localUri != null) {
                fetchArtworkAsync(
                    generation = generation,
                    trackId = trackId,
                    urlStr = thumbnailUrl,
                    localThumbnailPath = localThumbnailPath,
                    localUri = localUri
                )
            }
        } else {
            updateMetadata(trackId, title, artist, currentArtwork, durationMs, currentArtUri)
        }

        val notification = buildNotification(title, artist, isPlaying, currentArtwork)

        // Android 14+ requires explicit FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK flag
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ServiceCompat.startForeground(
                this,
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }

        checkIdleTeardown()

        return START_STICKY
    }

    private fun updatePlaybackState(isPlaying: Boolean, positionMs: Long) {
        val state = if (isPlaying) PlaybackStateCompat.STATE_PLAYING else PlaybackStateCompat.STATE_PAUSED
        val actions = PlaybackStateCompat.ACTION_PLAY or
                PlaybackStateCompat.ACTION_PAUSE or
                PlaybackStateCompat.ACTION_PLAY_PAUSE or
                PlaybackStateCompat.ACTION_SKIP_TO_NEXT or
                PlaybackStateCompat.ACTION_SKIP_TO_PREVIOUS or
                PlaybackStateCompat.ACTION_SEEK_TO or
                PlaybackStateCompat.ACTION_STOP

        currentPositionMs = positionMs
        lastPositionUpdateTimeMs = SystemClock.elapsedRealtime()

        val playbackState = PlaybackStateCompat.Builder()
            .setActions(actions)
            .setState(
                state,
                positionMs,
                if (isPlaying) 1.0f else 0.0f,
                lastPositionUpdateTimeMs
            )
            .build()

        mediaSession?.setPlaybackState(playbackState)
    }

    private fun updateMetadata(
        trackId: String?,
        title: String,
        artist: String,
        artwork: Bitmap?,
        durationMs: Long,
        artUri: String? = null
    ) {
        val metaBuilder = MediaMetadataCompat.Builder()
            .putString(MediaMetadataCompat.METADATA_KEY_TITLE, title)
            .putString(MediaMetadataCompat.METADATA_KEY_ARTIST, artist)
            .putString(MediaMetadataCompat.METADATA_KEY_ALBUM, "Melody Music")

        if (!trackId.isNullOrEmpty()) {
            metaBuilder.putString(MediaMetadataCompat.METADATA_KEY_MEDIA_ID, trackId)
        }

        if (durationMs > 0L) {
            metaBuilder.putLong(MediaMetadataCompat.METADATA_KEY_DURATION, durationMs)
        }

        if (artwork != null) {
            metaBuilder.putBitmap(MediaMetadataCompat.METADATA_KEY_ALBUM_ART, artwork)
            metaBuilder.putBitmap(MediaMetadataCompat.METADATA_KEY_DISPLAY_ICON, artwork)
            if (!artUri.isNullOrEmpty()) {
                metaBuilder.putString(MediaMetadataCompat.METADATA_KEY_ART_URI, artUri)
                metaBuilder.putString(MediaMetadataCompat.METADATA_KEY_ALBUM_ART_URI, artUri)
            } else {
                metaBuilder.putString(MediaMetadataCompat.METADATA_KEY_ART_URI, null)
                metaBuilder.putString(MediaMetadataCompat.METADATA_KEY_ALBUM_ART_URI, null)
            }
        } else {
            metaBuilder.putBitmap(MediaMetadataCompat.METADATA_KEY_ALBUM_ART, null)
            metaBuilder.putBitmap(MediaMetadataCompat.METADATA_KEY_DISPLAY_ICON, null)
            metaBuilder.putString(MediaMetadataCompat.METADATA_KEY_ART_URI, null)
            metaBuilder.putString(MediaMetadataCompat.METADATA_KEY_ALBUM_ART_URI, null)
        }
        mediaSession?.setMetadata(metaBuilder.build())
    }

    private fun isSharedAlbumArtUri(uriStr: String?): Boolean {
        return uriStr != null && uriStr.contains("/audio/albumart/", ignoreCase = true)
    }

    private fun readBoundedStreamBytes(
        input: InputStream,
        maxBytes: Int = 4 * 1024 * 1024
    ): ByteArray? {
        val out = ByteArrayOutputStream()
        val buf = ByteArray(16 * 1024)
        var total = 0
        while (true) {
            val read = input.read(buf)
            if (read <= 0) break
            total += read
            if (total > maxBytes) return null
            out.write(buf, 0, read)
        }
        return if (out.size() > 0) out.toByteArray() else null
    }

    private fun decodeSampledBitmap(bytes: ByteArray, maxSizePx: Int = 512): Bitmap? {
        if (bytes.isEmpty()) return null
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sampleSize = 1
        while (bounds.outWidth / sampleSize > maxSizePx || bounds.outHeight / sampleSize > maxSizePx) {
            sampleSize *= 2
        }
        val opts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
    }

    private fun decodeArtworkFromUri(uriStr: String): Bitmap? {
        return try {
            val bytes: ByteArray? = if (uriStr.startsWith("content://") || uriStr.startsWith("file://")) {
                contentResolver.openInputStream(android.net.Uri.parse(uriStr))?.use { input ->
                    readBoundedStreamBytes(input)
                }
            } else {
                val url = URL(uriStr)
                val connection = url.openConnection()
                try {
                    connection.connectTimeout = 3000
                    connection.readTimeout = 3000
                    connection.doInput = true
                    connection.connect()
                    connection.getInputStream().use { input ->
                        readBoundedStreamBytes(input)
                    }
                } finally {
                    (connection as? HttpURLConnection)?.disconnect()
                }
            }
            if (bytes != null) decodeSampledBitmap(bytes) else null
        } catch (_: Exception) {
            null
        }
    }

    private fun fetchArtworkAsync(
        generation: Long,
        trackId: String,
        urlStr: String?,
        localThumbnailPath: String?,
        localUri: String?
    ) {
        artworkExecutor.execute {
            if (generation != artworkGeneration.get()) return@execute

            var bitmap: Bitmap? = null
            var resolvedArtUri: String? = null

            // 1. Prefer Melody's per-track cached thumbnail file (works offline & avoids album_id collisions)
            if (!localThumbnailPath.isNullOrEmpty()) {
                try {
                    val file = File(localThumbnailPath)
                    val len = file.length()
                    if (file.exists() && len > 0L && len <= 4L * 1024L * 1024L) {
                        bitmap = decodeSampledBitmap(file.readBytes())
                        if (bitmap != null) {
                            resolvedArtUri = android.net.Uri.fromFile(file).toString()
                        }
                    }
                } catch (_: Exception) {}
            }

            if (generation != artworkGeneration.get()) return@execute

            // 2. If urlStr is Android's shared albumart/<album_id> and we have a localUri, prefer per-file embedded art first
            if (bitmap == null && isSharedAlbumArtUri(urlStr) && !localUri.isNullOrEmpty()) {
                bitmap = LocalAudioHandler.extractEmbeddedArtwork(this, localUri)
            }

            if (generation != artworkGeneration.get()) return@execute

            // 3. Try explicit thumbnail URL (http(s) / file / content)
            if (bitmap == null && !urlStr.isNullOrEmpty() && !isSharedAlbumArtUri(urlStr)) {
                bitmap = decodeArtworkFromUri(urlStr)
                if (bitmap != null) {
                    resolvedArtUri = urlStr
                }
            }

            if (generation != artworkGeneration.get()) return@execute

            // 4. Fallback to per-file embedded artwork when offline or when remote thumbnail failed/absent
            if (bitmap == null && !localUri.isNullOrEmpty()) {
                bitmap = LocalAudioHandler.extractEmbeddedArtwork(this, localUri)
            }

            if (generation != artworkGeneration.get()) return@execute

            // 5. Last resort for non-Melody tracks with explicit albumart URI when no embedded/remote art existed
            if (bitmap == null && isSharedAlbumArtUri(urlStr)) {
                bitmap = decodeArtworkFromUri(urlStr!!)
            }

            mainHandler.post {
                if (generation != artworkGeneration.get() ||
                    trackId != currentTrackId ||
                    mediaSession == null
                ) {
                    return@post
                }

                currentArtwork = bitmap
                currentArtUri = if (bitmap != null) resolvedArtUri else null
                updateMetadata(
                    trackId = currentTrackId,
                    title = currentTitle,
                    artist = currentArtist,
                    artwork = bitmap,
                    durationMs = currentDurationMs,
                    artUri = currentArtUri
                )

                val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                val updatedNotification = buildNotification(
                    currentTitle,
                    currentArtist,
                    currentIsPlaying,
                    bitmap
                )
                manager.notify(NOTIFICATION_ID, updatedNotification)
            }
        }
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Music Playback",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Shows active playback controls"
                setShowBadge(false)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            }
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.createNotificationChannel(channel)
        }
    }

    private fun buildNotification(title: String, artist: String, isPlaying: Boolean, artwork: Bitmap?): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
        val openPendingIntent = PendingIntent.getActivity(this, 0, openIntent, flags)

        val prevIntent = Intent(this, MediaNotificationService::class.java).apply { action = ACTION_PREV }
        val prevPending = PendingIntent.getService(this, 1, prevIntent, flags)

        val playPauseAction = if (isPlaying) ACTION_PAUSE else ACTION_PLAY
        val playPauseIntent = Intent(this, MediaNotificationService::class.java).apply { action = playPauseAction }
        val playPausePending = PendingIntent.getService(this, 2, playPauseIntent, flags)

        val nextIntent = Intent(this, MediaNotificationService::class.java).apply { action = ACTION_NEXT }
        val nextPending = PendingIntent.getService(this, 3, nextIntent, flags)

        val stopIntent = Intent(this, MediaNotificationService::class.java).apply { action = ACTION_STOP }
        val stopPending = PendingIntent.getService(this, 4, stopIntent, flags)

        val dismissIntent = Intent(this, MediaNotificationService::class.java).apply { action = ACTION_DISMISS }
        val dismissPending = PendingIntent.getService(this, 5, dismissIntent, flags)

        val mediaStyle = MediaStyle()
            .setShowActionsInCompactView(0, 1, 2)
        mediaSession?.sessionToken?.let {
            mediaStyle.setMediaSession(it)
        }

        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(title)
            .setContentText(artist)
            .setContentIntent(openPendingIntent)
            .setDeleteIntent(dismissPending)
            .setOngoing(isPlaying)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setCategory(NotificationCompat.CATEGORY_TRANSPORT)
            .setStyle(mediaStyle)
            .addAction(android.R.drawable.ic_media_previous, "Previous", prevPending)
            .addAction(
                if (isPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
                if (isPlaying) "Pause" else "Play",
                playPausePending
            )
            .addAction(android.R.drawable.ic_media_next, "Next", nextPending)

        if (artwork != null) {
            builder.setLargeIcon(artwork)
        }

        return builder.build()
    }
}
