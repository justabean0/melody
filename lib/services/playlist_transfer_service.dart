import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../models/song.dart';
import '../utils/artist_utils.dart';
import 'database_service.dart';
import 'log_service.dart';

enum PlaylistExportFormat {
  m3u,
  csv,
}

class ExportResult {
  final bool saved;
  final bool cancelled;
  final String? displayName;
  final String? uri;
  final int playlistsCount;
  final int tracksCount;

  const ExportResult({
    required this.saved,
    this.cancelled = false,
    this.displayName,
    this.uri,
    this.playlistsCount = 0,
    this.tracksCount = 0,
  });
}

class PickedImportFile {
  final bool cancelled;
  final String? tempFilePath;
  final String? displayName;
  final String? uri;
  final int sizeBytes;

  const PickedImportFile({
    required this.cancelled,
    this.tempFilePath,
    this.displayName,
    this.uri,
    this.sizeBytes = 0,
  });
}

class AutoBackupMirrorResult {
  final bool mirrored;
  final String? relativePath;
  final String? reason;

  const AutoBackupMirrorResult({
    required this.mirrored,
    this.relativePath,
    this.reason,
  });
}

class PlaylistTransferService {
  static final PlaylistTransferService _instance =
      PlaylistTransferService._internal();
  factory PlaylistTransferService() => _instance;
  PlaylistTransferService._internal()
      : _channel = const MethodChannel(channelName);

  @visibleForTesting
  PlaylistTransferService.forTesting({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'com.melody.music/playlist_transfer';
  static const int currentBackupSchemaVersion = 1;
  static const String autoBackupFileName = 'melody_playlists_backup.json';

  final MethodChannel _channel;
  StreamSubscription<void>? _librarySubscription;
  Timer? _autoBackupDebounce;
  bool _isMirroring = false;
  bool _mirrorRequestedAgain = false;

  /// Notifies listeners (such as Settings) when an auto-backup timestamp updates.
  final ValueNotifier<DateTime?> lastAutoBackupNotifier =
      ValueNotifier<DateTime?>(null);

  /// Initializes the reactive listener for auto-backup mirroring whenever
  /// playlists or Favourite Songs change.
  void init() {
    lastAutoBackupNotifier.value = DatabaseService.getLastAutoBackupAt();
    _librarySubscription ??= DatabaseService.onLibraryDataChanged.listen((_) {
      scheduleAutoBackupIfEnabled();
    });
  }

  void dispose() {
    _autoBackupDebounce?.cancel();
    _autoBackupDebounce = null;
    _librarySubscription?.cancel();
    _librarySubscription = null;
  }

  void scheduleAutoBackupIfEnabled() {
    if (!DatabaseService.getAutoBackupEnabled()) return;
    _autoBackupDebounce?.cancel();
    _autoBackupDebounce = Timer(const Duration(milliseconds: 600), () {
      unawaited(mirrorBackupIfEnabled());
    });
  }

  Future<AutoBackupMirrorResult> mirrorBackupIfEnabled() async {
    if (!DatabaseService.getAutoBackupEnabled()) {
      return const AutoBackupMirrorResult(
        mirrored: false,
        reason: 'disabled',
      );
    }
    return mirrorBackupNow();
  }

  Future<AutoBackupMirrorResult> mirrorBackupNow() async {
    if (_isMirroring) {
      _mirrorRequestedAgain = true;
      return const AutoBackupMirrorResult(
        mirrored: false,
        reason: 'in_progress',
      );
    }
    _isMirroring = true;
    try {
      final jsonPayload = buildFullBackupJson();
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'mirrorBackupToDocuments',
        {
          'fileName': autoBackupFileName,
          'content': jsonPayload,
        },
      );
      final mirrored = raw?['mirrored'] == true;
      final relativePath = raw?['relativePath']?.toString();
      final reason = raw?['reason']?.toString();
      if (mirrored) {
        final now = DateTime.now();
        await DatabaseService.setLastAutoBackupAt(now);
        lastAutoBackupNotifier.value = now;
      }
      return AutoBackupMirrorResult(
        mirrored: mirrored,
        relativePath: relativePath,
        reason: reason,
      );
    } on MissingPluginException {
      return const AutoBackupMirrorResult(
        mirrored: false,
        reason: 'platform_unavailable',
      );
    } catch (e) {
      LogService.warning(
        'Auto-backup mirror failed: $e',
        tag: 'PlaylistTransferService',
      );
      return AutoBackupMirrorResult(
        mirrored: false,
        reason: e.toString(),
      );
    } finally {
      _isMirroring = false;
      if (_mirrorRequestedAgain) {
        _mirrorRequestedAgain = false;
        if (DatabaseService.getAutoBackupEnabled()) {
          unawaited(mirrorBackupNow());
        }
      }
    }
  }

  /// Builds the versioned `.melody.json` full library backup payload
  /// containing Favourite Songs and all custom playlists.
  String buildFullBackupJson({DateTime? exportedAt}) {
    final now = (exportedAt ?? DateTime.now()).toUtc();
    final nowIso = now.toIso8601String();
    final favorites = DatabaseService.getLikedSongs();
    final likedTimestamps = DatabaseService.getLikedTimestamps();
    final playlists = DatabaseService.getPlaylists();

    final favoriteEntries = favorites.map((song) {
      final created = likedTimestamps[song.id]?.toUtc().toIso8601String() ?? nowIso;
      return _songToBackupMap(song, createdAtIso: created);
    }).toList();

    final playlistEntries = playlists.map((playlist) {
      final plCreated = _createdAtFromPlaylistId(playlist.id) ?? now;
      final plCreatedIso = plCreated.toUtc().toIso8601String();
      return {
        'id': playlist.id,
        'title': playlist.title,
        if (playlist.description != null && playlist.description!.isNotEmpty)
          'description': playlist.description,
        if (playlist.author != null && playlist.author!.isNotEmpty)
          'author': playlist.author,
        'thumbnailUrl': playlist.thumbnailUrl,
        'createdAt': plCreatedIso,
        'songs': playlist.songs
            .map((s) => _songToBackupMap(s, createdAtIso: plCreatedIso))
            .toList(),
      };
    }).toList();

    final payload = {
      'schemaVersion': currentBackupSchemaVersion,
      'app': 'Melody',
      'exportedAt': nowIso,
      'favorites': favoriteEntries,
      'playlists': playlistEntries,
    };

    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  static Map<String, dynamic> _songToBackupMap(
    Song song, {
    required String createdAtIso,
  }) {
    final cleanArtist = normalizeArtistString(
      song.artist,
      fallback: 'Unknown Artist',
    );
    return {
      'videoId': song.id,
      'title': song.title,
      'artist': cleanArtist,
      'duration': song.duration,
      'thumbnailUrl': song.thumbnailUrl,
      'createdAt': createdAtIso,
      if (song.artistId != null && song.artistId!.isNotEmpty)
        'artistId': song.artistId,
      if (song.album != null && song.album!.isNotEmpty) 'album': song.album,
      if (song.albumId != null && song.albumId!.isNotEmpty)
        'albumId': song.albumId,
      if (song.isVideo) 'isVideo': true,
      if (song.isPodcast) 'isPodcast': true,
      if (song.isLocal) 'isLocal': true,
      if (song.localUri != null && song.localUri!.isNotEmpty)
        'localUri': song.localUri,
    };
  }

  static DateTime? _createdAtFromPlaylistId(String id) {
    if (!id.startsWith('pl_')) return null;
    final parts = id.split('_');
    if (parts.length < 2) return null;
    final raw = int.tryParse(parts[1]);
    if (raw == null || raw <= 0) return null;
    // Support both millisecond (~13 digits) and microsecond (~16 digits) IDs
    if (raw > 100000000000000) {
      return DateTime.fromMicrosecondsSinceEpoch(raw, isUtc: true);
    }
    return DateTime.fromMillisecondsSinceEpoch(raw, isUtc: true);
  }

  /// Builds an Extended M3U (`.m3u`) playlist string.
  String buildM3u({
    required String playlistTitle,
    required List<Song> songs,
  }) {
    final buf = StringBuffer();
    buf.writeln('#EXTM3U');
    final safeTitle = _stripLineBreaks(playlistTitle).trim();
    if (safeTitle.isNotEmpty) {
      buf.writeln('#PLAYLIST:$safeTitle');
    }
    for (final song in songs) {
      final duration = song.duration < 0 ? 0 : song.duration;
      final artist = normalizeArtistString(_stripLineBreaks(song.artist));
      final title = _stripLineBreaks(song.title).trim();
      final displayArtist = artist.isEmpty ? 'Unknown Artist' : artist;
      final displayTitle = title.isEmpty ? 'Unknown Track' : title;
      buf.writeln('#EXTINF:$duration,$displayArtist - $displayTitle');
      if (song.isLocal && song.hasLocalSource) {
        buf.writeln(_stripLineBreaks(song.localUri!));
      } else {
        buf.writeln('https://music.youtube.com/watch?v=${song.id}');
      }
    }
    return buf.toString();
  }

  /// Builds a RiMusic / Metrolist / spreadsheet compatible `.csv` string.
  String buildCsv({
    required String playlistTitle,
    required List<Song> songs,
  }) {
    final buf = StringBuffer();
    buf.writeln('PlaylistName,MediaId,Title,Artists,Duration,ThumbnailUrl');
    final cleanPlaylistName =
        playlistTitle.trim().isEmpty ? 'Melody Playlist' : playlistTitle.trim();

    for (final song in songs) {
      final cleanArtist = normalizeArtistString(
        song.artist,
        fallback: 'Unknown Artist',
      );
      final row = [
        _escapeCsvField(cleanPlaylistName),
        _escapeCsvField(song.id),
        _escapeCsvField(song.title),
        _escapeCsvField(cleanArtist),
        _escapeCsvField((song.duration < 0 ? 0 : song.duration).toString()),
        _escapeCsvField(song.thumbnailUrl),
      ].join(',');
      buf.writeln(row);
    }
    return buf.toString();
  }

  static String _escapeCsvField(String value) {
    final needsQuotes = value.contains(',') ||
        value.contains('"') ||
        value.contains('\n') ||
        value.contains('\r');
    if (!needsQuotes) return value;
    final escaped = value.replaceAll('"', '""');
    return '"$escaped"';
  }

  static String _stripLineBreaks(String value) {
    return value.replaceAll(RegExp(r'[\r\n]+'), ' ');
  }

  static String sanitizeExportFileStem(String raw) {
    final cleaned = raw
        .replaceAll(RegExp(r'[/\\:*?"<>|\x00-\x1F]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleaned.isEmpty) return 'melody_playlist';
    return cleaned.length > 64 ? cleaned.substring(0, 64).trim() : cleaned;
  }

  /// Exports all playlists + Favourite Songs as `.melody.json` via Android SAF.
  Future<ExportResult> exportFullBackup({DateTime? now}) async {
    final date = now ?? DateTime.now();
    final stamp =
        '${date.year.toString().padLeft(4, '0')}${date.month.toString().padLeft(2, '0')}${date.day.toString().padLeft(2, '0')}';
    final favorites = DatabaseService.getLikedSongs();
    final playlists = DatabaseService.getPlaylists();
    final jsonContent = buildFullBackupJson(exportedAt: date);
    final trackTotal = favorites.length +
        playlists.fold<int>(0, (sum, p) => sum + p.songs.length);

    final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
      'createDocument',
      {
        'suggestedName': 'melody_backup_$stamp.melody.json',
        'mimeType': 'application/json',
        'content': jsonContent,
      },
    );

    final cancelled = raw?['cancelled'] == true;
    final saved = raw?['saved'] == true;
    return ExportResult(
      saved: saved,
      cancelled: cancelled || !saved,
      displayName: raw?['displayName']?.toString(),
      uri: raw?['uri']?.toString(),
      playlistsCount: playlists.length + (favorites.isNotEmpty ? 1 : 0),
      tracksCount: trackTotal,
    );
  }

  /// Exports a single playlist (including Favourite Songs) as `.m3u` or `.csv` via SAF.
  Future<ExportResult> exportPlaylist({
    required String playlistTitle,
    required List<Song> songs,
    required PlaylistExportFormat format,
  }) async {
    final stem = sanitizeExportFileStem(playlistTitle);
    final String suggestedName;
    final String mimeType;
    final String content;

    switch (format) {
      case PlaylistExportFormat.m3u:
        suggestedName = '$stem.m3u';
        mimeType = 'audio/x-mpegurl';
        content = buildM3u(playlistTitle: playlistTitle, songs: songs);
        break;
      case PlaylistExportFormat.csv:
        suggestedName = '$stem.csv';
        mimeType = 'text/csv';
        content = buildCsv(playlistTitle: playlistTitle, songs: songs);
        break;
    }

    final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
      'createDocument',
      {
        'suggestedName': suggestedName,
        'mimeType': mimeType,
        'content': content,
      },
    );

    final cancelled = raw?['cancelled'] == true;
    final saved = raw?['saved'] == true;
    return ExportResult(
      saved: saved,
      cancelled: cancelled || !saved,
      displayName: raw?['displayName']?.toString(),
      uri: raw?['uri']?.toString(),
      playlistsCount: 1,
      tracksCount: songs.length,
    );
  }

  /// Launches Android SAF file picker (`ACTION_OPEN_DOCUMENT`) and copies the
  /// selected file into app temp cache for safe inspection and cleanup.
  Future<PickedImportFile> pickImportFile() async {
    final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>('openDocument');
    if (raw == null || raw['cancelled'] == true) {
      return const PickedImportFile(cancelled: true);
    }
    return PickedImportFile(
      cancelled: false,
      tempFilePath: raw['tempFilePath']?.toString(),
      displayName: raw['displayName']?.toString(),
      uri: raw['uri']?.toString(),
      sizeBytes: (raw['sizeBytes'] as num?)?.toInt() ?? 0,
    );
  }

  /// Extracts `song.db` from a `.backup` ZIP archive via native `ZipInputStream`.
  Future<String> extractBackupZipNative(String zipPath) async {
    final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
      'extractBackupZip',
      {'zipPath': zipPath},
    );
    final path = raw?['extractedDbPath']?.toString();
    if (path == null || path.isEmpty) {
      throw const FormatException('Backup archive does not contain song.db.');
    }
    return path;
  }
}
