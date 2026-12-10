import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import '../models/browse_result.dart';
import '../models/search_result.dart';
import '../models/song.dart';
import '../utils/artist_utils.dart';
import 'database_service.dart';
import 'innertube_service.dart';
import 'playlist_transfer_service.dart';

enum ImportSourceFormat {
  melodyBackup('Melody Backup'),
  viMusicDb('ViMusic / ViTune / RiMusic'),
  innerTuneBackup('InnerTune / Muzza / Metrolist'),
  m3u('M3U Playlist'),
  csv('CSV Playlist'),
  youtubePlaylist('YouTube Playlist');

  final String label;
  const ImportSourceFormat(this.label);
}

class PlaylistImportException implements Exception {
  final String message;

  const PlaylistImportException(this.message);

  @override
  String toString() => message;
}

class ImportProgress {
  final String stage;
  final int processed;
  final int total;
  final int matched;
  final int skipped;
  final String? currentTrackLabel;

  const ImportProgress({
    required this.stage,
    this.processed = 0,
    this.total = 0,
    this.matched = 0,
    this.skipped = 0,
    this.currentTrackLabel,
  });

  double? get fraction => total > 0 ? (processed / total).clamp(0.0, 1.0) : null;
}

class ImportCancellationToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() {
    _cancelled = true;
  }
}

class ImportResult {
  final ImportSourceFormat? format;
  final bool cancelled;
  final int playlistsCreated;
  final int playlistsMerged;
  final int tracksAdded;
  final int favoritesAdded;
  final int skippedDuplicates;
  final int skippedUnmatched;
  final List<String> unmatchedTrackLabels;

  const ImportResult({
    this.format,
    this.cancelled = false,
    this.playlistsCreated = 0,
    this.playlistsMerged = 0,
    this.tracksAdded = 0,
    this.favoritesAdded = 0,
    this.skippedDuplicates = 0,
    this.skippedUnmatched = 0,
    this.unmatchedTrackLabels = const [],
  });

  int get playlistsAffected => playlistsCreated + playlistsMerged;
  int get totalTracksImported => tracksAdded + favoritesAdded;
  int get totalSkipped => skippedDuplicates + skippedUnmatched;
}

typedef TrackSearchCallback = Future<SearchResult> Function(String query);
typedef YouTubePlaylistFetcher = Future<PlaylistBrowseResult?> Function(
  String playlistId,
);

class ParsedPlaylistDraft {
  final String title;
  final List<ParsedTrackEntry> tracks;

  const ParsedPlaylistDraft({
    required this.title,
    required this.tracks,
  });
}

class ParsedTrackEntry {
  final Song? resolvedSong;
  final String title;
  final String artist;
  final int duration;
  final String thumbnailUrl;

  ParsedTrackEntry.resolved(Song song)
      : resolvedSong = song,
        title = song.title,
        artist = song.artist,
        duration = song.duration,
        thumbnailUrl = song.thumbnailUrl;

  const ParsedTrackEntry.needsSearch({
    required this.title,
    required this.artist,
    this.duration = 0,
    this.thumbnailUrl = '',
  }) : resolvedSong = null;
}

class PlaylistImportService {
  static const int maxConcurrentSearches = 3;
  static const int _maxExtractedDbBytes = 200 * 1024 * 1024;
  static final RegExp _youtubeVideoIdPattern = RegExp(r'^[A-Za-z0-9_-]{11}$');
  static final RegExp _playlistIdPattern = RegExp(r'^[A-Za-z0-9_-]{2,}$');
  static const List<int> _zipMagic = [0x50, 0x4B, 0x03, 0x04];
  static const List<int> _sqliteMagic = [
    0x53, 0x51, 0x4C, 0x69, 0x74, 0x65, 0x20, 0x66,
    0x6F, 0x72, 0x6D, 0x61, 0x74, 0x20, 0x33, 0x00,
  ];

  final PlaylistTransferService _transferService;
  final TrackSearchCallback _searchTrack;
  final YouTubePlaylistFetcher _playlistFetcher;
  final Directory? _tempDirOverride;

  PlaylistImportService({
    PlaylistTransferService? transferService,
    TrackSearchCallback? searchTrack,
    YouTubePlaylistFetcher? playlistFetcher,
    Directory? tempDirectory,
  })  : _transferService = transferService ?? PlaylistTransferService(),
        _searchTrack = searchTrack ?? _defaultSearchTrack,
        _playlistFetcher = playlistFetcher ?? _defaultFetchYouTubePlaylist,
        _tempDirOverride = tempDirectory;

  static Future<SearchResult> _defaultSearchTrack(String query) {
    return InnerTubeService.search(query, filter: SearchFilter.songs);
  }

  static Future<PlaylistBrowseResult?> _defaultFetchYouTubePlaylist(
    String playlistId,
  ) async {
    final browse = await InnerTubeService.browsePlaylist(playlistId);
    if (browse != null && browse.songs.isNotEmpty) {
      // InnerTube browse returns the first 100 tracks; supplement with
      // youtube_explode pagination when the playlist appears truncated.
      if (browse.songs.length >= 100) {
        final fullSongs = await InnerTubeService.getPlaylistSongs(playlistId);
        if (fullSongs.length > browse.songs.length) {
          return PlaylistBrowseResult(
            browseId: browse.browseId,
            playlistId: browse.playlistId,
            title: browse.title,
            author: browse.author,
            authorId: browse.authorId,
            thumbnailUrl: browse.thumbnailUrl,
            description: browse.description,
            songCount: fullSongs.length,
            songs: fullSongs,
          );
        }
      }
      return browse;
    }

    final fallbackSongs = await InnerTubeService.getPlaylistSongs(playlistId);
    if (fallbackSongs.isEmpty) return null;
    return PlaylistBrowseResult(
      browseId: playlistId.startsWith('VL') ? playlistId : 'VL$playlistId',
      playlistId: playlistId,
      title: 'YouTube Playlist',
      thumbnailUrl: fallbackSongs.first.thumbnailUrl,
      songCount: fallbackSongs.length,
      songs: fallbackSongs,
    );
  }

  /// Opens the Android SAF file picker and imports the selected file,
  /// cleaning up any temporary cache copies in `finally`.
  Future<ImportResult> pickAndImportFile({
    void Function(ImportProgress progress)? onProgress,
    ImportCancellationToken? cancellationToken,
  }) async {
    final picked = await _transferService.pickImportFile();
    if (picked.cancelled || picked.tempFilePath == null) {
      return const ImportResult(cancelled: true);
    }

    final tempFile = File(picked.tempFilePath!);
    try {
      return await importFromFile(
        tempFile,
        displayName: picked.displayName,
        onProgress: onProgress,
        cancellationToken: cancellationToken,
      );
    } finally {
      await _deleteQuietly(tempFile);
    }
  }

  /// Imports playlists (and liked songs where supported) from [file].
  Future<ImportResult> importFromFile(
    File file, {
    String? displayName,
    void Function(ImportProgress progress)? onProgress,
    ImportCancellationToken? cancellationToken,
  }) async {
    if (!await file.exists()) {
      throw const PlaylistImportException('Selected file no longer exists.');
    }

    onProgress?.call(const ImportProgress(stage: 'Inspecting file...'));
    final header = await _readHeaderBytes(file, 64);
    if (header.isEmpty) {
      throw const PlaylistImportException('Selected file is empty.');
    }

    // 1. Muzza / InnerTune / OuterTune / Metrolist .backup ZIP archive
    if (_startsWithBytes(header, _zipMagic)) {
      return _importFromBackupZip(
        file,
        onProgress: onProgress,
      );
    }

    // 2. SQLite .db (ViMusic / ViTune / RiMusic OR extracted/direct song.db)
    if (_startsWithBytes(header, _sqliteMagic)) {
      return _importFromSqliteFile(
        file.path,
        onProgress: onProgress,
      );
    }

    // 3. Text formats (.melody.json / .m3u / .m3u8 / .csv)
    final lowerName = (displayName ?? file.path).toLowerCase();
    if (lowerName.endsWith('.backup') || lowerName.endsWith('.zip')) {
      throw const PlaylistImportException(
        'Backup archive is corrupted or not a valid ZIP file.',
      );
    }
    if (lowerName.endsWith('.db') || lowerName.endsWith('.sqlite')) {
      throw const PlaylistImportException(
        'Database file is corrupted or not a valid SQLite 3 database.',
      );
    }

    final String content;
    try {
      final bytes = await file.readAsBytes();
      content = utf8.decode(bytes);
    } on FormatException {
      throw const PlaylistImportException(
        'Could not read this file. Make sure it is a valid backup, database, M3U, or CSV file.',
      );
    }

    final trimmed = _stripBom(content).trimLeft();
    if (trimmed.isEmpty) {
      throw const PlaylistImportException('Selected file contains no playlist data.');
    }

    final defaultPlaylistName = _derivePlaylistNameFromFilename(
      displayName ?? file.path,
    );

    if (trimmed.startsWith('{')) {
      return importMelodyJsonString(trimmed, onProgress: onProgress);
    }
    if (lowerName.endsWith('.json')) {
      throw const PlaylistImportException(
        'Invalid or corrupted Melody JSON backup file.',
      );
    }

    if (lowerName.endsWith('.m3u') ||
        lowerName.endsWith('.m3u8') ||
        trimmed.startsWith('#EXTM3U') ||
        trimmed.startsWith('#EXTINF:') ||
        trimmed.startsWith('#PLAYLIST:')) {
      return importM3uString(
        trimmed,
        defaultPlaylistName: defaultPlaylistName ?? 'Imported M3U Playlist',
        onProgress: onProgress,
        cancellationToken: cancellationToken,
      );
    }

    if (lowerName.endsWith('.csv') || _looksLikeCsvHeader(trimmed)) {
      return importCsvString(
        trimmed,
        defaultPlaylistName: defaultPlaylistName ?? 'Imported CSV Playlist',
        onProgress: onProgress,
        cancellationToken: cancellationToken,
      );
    }

    // Fallback: plain list of YouTube URLs or "Artist - Title" lines
    if (_looksLikePlainPlaylistLines(trimmed)) {
      return importM3uString(
        trimmed,
        defaultPlaylistName: defaultPlaylistName ?? 'Imported Playlist',
        onProgress: onProgress,
        cancellationToken: cancellationToken,
      );
    }

    throw PlaylistImportException(
      'Unsupported file format${displayName != null ? ' ($displayName)' : ''}. '
      'Supported: .melody.json, .db, .backup, .m3u/.m3u8, and .csv.',
    );
  }

  /// Imports a Melody `.melody.json` backup string (schemaVersion: 1).
  Future<ImportResult> importMelodyJsonString(
    String rawJson, {
    void Function(ImportProgress progress)? onProgress,
  }) async {
    onProgress?.call(const ImportProgress(stage: 'Reading Melody backup...'));
    final dynamic decoded;
    try {
      decoded = jsonDecode(_stripBom(rawJson));
    } catch (_) {
      throw const PlaylistImportException(
        'Invalid or corrupted Melody backup JSON.',
      );
    }

    if (decoded is! Map) {
      throw const PlaylistImportException(
        'Invalid Melody backup structure: expected a JSON object.',
      );
    }

    final schemaRaw = decoded['schemaVersion'];
    final int? schemaVersion =
        schemaRaw is int ? schemaRaw : (schemaRaw is num ? schemaRaw.toInt() : null);
    if (schemaVersion == null || schemaVersion <= 0) {
      throw const PlaylistImportException(
        'Missing or invalid schemaVersion in Melody backup file.',
      );
    }
    if (schemaVersion > PlaylistTransferService.currentBackupSchemaVersion) {
      throw PlaylistImportException(
        'Backup uses schema v$schemaVersion, which requires a newer version of Melody.',
      );
    }

    final rawFavorites = decoded['favorites'] ??
        decoded['favouriteSongs'] ??
        decoded['favoriteSongs'] ??
        decoded['likedSongs'];
    final rawPlaylists = decoded['playlists'];
    if (rawFavorites == null && rawPlaylists == null) {
      throw const PlaylistImportException(
        'Melody backup contains neither favorites nor playlists.',
      );
    }
    if (rawFavorites != null && rawFavorites is! List) {
      throw const PlaylistImportException(
        'Corrupted Melody backup: favorites field must be a list.',
      );
    }
    if (rawPlaylists != null && rawPlaylists is! List) {
      throw const PlaylistImportException(
        'Corrupted Melody backup: playlists field must be a list.',
      );
    }

    final parsedFavorites = <Song>[];
    final favoriteTimestamps = <String, DateTime>{};
    var skippedDuplicates = 0;
    final seenFavIds = <String>{};
    final seenFavKeys = <String>{};

    void addParsedFavorite(Song song, {String? createdAtRaw}) {
      final identityKey = normalizeTrackIdentityKey(song.title, song.artist);
      if (!seenFavIds.add(song.id) ||
          (identityKey != null && !seenFavKeys.add(identityKey))) {
        skippedDuplicates++;
        return;
      }
      parsedFavorites.add(song);
      if (createdAtRaw != null && createdAtRaw.isNotEmpty) {
        final dt = DateTime.tryParse(createdAtRaw);
        if (dt != null) {
          favoriteTimestamps[song.id] = dt;
        }
      }
    }

    if (rawFavorites is List) {
      for (final item in rawFavorites) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        final song = _songFromBackupMap(map);
        if (song == null) continue;
        addParsedFavorite(song, createdAtRaw: map['createdAt']?.toString());
      }
    }

    final parsedPlaylists = <({
      String title,
      String? description,
      String? author,
      String? thumbnailUrl,
      List<Song> songs,
    })>[];

    if (rawPlaylists is List) {
      for (final item in rawPlaylists) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        final title = (map['title'] ?? map['name'] ?? '').toString().trim();
        final rawSongs = map['songs'] ?? map['tracks'];
        final songs = <Song>[];
        if (rawSongs is List) {
          for (final rawSong in rawSongs) {
            if (rawSong is! Map) continue;
            final song = _songFromBackupMap(Map<String, dynamic>.from(rawSong));
            if (song != null) songs.add(song);
          }
        }
        if (isCanonicalFavouritePlaylistTitle(title)) {
          for (final song in songs) {
            addParsedFavorite(song);
          }
          continue;
        }
        parsedPlaylists.add((
          title: title.isEmpty ? 'Imported Playlist' : title,
          description: map['description']?.toString(),
          author: map['author']?.toString(),
          thumbnailUrl: map['thumbnailUrl']?.toString(),
          songs: songs,
        ));
      }
    }

    onProgress?.call(const ImportProgress(stage: 'Merging library...'));
    final favResult = parsedFavorites.isEmpty
        ? (added: 0, skippedDuplicates: 0)
        : await DatabaseService.mergeLikedSongs(
            parsedFavorites,
            timestamps: favoriteTimestamps,
          );
    final plResult = parsedPlaylists.isEmpty
        ? (
            playlistsCreated: 0,
            playlistsMerged: 0,
            tracksAdded: 0,
            skippedDuplicates: 0,
          )
        : await DatabaseService.mergeImportedPlaylists(parsedPlaylists);

    return ImportResult(
      format: ImportSourceFormat.melodyBackup,
      playlistsCreated: plResult.playlistsCreated,
      playlistsMerged: plResult.playlistsMerged,
      tracksAdded: plResult.tracksAdded,
      favoritesAdded: favResult.added,
      skippedDuplicates:
          skippedDuplicates + favResult.skippedDuplicates + plResult.skippedDuplicates,
    );
  }

  static Song? _songFromBackupMap(Map<String, dynamic> map) {
    final rawId = (map['videoId'] ?? map['id'] ?? map['mediaId'] ?? '')
        .toString()
        .trim();
    if (rawId.isEmpty) return null;

    final title = (map['title'] ?? '').toString().trim();
    final artist = normalizeArtistString(
      (map['artist'] ?? '').toString(),
      fallback: 'Unknown Artist',
    );
    final rawThumb = (map['thumbnailUrl'] ?? '').toString().trim();
    final durationNum = map['duration'];
    final int duration = durationNum is int
        ? durationNum
        : (durationNum is num
            ? durationNum.toInt()
            : int.tryParse(durationNum?.toString() ?? '') ?? 0);

    return Song(
      id: rawId,
      title: title.isEmpty ? 'Unknown Track' : title,
      artist: artist,
      artistId: map['artistId']?.toString(),
      album: map['album']?.toString(),
      albumId: map['albumId']?.toString(),
      duration: duration < 0 ? 0 : duration,
      thumbnailUrl: _resolveThumbnail(rawThumb, rawId),
      isVideo: map['isVideo'] == true,
      localUri: map['localUri']?.toString(),
      isLocal: map['isLocal'] == true,
      isPodcast: map['isPodcast'] == true,
    );
  }

  // --- ZIP & SQLite Importers (ViMusic/ViTune/RiMusic & Muzza/InnerTune/OuterTune/Metrolist) ---

  Future<ImportResult> _importFromBackupZip(
    File zipFile, {
    void Function(ImportProgress progress)? onProgress,
  }) async {
    onProgress?.call(const ImportProgress(stage: 'Extracting backup archive...'));
    File? extractedDb;
    try {
      String? extractedPath;
      try {
        extractedPath =
            await _transferService.extractBackupZipNative(zipFile.path);
      } on MissingPluginException {
        extractedPath = await _extractSongDbWithDartFallback(zipFile);
      }
      extractedDb = File(extractedPath);
      if (!await extractedDb.exists()) {
        throw const PlaylistImportException(
          'Extracted song.db could not be found in backup cache.',
        );
      }
      return await _importFromSqliteFile(
        extractedDb.path,
        preferredFormat: ImportSourceFormat.innerTuneBackup,
        onProgress: onProgress,
      );
    } finally {
      if (extractedDb != null) {
        await _deleteQuietly(extractedDb);
      }
    }
  }

  Future<String> _extractSongDbWithDartFallback(File zipFile) async {
    final bytes = await zipFile.readAsBytes();
    final dbBytes = extractSongDbBytesFromZip(bytes);
    final baseDir = _tempDirOverride ?? await getTemporaryDirectory();
    final importDir = Directory(p.join(baseDir.path, 'playlist_import'));
    if (!await importDir.exists()) {
      await importDir.create(recursive: true);
    }
    final outFile = File(
      p.join(
        importDir.path,
        'extracted_${DateTime.now().microsecondsSinceEpoch}_song.db',
      ),
    );
    await outFile.writeAsBytes(dbBytes, flush: true);
    return outFile.path;
  }

  /// Extracts `song.db` (or single fallback `.db`) bytes from a standard ZIP
  /// archive (`PK\x03\x04`) using Central Directory metadata and `ZLibDecoder(raw: true)`.
  @visibleForTesting
  static Uint8List extractSongDbBytesFromZip(Uint8List zipBytes) {
    if (zipBytes.length < 22 || !_startsWithBytes(zipBytes, _zipMagic)) {
      throw const PlaylistImportException(
        'Backup archive is corrupted or not a valid ZIP file.',
      );
    }

    final data = ByteData.sublistView(zipBytes);
    final eocdOffset = _findEndOfCentralDirectory(zipBytes, data);
    if (eocdOffset < 0) {
      throw const PlaylistImportException(
        'Backup ZIP archive header is damaged or incomplete.',
      );
    }

    final totalEntries = data.getUint16(eocdOffset + 10, Endian.little);
    final cdOffset = data.getUint32(eocdOffset + 16, Endian.little);
    if (cdOffset >= zipBytes.length) {
      throw const PlaylistImportException(
        'Backup ZIP central directory offset is invalid.',
      );
    }

    int cursor = cdOffset;
    _ZipCentralEntry? exactSongDb;
    _ZipCentralEntry? fallbackDb;

    for (var i = 0; i < totalEntries && cursor + 46 <= zipBytes.length; i++) {
      final sig = data.getUint32(cursor, Endian.little);
      if (sig != 0x02014b50) {
        throw const PlaylistImportException(
          'Backup ZIP central directory entry is corrupted.',
        );
      }

      final method = data.getUint16(cursor + 10, Endian.little);
      final compressedSize = data.getUint32(cursor + 20, Endian.little);
      final uncompressedSize = data.getUint32(cursor + 24, Endian.little);
      final nameLen = data.getUint16(cursor + 28, Endian.little);
      final extraLen = data.getUint16(cursor + 30, Endian.little);
      final commentLen = data.getUint16(cursor + 32, Endian.little);
      final localHeaderOffset = data.getUint32(cursor + 42, Endian.little);

      final nameStart = cursor + 46;
      final nameEnd = nameStart + nameLen;
      if (nameEnd > zipBytes.length) {
        throw const PlaylistImportException('Corrupted ZIP entry filename.');
      }
      final rawName = utf8.decode(
        zipBytes.sublist(nameStart, nameEnd),
        allowMalformed: true,
      );
      cursor = nameEnd + extraLen + commentLen;

      final normalized = rawName.replaceAll('\\', '/');
      if (normalized.contains('..')) {
        throw const PlaylistImportException(
          'Unsafe path traversal entry detected in backup archive.',
        );
      }
      if (normalized.endsWith('/')) continue;

      final baseName = normalized.split('/').last.toLowerCase();
      if (baseName != 'song.db' && !baseName.endsWith('.db')) continue;

      if (uncompressedSize > _maxExtractedDbBytes) {
        throw const PlaylistImportException(
          'Extracted database exceeds maximum size limit.',
        );
      }

      final entry = _ZipCentralEntry(
        name: normalized,
        method: method,
        compressedSize: compressedSize,
        localHeaderOffset: localHeaderOffset,
      );

      if (baseName == 'song.db') {
        exactSongDb = entry;
        break;
      }
      fallbackDb ??= entry;
    }

    final chosen = exactSongDb ?? fallbackDb;
    if (chosen == null) {
      throw const PlaylistImportException(
        'Backup archive does not contain song.db.',
      );
    }

    final lh = chosen.localHeaderOffset;
    if (lh + 30 > zipBytes.length || data.getUint32(lh, Endian.little) != 0x04034b50) {
      throw const PlaylistImportException(
        'Backup archive local file header for song.db is corrupted.',
      );
    }
    final localNameLen = data.getUint16(lh + 26, Endian.little);
    final localExtraLen = data.getUint16(lh + 28, Endian.little);
    final payloadStart = lh + 30 + localNameLen + localExtraLen;
    final payloadEnd = payloadStart + chosen.compressedSize;
    if (payloadStart < 0 || payloadEnd > zipBytes.length) {
      throw const PlaylistImportException(
        'Backup archive payload bounds for song.db are invalid.',
      );
    }

    final compressed = Uint8List.sublistView(zipBytes, payloadStart, payloadEnd);
    final Uint8List decompressed;
    if (chosen.method == 0) {
      decompressed = Uint8List.fromList(compressed);
    } else if (chosen.method == 8) {
      try {
        decompressed = Uint8List.fromList(
          ZLibDecoder(raw: true).convert(compressed),
        );
      } catch (_) {
        throw const PlaylistImportException(
          'Could not decompress song.db from backup archive.',
        );
      }
    } else {
      throw PlaylistImportException(
        'Unsupported ZIP compression method (${chosen.method}) in backup archive.',
      );
    }

    if (decompressed.isEmpty) {
      throw const PlaylistImportException(
        'Extracted song.db inside backup archive is empty.',
      );
    }
    return decompressed;
  }

  static int _findEndOfCentralDirectory(Uint8List bytes, ByteData data) {
    final minOffset = math.max(0, bytes.length - 65557);
    for (var i = bytes.length - 22; i >= minOffset; i--) {
      if (data.getUint32(i, Endian.little) == 0x06054b50) {
        return i;
      }
    }
    return -1;
  }

  Future<ImportResult> _importFromSqliteFile(
    String dbPath, {
    ImportSourceFormat? preferredFormat,
    void Function(ImportProgress progress)? onProgress,
  }) async {
    onProgress?.call(const ImportProgress(stage: 'Reading database...'));
    final header = await _readHeaderBytes(File(dbPath), 16);
    if (!_startsWithBytes(header, _sqliteMagic)) {
      throw const PlaylistImportException(
        'Selected database is corrupted or not a valid SQLite file.',
      );
    }

    Database? db;
    try {
      db = await openDatabase(
        dbPath,
        readOnly: true,
        singleInstance: false,
      );

      final tableRows = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table'",
      );
      final tablesByLower = <String, String>{};
      for (final row in tableRows) {
        final name = row['name']?.toString();
        if (name != null && name.isNotEmpty) {
          tablesByLower[name.toLowerCase()] = name;
        }
      }

      if (tablesByLower.containsKey('playlist_song_map') &&
          tablesByLower.containsKey('song') &&
          tablesByLower.containsKey('playlist')) {
        return await _readInnerTuneDatabase(
          db,
          tablesByLower,
          onProgress: onProgress,
        );
      }

      if (tablesByLower.containsKey('songplaylistmap') &&
          tablesByLower.containsKey('song') &&
          tablesByLower.containsKey('playlist')) {
        return await _readViMusicDatabase(
          db,
          tablesByLower,
          onProgress: onProgress,
        );
      }

      if (preferredFormat == ImportSourceFormat.innerTuneBackup &&
          tablesByLower.containsKey('song') &&
          tablesByLower.containsKey('playlist')) {
        return await _readInnerTuneDatabase(
          db,
          tablesByLower,
          onProgress: onProgress,
        );
      }

      throw const PlaylistImportException(
        'Unrecognized SQLite schema. Supported apps: ViMusic, ViTune, RiMusic, Muzza, InnerTune, OuterTune, and Metrolist.',
      );
    } on PlaylistImportException {
      rethrow;
    } on DatabaseException catch (e) {
      throw PlaylistImportException(
        'Could not read SQLite database: ${e.toString()}',
      );
    } finally {
      try {
        await db?.close();
      } catch (_) {}
    }
  }

  Future<Set<String>> _getTableColumns(Database db, String tableName) async {
    final rows = await db.rawQuery('PRAGMA table_info("$tableName")');
    return rows
        .map((r) => r['name']?.toString() ?? '')
        .where((n) => n.isNotEmpty)
        .toSet();
  }

  Future<ImportResult> _readViMusicDatabase(
    Database db,
    Map<String, String> tablesByLower, {
    void Function(ImportProgress progress)? onProgress,
  }) async {
    final songTable = tablesByLower['song']!;
    final playlistTable = tablesByLower['playlist']!;
    final mapTable = tablesByLower['songplaylistmap']!;

    final songCols = await _getTableColumns(db, songTable);
    final playlistCols = await _getTableColumns(db, playlistTable);
    final mapCols = await _getTableColumns(db, mapTable);

    if (!songCols.contains('id') ||
        !songCols.contains('title') ||
        !playlistCols.contains('id') ||
        !playlistCols.contains('name') ||
        !mapCols.contains('songId') ||
        !mapCols.contains('playlistId')) {
      throw const PlaylistImportException(
        'ViMusic/RiMusic database is missing expected Playlist/Song columns.',
      );
    }

    final artistCol = songCols.contains('artistsText')
        ? 'artistsText'
        : (songCols.contains('artist')
            ? 'artist'
            : (songCols.contains('artists') ? 'artists' : null));
    final durationTextCol =
        songCols.contains('durationText') ? 'durationText' : null;
    final durationIntCol = songCols.contains('duration') ? 'duration' : null;
    final thumbCol = songCols.contains('thumbnailUrl') ? 'thumbnailUrl' : null;
    final likedAtCol = songCols.contains('likedAt') ? 'likedAt' : null;
    final hasPosition = mapCols.contains('position');

    Song? buildSongFromRow(Map<String, Object?> row) {
      final rawId = row['id']?.toString().trim() ?? '';
      if (rawId.isEmpty) return null;
      final title = (row['title']?.toString() ?? '').trim();
      final rawArtist = artistCol != null
          ? (row[artistCol]?.toString() ?? '')
          : '';
      final artist = normalizeArtistString(
        rawArtist,
        fallback: 'Unknown Artist',
      );
      int duration = 0;
      if (durationTextCol != null) {
        duration = _parseDurationSeconds(row[durationTextCol]);
      }
      if (duration <= 0 && durationIntCol != null) {
        duration = _parseDurationSeconds(row[durationIntCol]);
      }
      final thumb = thumbCol != null ? (row[thumbCol]?.toString() ?? '').trim() : '';

      return Song(
        id: rawId,
        title: title.isEmpty ? 'Unknown Track' : title,
        artist: artist,
        duration: duration,
        thumbnailUrl: _resolveThumbnail(thumb, rawId),
      );
    }

    // Read playlists + tracks
    final playlistRows = await db.rawQuery(
      'SELECT id, name FROM "$playlistTable" ORDER BY id ASC',
    );
    final importedPlaylists = <({
      String title,
      String? description,
      String? author,
      String? thumbnailUrl,
      List<Song> songs,
    })>[];
    final likedSongs = <Song>[];
    final likedTimestamps = <String, DateTime>{};

    final orderByClause = hasPosition ? 'm.position ASC, m.rowid ASC' : 'm.rowid ASC';
    for (final plRow in playlistRows) {
      final plId = plRow['id'];
      final plName = (plRow['name']?.toString() ?? '').trim();
      if (plId == null) continue;

      final joinRows = await db.rawQuery(
        '''
        SELECT s.*
        FROM "$mapTable" m
        JOIN "$songTable" s ON s.id = m.songId
        WHERE m.playlistId = ?
        ORDER BY $orderByClause
        ''',
        [plId],
      );

      final songs = <Song>[];
      for (final row in joinRows) {
        final song = buildSongFromRow(row);
        if (song != null) songs.add(song);
      }

      if (isCanonicalFavouritePlaylistTitle(plName)) {
        likedSongs.addAll(songs);
        continue;
      }

      importedPlaylists.add((
        title: plName.isEmpty ? 'Imported Playlist' : plName,
        description: null,
        author: 'You',
        thumbnailUrl: songs.isNotEmpty ? songs.first.thumbnailUrl : null,
        songs: songs,
      ));
    }

    // Read liked songs (Song.likedAt IS NOT NULL, excluding -1 dislike sentinel)
    if (likedAtCol != null) {
      final likedRows = await db.rawQuery(
        'SELECT * FROM "$songTable" WHERE "$likedAtCol" IS NOT NULL AND "$likedAtCol" >= 0 ORDER BY "$likedAtCol" DESC',
      );
      for (final row in likedRows) {
        final song = buildSongFromRow(row);
        if (song == null) continue;
        likedSongs.add(song);
        final tsVal = row[likedAtCol];
        final tsMs = tsVal is int ? tsVal : int.tryParse(tsVal?.toString() ?? '');
        if (tsMs != null && tsMs > 0) {
          likedTimestamps[song.id] = DateTime.fromMillisecondsSinceEpoch(tsMs);
        }
      }
    }

    onProgress?.call(const ImportProgress(stage: 'Saving imported playlists...'));
    final favRes = likedSongs.isEmpty
        ? (added: 0, skippedDuplicates: 0)
        : await DatabaseService.mergeLikedSongs(
            likedSongs,
            timestamps: likedTimestamps,
          );
    final plRes = importedPlaylists.isEmpty
        ? (
            playlistsCreated: 0,
            playlistsMerged: 0,
            tracksAdded: 0,
            skippedDuplicates: 0,
          )
        : await DatabaseService.mergeImportedPlaylists(importedPlaylists);

    return ImportResult(
      format: ImportSourceFormat.viMusicDb,
      playlistsCreated: plRes.playlistsCreated,
      playlistsMerged: plRes.playlistsMerged,
      tracksAdded: plRes.tracksAdded,
      favoritesAdded: favRes.added,
      skippedDuplicates: favRes.skippedDuplicates + plRes.skippedDuplicates,
    );
  }

  Future<ImportResult> _readInnerTuneDatabase(
    Database db,
    Map<String, String> tablesByLower, {
    void Function(ImportProgress progress)? onProgress,
  }) async {
    final songTable = tablesByLower['song']!;
    final playlistTable = tablesByLower['playlist']!;
    final mapTable = tablesByLower['playlist_song_map'];
    final artistTable = tablesByLower['artist'];
    final songArtistMapTable = tablesByLower['song_artist_map'];

    final songCols = await _getTableColumns(db, songTable);
    final playlistCols = await _getTableColumns(db, playlistTable);
    if (!songCols.contains('id') ||
        !songCols.contains('title') ||
        !playlistCols.contains('id') ||
        !playlistCols.contains('name')) {
      throw const PlaylistImportException(
        'InnerTune/Metrolist database is missing expected playlist or song columns.',
      );
    }

    // Build O(1) songId -> artist display string lookup
    final songArtists = <String, List<String>>{};
    if (artistTable != null && songArtistMapTable != null) {
      final samCols = await _getTableColumns(db, songArtistMapTable);
      final artistCols = await _getTableColumns(db, artistTable);
      if (samCols.contains('songId') &&
          samCols.contains('artistId') &&
          artistCols.contains('id') &&
          artistCols.contains('name')) {
        final samOrder = samCols.contains('position')
            ? 'sam.songId, sam.position ASC, sam.rowid ASC'
            : 'sam.songId, sam.rowid ASC';
        final artistRows = await db.rawQuery(
          '''
          SELECT sam.songId AS songId, a.name AS artistName
          FROM "$songArtistMapTable" sam
          JOIN "$artistTable" a ON a.id = sam.artistId
          ORDER BY $samOrder
          ''',
        );
        for (final row in artistRows) {
          final songId = row['songId']?.toString() ?? '';
          final name = (row['artistName']?.toString() ?? '').trim();
          if (songId.isEmpty || name.isEmpty) continue;
          final list = songArtists.putIfAbsent(songId, () => <String>[]);
          if (!list.contains(name)) {
            list.add(name);
          }
        }
      }
    }

    final durationCol = songCols.contains('duration') ? 'duration' : null;
    final thumbCol = songCols.contains('thumbnailUrl') ? 'thumbnailUrl' : null;
    final albumCol = songCols.contains('albumName') ? 'albumName' : null;
    final albumIdCol = songCols.contains('albumId') ? 'albumId' : null;
    final likedCol = songCols.contains('liked') ? 'liked' : null;
    final likedDateCol = songCols.contains('likedDate') ? 'likedDate' : null;
    final inlineArtistCol = songCols.contains('artistsText')
        ? 'artistsText'
        : (songCols.contains('artistName') ? 'artistName' : null);

    Song? buildSongFromRow(Map<String, Object?> row) {
      final rawId = row['id']?.toString().trim() ?? '';
      if (rawId.isEmpty) return null;
      final title = (row['title']?.toString() ?? '').trim();
      final mappedArtists = songArtists[rawId];
      final fallbackArtist = inlineArtistCol != null
          ? (row[inlineArtistCol]?.toString() ?? '')
          : '';
      final rawArtist = (mappedArtists != null && mappedArtists.isNotEmpty)
          ? mappedArtists.join(', ')
          : fallbackArtist;
      final artist = normalizeArtistString(
        rawArtist,
        fallback: 'Unknown Artist',
      );
      final duration =
          durationCol != null ? _parseDurationSeconds(row[durationCol]) : 0;
      final thumb = thumbCol != null ? (row[thumbCol]?.toString() ?? '').trim() : '';

      return Song(
        id: rawId,
        title: title.isEmpty ? 'Unknown Track' : title,
        artist: artist,
        album: albumCol != null ? row[albumCol]?.toString() : null,
        albumId: albumIdCol != null ? row[albumIdCol]?.toString() : null,
        duration: duration,
        thumbnailUrl: _resolveThumbnail(thumb, rawId),
      );
    }

    final importedPlaylists = <({
      String title,
      String? description,
      String? author,
      String? thumbnailUrl,
      List<Song> songs,
    })>[];
    final likedSongs = <Song>[];
    final likedTimestamps = <String, DateTime>{};

    if (mapTable != null) {
      final mapCols = await _getTableColumns(db, mapTable);
      if (mapCols.contains('playlistId') && mapCols.contains('songId')) {
        final playlistRows = await db.rawQuery(
          'SELECT id, name FROM "$playlistTable" ORDER BY rowid ASC',
        );
        final mapOrder =
            mapCols.contains('position') ? 'm.position ASC, m.rowid ASC' : 'm.rowid ASC';
        for (final plRow in playlistRows) {
          final plId = plRow['id']?.toString();
          final plName = (plRow['name']?.toString() ?? '').trim();
          if (plId == null || plId.isEmpty) continue;

          final joinRows = await db.rawQuery(
            '''
            SELECT s.*
            FROM "$mapTable" m
            JOIN "$songTable" s ON s.id = m.songId
            WHERE m.playlistId = ?
            ORDER BY $mapOrder
            ''',
            [plId],
          );

          final songs = <Song>[];
          for (final row in joinRows) {
            final song = buildSongFromRow(row);
            if (song != null) songs.add(song);
          }

          if (isCanonicalFavouritePlaylistTitle(plName)) {
            likedSongs.addAll(songs);
            continue;
          }

          importedPlaylists.add((
            title: plName.isEmpty ? 'Imported Playlist' : plName,
            description: null,
            author: 'You',
            thumbnailUrl: songs.isNotEmpty ? songs.first.thumbnailUrl : null,
            songs: songs,
          ));
        }
      }
    }

    if (likedCol != null) {
      final likedOrder = likedDateCol != null
          ? 'ORDER BY "$likedDateCol" DESC, rowid ASC'
          : 'ORDER BY rowid ASC';
      final likedRows = await db.rawQuery(
        'SELECT * FROM "$songTable" WHERE "$likedCol" = 1 $likedOrder',
      );
      for (final row in likedRows) {
        final song = buildSongFromRow(row);
        if (song == null) continue;
        likedSongs.add(song);
        if (likedDateCol != null) {
          final rawTs = row[likedDateCol];
          final tsMs =
              rawTs is int ? rawTs : int.tryParse(rawTs?.toString() ?? '');
          if (tsMs != null && tsMs > 0) {
            likedTimestamps[song.id] = DateTime.fromMillisecondsSinceEpoch(tsMs);
          }
        }
      }
    }

    onProgress?.call(const ImportProgress(stage: 'Saving imported playlists...'));
    final favRes = likedSongs.isEmpty
        ? (added: 0, skippedDuplicates: 0)
        : await DatabaseService.mergeLikedSongs(
            likedSongs,
            timestamps: likedTimestamps,
          );
    final plRes = importedPlaylists.isEmpty
        ? (
            playlistsCreated: 0,
            playlistsMerged: 0,
            tracksAdded: 0,
            skippedDuplicates: 0,
          )
        : await DatabaseService.mergeImportedPlaylists(importedPlaylists);

    return ImportResult(
      format: ImportSourceFormat.innerTuneBackup,
      playlistsCreated: plRes.playlistsCreated,
      playlistsMerged: plRes.playlistsMerged,
      tracksAdded: plRes.tracksAdded,
      favoritesAdded: favRes.added,
      skippedDuplicates: favRes.skippedDuplicates + plRes.skippedDuplicates,
    );
  }

  // --- M3U / M3U8 Importer ---

  Future<ImportResult> importM3uString(
    String rawM3u, {
    String defaultPlaylistName = 'Imported M3U Playlist',
    void Function(ImportProgress progress)? onProgress,
    ImportCancellationToken? cancellationToken,
  }) async {
    onProgress?.call(const ImportProgress(stage: 'Parsing M3U playlist...'));
    final draft = parseM3uDraft(
      rawM3u,
      defaultPlaylistName: defaultPlaylistName,
    );
    if (draft.tracks.isEmpty) {
      throw const PlaylistImportException(
        'No tracks were found in this M3U playlist.',
      );
    }

    return _resolveAndSaveDrafts(
      format: ImportSourceFormat.m3u,
      drafts: [draft],
      onProgress: onProgress,
      cancellationToken: cancellationToken,
    );
  }

  @visibleForTesting
  static ParsedPlaylistDraft parseM3uDraft(
    String rawM3u, {
    String defaultPlaylistName = 'Imported M3U Playlist',
  }) {
    final cleaned = _stripBom(rawM3u);
    final lines = cleaned.split(RegExp(r'\r\n|\r|\n'));

    String playlistName = defaultPlaylistName.trim().isEmpty
        ? 'Imported M3U Playlist'
        : defaultPlaylistName.trim();
    int pendingDuration = 0;
    String pendingTitle = '';
    String pendingArtist = '';
    bool hasPendingExtInf = false;

    final tracks = <ParsedTrackEntry>[];

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      if (line.startsWith('#')) {
        if (line.toUpperCase().startsWith('#PLAYLIST:')) {
          final name = line.substring('#PLAYLIST:'.length).trim();
          if (name.isNotEmpty) playlistName = name;
        } else if (line.toUpperCase().startsWith('#EXTINF:')) {
          final parsed = _parseExtInfLine(line);
          pendingDuration = parsed.duration;
          pendingTitle = parsed.title;
          pendingArtist = parsed.artist;
          hasPendingExtInf = true;
        }
        continue;
      }

      final videoId = extractYouTubeVideoId(line);
      if (videoId != null) {
        final resolvedTitle =
            hasPendingExtInf && pendingTitle.isNotEmpty
                ? pendingTitle
                : 'Track $videoId';
        final resolvedArtist = hasPendingExtInf
            ? normalizeArtistString(
                pendingArtist,
                fallback: 'Unknown Artist',
              )
            : 'Unknown Artist';
        tracks.add(
          ParsedTrackEntry.resolved(
            Song(
              id: videoId,
              title: resolvedTitle,
              artist: resolvedArtist,
              duration: pendingDuration,
              thumbnailUrl: _defaultYtThumbnail(videoId),
            ),
          ),
        );
      } else {
        var title = hasPendingExtInf ? pendingTitle : '';
        var artist = hasPendingExtInf
            ? normalizeArtistString(pendingArtist)
            : '';
        if (title.isEmpty) {
          final derived = _deriveTitleArtistFromM3uTarget(line);
          title = derived.title;
          if (artist.isEmpty) {
            artist = normalizeArtistString(derived.artist);
          }
        }
        if (title.isNotEmpty) {
          tracks.add(
            ParsedTrackEntry.needsSearch(
              title: title,
              artist: artist,
              duration: pendingDuration,
            ),
          );
        }
      }

      pendingDuration = 0;
      pendingTitle = '';
      pendingArtist = '';
      hasPendingExtInf = false;
    }

    return ParsedPlaylistDraft(
      title: playlistName,
      tracks: tracks,
    );
  }

  static ({int duration, String artist, String title}) _parseExtInfLine(
    String line,
  ) {
    final body = line.substring('#EXTINF:'.length).trim();
    final commaIdx = _findFirstUnquotedComma(body);
    final metaPart =
        (commaIdx >= 0 ? body.substring(0, commaIdx) : body).trim();
    final displayPart =
        commaIdx >= 0 ? body.substring(commaIdx + 1).trim() : '';

    final durToken = metaPart.split(RegExp(r'\s+')).firstOrNull ?? '0';
    final durParsed = double.tryParse(durToken);
    final duration =
        (durParsed != null && durParsed.isFinite && durParsed > 0)
            ? durParsed.round()
            : 0;

    final split = _splitArtistAndTitle(displayPart);
    return (
      duration: duration,
      artist: normalizeArtistString(split.artist),
      title: split.title,
    );
  }

  static int _findFirstUnquotedComma(String input) {
    var inQuotes = false;
    for (var i = 0; i < input.length; i++) {
      final ch = input[i];
      if (ch == '"') {
        inQuotes = !inQuotes;
      } else if (ch == ',' && !inQuotes) {
        return i;
      }
    }
    return -1;
  }

  static ({String artist, String title}) _splitArtistAndTitle(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return (artist: '', title: '');
    for (final sep in const [' - ', ' – ', ' — ']) {
      final idx = trimmed.indexOf(sep);
      if (idx > 0 && idx + sep.length < trimmed.length) {
        return (
          artist: trimmed.substring(0, idx).trim(),
          title: trimmed.substring(idx + sep.length).trim(),
        );
      }
    }
    return (artist: '', title: trimmed);
  }

  static ({String artist, String title}) _deriveTitleArtistFromM3uTarget(
    String target,
  ) {
    // Skip opaque HTTP/HTTPS/Spotify URLs without readable track info
    final lower = target.toLowerCase();
    if (lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('spotify:')) {
      return (artist: '', title: '');
    }
    final normalized = target.replaceAll('\\', '/');
    var name = normalized.split('/').last.trim();
    name = name.replaceFirst(
      RegExp(r'\.(mp3|m4a|flac|wav|ogg|opus|aac|wma)$', caseSensitive: false),
      '',
    );
    return _splitArtistAndTitle(name);
  }

  // --- CSV Importer ---

  Future<ImportResult> importCsvString(
    String rawCsv, {
    String defaultPlaylistName = 'Imported CSV Playlist',
    void Function(ImportProgress progress)? onProgress,
    ImportCancellationToken? cancellationToken,
  }) async {
    onProgress?.call(const ImportProgress(stage: 'Parsing CSV playlist...'));
    final drafts = parseCsvDrafts(
      rawCsv,
      defaultPlaylistName: defaultPlaylistName,
    );
    if (drafts.isEmpty || drafts.every((d) => d.tracks.isEmpty)) {
      throw const PlaylistImportException(
        'No valid tracks were found in this CSV file.',
      );
    }

    return _resolveAndSaveDrafts(
      format: ImportSourceFormat.csv,
      drafts: drafts,
      onProgress: onProgress,
      cancellationToken: cancellationToken,
    );
  }

  @visibleForTesting
  static List<ParsedPlaylistDraft> parseCsvDrafts(
    String rawCsv, {
    String defaultPlaylistName = 'Imported CSV Playlist',
  }) {
    final cleaned = _stripBom(rawCsv).trim();
    if (cleaned.isEmpty) {
      throw const PlaylistImportException('Selected CSV file is empty.');
    }

    final firstLine = cleaned.split(RegExp(r'\r\n|\r|\n')).first;
    final delimiter = _detectCsvDelimiter(firstLine);
    final rows = parseCsvRows(cleaned, delimiter: delimiter);
    if (rows.length < 2) {
      throw const PlaylistImportException(
        'CSV file does not contain header and track rows.',
      );
    }

    final headers = rows.first;
    final normHeaders = headers.map(_normalizeCsvHeader).toList();

    int? findCol(List<String> candidates) {
      for (final candidate in candidates) {
        final idx = normHeaders.indexOf(candidate);
        if (idx >= 0) return idx;
      }
      return null;
    }

    final mediaIdCol = findCol([
      'mediaid',
      'videoid',
      'youtubeid',
      'youtubevideoid',
      'ytid',
      'songid',
      'id',
    ]);
    final urlCol = findCol([
      'url',
      'youtubeurl',
      'youtubemusicurl',
      'link',
      'trackurl',
      'uri',
      'trackuri',
    ]);
    final titleCol = findCol([
      'title',
      'trackname',
      'songname',
      'name',
      'song',
      'track',
    ]);
    final artistCol = findCol([
      'artists',
      'artist',
      'artistnames',
      'artistname',
      'artistsname',
      'artiststext',
      'author',
      'channel',
    ]);
    final durationCol = findCol([
      'duration',
      'durationseconds',
      'durationsec',
      'durationms',
      'trackdurationms',
      'length',
    ]);
    final thumbnailCol = findCol([
      'thumbnailurl',
      'thumbnail',
      'artwork',
      'cover',
      'albumimageurl',
      'imageurl',
    ]);
    final playlistCol = findCol([
      'playlistname',
      'playlist',
      'playlisttitle',
    ]);

    if (mediaIdCol == null && urlCol == null && titleCol == null) {
      throw const PlaylistImportException(
        'Could not find recognizable CSV headers (Title/Track Name, MediaId/VideoId, or URL).',
      );
    }

    final durationInMs =
        durationCol != null && normHeaders[durationCol].endsWith('ms');

    String cell(List<String> row, int? index) {
      if (index == null || index < 0 || index >= row.length) return '';
      return row[index].trim();
    }

    final groupedTracks = <String, List<ParsedTrackEntry>>{};
    final playlistOrder = <String>[];
    final fallbackTitle = defaultPlaylistName.trim().isEmpty
        ? 'Imported CSV Playlist'
        : defaultPlaylistName.trim();

    for (var r = 1; r < rows.length; r++) {
      final row = rows[r];
      if (row.every((c) => c.trim().isEmpty)) continue;

      final playlistRaw = cell(row, playlistCol);
      final playlistName =
          playlistRaw.isNotEmpty ? playlistRaw : fallbackTitle;

      final rawMediaId = cell(row, mediaIdCol);
      final rawUrl = cell(row, urlCol);
      final title = cell(row, titleCol);
      final artist = normalizeArtistString(cell(row, artistCol));
      final rawDuration = cell(row, durationCol);
      var duration = _parseDurationSeconds(rawDuration);
      if (durationInMs && duration > 0) {
        duration = (duration / 1000).round();
      }
      final thumb = cell(row, thumbnailCol);

      final videoId = extractYouTubeVideoId(rawMediaId) ??
          extractYouTubeVideoId(rawUrl);

      ParsedTrackEntry? entry;
      if (videoId != null) {
        entry = ParsedTrackEntry.resolved(
          Song(
            id: videoId,
            title: title.isNotEmpty ? title : 'Track $videoId',
            artist: artist.isNotEmpty ? artist : 'Unknown Artist',
            duration: duration,
            thumbnailUrl: _resolveThumbnail(thumb, videoId),
          ),
        );
      } else if (title.isNotEmpty) {
        entry = ParsedTrackEntry.needsSearch(
          title: title,
          artist: artist,
          duration: duration,
          thumbnailUrl: thumb,
        );
      }

      if (entry == null) continue;
      if (!groupedTracks.containsKey(playlistName)) {
        groupedTracks[playlistName] = <ParsedTrackEntry>[];
        playlistOrder.add(playlistName);
      }
      groupedTracks[playlistName]!.add(entry);
    }

    return playlistOrder
        .map(
          (name) => ParsedPlaylistDraft(
            title: name,
            tracks: groupedTracks[name]!,
          ),
        )
        .toList();
  }

  static String _normalizeCsvHeader(String raw) {
    return raw.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  }

  static String _detectCsvDelimiter(String headerLine) {
    final commaCols = parseCsvRows(headerLine, delimiter: ',').first.length;
    if (commaCols >= 2) return ',';
    final semiCols = parseCsvRows(headerLine, delimiter: ';').first.length;
    if (semiCols >= 2) return ';';
    final tabCols = parseCsvRows(headerLine, delimiter: '\t').first.length;
    if (tabCols >= 2) return '\t';
    return ',';
  }

  /// RFC 4180 compliant CSV parser supporting quoted fields, escaped `""`,
  /// and embedded commas or newlines.
  @visibleForTesting
  static List<List<String>> parseCsvRows(
    String input, {
    String delimiter = ',',
  }) {
    final rows = <List<String>>[];
    var currentRow = <String>[];
    final currentCell = StringBuffer();
    var inQuotes = false;
    var i = 0;

    while (i < input.length) {
      final ch = input[i];
      if (inQuotes) {
        if (ch == '"') {
          if (i + 1 < input.length && input[i + 1] == '"') {
            currentCell.write('"');
            i += 2;
            continue;
          }
          inQuotes = false;
          i++;
          continue;
        }
        currentCell.write(ch);
        i++;
        continue;
      }

      if (ch == '"') {
        if (currentCell.isEmpty) {
          inQuotes = true;
          i++;
          continue;
        }
        currentCell.write(ch);
        i++;
        continue;
      }

      if (ch == delimiter) {
        currentRow.add(currentCell.toString());
        currentCell.clear();
        i++;
        continue;
      }

      if (ch == '\r' || ch == '\n') {
        if (ch == '\r' && i + 1 < input.length && input[i + 1] == '\n') {
          i++;
        }
        currentRow.add(currentCell.toString());
        currentCell.clear();
        rows.add(currentRow);
        currentRow = <String>[];
        i++;
        continue;
      }

      currentCell.write(ch);
      i++;
    }

    if (currentCell.isNotEmpty || currentRow.isNotEmpty) {
      currentRow.add(currentCell.toString());
      rows.add(currentRow);
    }

    return rows;
  }

  // --- Bounded Concurrency Track Resolution ---

  Future<ImportResult> _resolveAndSaveDrafts({
    required ImportSourceFormat format,
    required List<ParsedPlaylistDraft> drafts,
    void Function(ImportProgress progress)? onProgress,
    ImportCancellationToken? cancellationToken,
  }) async {
    final unresolvedTasks = <({String queryKey, String query, ParsedTrackEntry entry})>[];
    final seenQueries = <String>{};

    for (final draft in drafts) {
      for (final entry in draft.tracks) {
        if (entry.resolvedSong != null) continue;
        final key =
            '${entry.title.trim().toLowerCase()}::${entry.artist.trim().toLowerCase()}';
        if (seenQueries.add(key)) {
          final query = entry.artist.isNotEmpty
              ? '${entry.title} ${entry.artist}'
              : entry.title;
          unresolvedTasks.add((queryKey: key, query: query, entry: entry));
        }
      }
    }

    final resolvedCache = <String, Song?>{};
    final totalToResolve = unresolvedTasks.length;
    var processed = 0;
    var matchedCount = 0;
    var skippedCount = 0;

    if (totalToResolve > 0) {
      onProgress?.call(
        ImportProgress(
          stage: 'Matching tracks on YouTube Music...',
          processed: 0,
          total: totalToResolve,
        ),
      );

      var nextIndex = 0;
      final workerCount = math.min(maxConcurrentSearches, totalToResolve);

      Future<void> runWorker() async {
        while (true) {
          if (cancellationToken?.isCancelled == true) return;
          final idx = nextIndex++;
          if (idx >= totalToResolve) return;

          final task = unresolvedTasks[idx];
          Song? match;
          try {
            final res = await _searchTrack(task.query);
            match = _pickBestSearchMatch(res, task.entry);
          } catch (_) {
            match = null;
          }

          if (cancellationToken?.isCancelled == true) return;

          resolvedCache[task.queryKey] = match;
          processed++;
          if (match != null) {
            matchedCount++;
          } else {
            skippedCount++;
          }

          final label = task.entry.artist.isNotEmpty
              ? '${task.entry.title} — ${task.entry.artist}'
              : task.entry.title;
          onProgress?.call(
            ImportProgress(
              stage: 'Matching tracks on YouTube Music...',
              processed: processed,
              total: totalToResolve,
              matched: matchedCount,
              skipped: skippedCount,
              currentTrackLabel: label,
            ),
          );
        }
      }

      await Future.wait(List.generate(workerCount, (_) => runWorker()));
    }

    if (cancellationToken?.isCancelled == true) {
      return ImportResult(format: format, cancelled: true);
    }

    final unmatchedLabels = <String>[];
    var totalUnmatched = 0;
    final favoriteSongsToMerge = <Song>[];
    final playlistsToMerge = <({
      String title,
      String? description,
      String? author,
      String? thumbnailUrl,
      List<Song> songs,
    })>[];

    for (final draft in drafts) {
      final songs = <Song>[];
      for (final entry in draft.tracks) {
        if (entry.resolvedSong != null) {
          final s = entry.resolvedSong!;
          final cleanArtist = normalizeArtistString(
            s.artist,
            fallback: 'Unknown Artist',
          );
          songs.add(cleanArtist == s.artist ? s : s.copyWith(artist: cleanArtist));
          continue;
        }
        final key =
            '${entry.title.trim().toLowerCase()}::${entry.artist.trim().toLowerCase()}';
        final matched = resolvedCache[key];
        if (matched != null) {
          songs.add(
            matched.copyWith(
              artist: normalizeArtistString(
                matched.artist,
                fallback: 'Unknown Artist',
              ),
              duration:
                  matched.duration > 0 ? matched.duration : entry.duration,
              thumbnailUrl: matched.thumbnailUrl.isNotEmpty
                  ? matched.thumbnailUrl
                  : _resolveThumbnail(entry.thumbnailUrl, matched.id),
            ),
          );
        } else {
          totalUnmatched++;
          final label = entry.artist.isNotEmpty
              ? '${entry.title} — ${entry.artist}'
              : entry.title;
          if (unmatchedLabels.length < 25) {
            unmatchedLabels.add(label);
          }
        }
      }

      if (songs.isNotEmpty) {
        if (isCanonicalFavouritePlaylistTitle(draft.title)) {
          favoriteSongsToMerge.addAll(songs);
        } else {
          playlistsToMerge.add((
            title: draft.title,
            description: null,
            author: 'You',
            thumbnailUrl: songs.first.thumbnailUrl,
            songs: songs,
          ));
        }
      }
    }

    if (favoriteSongsToMerge.isEmpty && playlistsToMerge.isEmpty) {
      return ImportResult(
        format: format,
        skippedUnmatched: totalUnmatched,
        unmatchedTrackLabels: unmatchedLabels,
      );
    }

    onProgress?.call(
      ImportProgress(
        stage: 'Saving playlists...',
        processed: totalToResolve,
        total: totalToResolve,
        matched: matchedCount,
        skipped: skippedCount,
      ),
    );
    final favRes = favoriteSongsToMerge.isEmpty
        ? (added: 0, skippedDuplicates: 0)
        : await DatabaseService.mergeLikedSongs(favoriteSongsToMerge);
    final merged = playlistsToMerge.isEmpty
        ? (
            playlistsCreated: 0,
            playlistsMerged: 0,
            tracksAdded: 0,
            skippedDuplicates: 0,
          )
        : await DatabaseService.mergeImportedPlaylists(playlistsToMerge);

    return ImportResult(
      format: format,
      playlistsCreated: merged.playlistsCreated,
      playlistsMerged: merged.playlistsMerged,
      tracksAdded: merged.tracksAdded,
      favoritesAdded: favRes.added,
      skippedDuplicates: favRes.skippedDuplicates + merged.skippedDuplicates,
      skippedUnmatched: totalUnmatched,
      unmatchedTrackLabels: unmatchedLabels,
    );
  }

  static Song? _pickBestSearchMatch(SearchResult result, ParsedTrackEntry entry) {
    final candidates = <Song>[
      ...result.songs,
      ...result.videos,
    ];
    if (candidates.isEmpty) return null;

    final targetTitle = _normalizeTokens(entry.title);
    final targetArtist = _normalizeTokens(entry.artist);

    Song best = candidates.first;
    var bestScore = -1;

    for (final candidate in candidates.take(5)) {
      final candTitle = _normalizeTokens(candidate.title);
      final candArtist = _normalizeTokens(candidate.artist);
      var score = 0;

      for (final token in targetTitle) {
        if (candTitle.contains(token)) score += 3;
      }
      for (final token in targetArtist) {
        if (candArtist.contains(token) || candTitle.contains(token)) score += 2;
      }
      if (candTitle.length == targetTitle.length &&
          candTitle.containsAll(targetTitle)) {
        score += 4;
      }
      if (score > bestScore) {
        bestScore = score;
        best = candidate;
      }
    }

    return best;
  }

  static Set<String> _normalizeTokens(String text) {
    return text
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .split(RegExp(r'\s+'))
        .where((t) => t.length >= 2)
        .toSet();
  }

  // --- YouTube / YT Music Playlist URL Importer ---

  /// Extracts a YouTube / YT Music playlist ID from a pasted playlist URL.
  static String? extractYouTubePlaylistId(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return null;

    final withScheme = trimmed.contains('://') ? trimmed : 'https://$trimmed';
    final uri = Uri.tryParse(withScheme);
    if (uri == null || uri.host.isEmpty) return null;

    final host = uri.host.toLowerCase();
    final isYouTubeHost = host == 'youtube.com' ||
        host == 'www.youtube.com' ||
        host == 'm.youtube.com' ||
        host == 'music.youtube.com' ||
        host == 'youtu.be' ||
        host == 'www.youtu.be';
    if (!isYouTubeHost) return null;

    final listId = uri.queryParameters['list']?.trim();
    if (listId == null || !_playlistIdPattern.hasMatch(listId)) {
      return null;
    }
    return listId;
  }

  Future<ImportResult> importFromYouTubeUrl(
    String rawUrl, {
    void Function(ImportProgress progress)? onProgress,
    ImportCancellationToken? cancellationToken,
  }) async {
    final playlistId = extractYouTubePlaylistId(rawUrl);
    if (playlistId == null) {
      throw const PlaylistImportException(
        'Enter a valid youtube.com, music.youtube.com, or youtu.be URL with a list= playlist ID.',
      );
    }

    onProgress?.call(
      const ImportProgress(stage: 'Fetching YouTube playlist...'),
    );

    final fetched = await _playlistFetcher(playlistId);
    if (cancellationToken?.isCancelled == true) {
      return const ImportResult(
        format: ImportSourceFormat.youtubePlaylist,
        cancelled: true,
      );
    }

    if (fetched == null || fetched.songs.isEmpty) {
      throw const PlaylistImportException(
        'Could not load tracks from that YouTube playlist. Make sure it is public or unlisted and try again.',
      );
    }

    final cleanTitle = fetched.title.trim().isNotEmpty
        ? fetched.title.trim()
        : 'YouTube Playlist';
    final sanitizedSongs = fetched.songs.map((s) {
      final cleanArtist = normalizeArtistString(
        s.artist,
        fallback: 'Unknown Artist',
      );
      return cleanArtist == s.artist ? s : s.copyWith(artist: cleanArtist);
    }).toList();

    if (isCanonicalFavouritePlaylistTitle(cleanTitle)) {
      final favRes = await DatabaseService.mergeLikedSongs(sanitizedSongs);
      return ImportResult(
        format: ImportSourceFormat.youtubePlaylist,
        favoritesAdded: favRes.added,
        skippedDuplicates: favRes.skippedDuplicates,
      );
    }

    final merged = await DatabaseService.mergeImportedPlaylists([
      (
        title: cleanTitle,
        description: fetched.description,
        author: fetched.author ?? 'YouTube Music',
        thumbnailUrl: fetched.thumbnailUrl.isNotEmpty
            ? fetched.thumbnailUrl
            : sanitizedSongs.first.thumbnailUrl,
        songs: sanitizedSongs,
      ),
    ]);

    return ImportResult(
      format: ImportSourceFormat.youtubePlaylist,
      playlistsCreated: merged.playlistsCreated,
      playlistsMerged: merged.playlistsMerged,
      tracksAdded: merged.tracksAdded,
      skippedDuplicates: merged.skippedDuplicates,
    );
  }

  // --- Shared Parsers & Helpers ---

  /// Extracts a strict 11-character YouTube `videoId` from a YouTube/YT Music
  /// URL or bare 11-character ID string.
  static String? extractYouTubeVideoId(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    if (_youtubeVideoIdPattern.hasMatch(trimmed)) {
      return trimmed;
    }

    final looksLikeUrl = trimmed.contains('://') ||
        trimmed.startsWith('www.') ||
        trimmed.startsWith('music.youtube.') ||
        trimmed.startsWith('youtube.') ||
        trimmed.startsWith('youtu.be/');
    if (!looksLikeUrl) return null;

    final withScheme = trimmed.contains('://') ? trimmed : 'https://$trimmed';
    final uri = Uri.tryParse(withScheme);
    if (uri == null || uri.host.isEmpty) return null;

    final host = uri.host.toLowerCase();
    if (host == 'youtu.be' || host == 'www.youtu.be') {
      final seg = uri.pathSegments.firstOrNull?.trim() ?? '';
      return _youtubeVideoIdPattern.hasMatch(seg) ? seg : null;
    }

    final isYtHost = host == 'youtube.com' ||
        host == 'www.youtube.com' ||
        host == 'm.youtube.com' ||
        host == 'music.youtube.com' ||
        host == 'youtube-nocookie.com' ||
        host == 'www.youtube-nocookie.com';
    if (!isYtHost) return null;

    final vParam = uri.queryParameters['v']?.trim();
    if (vParam != null && _youtubeVideoIdPattern.hasMatch(vParam)) {
      return vParam;
    }

    if (uri.pathSegments.length >= 2) {
      final kind = uri.pathSegments[0].toLowerCase();
      if (kind == 'shorts' ||
          kind == 'embed' ||
          kind == 'v' ||
          kind == 'live') {
        final candidate = uri.pathSegments[1].trim();
        if (_youtubeVideoIdPattern.hasMatch(candidate)) {
          return candidate;
        }
      }
    }
    return null;
  }

  static int _parseDurationSeconds(Object? raw) {
    if (raw == null) return 0;
    if (raw is int) return raw < 0 ? 0 : raw;
    if (raw is num) {
      if (!raw.isFinite || raw <= 0) return 0;
      return raw.round();
    }
    final text = raw.toString().trim();
    if (text.isEmpty) return 0;

    final numeric = double.tryParse(text);
    if (numeric != null) {
      return (numeric.isFinite && numeric > 0) ? numeric.round() : 0;
    }

    final parts = text.split(':').map((e) => int.tryParse(e.trim())).toList();
    if (parts.any((e) => e == null)) return 0;
    if (parts.length == 2) {
      return math.max(0, parts[0]! * 60 + parts[1]!);
    }
    if (parts.length == 3) {
      return math.max(0, parts[0]! * 3600 + parts[1]! * 60 + parts[2]!);
    }
    return 0;
  }

  static String _defaultYtThumbnail(String videoId) {
    if (_youtubeVideoIdPattern.hasMatch(videoId)) {
      return 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg';
    }
    return '';
  }

  static String _resolveThumbnail(String rawThumb, String videoId) {
    if (rawThumb.startsWith('http://') || rawThumb.startsWith('https://')) {
      return rawThumb;
    }
    return _defaultYtThumbnail(videoId);
  }

  static String _stripBom(String value) {
    if (value.startsWith('\uFEFF')) {
      return value.substring(1);
    }
    return value;
  }

  static String? _derivePlaylistNameFromFilename(String pathOrName) {
    var base = pathOrName.replaceAll('\\', '/').split('/').last.trim();
    if (base.isEmpty) return null;
    base = base.replaceFirst(
      RegExp(
        r'\.(melody\.json|json|m3u8|m3u|csv|db|sqlite|backup)$',
        caseSensitive: false,
      ),
      '',
    );
    // Strip our internal import_<timestamp>_ prefix if present
    base = base.replaceFirst(RegExp(r'^import_\d+_'), '');
    final cleaned = base.replaceAll('_', ' ').trim();
    return cleaned.isEmpty ? null : cleaned;
  }

  static bool _looksLikeCsvHeader(String text) {
    final firstLine = text.split(RegExp(r'\r\n|\r|\n')).first.toLowerCase();
    return (firstLine.contains(',') ||
            firstLine.contains(';') ||
            firstLine.contains('\t')) &&
        (firstLine.contains('title') ||
            firstLine.contains('track') ||
            firstLine.contains('mediaid') ||
            firstLine.contains('videoid') ||
            firstLine.contains('artist') ||
            firstLine.contains('playlist'));
  }

  static bool _looksLikePlainPlaylistLines(String text) {
    final lines = text
        .split(RegExp(r'\r\n|\r|\n'))
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty && !l.startsWith('#'))
        .take(5)
        .toList();
    if (lines.isEmpty) return false;
    return lines.any((l) => extractYouTubeVideoId(l) != null);
  }

  static Future<Uint8List> _readHeaderBytes(File file, int count) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in file.openRead(0, count)) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  static bool _startsWithBytes(List<int> data, List<int> prefix) {
    if (data.length < prefix.length) return false;
    for (var i = 0; i < prefix.length; i++) {
      if (data[i] != prefix[i]) return false;
    }
    return true;
  }

  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }
}

class _ZipCentralEntry {
  final String name;
  final int method;
  final int compressedSize;
  final int localHeaderOffset;

  const _ZipCentralEntry({
    required this.name,
    required this.method,
    required this.compressedSize,
    required this.localHeaderOffset,
  });
}
