import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../models/song.dart';
import '../utils/artist_utils.dart';
import 'database_service.dart';

class AudioPermissionStatus {
  final bool granted;
  final bool permanentlyDenied;

  const AudioPermissionStatus({
    required this.granted,
    required this.permanentlyDenied,
  });
}

class LocalAudioMatch {
  final String contentUri;
  final String? videoId;
  final String title;
  final String artist;
  final int durationSeconds;
  final String? thumbnailUrl;
  final String? localThumbnailPath;
  final bool isMelodyDownload;

  const LocalAudioMatch({
    required this.contentUri,
    this.videoId,
    required this.title,
    required this.artist,
    this.durationSeconds = 0,
    this.thumbnailUrl,
    this.localThumbnailPath,
    this.isMelodyDownload = false,
  });
}

class LocalAudioTrack {
  final String id;
  final String contentUri;
  final String title;
  final String artist;
  final String? album;
  final int durationMs;
  final int dateAdded;
  final String relativePath;
  final String displayName;
  final bool isMelodyDownload;
  final String? albumArtUri;
  final String? videoId;
  final String? thumbnailUrl;
  final String? localThumbnailPath;
  final String? artistId;

  const LocalAudioTrack({
    required this.id,
    required this.contentUri,
    required this.title,
    required this.artist,
    this.album,
    this.durationMs = 0,
    this.dateAdded = 0,
    this.relativePath = '',
    this.displayName = '',
    this.isMelodyDownload = false,
    this.albumArtUri,
    this.videoId,
    this.thumbnailUrl,
    this.localThumbnailPath,
    this.artistId,
  });

  LocalAudioTrack copyWith({
    String? id,
    String? contentUri,
    String? title,
    String? artist,
    String? album,
    int? durationMs,
    int? dateAdded,
    String? relativePath,
    String? displayName,
    bool? isMelodyDownload,
    String? albumArtUri,
    String? videoId,
    String? thumbnailUrl,
    String? localThumbnailPath,
    String? artistId,
  }) {
    return LocalAudioTrack(
      id: id ?? this.id,
      contentUri: contentUri ?? this.contentUri,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      durationMs: durationMs ?? this.durationMs,
      dateAdded: dateAdded ?? this.dateAdded,
      relativePath: relativePath ?? this.relativePath,
      displayName: displayName ?? this.displayName,
      isMelodyDownload: isMelodyDownload ?? this.isMelodyDownload,
      albumArtUri: albumArtUri ?? this.albumArtUri,
      videoId: videoId ?? this.videoId,
      thumbnailUrl: thumbnailUrl ?? this.thumbnailUrl,
      localThumbnailPath: localThumbnailPath ?? this.localThumbnailPath,
      artistId: artistId ?? this.artistId,
    );
  }

  factory LocalAudioTrack.fromMap(Map<dynamic, dynamic> map) {
    final durationRaw = map['durationMs'];
    final dateRaw = map['dateAdded'];
    final rawTitle = map['title']?.toString() ?? '';
    final rawArtist = map['artist']?.toString() ?? '';
    final displayName = map['displayName']?.toString() ?? '';
    final isMelodyDownload = map['isMelodyDownload'] == true;
    final resolved = LocalAudioService.resolveFallbackMetadata(
      rawTitle: rawTitle,
      rawArtist: rawArtist,
      displayName: displayName,
    );
    return LocalAudioTrack(
      id: map['id']?.toString() ?? '',
      contentUri: map['contentUri']?.toString() ?? '',
      title: resolved.title,
      artist: resolved.artist,
      album: map['album']?.toString(),
      durationMs: durationRaw is int
          ? durationRaw
          : int.tryParse(durationRaw?.toString() ?? '') ?? 0,
      dateAdded: dateRaw is int
          ? dateRaw
          : int.tryParse(dateRaw?.toString() ?? '') ?? 0,
      relativePath: map['relativePath']?.toString() ?? '',
      displayName: displayName,
      isMelodyDownload: isMelodyDownload,
      albumArtUri: isMelodyDownload ? null : map['albumArtUri']?.toString(),
      videoId: map['videoId']?.toString(),
      thumbnailUrl: map['thumbnailUrl']?.toString(),
      localThumbnailPath: map['localThumbnailPath']?.toString(),
      artistId: map['artistId']?.toString(),
    );
  }

  Song toSong() {
    final resolvedId =
        (videoId != null && videoId!.trim().isNotEmpty) ? videoId!.trim() : 'local_$id';
    final explicitThumb = (thumbnailUrl ?? '').trim();
    final safeAlbumArt = isMelodyDownload ? '' : (albumArtUri ?? '').trim();
    final resolvedThumb = explicitThumb.isNotEmpty ? explicitThumb : safeAlbumArt;
    return Song(
      id: resolvedId,
      title: title,
      artist: artist,
      artistId: artistId,
      album: album,
      duration: durationMs > 0 ? (durationMs / 1000).round() : 0,
      thumbnailUrl: resolvedThumb,
      localUri: contentUri,
      isLocal: true,
    );
  }
}

class MediaStoreSaveResult {
  final String contentUri;
  final String displayName;
  final String relativePath;
  final String? filePath;

  const MediaStoreSaveResult({
    required this.contentUri,
    required this.displayName,
    required this.relativePath,
    this.filePath,
  });
}

class LocalAudioService extends ChangeNotifier {
  static final LocalAudioService _instance = LocalAudioService._internal();
  factory LocalAudioService() => _instance;
  LocalAudioService._internal() : _channel = const MethodChannel(channelName);

  @visibleForTesting
  LocalAudioService.forTesting({
    MethodChannel? channel,
  }) : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'com.melody.music/local_audio';

  static final RegExp _audioExtRegex = RegExp(
    r'\.(?:m4a|mp3|webm|ogg|opus|flac|wav|aac|m4b|wma|alac|aiff|3gp)$',
    caseSensitive: false,
  );
  static final RegExp _benignTagRegex = RegExp(
    r'\s*[\(\[]\s*(?:official(?:\s+(?:music\s+)?(?:video|audio|visualizer))?|lyric(?:s)?(?:\s+video)?|audio|hd|hq|4k)\s*[\)\]]',
    caseSensitive: false,
  );
  static final RegExp _artistSplitRegex = RegExp(
    r'\s*(?:,|;|\bfeat\.?\b|\bft\.?\b)\s*',
    caseSensitive: false,
  );

  final MethodChannel _channel;

  List<LocalAudioTrack> _tracks = const [];
  List<LocalAudioTrack> get tracks => List.unmodifiable(_tracks);

  final Map<String, LocalAudioMatch> _videoIdIndex = {};
  final Map<String, LocalAudioMatch> _titleArtistIndex = {};
  final Map<String, LocalAudioMatch> _primaryTitleArtistIndex = {};

  bool _hasPermission = false;
  bool get hasPermission => _hasPermission;

  bool _isPermanentlyDenied = false;
  bool get isPermanentlyDenied => _isPermanentlyDenied;

  bool _isScanning = false;
  bool get isScanning => _isScanning;
  Future<List<LocalAudioTrack>>? _inFlightFullScan;

  @visibleForTesting
  Future<bool> Function(String uri)? uriReadabilityOverride;

  static bool isUnknownArtist(String? raw) {
    final trimmed = (raw ?? '').trim().toLowerCase();
    return trimmed.isEmpty ||
        trimmed == '<unknown>' ||
        trimmed == 'unknown' ||
        trimmed == 'unknown artist';
  }

  static String stripAudioExtension(String raw) {
    return raw.trim().replaceFirst(_audioExtRegex, '').trim();
  }

  static ({String title, String artist}) parseTitleArtist(String raw) {
    final stem = stripAudioExtension(raw);
    if (stem.isEmpty) {
      return (title: 'Unknown Track', artist: 'Unknown Artist');
    }
    final sep = stem.lastIndexOf(' - ');
    if (sep > 0) {
      final parsedTitle = stem.substring(0, sep).trim();
      final parsedArtist = stem.substring(sep + 3).trim();
      if (parsedTitle.isNotEmpty && !isUnknownArtist(parsedArtist)) {
        return (title: parsedTitle, artist: parsedArtist);
      }
    }
    return (title: stem, artist: 'Unknown Artist');
  }

  static ({String title, String artist}) resolveFallbackMetadata({
    required String rawTitle,
    required String rawArtist,
    String displayName = '',
  }) {
    final cleanTitleInput = stripAudioExtension(rawTitle);
    final displayStem = stripAudioExtension(displayName);
    if (!isUnknownArtist(rawArtist)) {
      return (
        title: cleanTitleInput.isNotEmpty
            ? cleanTitleInput
            : (displayStem.isNotEmpty ? displayStem : 'Unknown Track'),
        artist: normalizeArtistString(
          rawArtist,
          fallback: 'Unknown Artist',
        ),
      );
    }

    if (displayStem.isNotEmpty) {
      final fromDisplay = parseTitleArtist(displayStem);
      if (!isUnknownArtist(fromDisplay.artist)) {
        final useParsedTitle = cleanTitleInput.isEmpty ||
            cleanTitleInput.toLowerCase() == displayStem.toLowerCase() ||
            cleanTitleInput.contains(' - ');
        return (
          title: useParsedTitle ? fromDisplay.title : cleanTitleInput,
          artist: normalizeArtistString(
            fromDisplay.artist,
            fallback: 'Unknown Artist',
          ),
        );
      }
    }

    if (cleanTitleInput.isNotEmpty) {
      final fromTitle = parseTitleArtist(cleanTitleInput);
      if (!isUnknownArtist(fromTitle.artist)) {
        return (
          title: fromTitle.title,
          artist: normalizeArtistString(
            fromTitle.artist,
            fallback: 'Unknown Artist',
          ),
        );
      }
      return (title: cleanTitleInput, artist: 'Unknown Artist');
    }

    return (
      title: displayStem.isNotEmpty ? displayStem : 'Unknown Track',
      artist: 'Unknown Artist',
    );
  }

  static String _normalizeTitleForIndex(String title) {
    var s = stripAudioExtension(title).toLowerCase();
    s = s.replaceAll('’', "'").replaceAll('‘', "'").replaceAll('“', '"').replaceAll('”', '"');
    s = s.replaceAll(_benignTagRegex, ' ');
    s = s.replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return s;
  }

  static String _normalizeArtistForIndex(String artist) {
    var s = artist.trim().toLowerCase();
    s = s.replaceAll('’', "'").replaceAll('‘', "'");
    s = s.replaceAll(RegExp(r'[^\p{L}\p{N}\s,&]', unicode: true), ' ');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return s;
  }

  static String? normalizeTitleArtistKey(String title, String artist) {
    if (isUnknownArtist(artist)) return null;
    final normTitle = _normalizeTitleForIndex(title);
    final normArtist = _normalizeArtistForIndex(artist);
    if (normTitle.length < 2 || normArtist.length < 2) return null;
    return '$normTitle|$normArtist';
  }

  static String? _primaryTitleArtistKey(String title, String artist) {
    if (isUnknownArtist(artist)) return null;
    final normTitle = _normalizeTitleForIndex(title);
    final firstPart = artist.split(_artistSplitRegex).first.trim();
    final normPrimary = _normalizeArtistForIndex(firstPart);
    if (normTitle.length < 2 || normPrimary.length < 2) return null;
    return '$normTitle|$normPrimary';
  }

  static String? _mediaStoreIdFromUri(String? uri) {
    if (uri == null || uri.isEmpty) return null;
    final parsed = Uri.tryParse(uri);
    if (parsed == null || parsed.pathSegments.isEmpty) return null;
    final last = parsed.pathSegments.last;
    return int.tryParse(last) != null ? last : null;
  }

  static String _sanitizeNamePart(String raw, String fallback) {
    final cleaned = raw
        .replaceAll(RegExp(r'[/\\:*?"<>|\x00-\x1F]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleaned.isEmpty) return fallback;
    return cleaned.length > 80 ? cleaned.substring(0, 80).trim() : cleaned;
  }

  static List<LocalAudioTrack> enrichTracksWithDownloads(
    List<LocalAudioTrack> tracks,
    Map<String, Map<String, dynamic>> downloads,
  ) {
    if (tracks.isEmpty) return const [];
    final byUri = <String, MapEntry<String, Map<String, dynamic>>>{};
    final byMediaId = <String, MapEntry<String, Map<String, dynamic>>>{};
    final byDisplayStem = <String, MapEntry<String, Map<String, dynamic>>>{};
    final byExpectedStem = <String, MapEntry<String, Map<String, dynamic>>>{};
    final byTitleArtist = <String, MapEntry<String, Map<String, dynamic>>>{};

    for (final entry in downloads.entries) {
      final rec = entry.value;
      final uri = rec['contentUri']?.toString() ?? '';
      if (uri.isNotEmpty) {
        byUri[uri] = entry;
        final mediaId = _mediaStoreIdFromUri(uri);
        if (mediaId != null) byMediaId[mediaId] = entry;
      }
      final disp = rec['displayName']?.toString() ?? '';
      final dispStem = stripAudioExtension(disp).toLowerCase();
      if (dispStem.isNotEmpty) {
        byDisplayStem[dispStem] = entry;
      }
      final t = rec['title']?.toString() ?? '';
      final a = rec['artist']?.toString() ?? '';
      if (t.isNotEmpty && !isUnknownArtist(a)) {
        final expectedStem =
            '${_sanitizeNamePart(t, 'Melody Track')} - ${_sanitizeNamePart(a, 'Unknown Artist')}'
                .toLowerCase();
        byExpectedStem[expectedStem] = entry;
        final taKey = normalizeTitleArtistKey(t, a);
        if (taKey != null) {
          byTitleArtist[taKey] = entry;
        }
      }
    }

    return tracks.map((track) {
      final trackStem = stripAudioExtension(track.displayName).toLowerCase();
      final titleStem = stripAudioExtension(track.title).toLowerCase();
      final fallbackMeta = resolveFallbackMetadata(
        rawTitle: track.title,
        rawArtist: track.artist,
        displayName: track.displayName,
      );
      final trackTaKey = normalizeTitleArtistKey(
        fallbackMeta.title,
        fallbackMeta.artist,
      );
      final matched = byUri[track.contentUri] ??
          byMediaId[track.id] ??
          (trackStem.isNotEmpty ? byDisplayStem[trackStem] : null) ??
          (trackStem.isNotEmpty ? byExpectedStem[trackStem] : null) ??
          (track.isMelodyDownload && titleStem.isNotEmpty
              ? (byDisplayStem[titleStem] ?? byExpectedStem[titleStem])
              : null) ??
          (track.isMelodyDownload && trackTaKey != null
              ? byTitleArtist[trackTaKey]
              : null);

      if (matched == null) {
        if (fallbackMeta.title == track.title &&
            fallbackMeta.artist == track.artist) {
          return track;
        }
        return track.copyWith(
          title: fallbackMeta.title,
          artist: fallbackMeta.artist,
        );
      }

      final rec = matched.value;
      final recTitle = rec['title']?.toString().trim() ?? '';
      final recArtist = rec['artist']?.toString().trim() ?? '';
      final recThumb = rec['thumbnailUrl']?.toString().trim() ?? '';
      final recLocalThumb = rec['localThumbnailPath']?.toString().trim() ?? '';
      final recDur = (rec['duration'] as num?)?.toInt() ?? 0;
      final recAlbum = rec['album']?.toString().trim();
      final recArtistId = rec['artistId']?.toString().trim();

      final effectiveTitle = recTitle.isNotEmpty ? recTitle : fallbackMeta.title;
      final effectiveArtist =
          !isUnknownArtist(recArtist) ? recArtist : fallbackMeta.artist;
      final effectiveDurMs =
          track.durationMs > 0 ? track.durationMs : (recDur > 0 ? recDur * 1000 : 0);

      return track.copyWith(
        title: effectiveTitle,
        artist: effectiveArtist,
        album: (track.album != null && track.album!.isNotEmpty)
            ? track.album
            : (recAlbum != null && recAlbum.isNotEmpty ? recAlbum : null),
        durationMs: effectiveDurMs,
        isMelodyDownload: true,
        videoId: matched.key,
        thumbnailUrl: recThumb.isNotEmpty ? recThumb : track.thumbnailUrl,
        localThumbnailPath: recLocalThumb.isNotEmpty
            ? recLocalThumb
            : track.localThumbnailPath,
        artistId: (recArtistId != null && recArtistId.isNotEmpty)
            ? recArtistId
            : track.artistId,
      );
    }).toList();
  }

  void _insertMatchIntoSecondaryMaps(LocalAudioMatch match) {
    final fullKey = normalizeTitleArtistKey(match.title, match.artist);
    if (fullKey != null) {
      final existing = _titleArtistIndex[fullKey];
      if (existing == null || match.isMelodyDownload) {
        _titleArtistIndex[fullKey] = match;
      }
    }
    final primaryKey = _primaryTitleArtistKey(match.title, match.artist);
    if (primaryKey != null) {
      final existing = _primaryTitleArtistIndex[primaryKey];
      if (existing == null || match.isMelodyDownload) {
        _primaryTitleArtistIndex[primaryKey] = match;
      }
    }
  }

  void _rebuildLookupIndex({
    Map<String, Map<String, dynamic>>? downloadsOverride,
  }) {
    _videoIdIndex.clear();
    _titleArtistIndex.clear();
    _primaryTitleArtistIndex.clear();

    final downloads = downloadsOverride ?? DatabaseService.getDownloadedTracks();
    for (final entry in downloads.entries) {
      final rec = entry.value;
      final uri = rec['contentUri']?.toString().trim() ?? '';
      if (uri.isEmpty) continue;
      final title = rec['title']?.toString().trim() ?? '';
      final artist = rec['artist']?.toString().trim() ?? '';
      final dur = (rec['duration'] as num?)?.toInt() ?? 0;
      final thumb = rec['thumbnailUrl']?.toString().trim();
      final localThumb = rec['localThumbnailPath']?.toString().trim();
      final match = LocalAudioMatch(
        contentUri: uri,
        videoId: entry.key,
        title: title.isNotEmpty ? title : 'Unknown Track',
        artist: artist.isNotEmpty ? artist : 'Unknown Artist',
        durationSeconds: dur,
        thumbnailUrl: (thumb != null && thumb.isNotEmpty) ? thumb : null,
        localThumbnailPath:
            (localThumb != null && localThumb.isNotEmpty) ? localThumb : null,
        isMelodyDownload: true,
      );
      _videoIdIndex[entry.key] = match;
      _insertMatchIntoSecondaryMaps(match);
    }

    for (final track in _tracks) {
      if (track.contentUri.isEmpty) continue;
      final match = LocalAudioMatch(
        contentUri: track.contentUri,
        videoId: track.videoId,
        title: track.title,
        artist: track.artist,
        durationSeconds:
            track.durationMs > 0 ? (track.durationMs / 1000).round() : 0,
        thumbnailUrl: track.thumbnailUrl,
        localThumbnailPath: track.localThumbnailPath,
        isMelodyDownload: track.isMelodyDownload,
      );
      if (track.videoId != null && track.videoId!.isNotEmpty) {
        _videoIdIndex[track.videoId!] = match;
      }
      _insertMatchIntoSecondaryMaps(match);
    }
  }

  /// Synchronously populates the primary in-memory index from persisted downloads.
  void indexPersistedDownloads(Map<String, Map<String, dynamic>> records) {
    _rebuildLookupIndex(downloadsOverride: records);
  }

  /// Registers a newly completed Melody download in the in-memory index.
  void registerDownloadMatch({
    required String songId,
    required String contentUri,
    required String title,
    required String artist,
    String? thumbnailUrl,
    String? localThumbnailPath,
    int durationSeconds = 0,
  }) {
    if (songId.isEmpty || contentUri.isEmpty) return;
    final match = LocalAudioMatch(
      contentUri: contentUri,
      videoId: songId,
      title: title,
      artist: artist,
      durationSeconds: durationSeconds,
      thumbnailUrl: (thumbnailUrl != null && thumbnailUrl.isNotEmpty)
          ? thumbnailUrl
          : null,
      localThumbnailPath:
          (localThumbnailPath != null && localThumbnailPath.isNotEmpty)
              ? localThumbnailPath
              : null,
      isMelodyDownload: true,
    );
    _videoIdIndex[songId] = match;
    _insertMatchIntoSecondaryMaps(match);
  }

  /// Deletes a downloaded Melody track from Android MediaStore / local storage.
  Future<bool> deleteTrackUri(String contentUri) async {
    final trimmed = contentUri.trim();
    if (trimmed.isEmpty) return false;
    try {
      final res = await _channel.invokeMethod<bool>(
        'deleteFromMediaStore',
        {'uri': trimmed},
      );
      return res ?? false;
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Removes a deleted Melody download from the in-memory index and scanned tracks.
  void removeDownloadMatch(String songId, {String? contentUri}) {
    final removed = _videoIdIndex.remove(songId);
    final resolvedUri = contentUri ?? removed?.contentUri;
    _titleArtistIndex.removeWhere(
      (_, m) =>
          m.videoId == songId ||
          (resolvedUri != null && m.contentUri == resolvedUri),
    );
    _primaryTitleArtistIndex.removeWhere(
      (_, m) =>
          m.videoId == songId ||
          (resolvedUri != null && m.contentUri == resolvedUri),
    );
    if (_tracks.isNotEmpty) {
      final filtered = _tracks
          .where(
            (t) =>
                t.videoId != songId &&
                (resolvedUri == null || t.contentUri != resolvedUri),
          )
          .toList(growable: false);
      if (filtered.length != _tracks.length) {
        _tracks = List.unmodifiable(filtered);
        notifyListeners();
      }
    }
  }

  /// Synchronous O(1) lookup for an existing local/downloaded audio match.
  LocalAudioMatch? lookupMatch(Song song) {
    if (song.id.isNotEmpty && !song.id.startsWith('local_')) {
      final primary = _videoIdIndex[song.id];
      if (primary != null) return primary;
    }

    final fullKey = normalizeTitleArtistKey(song.title, song.artist);
    LocalAudioMatch? candidate =
        fullKey != null ? _titleArtistIndex[fullKey] : null;
    if (candidate == null) {
      final primaryKey = _primaryTitleArtistKey(song.title, song.artist);
      if (primaryKey != null) {
        candidate = _primaryTitleArtistIndex[primaryKey];
      }
    }
    if (candidate == null) return null;

    if (song.duration > 0 &&
        candidate.durationSeconds > 0 &&
        (song.duration - candidate.durationSeconds).abs() > 15) {
      return null;
    }
    return candidate;
  }

  /// Verifies whether a local `file://` path or `content://` URI is still readable.
  Future<bool> isLocalUriReadable(String uri) async {
    final trimmed = uri.trim();
    if (trimmed.isEmpty) return false;
    final override = uriReadabilityOverride;
    if (override != null) {
      try {
        return await override(trimmed);
      } catch (_) {
        return false;
      }
    }

    if (trimmed.startsWith('file://') || !trimmed.contains('://')) {
      try {
        final path =
            trimmed.startsWith('file://') ? Uri.parse(trimmed).toFilePath() : trimmed;
        final file = File(path);
        return await file.exists() && await file.length() > 0;
      } catch (_) {
        return false;
      }
    }

    if (trimmed.startsWith('content://')) {
      try {
        final res = await _channel.invokeMethod<bool>(
          'isUriReadable',
          {'uri': trimmed},
        );
        return res ?? false;
      } on MissingPluginException {
        return true;
      } catch (_) {
        return false;
      }
    }

    return false;
  }

  /// Evicts a stale/deleted local entry from the in-memory index.
  void evictLocalMatch(Song song, LocalAudioMatch match) {
    if (song.id.isNotEmpty && _videoIdIndex[song.id]?.contentUri == match.contentUri) {
      _videoIdIndex.remove(song.id);
    }
    if (match.videoId != null &&
        _videoIdIndex[match.videoId!]?.contentUri == match.contentUri) {
      _videoIdIndex.remove(match.videoId!);
    }
    _titleArtistIndex.removeWhere((_, m) => m.contentUri == match.contentUri);
    _primaryTitleArtistIndex.removeWhere((_, m) => m.contentUri == match.contentUri);
    if (_tracks.isNotEmpty) {
      _tracks = List.unmodifiable(
        _tracks.where((t) => t.contentUri != match.contentUri),
      );
      notifyListeners();
    }
  }

  /// Populates the secondary local-audio index in the background at startup if permitted.
  Future<void> refreshStartupIndexIfPermitted() async {
    final permitted = await hasAudioPermission();
    if (permitted) {
      await scanLocalAudio();
    }
  }

  Future<bool> hasAudioPermission() async {
    try {
      final res = await _channel.invokeMethod<bool>('hasAudioPermission');
      _hasPermission = res ?? false;
      return _hasPermission;
    } on MissingPluginException {
      return _hasPermission;
    } catch (_) {
      return false;
    }
  }

  Future<AudioPermissionStatus> getPermissionStatus() async {
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'getAudioPermissionStatus',
      );
      final granted = raw?['granted'] == true;
      final permanentlyDenied = raw?['permanentlyDenied'] == true;
      _hasPermission = granted;
      _isPermanentlyDenied = permanentlyDenied;
      notifyListeners();
      return AudioPermissionStatus(
        granted: granted,
        permanentlyDenied: permanentlyDenied,
      );
    } on MissingPluginException {
      return AudioPermissionStatus(
        granted: _hasPermission,
        permanentlyDenied: _isPermanentlyDenied,
      );
    } catch (_) {
      return AudioPermissionStatus(
        granted: _hasPermission,
        permanentlyDenied: _isPermanentlyDenied,
      );
    }
  }

  Future<AudioPermissionStatus> requestAudioPermission() async {
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'requestAudioPermission',
      );
      final granted = raw?['granted'] == true;
      final permanentlyDenied = raw?['permanentlyDenied'] == true;
      _hasPermission = granted;
      _isPermanentlyDenied = permanentlyDenied;
      notifyListeners();
      if (granted) {
        await scanLocalAudio();
      }
      return AudioPermissionStatus(
        granted: granted,
        permanentlyDenied: permanentlyDenied,
      );
    } on MissingPluginException {
      return const AudioPermissionStatus(
        granted: false,
        permanentlyDenied: false,
      );
    } catch (_) {
      return AudioPermissionStatus(
        granted: _hasPermission,
        permanentlyDenied: _isPermanentlyDenied,
      );
    }
  }

  Future<bool> openAppSettings() async {
    try {
      final res = await _channel.invokeMethod<bool>('openAppSettings');
      return res ?? false;
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<List<LocalAudioTrack>> scanLocalAudio({bool melodyOnly = false}) {
    if (!melodyOnly) {
      final existing = _inFlightFullScan;
      if (existing != null) return existing;
      final future = _performScanLocalAudio(melodyOnly: false);
      _inFlightFullScan = future;
      return future.whenComplete(() {
        if (identical(_inFlightFullScan, future)) {
          _inFlightFullScan = null;
        }
      });
    }
    return _performScanLocalAudio(melodyOnly: true);
  }

  Future<List<LocalAudioTrack>> _performScanLocalAudio({
    required bool melodyOnly,
  }) async {
    if (!melodyOnly) {
      _isScanning = true;
      notifyListeners();
    }
    try {
      final rawList = await _channel.invokeMethod<List<dynamic>>(
        'scanLocalAudio',
        {'melodyOnly': melodyOnly},
      );
      final downloads = DatabaseService.getDownloadedTracks();
      final parsed = enrichTracksWithDownloads(
        (rawList ?? const <dynamic>[])
            .whereType<Map<dynamic, dynamic>>()
            .map(LocalAudioTrack.fromMap)
            .where((t) => t.contentUri.isNotEmpty)
            .toList(),
        downloads,
      );
      if (!melodyOnly) {
        _tracks = parsed;
        _rebuildLookupIndex(downloadsOverride: downloads);
      }
      return parsed;
    } on MissingPluginException {
      return melodyOnly ? const [] : _tracks;
    } catch (_) {
      return melodyOnly ? const [] : _tracks;
    } finally {
      if (!melodyOnly) {
        _isScanning = false;
        notifyListeners();
      }
    }
  }

  Future<MediaStoreSaveResult> saveTrackToMediaStore({
    required String tempFilePath,
    required String title,
    required String artist,
    required String extension,
    required String mimeType,
  }) async {
    final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
      'saveTrackToMediaStore',
      {
        'tempFilePath': tempFilePath,
        'title': title,
        'artist': artist,
        'extension': extension,
        'mimeType': mimeType,
      },
    );
    if (raw == null || (raw['contentUri']?.toString().isEmpty ?? true)) {
      throw StateError('MediaStore did not return a saved content URI');
    }
    final result = MediaStoreSaveResult(
      contentUri: raw['contentUri'].toString(),
      displayName: raw['displayName']?.toString() ?? '$title - $artist.$extension',
      relativePath: raw['relativePath']?.toString() ?? 'Music/Melody/',
      filePath: raw['filePath']?.toString(),
    );
    // Refresh scanned tracks if permission is already granted so the Local tab updates immediately
    if (_hasPermission) {
      await scanLocalAudio();
    } else {
      notifyListeners();
    }
    return result;
  }

  @visibleForTesting
  void setTracksForTesting(
    List<LocalAudioTrack> tracks, {
    bool hasPermission = true,
    bool isPermanentlyDenied = false,
  }) {
    _tracks = List.unmodifiable(tracks);
    _hasPermission = hasPermission;
    _isPermanentlyDenied = isPermanentlyDenied;
    _rebuildLookupIndex();
    notifyListeners();
  }

  @visibleForTesting
  void reset() {
    _tracks = const [];
    _videoIdIndex.clear();
    _titleArtistIndex.clear();
    _primaryTitleArtistIndex.clear();
    _hasPermission = false;
    _isPermanentlyDenied = false;
    _isScanning = false;
    uriReadabilityOverride = null;
    notifyListeners();
  }
}
