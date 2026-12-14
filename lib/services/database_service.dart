import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import '../models/browse_result.dart';
import '../models/song.dart';
import '../utils/artist_utils.dart';
import 'battery_service.dart';
import 'local_audio_service.dart';
import 'log_service.dart';

class PlaybackSession {
  final Song song;
  final Duration position;
  final Duration duration;
  final List<Song> queue;
  final int queueIndex;
  final DateTime updatedAt;

  const PlaybackSession({
    required this.song,
    required this.position,
    required this.duration,
    required this.queue,
    required this.queueIndex,
    required this.updatedAt,
  });
}

class PlaytimeBucket {
  final String key;
  final String label;
  final int seconds;
  final DateTime periodStart;

  const PlaytimeBucket({
    required this.key,
    required this.label,
    required this.seconds,
    required this.periodStart,
  });
}

class PlayLogEntry {
  final String sessionKey;
  final String songId;
  final String title;
  final String artist;
  final String thumbnailUrl;
  final int durationSeconds;
  final DateTime playedAt;

  const PlayLogEntry({
    required this.sessionKey,
    required this.songId,
    required this.title,
    required this.artist,
    required this.thumbnailUrl,
    required this.durationSeconds,
    required this.playedAt,
  });

  Map<String, dynamic> toJson() => {
        'sessionKey': sessionKey,
        'songId': songId,
        'title': title,
        'artist': artist,
        'thumbnailUrl': thumbnailUrl,
        'durationSeconds': durationSeconds,
        'playedAtMs': playedAt.millisecondsSinceEpoch,
      };

  factory PlayLogEntry.fromJson(Map<String, dynamic> json) => PlayLogEntry(
        sessionKey: (json['sessionKey'] ?? '').toString(),
        songId: (json['songId'] ?? '').toString(),
        title: (json['title'] ?? 'Unknown Track').toString(),
        artist: (json['artist'] ?? 'Unknown Artist').toString(),
        thumbnailUrl: (json['thumbnailUrl'] ?? '').toString(),
        durationSeconds: (json['durationSeconds'] as num?)?.toInt() ?? 0,
        playedAt: DateTime.fromMillisecondsSinceEpoch(
          (json['playedAtMs'] as num?)?.toInt() ?? 0,
        ),
      );
}

class TasteSignalEntry {
  final String sessionKey;
  final String songId;
  final String title;
  final String artist;
  final String? artistId;
  final String thumbnailUrl;
  final int trackDurationSeconds;
  final int listenedSeconds;
  final String signalType; // 'play', 'skip', 'search_select'
  final bool completed;
  final bool isEarlySkip;
  final bool isPodcast;
  final DateTime timestamp;

  const TasteSignalEntry({
    required this.sessionKey,
    required this.songId,
    required this.title,
    required this.artist,
    this.artistId,
    required this.thumbnailUrl,
    required this.trackDurationSeconds,
    required this.listenedSeconds,
    required this.signalType,
    this.completed = false,
    this.isEarlySkip = false,
    this.isPodcast = false,
    required this.timestamp,
  });

  Song toSong() => Song(
        id: songId,
        title: title,
        artist: artist,
        artistId: artistId,
        duration: trackDurationSeconds,
        thumbnailUrl: thumbnailUrl,
        isPodcast: isPodcast,
      );

  Map<String, dynamic> toJson() => {
        'sessionKey': sessionKey,
        'songId': songId,
        'title': title,
        'artist': artist,
        'artistId': artistId,
        'thumbnailUrl': thumbnailUrl,
        'trackDurationSeconds': trackDurationSeconds,
        'listenedSeconds': listenedSeconds,
        'signalType': signalType,
        'completed': completed,
        'isEarlySkip': isEarlySkip,
        'isPodcast': isPodcast,
        'timestampMs': timestamp.millisecondsSinceEpoch,
      };

  factory TasteSignalEntry.fromJson(Map<String, dynamic> json) =>
      TasteSignalEntry(
        sessionKey: (json['sessionKey'] ?? '').toString(),
        songId: (json['songId'] ?? '').toString(),
        title: (json['title'] ?? 'Unknown Track').toString(),
        artist: (json['artist'] ?? 'Unknown Artist').toString(),
        artistId: json['artistId'] as String?,
        thumbnailUrl: (json['thumbnailUrl'] ?? '').toString(),
        trackDurationSeconds:
            (json['trackDurationSeconds'] as num?)?.toInt() ?? 0,
        listenedSeconds: (json['listenedSeconds'] as num?)?.toInt() ?? 0,
        signalType: (json['signalType'] ?? 'play').toString(),
        completed: json['completed'] == true || json['completed'] == 1,
        isEarlySkip: json['isEarlySkip'] == true || json['isEarlySkip'] == 1,
        isPodcast: json['isPodcast'] == true || json['isPodcast'] == 1,
        timestamp: DateTime.fromMillisecondsSinceEpoch(
          (json['timestampMs'] as num?)?.toInt() ?? 0,
        ),
      );
}

class FormattedSplitPlaytime {
  final String primaryValue;
  final String primaryUnit;
  final String secondaryValue;
  final String secondaryUnit;

  const FormattedSplitPlaytime({
    required this.primaryValue,
    required this.primaryUnit,
    required this.secondaryValue,
    required this.secondaryUnit,
  });

  String get summary => '$primaryValue $primaryUnit / $secondaryValue $secondaryUnit';
}

class DatabaseService {
  static const String _favoritesKey = 'melody_favorites';
  static const String _playlistsKey = 'melody_playlists';
  static const String _historyKey = 'melody_history';
  static const String _themeModeKey = 'melody_theme_mode';
  static const String _pureBlackKey = 'melody_pure_black';
  static const String _surfaceStyleKey = 'melody_surface_style';
  static const String _accentColorKey = 'melody_accent_color';
  static const String _adaptivePlayerTintKey = 'melody_adaptive_player_tint';
  static const String _audioQualityKey = 'melody_audio_quality';
  static const String _skipSilenceKey = 'melody_skip_silence';
  static const String _normalizeVolumeKey = 'melody_normalize_volume';
  static const String _updateSourceKey = 'melody_update_source';
  static const String _autoCheckUpdatesKey = 'melody_auto_check_updates';
  static const String _betaUpdatesEnabledKey = 'melody_beta_updates_enabled';
  static const String _lastUpdateCheckKey = 'melody_last_update_check';
  static const String _musicLanguagesKey = 'melody_music_languages';
  static const String _hasSelectedLanguagesKey = 'melody_has_selected_languages';
  static const String _languagePromptCompletedKey = 'melody_language_onboarding_v2_completed';
  static const String _searchHistoryKey = 'melody_search_history';
  static const String _batteryOptPromptShownKey = 'melody_battery_opt_prompt_shown';
  static const String _backgroundPlaybackKey = 'melody_background_playback_enabled';
  static const String _dailyListeningSecondsKey = 'melody_daily_listening_seconds';
  static const String _playLogsFallbackKey = 'melody_play_logs_v1';
  static const String _tasteSignalsFallbackKey = 'melody_taste_signals_v1';
  static const String _likedTimestampsKey = 'melody_liked_timestamps_v1';
  static const String _downloadedTracksKey = 'melody_downloaded_tracks_v1';
  static const String _autoBackupEnabledKey = 'melody_auto_backup_enabled';
  static const String _lastAutoBackupMsKey = 'melody_last_auto_backup_ms';
  static const String _verboseDiagnosticsKey = 'melody_verbose_diagnostics_enabled';
  static const String _feedCacheVersion = 'v4';

  static String _feedCacheKey(String cacheKey) => 'melody_feed_cache_${_feedCacheVersion}_$cacheKey';
  static String _feedCacheTimestampKey(String cacheKey) => 'melody_feed_cache_ts_${_feedCacheVersion}_$cacheKey';
  static String _feedCacheTasteVersionKey(String cacheKey) => 'melody_feed_cache_taste_${_feedCacheVersion}_$cacheKey';
  static String _browseCacheKey(String cacheKey) => 'melody_browse_cache_${_feedCacheVersion}_$cacheKey';
  static String _browseCacheTimestampKey(String cacheKey) => 'melody_browse_cache_ts_${_feedCacheVersion}_$cacheKey';
  static String _shelvesCacheKey(String cacheKey) => 'melody_shelves_cache_${_feedCacheVersion}_$cacheKey';
  static String _podcastCacheKey(String langKey) => 'melody_podcast_cache_${_feedCacheVersion}_$langKey';
  static String _podcastCacheTimestampKey(String langKey) => 'melody_podcast_cache_ts_${_feedCacheVersion}_$langKey';

  static int _tasteVersion = 0;

  /// Monotonically increases whenever playback history or liked songs change.
  static int get tasteVersion => _tasteVersion;

  /// Reactive notifier for real-time synchronization when user changes music languages
  static final ValueNotifier<List<String>> musicLanguagesNotifier = ValueNotifier<List<String>>([]);

  static SharedPreferences? _prefs;
  static Database? _db;
  static int _playlistIdSeq = 0;
  static List<PlayLogEntry> _recentPlayLogsCache = const [];
  static List<TasteSignalEntry> _tasteSignalsCache = const [];

  @visibleForTesting
  static void setDatabaseForTesting(Database? db) {
    _db = db;
    if (db == null) {
      _recentPlayLogsCache = const [];
      _tasteSignalsCache = const [];
    }
  }

  @visibleForTesting
  static void setPrefsForTesting(SharedPreferences? prefs) {
    _prefs = prefs;
    if (prefs == null) {
      _recentPlayLogsCache = const [];
      _tasteSignalsCache = const [];
    }
    musicLanguagesNotifier.value = getMusicLanguages();
  }

  static Future<void> init({String? dbName}) async {
    _prefs = await SharedPreferences.getInstance();
    musicLanguagesNotifier.value = getMusicLanguages();
    LogService.setVerboseCaptureEnabled(getVerboseDiagnostics());

    if (_db == null) {
      try {
        final databasesPath = await getDatabasesPath();
        final path = p.join(databasesPath, dbName ?? 'melody.db');

        _db = await openDatabase(
          path,
          version: 3,
          onCreate: (db, version) async {
            await _createTables(db);
          },
          onUpgrade: (db, oldVersion, newVersion) async {
            await _createTables(db);
          },
          onOpen: (db) async {
            await _createTables(db);
          },
        );
      } catch (e) {
        debugPrint('DatabaseService init database error: $e');
      }
    } else {
      try {
        await _createTables(_db!);
      } catch (e) {
        debugPrint('DatabaseService _createTables error: $e');
      }
    }

    await _refreshPlayLogsCache();
    await _refreshTasteSignalsCache();
    await repairBadMetadataHistory();
    await _migrateArtistsAndCanonicalFavourites();

    try {
      final bgEnabled = await getBackgroundPlaybackEnabled();
      await BatteryService.syncBackgroundPlayback(bgEnabled);
    } catch (_) {}

    await pruneOldFeedCaches();
  }

  /// Prunes all feed cache keys from previous versions (e.g. pre-v4 all-Hindi cache pollution)
  static Future<void> pruneOldFeedCaches() async {
    try {
      final keys = _prefs?.getKeys() ?? <String>{};
      for (final key in keys) {
        if ((key.startsWith('melody_feed_cache_') &&
                !key.startsWith('melody_feed_cache_${_feedCacheVersion}_') &&
                !key.startsWith('melody_feed_cache_ts_${_feedCacheVersion}_') &&
                !key.startsWith('melody_feed_cache_taste_${_feedCacheVersion}_')) ||
            (key.startsWith('melody_shelves_cache_') &&
                !key.startsWith('melody_shelves_cache_${_feedCacheVersion}_'))) {
          await _prefs?.remove(key);
        }
      }
    } catch (_) {}
  }

  static Future<void> _createTables(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS app_settings (
        key TEXT PRIMARY KEY,
        value TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS last_playback_session (
        id INTEGER PRIMARY KEY,
        song_id TEXT,
        title TEXT,
        artist TEXT,
        album TEXT,
        thumbnail_url TEXT,
        duration_ms INTEGER,
        position_ms INTEGER,
        queue_json TEXT,
        queue_index INTEGER,
        updated_at INTEGER
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS listening_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        session_key TEXT UNIQUE,
        song_id TEXT NOT NULL,
        title TEXT NOT NULL,
        artist TEXT NOT NULL,
        thumbnail_url TEXT,
        duration_seconds INTEGER NOT NULL,
        played_at_ms INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_listening_logs_played_at
      ON listening_logs (played_at_ms DESC)
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS taste_signals (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        session_key TEXT UNIQUE,
        song_id TEXT NOT NULL,
        title TEXT NOT NULL,
        artist TEXT NOT NULL,
        artist_id TEXT,
        thumbnail_url TEXT,
        track_duration_seconds INTEGER NOT NULL DEFAULT 0,
        listened_seconds INTEGER NOT NULL DEFAULT 0,
        signal_type TEXT NOT NULL,
        completed INTEGER NOT NULL DEFAULT 0,
        is_early_skip INTEGER NOT NULL DEFAULT 0,
        is_podcast INTEGER NOT NULL DEFAULT 0,
        timestamp_ms INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_taste_signals_ts
      ON taste_signals (timestamp_ms DESC)
    ''');
  }

  // --- Background Playback Setting ---
  static Future<bool> getBackgroundPlaybackEnabled() async {
    if (_db != null) {
      try {
        final rows = await _db!.query(
          'app_settings',
          columns: ['value'],
          where: 'key = ?',
          whereArgs: ['background_playback_enabled'],
          limit: 1,
        );
        if (rows.isNotEmpty) {
          final val = rows.first['value'];
          return val == '1' || val == 'true';
        }
      } catch (e) {
        debugPrint('Error reading background playback setting from SQLite: $e');
      }
    }
    return _prefs?.getBool(_backgroundPlaybackKey) ?? false;
  }

  static Future<void> setBackgroundPlaybackEnabled(bool enabled) async {
    await _prefs?.setBool(_backgroundPlaybackKey, enabled);
    if (_db != null) {
      try {
        await _db!.insert(
          'app_settings',
          {'key': 'background_playback_enabled', 'value': enabled ? '1' : '0'},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      } catch (e) {
        debugPrint('Error saving background playback setting to SQLite: $e');
      }
    }
    await BatteryService.syncBackgroundPlayback(enabled);
  }

  static Song _sanitizeSong(Song song) {
    final cleanArtist = normalizeArtistString(
      song.artist,
      fallback: 'Unknown Artist',
    );
    return cleanArtist == song.artist ? song : song.copyWith(artist: cleanArtist);
  }

  // --- Last Playback Session ---
  static Future<void> savePlaybackSession({
    required Song song,
    required Duration position,
    required Duration duration,
    required List<Song> queue,
    required int queueIndex,
  }) async {
    if (_db == null) return;
    try {
      final cleanSong = _sanitizeSong(song);
      final cleanQueue = queue.take(100).map(_sanitizeSong).toList();
      final queueJson = jsonEncode(cleanQueue.map((s) => s.toJson()).toList());
      final nowMs = DateTime.now().millisecondsSinceEpoch;

      await _db!.insert(
        'last_playback_session',
        {
          'id': 1,
          'song_id': cleanSong.id,
          'title': cleanSong.title,
          'artist': cleanSong.artist,
          'album': cleanSong.album,
          'thumbnail_url': cleanSong.thumbnailUrl,
          'duration_ms': duration.inMilliseconds,
          'position_ms': position.inMilliseconds,
          'queue_json': queueJson,
          'queue_index': queueIndex,
          'updated_at': nowMs,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (e) {
      debugPrint('Error saving last playback session: $e');
    }
  }

  static Future<PlaybackSession?> getLastPlaybackSession() async {
    if (_db == null) return null;
    try {
      final rows = await _db!.query(
        'last_playback_session',
        where: 'id = ?',
        whereArgs: [1],
        limit: 1,
      );
      if (rows.isEmpty) return null;

      final row = rows.first;
      final songId = row['song_id'] as String?;
      final title = row['title'] as String?;
      if (songId == null || title == null) return null;

      final artist = row['artist'] as String? ?? 'Unknown Artist';
      final album = row['album'] as String? ?? '';
      final thumbnailUrl = row['thumbnail_url'] as String? ?? '';
      final durationMs = row['duration_ms'] as int? ?? 0;
      final positionMs = row['position_ms'] as int? ?? 0;
      final queueJson = row['queue_json'] as String? ?? '[]';
      final queueIndex = row['queue_index'] as int? ?? 0;
      final updatedAtMs = row['updated_at'] as int? ?? 0;

      final song = Song(
        id: songId,
        title: title,
        artist: artist,
        album: album,
        thumbnailUrl: thumbnailUrl,
        duration: durationMs ~/ 1000,
      );

      List<Song> queue = [];
      try {
        final decoded = jsonDecode(queueJson) as List<dynamic>;
        queue = decoded.map((item) => Song.fromJson(item as Map<String, dynamic>)).toList();
      } catch (_) {
        queue = [song];
      }

      return PlaybackSession(
        song: song,
        position: Duration(milliseconds: positionMs),
        duration: Duration(milliseconds: durationMs),
        queue: queue,
        queueIndex: queueIndex,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedAtMs),
      );
    } catch (e) {
      debugPrint('Error getting last playback session: $e');
      return null;
    }
  }

  static Future<void> clearPlaybackSession() async {
    if (_db == null) return;
    try {
      await _db!.delete(
        'last_playback_session',
        where: 'id = ?',
        whereArgs: [1],
      );
    } catch (e) {
      debugPrint('Error clearing playback session: $e');
    }
  }

  // --- Liked Songs ---
  static List<Song> getLikedSongs() {
    final raw = _prefs?.getStringList(_favoritesKey) ?? [];
    return raw.map((str) => Song.fromJson(jsonDecode(str))).toList();
  }

  static Map<String, int> _readLikedTimestampsMap() {
    final raw = _prefs?.getString(_likedTimestampsKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final out = <String, int>{};
        for (final entry in decoded.entries) {
          final ms = (entry.value as num?)?.toInt();
          if (ms != null && ms > 0) {
            out[entry.key.toString()] = ms;
          }
        }
        return out;
      }
    } catch (_) {}
    return {};
  }

  static Map<String, DateTime> getLikedTimestamps() {
    final map = _readLikedTimestampsMap();
    return map.map(
      (id, ms) => MapEntry(id, DateTime.fromMillisecondsSinceEpoch(ms)),
    );
  }

  static Future<void> toggleLike(Song song, {DateTime? timestamp}) async {
    final cleanSong = _sanitizeSong(song);
    final list = getLikedSongs();
    final likedTs = _readLikedTimestampsMap();
    final index = list.indexWhere((s) => s.id == cleanSong.id);
    if (index >= 0) {
      list.removeAt(index);
      likedTs.remove(cleanSong.id);
    } else {
      list.insert(0, cleanSong);
      likedTs[cleanSong.id] =
          (timestamp ?? DateTime.now()).millisecondsSinceEpoch;
    }
    final raw = list.map((s) => jsonEncode(s.toJson())).toList();
    await _prefs?.setStringList(_favoritesKey, raw);
    await _prefs?.setString(_likedTimestampsKey, jsonEncode(likedTs));
    _tasteVersion++;
    _libraryDataChangedController.add(null);
  }

  /// Safely merges [songs] into Favourite Songs, deduplicating by both
  /// `song.id` and normalized `title|artist` without removing or duplicating
  /// existing favourites.
  static Future<({int added, int skippedDuplicates})> mergeLikedSongs(
    List<Song> songs, {
    Map<String, DateTime>? timestamps,
  }) async {
    final list = getLikedSongs();
    final likedTs = _readLikedTimestampsMap();
    final seenIds = list.map((s) => s.id).toSet();
    final seenIdentityKeys = <String>{};
    for (final existing in list) {
      final key = normalizeTrackIdentityKey(existing.title, existing.artist);
      if (key != null) seenIdentityKeys.add(key);
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    var added = 0;
    var skippedDuplicates = 0;
    for (final rawSong in songs) {
      if (rawSong.id.trim().isEmpty) continue;
      final song = _sanitizeSong(rawSong);
      final identityKey = normalizeTrackIdentityKey(song.title, song.artist);
      if (seenIds.contains(song.id) ||
          (identityKey != null && seenIdentityKeys.contains(identityKey))) {
        skippedDuplicates++;
        continue;
      }
      seenIds.add(song.id);
      if (identityKey != null) seenIdentityKeys.add(identityKey);
      list.add(song);
      final tsMs = timestamps?[song.id]?.millisecondsSinceEpoch;
      likedTs[song.id] = (tsMs != null && tsMs > 0) ? tsMs : nowMs;
      added++;
    }

    if (added > 0) {
      final raw = list.map((s) => jsonEncode(s.toJson())).toList();
      await _prefs?.setStringList(_favoritesKey, raw);
      await _prefs?.setString(_likedTimestampsKey, jsonEncode(likedTs));
      _tasteVersion++;
      _libraryDataChangedController.add(null);
    }

    return (added: added, skippedDuplicates: skippedDuplicates);
  }

  static bool isLiked(String songId) {
    final list = getLikedSongs();
    return list.any((s) => s.id == songId);
  }

  // --- Playlists ---
  static List<Playlist> getPlaylists() {
    final raw = _prefs?.getStringList(_playlistsKey) ?? [];
    return raw.map((str) => Playlist.fromJson(jsonDecode(str))).toList();
  }

  static Future<void> savePlaylists(List<Playlist> playlists) async {
    final raw = playlists.map((p) => jsonEncode(p.toJson())).toList();
    await _prefs?.setStringList(_playlistsKey, raw);
    _libraryDataChangedController.add(null);
  }

  static String _nextPlaylistId() {
    _playlistIdSeq++;
    return 'pl_${DateTime.now().microsecondsSinceEpoch}_$_playlistIdSeq';
  }

  static Future<void> createPlaylist(String title, {String? description}) async {
    final list = getPlaylists();
    final newPlaylist = Playlist(
      id: _nextPlaylistId(),
      title: title,
      author: 'You',
      description: description,
      thumbnailUrl: 'https://picsum.photos/300/300',
      songCount: 0,
      songs: [],
    );
    list.add(newPlaylist);
    await savePlaylists(list);
  }

  /// Safely merges imported playlists into the local library without overwriting
  /// existing playlists or duplicating tracks (deduplicated by `song.id`).
  static Future<
      ({
        int playlistsCreated,
        int playlistsMerged,
        int tracksAdded,
        int skippedDuplicates,
      })> mergeImportedPlaylists(
    List<
            ({
              String title,
              String? description,
              String? author,
              String? thumbnailUrl,
              List<Song> songs,
            })>
        importedPlaylists,
  ) async {
    final existing = getPlaylists();
    final byNormalizedTitle = <String, int>{};
    for (var i = 0; i < existing.length; i++) {
      final key = existing[i].title.trim().toLowerCase();
      if (key.isNotEmpty) {
        byNormalizedTitle.putIfAbsent(key, () => i);
      }
    }

    var playlistsCreated = 0;
    var playlistsMerged = 0;
    var tracksAdded = 0;
    var skippedDuplicates = 0;
    var changed = false;

    for (final incoming in importedPlaylists) {
      final cleanTitle =
          incoming.title.trim().isEmpty ? 'Imported Playlist' : incoming.title.trim();
      if (isCanonicalFavouritePlaylistTitle(cleanTitle)) {
        final favRes = await mergeLikedSongs(incoming.songs);
        tracksAdded += favRes.added;
        skippedDuplicates += favRes.skippedDuplicates;
        continue;
      }
      final normKey = cleanTitle.toLowerCase();

      // Deduplicate within the incoming playlist itself
      final dedupedIncoming = <Song>[];
      final incomingSeen = <String>{};
      for (final rawSong in incoming.songs) {
        if (rawSong.id.trim().isEmpty) continue;
        final song = _sanitizeSong(rawSong);
        if (!incomingSeen.add(song.id)) {
          skippedDuplicates++;
          continue;
        }
        dedupedIncoming.add(song);
      }

      final existingIndex = byNormalizedTitle[normKey];
      if (existingIndex != null) {
        final target = existing[existingIndex];
        final existingIds = target.songs.map((s) => s.id).toSet();
        final additions = <Song>[];
        for (final song in dedupedIncoming) {
          if (existingIds.contains(song.id)) {
            skippedDuplicates++;
          } else {
            existingIds.add(song.id);
            additions.add(song);
          }
        }
        if (additions.isNotEmpty) {
          final mergedSongs = List<Song>.from(target.songs)..addAll(additions);
          final resolvedThumb =
              (target.thumbnailUrl.isNotEmpty &&
                      !target.thumbnailUrl.contains('picsum.photos'))
                  ? target.thumbnailUrl
                  : (mergedSongs.first.hasRemoteThumbnail
                      ? mergedSongs.first.thumbnailUrl
                      : (incoming.thumbnailUrl ?? target.thumbnailUrl));
          existing[existingIndex] = Playlist(
            id: target.id,
            playlistId: target.playlistId,
            title: target.title,
            author: target.author ?? incoming.author,
            description: (target.description != null &&
                    target.description!.trim().isNotEmpty)
                ? target.description
                : incoming.description,
            thumbnailUrl: resolvedThumb,
            songCount: mergedSongs.length,
            songs: mergedSongs,
          );
          playlistsMerged++;
          tracksAdded += additions.length;
          changed = true;
        }
      } else {
        final resolvedThumb = dedupedIncoming.isNotEmpty &&
                dedupedIncoming.first.hasRemoteThumbnail
            ? dedupedIncoming.first.thumbnailUrl
            : (incoming.thumbnailUrl != null &&
                    incoming.thumbnailUrl!.trim().isNotEmpty
                ? incoming.thumbnailUrl!.trim()
                : 'https://picsum.photos/300/300');
        final created = Playlist(
          id: _nextPlaylistId(),
          title: cleanTitle,
          author: (incoming.author != null && incoming.author!.trim().isNotEmpty)
              ? incoming.author!.trim()
              : 'You',
          description: incoming.description,
          thumbnailUrl: resolvedThumb,
          songCount: dedupedIncoming.length,
          songs: dedupedIncoming,
        );
        existing.add(created);
        byNormalizedTitle[normKey] = existing.length - 1;
        playlistsCreated++;
        tracksAdded += dedupedIncoming.length;
        changed = true;
      }
    }

    if (changed) {
      await savePlaylists(existing);
    }

    return (
      playlistsCreated: playlistsCreated,
      playlistsMerged: playlistsMerged,
      tracksAdded: tracksAdded,
      skippedDuplicates: skippedDuplicates,
    );
  }

  static Future<void> addSongToPlaylist(String playlistId, Song song) async {
    final cleanSong = _sanitizeSong(song);
    final list = getPlaylists();
    final index = list.indexWhere((p) => p.id == playlistId);
    if (index >= 0) {
      final p = list[index];
      if (!p.songs.any((s) => s.id == cleanSong.id)) {
        final updatedSongs = List<Song>.from(p.songs)..add(cleanSong);
        list[index] = Playlist(
          id: p.id,
          title: p.title,
          author: p.author,
          description: p.description,
          thumbnailUrl: updatedSongs.isNotEmpty ? updatedSongs.first.thumbnailUrl : p.thumbnailUrl,
          songCount: updatedSongs.length,
          songs: updatedSongs,
        );
        await savePlaylists(list);
      }
    }
  }

  static Future<void> removeSongFromPlaylist(String playlistId, String songId) async {
    final list = getPlaylists();
    final index = list.indexWhere((p) => p.id == playlistId);
    if (index < 0) return;
    final p = list[index];
    final updatedSongs = p.songs.where((s) => s.id != songId).toList();
    if (updatedSongs.length == p.songs.length) return;
    list[index] = Playlist(
      id: p.id,
      title: p.title,
      author: p.author,
      description: p.description,
      thumbnailUrl: updatedSongs.isNotEmpty
          ? updatedSongs.first.thumbnailUrl
          : 'https://picsum.photos/300/300',
      songCount: updatedSongs.length,
      songs: updatedSongs,
    );
    await savePlaylists(list);
  }

  static Future<void> deletePlaylist(String playlistId) async {
    final list = getPlaylists();
    list.removeWhere((p) => p.id == playlistId);
    await savePlaylists(list);
  }

  // --- Library (Playlists & Favourites) Change Stream ---
  static final StreamController<void> _libraryDataChangedController =
      StreamController<void>.broadcast();
  static Stream<void> get onLibraryDataChanged =>
      _libraryDataChangedController.stream;

  // --- History ---
  static final StreamController<void> _historyChangedController = StreamController<void>.broadcast();
  static Stream<void> get onHistoryChanged => _historyChangedController.stream;

  // --- Local Listening Stats ---
  static final StreamController<void> _listeningStatsChangedController =
      StreamController<void>.broadcast();
  static Stream<void> get onListeningStatsChanged =>
      _listeningStatsChangedController.stream;

  static String _dayKey(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  static final RegExp _dateKeyPattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  static bool _isValidDateKey(String key) {
    if (!_dateKeyPattern.hasMatch(key)) return false;
    final parts = key.split('-');
    final year = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    final day = int.tryParse(parts[2]);
    if (year == null || month == null || day == null) return false;
    final dt = DateTime(year, month, day);
    return dt.year == year && dt.month == month && dt.day == day;
  }

  static Map<String, int> _readDailyListeningMap() {
    final raw = _prefs?.getString(_dailyListeningSecondsKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final result = <String, int>{};
        for (final entry in decoded.entries) {
          final k = entry.key.toString();
          if (!_isValidDateKey(k)) continue;
          final v = entry.value;
          if (v is int && v > 0) {
            result[k] = v;
          } else if (v is num && v.isFinite && v > 0) {
            final truncated = v.toInt();
            if (truncated > 0) result[k] = truncated;
          }
        }
        return result;
      }
    } catch (_) {}
    return {};
  }

  static const List<String> _shortWeekdays = [
    'Mon',
    'Tue',
    'Wed',
    'Thu',
    'Fri',
    'Sat',
    'Sun',
  ];

  static const List<String> _shortMonths = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  /// Records locally played [seconds] into today's bucket (or [date] for testing)
  /// and optionally updates the detailed play log for [song] / [sessionKey].
  static Future<void> recordListeningSeconds(
    int seconds, {
    DateTime? date,
    Song? song,
    String? sessionKey,
  }) async {
    if (seconds <= 0) return;
    final now = date ?? DateTime.now();
    final key = _dayKey(now);
    final map = _readDailyListeningMap();
    map[key] = (map[key] ?? 0) + seconds;

    // Retain at least 12 months (366 days) of second-accurate daily buckets for 6-month charts
    final cutoff = now.subtract(const Duration(days: 366));
    final cutoffKey = _dayKey(cutoff);
    map.removeWhere((k, _) => k.compareTo(cutoffKey) < 0);

    await _prefs?.setString(_dailyListeningSecondsKey, jsonEncode(map));

    if (song != null) {
      await _recordPlayLog(
        seconds: seconds,
        playedAt: now,
        song: song,
        sessionKey: sessionKey,
      );
    }

    _listeningStatsChangedController.add(null);
  }

  static Future<void> _recordPlayLog({
    required int seconds,
    required DateTime playedAt,
    required Song song,
    String? sessionKey,
  }) async {
    final cleanSong = _sanitizeSong(song);
    final resolvedKey = (sessionKey != null && sessionKey.trim().isNotEmpty)
        ? sessionKey.trim()
        : 'plog_${playedAt.microsecondsSinceEpoch}_${cleanSong.id}';
    final playedAtMs = playedAt.millisecondsSinceEpoch;

    if (_db != null) {
      try {
        final existing = await _db!.query(
          'listening_logs',
          columns: ['id', 'duration_seconds'],
          where: 'session_key = ?',
          whereArgs: [resolvedKey],
          limit: 1,
        );
        if (existing.isNotEmpty) {
          final prevDuration =
              (existing.first['duration_seconds'] as num?)?.toInt() ?? 0;
          await _db!.update(
            'listening_logs',
            {
              'title': cleanSong.title,
              'artist': cleanSong.artist,
              'thumbnail_url': cleanSong.thumbnailUrl,
              'duration_seconds': prevDuration + seconds,
              'played_at_ms': playedAtMs,
            },
            where: 'session_key = ?',
            whereArgs: [resolvedKey],
          );
        } else {
          await _db!.insert(
            'listening_logs',
            {
              'session_key': resolvedKey,
              'song_id': cleanSong.id,
              'title': cleanSong.title,
              'artist': cleanSong.artist,
              'thumbnail_url': cleanSong.thumbnailUrl,
              'duration_seconds': seconds,
              'played_at_ms': playedAtMs,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          await _db!.rawDelete(
            '''
            DELETE FROM listening_logs
            WHERE id NOT IN (
              SELECT id FROM listening_logs ORDER BY played_at_ms DESC, id DESC LIMIT 200
            )
            ''',
          );
        }
        await _refreshPlayLogsCache();
        return;
      } catch (e) {
        debugPrint('DatabaseService: Error writing listening_logs: $e');
      }
    }

    // Fallback JSON list in SharedPreferences when SQLite is not initialized
    final list = List<PlayLogEntry>.from(_readFallbackPlayLogs());
    final idx = list.indexWhere((e) => e.sessionKey == resolvedKey);
    if (idx >= 0) {
      final prev = list.removeAt(idx);
      list.insert(
        0,
        PlayLogEntry(
          sessionKey: resolvedKey,
          songId: cleanSong.id,
          title: cleanSong.title,
          artist: cleanSong.artist,
          thumbnailUrl: cleanSong.thumbnailUrl,
          durationSeconds: prev.durationSeconds + seconds,
          playedAt: playedAt,
        ),
      );
    } else {
      list.insert(
        0,
        PlayLogEntry(
          sessionKey: resolvedKey,
          songId: cleanSong.id,
          title: cleanSong.title,
          artist: cleanSong.artist,
          thumbnailUrl: cleanSong.thumbnailUrl,
          durationSeconds: seconds,
          playedAt: playedAt,
        ),
      );
    }
    if (list.length > 50) {
      list.removeRange(50, list.length);
    }
    await _prefs?.setString(
      _playLogsFallbackKey,
      jsonEncode(list.map((e) => e.toJson()).toList()),
    );
    _recentPlayLogsCache = List.unmodifiable(list);
  }

  static List<PlayLogEntry> _readFallbackPlayLogs() {
    final raw = _prefs?.getString(_playLogsFallbackKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((item) => PlayLogEntry.fromJson(Map<String, dynamic>.from(item)))
            .where((entry) => entry.durationSeconds > 0)
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  static Future<void> _refreshPlayLogsCache({int limit = 50}) async {
    if (_db != null) {
      try {
        final rows = await _db!.query(
          'listening_logs',
          orderBy: 'played_at_ms DESC, id DESC',
          limit: limit,
        );
        _recentPlayLogsCache = List.unmodifiable(
          rows
              .map(
                (r) => PlayLogEntry(
                  sessionKey: (r['session_key'] ?? '').toString(),
                  songId: (r['song_id'] ?? '').toString(),
                  title: (r['title'] ?? 'Unknown Track').toString(),
                  artist: (r['artist'] ?? 'Unknown Artist').toString(),
                  thumbnailUrl: (r['thumbnail_url'] ?? '').toString(),
                  durationSeconds: (r['duration_seconds'] as num?)?.toInt() ?? 0,
                  playedAt: DateTime.fromMillisecondsSinceEpoch(
                    (r['played_at_ms'] as num?)?.toInt() ?? 0,
                  ),
                ),
              )
              .where((entry) => entry.durationSeconds > 0)
              .toList(),
        );
        return;
      } catch (e) {
        debugPrint('DatabaseService: Error reading listening_logs: $e');
      }
    }
    _recentPlayLogsCache = List.unmodifiable(_readFallbackPlayLogs());
  }

  /// Returns recent detailed play logs synchronously from the active cache.
  static List<PlayLogEntry> getRecentPlayLogs({int limit = 25}) {
    if (_recentPlayLogsCache.length <= limit) {
      return _recentPlayLogsCache;
    }
    return List.unmodifiable(_recentPlayLogsCache.take(limit));
  }

  /// Queries recent detailed play logs directly from SQLite (or fallback store).
  static Future<List<PlayLogEntry>> loadRecentPlayLogs({int limit = 50}) async {
    await _refreshPlayLogsCache(limit: limit);
    return getRecentPlayLogs(limit: limit);
  }

  static List<TasteSignalEntry> _readFallbackTasteSignals() {
    final raw = _prefs?.getString(_tasteSignalsFallbackKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((item) =>
                TasteSignalEntry.fromJson(Map<String, dynamic>.from(item)))
            .where((entry) => entry.songId.isNotEmpty)
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  static Future<void> _refreshTasteSignalsCache({int limit = 400}) async {
    if (_db != null) {
      try {
        final rows = await _db!.query(
          'taste_signals',
          orderBy: 'timestamp_ms DESC, id DESC',
          limit: limit,
        );
        _tasteSignalsCache = List.unmodifiable(
          rows
              .map(
                (r) => TasteSignalEntry(
                  sessionKey: (r['session_key'] ?? '').toString(),
                  songId: (r['song_id'] ?? '').toString(),
                  title: (r['title'] ?? 'Unknown Track').toString(),
                  artist: (r['artist'] ?? 'Unknown Artist').toString(),
                  artistId: r['artist_id'] as String?,
                  thumbnailUrl: (r['thumbnail_url'] ?? '').toString(),
                  trackDurationSeconds:
                      (r['track_duration_seconds'] as num?)?.toInt() ?? 0,
                  listenedSeconds:
                      (r['listened_seconds'] as num?)?.toInt() ?? 0,
                  signalType: (r['signal_type'] ?? 'play').toString(),
                  completed: (r['completed'] as num?)?.toInt() == 1,
                  isEarlySkip: (r['is_early_skip'] as num?)?.toInt() == 1,
                  isPodcast: (r['is_podcast'] as num?)?.toInt() == 1,
                  timestamp: DateTime.fromMillisecondsSinceEpoch(
                    (r['timestamp_ms'] as num?)?.toInt() ?? 0,
                  ),
                ),
              )
              .where((entry) => entry.songId.isNotEmpty)
              .toList(),
        );
        return;
      } catch (e) {
        debugPrint('DatabaseService: Error reading taste_signals: $e');
      }
    }
    _tasteSignalsCache = List.unmodifiable(_readFallbackTasteSignals());
  }

  /// Returns recent playback & skip taste signals synchronously from cache.
  static List<TasteSignalEntry> getTasteSignals({int limit = 400}) {
    if (_tasteSignalsCache.length <= limit) {
      return _tasteSignalsCache;
    }
    return List.unmodifiable(_tasteSignalsCache.take(limit));
  }

  /// Records a weighted playback, early-skip, or manual search-selection signal
  /// for taste scoring without altering playtime stats.
  static Future<void> recordTrackPlaybackSignal({
    required Song song,
    required int listenedSeconds,
    int? trackDurationSeconds,
    bool completed = false,
    bool isEarlySkip = false,
    bool isManualSearchSelection = false,
    String? sessionKey,
    DateTime? timestamp,
    bool bumpTasteVersion = true,
  }) async {
    if (song.id.isEmpty) return;
    final cleanSong = _sanitizeSong(song);
    final now = timestamp ?? DateTime.now();
    final effectiveDuration = (trackDurationSeconds != null && trackDurationSeconds > 0)
        ? trackDurationSeconds
        : cleanSong.duration;
    final safeListened = listenedSeconds < 0 ? 0 : listenedSeconds;
    final String signalType = isManualSearchSelection
        ? 'search_select'
        : (isEarlySkip ? 'skip' : 'play');
    final resolvedKey = (sessionKey != null && sessionKey.trim().isNotEmpty)
        ? sessionKey.trim()
        : '${signalType}_${now.microsecondsSinceEpoch}_${cleanSong.id}';

    final entry = TasteSignalEntry(
      sessionKey: resolvedKey,
      songId: cleanSong.id,
      title: cleanSong.title,
      artist: cleanSong.artist,
      artistId: cleanSong.artistId,
      thumbnailUrl: cleanSong.thumbnailUrl,
      trackDurationSeconds: effectiveDuration,
      listenedSeconds: safeListened,
      signalType: signalType,
      completed: completed,
      isEarlySkip: isEarlySkip,
      isPodcast: cleanSong.isPodcast,
      timestamp: now,
    );

    if (bumpTasteVersion) {
      _tasteVersion++;
    }

    if (_db != null) {
      try {
        await _db!.insert(
          'taste_signals',
          {
            'session_key': entry.sessionKey,
            'song_id': entry.songId,
            'title': entry.title,
            'artist': entry.artist,
            'artist_id': entry.artistId,
            'thumbnail_url': entry.thumbnailUrl,
            'track_duration_seconds': entry.trackDurationSeconds,
            'listened_seconds': entry.listenedSeconds,
            'signal_type': entry.signalType,
            'completed': entry.completed ? 1 : 0,
            'is_early_skip': entry.isEarlySkip ? 1 : 0,
            'is_podcast': entry.isPodcast ? 1 : 0,
            'timestamp_ms': now.millisecondsSinceEpoch,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        await _db!.rawDelete(
          '''
          DELETE FROM taste_signals
          WHERE id NOT IN (
            SELECT id FROM taste_signals ORDER BY timestamp_ms DESC, id DESC LIMIT 400
          )
          ''',
        );
        await _refreshTasteSignalsCache();
        return;
      } catch (e) {
        debugPrint('DatabaseService: Error writing taste_signals: $e');
      }
    }

    final list = List<TasteSignalEntry>.from(_readFallbackTasteSignals());
    list.removeWhere((e) => e.sessionKey == resolvedKey);
    list.insert(0, entry);
    if (list.length > 250) {
      list.removeRange(250, list.length);
    }
    _tasteSignalsCache = List.unmodifiable(list);
    await _prefs?.setString(
      _tasteSignalsFallbackKey,
      jsonEncode(list.map((e) => e.toJson()).toList()),
    );
  }

  /// Records a manual search result selection (+2.0 taste boost).
  static Future<void> recordSearchSelection(
    Song song, {
    DateTime? timestamp,
  }) async {
    if (song.isPodcast) return;
    await recordTrackPlaybackSignal(
      song: song,
      listenedSeconds: 0,
      trackDurationSeconds: song.duration,
      isManualSearchSelection: true,
      timestamp: timestamp,
      bumpTasteVersion: true,
    );
  }

  /// Returns total local listening seconds recorded for today (or [now]).
  static int getTodayListeningSeconds({DateTime? now}) {
    final ref = now ?? DateTime.now();
    final map = _readDailyListeningMap();
    return map[_dayKey(ref)] ?? 0;
  }

  /// Returns total local listening seconds recorded in the current calendar month.
  static int getMonthlyListeningSeconds({DateTime? now}) {
    final ref = now ?? DateTime.now();
    final prefix =
        '${ref.year.toString().padLeft(4, '0')}-${ref.month.toString().padLeft(2, '0')}-';
    final map = _readDailyListeningMap();
    var total = 0;
    for (final entry in map.entries) {
      if (entry.key.startsWith(prefix) && entry.value > 0) {
        total += entry.value;
      }
    }
    return total;
  }

  /// Returns daily listening seconds for the trailing [days] ending at [now] (oldest to newest).
  static List<int> getDailyListeningSeries({int days = 14, DateTime? now}) {
    final count = days < 2 ? 2 : days;
    final ref = now ?? DateTime.now();
    final today = DateTime(ref.year, ref.month, ref.day);
    final map = _readDailyListeningMap();
    return List<int>.generate(count, (i) {
      final day = today.subtract(Duration(days: count - 1 - i));
      return map[_dayKey(day)] ?? 0;
    });
  }

  /// Returns structured daily buckets for the trailing [days] ending at [now] (oldest to newest).
  static List<PlaytimeBucket> getDailyPlaytimeBuckets({
    int days = 7,
    DateTime? now,
  }) {
    final count = days < 1 ? 1 : days;
    final ref = now ?? DateTime.now();
    final today = DateTime(ref.year, ref.month, ref.day);
    final map = _readDailyListeningMap();
    return List<PlaytimeBucket>.generate(count, (i) {
      final day = today.subtract(Duration(days: count - 1 - i));
      final key = _dayKey(day);
      return PlaytimeBucket(
        key: key,
        label: _shortWeekdays[day.weekday - 1],
        seconds: map[key] ?? 0,
        periodStart: day,
      );
    });
  }

  /// Returns structured monthly buckets for the trailing [months] ending at [now] (oldest to newest).
  static List<PlaytimeBucket> getMonthlyPlaytimeBuckets({
    int months = 6,
    DateTime? now,
  }) {
    final count = months < 1 ? 1 : months;
    final ref = now ?? DateTime.now();
    final map = _readDailyListeningMap();

    return List<PlaytimeBucket>.generate(count, (i) {
      final offset = count - 1 - i;
      final monthStart = DateTime(ref.year, ref.month - offset, 1);
      final ymPrefix =
          '${monthStart.year.toString().padLeft(4, '0')}-${monthStart.month.toString().padLeft(2, '0')}';
      var sum = 0;
      for (final entry in map.entries) {
        if (entry.key.startsWith('$ymPrefix-') && entry.value > 0) {
          sum += entry.value;
        }
      }
      return PlaytimeBucket(
        key: ymPrefix,
        label: _shortMonths[monthStart.month - 1],
        seconds: sum,
        periodStart: monthStart,
      );
    });
  }

  /// Formats [totalSeconds] into split stacked playtime units:
  /// - `< 3600s`: `min` on top, `sec` below (`0 min / 0 sec`, `59 min / 59 sec`)
  /// - `>= 3600s`: `hr` on top, `min` below (`1 hr / 0 min`, `2 hr / 15 min`)
  static FormattedSplitPlaytime formatSplitPlaytime(int totalSeconds) {
    final safe = totalSeconds < 0 ? 0 : totalSeconds;
    if (safe < 3600) {
      final mins = safe ~/ 60;
      final secs = safe % 60;
      return FormattedSplitPlaytime(
        primaryValue: '$mins',
        primaryUnit: 'min',
        secondaryValue: '$secs',
        secondaryUnit: 'sec',
      );
    }
    final hrs = safe ~/ 3600;
    final mins = (safe % 3600) ~/ 60;
    return FormattedSplitPlaytime(
      primaryValue: '$hrs',
      primaryUnit: 'hr',
      secondaryValue: '$mins',
      secondaryUnit: 'min',
    );
  }

  /// Formats [totalSeconds] concisely for bar inspection & play logs (`18s`, `14m 32s`, `2h 15m`).
  static String formatCompactPlaytime(int totalSeconds) {
    final safe = totalSeconds < 0 ? 0 : totalSeconds;
    if (safe < 60) return '${safe}s';
    if (safe < 3600) {
      final mins = safe ~/ 60;
      final secs = safe % 60;
      return '${mins}m ${secs}s';
    }
    final hrs = safe ~/ 3600;
    final mins = (safe % 3600) ~/ 60;
    return '${hrs}h ${mins}m';
  }

  /// Formats total listening seconds as compact hours (`36h`) or minutes (`0m` / `45m`).
  static String formatListeningDuration(int totalSeconds) {
    if (totalSeconds < 60) return '0m';
    final totalMinutes = totalSeconds ~/ 60;
    if (totalMinutes < 60) return '${totalMinutes}m';
    final totalHours = totalMinutes ~/ 60;
    return '${totalHours}h';
  }

  static List<Song> getHistory() {
    final raw = _prefs?.getStringList(_historyKey) ?? [];
    final List<Song> list = [];
    for (final str in raw) {
      try {
        final decoded = jsonDecode(str);
        if (decoded is Map) {
          list.add(Song.fromJson(Map<String, dynamic>.from(decoded)));
        }
      } catch (e) {
        debugPrint('DatabaseService: Skipping corrupted history entry: $e');
      }
    }
    return list;
  }

  static ({
    String songId,
    String title,
    String artist,
    String thumbnailUrl,
    String? localUri,
    int duration,
    bool changed,
  }) _repairTrackMetadata({
    required String songId,
    required String title,
    required String artist,
    required String thumbnailUrl,
    String? localUri,
    int duration = 0,
    required Map<String, MapEntry<String, Map<String, dynamic>>> byId,
    required Map<String, MapEntry<String, Map<String, dynamic>>> byUri,
    required Map<String, MapEntry<String, Map<String, dynamic>>> byStem,
  }) {
    final stem = LocalAudioService.stripAudioExtension(title).toLowerCase();
    final matched = byId[songId] ??
        (localUri != null && localUri.isNotEmpty ? byUri[localUri] : null) ??
        (stem.isNotEmpty ? byStem[stem] : null);

    if (matched != null) {
      final rec = matched.value;
      final recId = matched.key;
      final recTitle = rec['title']?.toString().trim() ?? '';
      final recArtist = rec['artist']?.toString().trim() ?? '';
      final recThumb = rec['thumbnailUrl']?.toString().trim() ?? '';
      final recUri = rec['contentUri']?.toString().trim() ?? '';
      final recDur = (rec['duration'] as num?)?.toInt() ?? 0;

      final nextId =
          (songId.isEmpty || songId.startsWith('local_')) ? recId : songId;
      final nextTitle = recTitle.isNotEmpty ? recTitle : title;
      final nextArtist =
          !LocalAudioService.isUnknownArtist(recArtist) ? recArtist : artist;
      final nextThumb = recThumb.isNotEmpty ? recThumb : thumbnailUrl;
      final nextUri = (localUri == null || localUri.isEmpty) && recUri.isNotEmpty
          ? recUri
          : localUri;
      final nextDur = duration > 0 ? duration : recDur;

      final changed = nextId != songId ||
          nextTitle != title ||
          nextArtist != artist ||
          nextThumb != thumbnailUrl ||
          nextUri != localUri ||
          nextDur != duration;
      return (
        songId: nextId,
        title: nextTitle,
        artist: nextArtist,
        thumbnailUrl: nextThumb,
        localUri: nextUri,
        duration: nextDur,
        changed: changed,
      );
    }

    if (LocalAudioService.isUnknownArtist(artist)) {
      final parsed = LocalAudioService.parseTitleArtist(title);
      if (!LocalAudioService.isUnknownArtist(parsed.artist)) {
        return (
          songId: songId,
          title: parsed.title,
          artist: parsed.artist,
          thumbnailUrl: thumbnailUrl,
          localUri: localUri,
          duration: duration,
          changed: parsed.title != title || parsed.artist != artist,
        );
      }
    }

    return (
      songId: songId,
      title: title,
      artist: artist,
      thumbnailUrl: thumbnailUrl,
      localUri: localUri,
      duration: duration,
      changed: false,
    );
  }

  /// Repairs existing History, listening_logs, taste_signals, and playback session rows
  /// that have `Unknown Artist` / `<unknown>` or stale `local_` IDs when a download record
  /// or `"Title - Artist"` filename pattern is available.
  static Future<int> repairBadMetadataHistory() async {
    final downloads = getDownloadedTracks();
    final byId = <String, MapEntry<String, Map<String, dynamic>>>{};
    final byUri = <String, MapEntry<String, Map<String, dynamic>>>{};
    final byStem = <String, MapEntry<String, Map<String, dynamic>>>{};

    for (final entry in downloads.entries) {
      byId[entry.key] = entry;
      final rec = entry.value;
      final uri = rec['contentUri']?.toString().trim() ?? '';
      if (uri.isNotEmpty) byUri[uri] = entry;
      final dispStem = LocalAudioService.stripAudioExtension(
        rec['displayName']?.toString() ?? '',
      ).toLowerCase();
      if (dispStem.isNotEmpty) byStem[dispStem] = entry;
      final recTitle = rec['title']?.toString().trim() ?? '';
      final recArtist = rec['artist']?.toString().trim() ?? '';
      if (recTitle.isNotEmpty && !LocalAudioService.isUnknownArtist(recArtist)) {
        byStem['$recTitle - $recArtist'.toLowerCase()] = entry;
      }
    }

    int repairedCount = 0;

    // 1. Repair SharedPreferences melody_history
    final historyList = getHistory();
    if (historyList.isNotEmpty) {
      bool historyChanged = false;
      final repairedHistory = <Song>[];
      final seenIds = <String>{};
      for (final song in historyList) {
        final needsCheck = LocalAudioService.isUnknownArtist(song.artist) ||
            song.thumbnailUrl.trim().isEmpty ||
            song.id.startsWith('local_');
        if (!needsCheck) {
          if (seenIds.add(song.id)) {
            repairedHistory.add(song);
          }
          continue;
        }
        final fixed = _repairTrackMetadata(
          songId: song.id,
          title: song.title,
          artist: song.artist,
          thumbnailUrl: song.thumbnailUrl,
          localUri: song.localUri,
          duration: song.duration,
          byId: byId,
          byUri: byUri,
          byStem: byStem,
        );
        if (fixed.changed) {
          historyChanged = true;
          repairedCount++;
        }
        final updated = song.copyWith(
          id: fixed.songId,
          title: fixed.title,
          artist: fixed.artist,
          thumbnailUrl: fixed.thumbnailUrl,
          localUri: fixed.localUri,
          duration: fixed.duration,
        );
        if (seenIds.add(updated.id)) {
          repairedHistory.add(updated);
        } else {
          historyChanged = true;
        }
      }
      if (historyChanged) {
        await _prefs?.setStringList(
          _historyKey,
          repairedHistory.map((s) => jsonEncode(s.toJson())).toList(),
        );
        _historyChangedController.add(null);
      }
    }

    // 2. Repair SQLite listening_logs, taste_signals, and last_playback_session
    if (_db != null) {
      Future<bool> repairTableRows(String table) async {
        bool tableChanged = false;
        try {
          final rows = await _db!.query(
            table,
            where:
                "artist IS NULL OR TRIM(artist) = '' OR LOWER(TRIM(artist)) IN ('<unknown>', 'unknown', 'unknown artist') OR thumbnail_url IS NULL OR TRIM(thumbnail_url) = '' OR song_id LIKE 'local_%'",
          );
          for (final row in rows) {
            final id = row['id'];
            final fixed = _repairTrackMetadata(
              songId: (row['song_id'] ?? '').toString(),
              title: (row['title'] ?? '').toString(),
              artist: (row['artist'] ?? '').toString(),
              thumbnailUrl: (row['thumbnail_url'] ?? '').toString(),
              byId: byId,
              byUri: byUri,
              byStem: byStem,
            );
            if (fixed.changed && id != null) {
              await _db!.update(
                table,
                {
                  'song_id': fixed.songId,
                  'title': fixed.title,
                  'artist': fixed.artist,
                  'thumbnail_url': fixed.thumbnailUrl,
                },
                where: 'id = ?',
                whereArgs: [id],
              );
              tableChanged = true;
              repairedCount++;
            }
          }
        } catch (e) {
          debugPrint('DatabaseService: Error repairing $table: $e');
        }
        return tableChanged;
      }

      final logsChanged = await repairTableRows('listening_logs');
      final signalsChanged = await repairTableRows('taste_signals');

      try {
        final sessRows = await _db!.query(
          'last_playback_session',
          where: 'id = ?',
          whereArgs: [1],
          limit: 1,
        );
        if (sessRows.isNotEmpty) {
          final row = sessRows.first;
          final fixed = _repairTrackMetadata(
            songId: (row['song_id'] ?? '').toString(),
            title: (row['title'] ?? '').toString(),
            artist: (row['artist'] ?? '').toString(),
            thumbnailUrl: (row['thumbnail_url'] ?? '').toString(),
            byId: byId,
            byUri: byUri,
            byStem: byStem,
          );
          if (fixed.changed) {
            await _db!.update(
              'last_playback_session',
              {
                'song_id': fixed.songId,
                'title': fixed.title,
                'artist': fixed.artist,
                'thumbnail_url': fixed.thumbnailUrl,
              },
              where: 'id = ?',
              whereArgs: [1],
            );
            repairedCount++;
          }
        }
      } catch (e) {
        debugPrint('DatabaseService: Error repairing last_playback_session: $e');
      }

      if (logsChanged) {
        await _refreshPlayLogsCache();
        _listeningStatsChangedController.add(null);
      }
      if (signalsChanged) {
        await _refreshTasteSignalsCache();
      }
    }

    return repairedCount;
  }

  /// Idempotently repairs semicolon-delimited artist strings across all persisted
  /// stores and merges any legacy custom playlists matching canonical Liked/Favourite
  /// names into `Favourite Songs` without duplicates.
  static Future<void> _migrateArtistsAndCanonicalFavourites() async {
    final liked = getLikedSongs();
    final likedTs = _readLikedTimestampsMap();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    var favoritesChanged = false;

    final cleanedLiked = <Song>[];
    final seenLikedIds = <String>{};
    final seenLikedKeys = <String>{};

    for (final rawSong in liked) {
      if (rawSong.id.trim().isEmpty) {
        favoritesChanged = true;
        continue;
      }
      final song = _sanitizeSong(rawSong);
      if (song.artist != rawSong.artist) {
        favoritesChanged = true;
      }
      if (!seenLikedIds.add(song.id)) {
        favoritesChanged = true;
        continue;
      }
      final identityKey = normalizeTrackIdentityKey(song.title, song.artist);
      if (identityKey != null) seenLikedKeys.add(identityKey);
      cleanedLiked.add(song);
    }

    final validLikedIds = seenLikedIds;
    final staleTsKeys =
        likedTs.keys.where((id) => !validLikedIds.contains(id)).toList();
    if (staleTsKeys.isNotEmpty) {
      for (final staleId in staleTsKeys) {
        likedTs.remove(staleId);
      }
      favoritesChanged = true;
    }

    final playlists = getPlaylists();
    final remainingPlaylists = <Playlist>[];
    var playlistsChanged = false;

    for (final pl in playlists) {
      if (isCanonicalFavouritePlaylistTitle(pl.title)) {
        playlistsChanged = true;
        for (final rawSong in pl.songs) {
          if (rawSong.id.trim().isEmpty) continue;
          final song = _sanitizeSong(rawSong);
          final identityKey = normalizeTrackIdentityKey(song.title, song.artist);
          if (seenLikedIds.contains(song.id) ||
              (identityKey != null && seenLikedKeys.contains(identityKey))) {
            continue;
          }
          seenLikedIds.add(song.id);
          if (identityKey != null) seenLikedKeys.add(identityKey);
          cleanedLiked.add(song);
          likedTs.putIfAbsent(song.id, () => nowMs);
          favoritesChanged = true;
        }
        continue;
      }

      var plSongsChanged = false;
      final cleanedSongs = <Song>[];
      for (final rawSong in pl.songs) {
        final song = _sanitizeSong(rawSong);
        if (song.artist != rawSong.artist) {
          plSongsChanged = true;
        }
        cleanedSongs.add(song);
      }
      if (plSongsChanged) {
        playlistsChanged = true;
        remainingPlaylists.add(
          Playlist(
            id: pl.id,
            playlistId: pl.playlistId,
            title: pl.title,
            author: pl.author,
            description: pl.description,
            thumbnailUrl: pl.thumbnailUrl,
            songCount: cleanedSongs.length,
            songs: cleanedSongs,
          ),
        );
      } else {
        remainingPlaylists.add(pl);
      }
    }

    if (favoritesChanged) {
      await _prefs?.setStringList(
        _favoritesKey,
        cleanedLiked.map((s) => jsonEncode(s.toJson())).toList(),
      );
      await _prefs?.setString(_likedTimestampsKey, jsonEncode(likedTs));
      _tasteVersion++;
    }
    if (playlistsChanged) {
      await _prefs?.setStringList(
        _playlistsKey,
        remainingPlaylists.map((p) => jsonEncode(p.toJson())).toList(),
      );
    }
    if (favoritesChanged || playlistsChanged) {
      _libraryDataChangedController.add(null);
    }

    // Repair melody_history
    final rawHistory = _prefs?.getStringList(_historyKey);
    if (rawHistory != null && rawHistory.isNotEmpty) {
      var historyChanged = false;
      final cleanedHistory = <String>[];
      for (final item in rawHistory) {
        try {
          final decoded = jsonDecode(item);
          if (decoded is Map<String, dynamic>) {
            final rawArtist = (decoded['artist'] ?? '').toString();
            final fixedArtist = normalizeArtistString(
              rawArtist,
              fallback: 'Unknown Artist',
            );
            if (fixedArtist != rawArtist) {
              decoded['artist'] = fixedArtist;
              historyChanged = true;
            }
            cleanedHistory.add(jsonEncode(decoded));
            continue;
          }
        } catch (_) {}
        cleanedHistory.add(item);
      }
      if (historyChanged) {
        await _prefs?.setStringList(_historyKey, cleanedHistory);
        _historyChangedController.add(null);
      }
    }

    // Repair melody_downloaded_tracks_v1
    final downloads = getDownloadedTracks();
    if (downloads.isNotEmpty) {
      var downloadsChanged = false;
      final updatedDownloads = <String, Map<String, dynamic>>{};
      for (final entry in downloads.entries) {
        final rec = Map<String, dynamic>.from(entry.value);
        final rawArtist = (rec['artist'] ?? '').toString();
        final fixedArtist = normalizeArtistString(
          rawArtist,
          fallback: 'Unknown Artist',
        );
        if (fixedArtist != rawArtist) {
          rec['artist'] = fixedArtist;
          downloadsChanged = true;
        }
        updatedDownloads[entry.key] = rec;
      }
      if (downloadsChanged) {
        await replaceDownloadedTrackRecords(updatedDownloads);
      }
    }

    // Repair fallback prefs play logs & taste signals
    final fallbackLogs = _readFallbackPlayLogs();
    if (fallbackLogs.isNotEmpty) {
      var logsFallbackChanged = false;
      final cleaned = fallbackLogs.map((entry) {
        final fixed = normalizeArtistString(
          entry.artist,
          fallback: 'Unknown Artist',
        );
        if (fixed != entry.artist) {
          logsFallbackChanged = true;
          return PlayLogEntry(
            sessionKey: entry.sessionKey,
            songId: entry.songId,
            title: entry.title,
            artist: fixed,
            thumbnailUrl: entry.thumbnailUrl,
            durationSeconds: entry.durationSeconds,
            playedAt: entry.playedAt,
          );
        }
        return entry;
      }).toList();
      if (logsFallbackChanged) {
        await _prefs?.setString(
          _playLogsFallbackKey,
          jsonEncode(cleaned.map((e) => e.toJson()).toList()),
        );
        if (_db == null) {
          _recentPlayLogsCache = List.unmodifiable(cleaned);
          _listeningStatsChangedController.add(null);
        }
      }
    }

    final fallbackSignals = _readFallbackTasteSignals();
    if (fallbackSignals.isNotEmpty) {
      var sigFallbackChanged = false;
      final cleaned = fallbackSignals.map((entry) {
        final fixed = normalizeArtistString(
          entry.artist,
          fallback: 'Unknown Artist',
        );
        if (fixed != entry.artist) {
          sigFallbackChanged = true;
          return TasteSignalEntry(
            sessionKey: entry.sessionKey,
            songId: entry.songId,
            title: entry.title,
            artist: fixed,
            artistId: entry.artistId,
            thumbnailUrl: entry.thumbnailUrl,
            trackDurationSeconds: entry.trackDurationSeconds,
            listenedSeconds: entry.listenedSeconds,
            signalType: entry.signalType,
            completed: entry.completed,
            isEarlySkip: entry.isEarlySkip,
            isPodcast: entry.isPodcast,
            timestamp: entry.timestamp,
          );
        }
        return entry;
      }).toList();
      if (sigFallbackChanged) {
        await _prefs?.setString(
          _tasteSignalsFallbackKey,
          jsonEncode(cleaned.map((e) => e.toJson()).toList()),
        );
        if (_db == null) {
          _tasteSignalsCache = List.unmodifiable(cleaned);
        }
      }
    }

    // Repair SQLite tables
    if (_db != null) {
      Future<bool> normalizeTableArtists(String table) async {
        var changed = false;
        try {
          final rows = await _db!.query(
            table,
            columns: ['id', 'artist'],
            where:
                "artist LIKE '%;%' OR artist LIKE '%,%' OR artist LIKE '%  %' OR TRIM(artist) != artist",
          );
          for (final row in rows) {
            final id = row['id'];
            final rawArtist = (row['artist'] ?? '').toString();
            final fixed = normalizeArtistString(
              rawArtist,
              fallback: 'Unknown Artist',
            );
            if (id != null && fixed != rawArtist) {
              await _db!.update(
                table,
                {'artist': fixed},
                where: 'id = ?',
                whereArgs: [id],
              );
              changed = true;
            }
          }
        } catch (e) {
          debugPrint('DatabaseService: Error normalizing $table artists: $e');
        }
        return changed;
      }

      final logsUpdated = await normalizeTableArtists('listening_logs');
      final signalsUpdated = await normalizeTableArtists('taste_signals');

      try {
        final sessRows = await _db!.query(
          'last_playback_session',
          columns: ['artist', 'queue_json'],
          where: 'id = ?',
          whereArgs: [1],
          limit: 1,
        );
        if (sessRows.isNotEmpty) {
          final row = sessRows.first;
          final rawArtist = (row['artist'] ?? '').toString();
          final fixedArtist = normalizeArtistString(
            rawArtist,
            fallback: 'Unknown Artist',
          );
          var updates = <String, Object?>{};
          if (fixedArtist != rawArtist) {
            updates['artist'] = fixedArtist;
          }
          final queueJson = (row['queue_json'] ?? '').toString();
          if (queueJson.contains(';') || queueJson.contains(',')) {
            try {
              final decoded = jsonDecode(queueJson);
              if (decoded is List) {
                var queueChanged = false;
                final updatedQueue = decoded.map((item) {
                  if (item is Map) {
                    final m = Map<String, dynamic>.from(item);
                    final a = (m['artist'] ?? '').toString();
                    final fixed = normalizeArtistString(
                      a,
                      fallback: 'Unknown Artist',
                    );
                    if (fixed != a) {
                      m['artist'] = fixed;
                      queueChanged = true;
                    }
                    return m;
                  }
                  return item;
                }).toList();
                if (queueChanged) {
                  updates['queue_json'] = jsonEncode(updatedQueue);
                }
              }
            } catch (_) {}
          }
          if (updates.isNotEmpty) {
            await _db!.update(
              'last_playback_session',
              updates,
              where: 'id = ?',
              whereArgs: [1],
            );
          }
        }
      } catch (e) {
        debugPrint('DatabaseService: Error normalizing last_playback_session: $e');
      }

      if (logsUpdated) {
        await _refreshPlayLogsCache();
        _listeningStatsChangedController.add(null);
      }
      if (signalsUpdated) {
        await _refreshTasteSignalsCache();
      }
    }
  }

  static Future<void> addToHistory(Song song) async {
    final cleanSong = _sanitizeSong(song);
    final list = getHistory();
    list.removeWhere((s) => s.id == cleanSong.id);
    list.insert(0, cleanSong);
    if (list.length > 50) list.removeLast();
    final raw = list.map((s) => jsonEncode(s.toJson())).toList();
    await _prefs?.setStringList(_historyKey, raw);
    _tasteVersion++;
    _historyChangedController.add(null);
  }

  static Future<void> clearHistory() async {
    _tasteSignalsCache = const [];
    _tasteVersion++;
    await _prefs?.remove(_historyKey);
    _historyChangedController.add(null);
    await _prefs?.remove(_tasteSignalsFallbackKey);
    if (_db != null) {
      try {
        await _db!.delete('taste_signals');
      } catch (_) {}
    }
  }

  // --- Settings ---
  static String getThemeMode() =>
      _prefs?.getString(_themeModeKey) ?? 'system';
  static Future<void> setThemeMode(String mode) async =>
      await _prefs?.setString(_themeModeKey, mode);

  static bool getPureBlack() =>
      _prefs?.getBool(_pureBlackKey) ?? true;
  static bool hasExplicitPureBlack() =>
      _prefs?.containsKey(_pureBlackKey) ?? false;
  static Future<void> setPureBlack(bool val) async =>
      await _prefs?.setBool(_pureBlackKey, val);

  static String? getStoredSurfaceStyle() =>
      _prefs?.getString(_surfaceStyleKey);
  static Future<void> setSurfaceStyle(String style) async =>
      await _prefs?.setString(_surfaceStyleKey, style);

  static int getAccentColor() =>
      _prefs?.getInt(_accentColorKey) ?? 0xFF8E24AA; // Default Purple
  static Future<void> setAccentColor(int color) async =>
      await _prefs?.setInt(_accentColorKey, color);

  static bool getAdaptivePlayerTint() =>
      _prefs?.getBool(_adaptivePlayerTintKey) ?? false;
  static Future<void> setAdaptivePlayerTint(bool val) async =>
      await _prefs?.setBool(_adaptivePlayerTintKey, val);

  static String normalizeAudioQuality(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case 'low':
        return 'Low';
      case 'medium':
        return 'Medium';
      case 'high':
      default:
        return 'High';
    }
  }

  static String getAudioQuality() =>
      normalizeAudioQuality(_prefs?.getString(_audioQualityKey));
  static Future<void> setAudioQuality(String quality) async =>
      await _prefs?.setString(_audioQualityKey, normalizeAudioQuality(quality));

  static bool getSkipSilence() =>
      _prefs?.getBool(_skipSilenceKey) ?? false;
  static Future<void> setSkipSilence(bool val) async =>
      await _prefs?.setBool(_skipSilenceKey, val);

  static bool getNormalizeVolume() =>
      _prefs?.getBool(_normalizeVolumeKey) ?? true;
  static Future<void> setNormalizeVolume(bool val) async =>
      await _prefs?.setBool(_normalizeVolumeKey, val);

  // --- Updates ---
  static String getUpdateSource() {
    final saved = _prefs?.getString(_updateSourceKey);
    if (saved == null ||
        saved.isEmpty ||
        saved.contains('Srijan/melody') ||
        saved.contains('YOUR_USERNAME')) {
      const correct =
          'https://api.github.com/repos/justabean0/melody/releases/latest';
      _prefs?.setString(_updateSourceKey, correct);
      return correct;
    }
    return saved;
  }
  static Future<void> setUpdateSource(String source) async =>
      await _prefs?.setString(_updateSourceKey, source);

  static bool getAutoCheckUpdates() =>
      _prefs?.getBool(_autoCheckUpdatesKey) ?? true;
  static Future<void> setAutoCheckUpdates(bool val) async =>
      await _prefs?.setBool(_autoCheckUpdatesKey, val);

  static bool getBetaUpdatesEnabled() =>
      _prefs?.getBool(_betaUpdatesEnabledKey) ?? false;
  static Future<void> setBetaUpdatesEnabled(bool val) async =>
      await _prefs?.setBool(_betaUpdatesEnabledKey, val);

  // --- Playlist Backup & Auto-Backup ---
  static bool getAutoBackupEnabled() =>
      _prefs?.getBool(_autoBackupEnabledKey) ?? false;
  static Future<void> setAutoBackupEnabled(bool val) async =>
      await _prefs?.setBool(_autoBackupEnabledKey, val);

  static DateTime? getLastAutoBackupAt() {
    final ms = _prefs?.getInt(_lastAutoBackupMsKey);
    if (ms == null || ms <= 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(ms);
  }

  static Future<void> setLastAutoBackupAt(DateTime dt) async =>
      await _prefs?.setInt(_lastAutoBackupMsKey, dt.millisecondsSinceEpoch);

  static int getLastUpdateCheck() =>
      _prefs?.getInt(_lastUpdateCheckKey) ?? 0;
  static Future<void> setLastUpdateCheck(int timestamp) async =>
      await _prefs?.setInt(_lastUpdateCheckKey, timestamp);

  // --- Diagnostics ---
  static bool getVerboseDiagnostics() =>
      _prefs?.getBool(_verboseDiagnosticsKey) ?? false;

  static Future<void> setVerboseDiagnostics(bool val) async {
    await _prefs?.setBool(_verboseDiagnosticsKey, val);
    LogService.setVerboseCaptureEnabled(val);
  }

  // --- Battery Optimization Prompt ---
  static bool hasShownBatteryOptPrompt() =>
      _prefs?.getBool(_batteryOptPromptShownKey) ?? false;
  static Future<void> markBatteryOptPromptShown() async =>
      await _prefs?.setBool(_batteryOptPromptShownKey, true);

  // --- Music Languages Preferences ---
  static List<String> getMusicLanguages() {
    final list = _prefs?.getStringList(_musicLanguagesKey);
    if (list != null && list.isNotEmpty) return list;
    return ['English'];
  }

  static List<String> getSavedMusicLanguages() {
    return _prefs?.getStringList(_musicLanguagesKey) ?? [];
  }

  static bool hasSelectedMusicLanguages() {
    final list = _prefs?.getStringList(_musicLanguagesKey);
    return list != null && list.isNotEmpty;
  }

  static Future<void> setMusicLanguages(List<String> languages) async {
    await _prefs?.setStringList(_musicLanguagesKey, languages);
    await _prefs?.setBool(_hasSelectedLanguagesKey, true);
    await _prefs?.setBool(_languagePromptCompletedKey, true);
    musicLanguagesNotifier.value = List.unmodifiable(languages);
  }

  static bool hasSelectedLanguages() {
    return _prefs?.getBool(_hasSelectedLanguagesKey) ?? false;
  }

  static bool hasCompletedLanguageOnboarding() {
    return _prefs?.getBool(_languagePromptCompletedKey) ?? false;
  }

  static Future<void> markLanguageOnboardingCompleted() async {
    await _prefs?.setBool(_languagePromptCompletedKey, true);
  }

  // --- Cached Feed (Instant Stale-While-Revalidate Home Display) ---
  static List<Song> getCachedFeed(String cacheKey) {
    final raw = _prefs?.getString(_feedCacheKey(cacheKey));
    if (raw == null) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list.map((item) => Song.fromJson(item as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }

  static DateTime? getCachedFeedTimestamp(String cacheKey) {
    final ms = _prefs?.getInt(_feedCacheTimestampKey(cacheKey));
    if (ms == null) return null;
    return DateTime.fromMillisecondsSinceEpoch(ms);
  }

  static int? getCachedFeedTasteVersion(String cacheKey) {
    return _prefs?.getInt(_feedCacheTasteVersionKey(cacheKey));
  }

  static Future<void> saveCachedFeed(String cacheKey, List<Song> songs) async {
    try {
      final jsonStr = jsonEncode(songs.map((s) => s.toJson()).toList());
      await _prefs?.setString(_feedCacheKey(cacheKey), jsonStr);
      await _prefs?.setInt(
        _feedCacheTimestampKey(cacheKey),
        DateTime.now().millisecondsSinceEpoch,
      );
      await _prefs?.setInt(
        _feedCacheTasteVersionKey(cacheKey),
        _tasteVersion,
      );
    } catch (_) {}
  }

  static Future<void> clearCachedFeed(String cacheKey) async {
    try {
      await _prefs?.remove(_feedCacheKey(cacheKey));
      await _prefs?.remove(_feedCacheTimestampKey(cacheKey));
      await _prefs?.remove(_feedCacheTasteVersionKey(cacheKey));
      await _prefs?.remove(_browseCacheKey(cacheKey));
      await _prefs?.remove(_browseCacheTimestampKey(cacheKey));
      await _prefs?.remove(_shelvesCacheKey(cacheKey));
    } catch (_) {}
  }

  /// Reads cached Featured & Trending / Albums items for [cacheKey].
  static List<BrowseMediaItem> getCachedBrowseItems(String cacheKey) {
    final raw = _prefs?.getString(_browseCacheKey(cacheKey));
    if (raw == null) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map>()
          .map((item) => BrowseMediaItem.fromJson(Map<String, dynamic>.from(item)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// Returns timestamp when [cacheKey] browse shelves were persisted.
  static DateTime? getCachedBrowseTimestamp(String cacheKey) {
    final ms = _prefs?.getInt(_browseCacheTimestampKey(cacheKey));
    if (ms == null) return null;
    return DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// Persists Featured & Trending / Albums browse items for [cacheKey].
  static Future<void> saveCachedBrowseItems(
    String cacheKey,
    List<BrowseMediaItem> items,
  ) async {
    try {
      final jsonStr = jsonEncode(items.map((item) => item.toJson()).toList());
      await _prefs?.setString(_browseCacheKey(cacheKey), jsonStr);
      await _prefs?.setInt(
        _browseCacheTimestampKey(cacheKey),
        DateTime.now().millisecondsSinceEpoch,
      );
    } catch (_) {}
  }

  /// Reads cached personalized "More For You" shelves for [cacheKey].
  static List<PersonalizedShelf> getCachedPersonalizedShelves(String cacheKey) {
    final raw = _prefs?.getString(_shelvesCacheKey(cacheKey));
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map>()
          .map((item) => PersonalizedShelf.fromJson(Map<String, dynamic>.from(item)))
          .where((shelf) => shelf.title.isNotEmpty && shelf.songs.isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// Persists personalized "More For You" shelves for [cacheKey].
  static Future<void> saveCachedPersonalizedShelves(
    String cacheKey,
    List<PersonalizedShelf> shelves,
  ) async {
    try {
      final jsonStr = jsonEncode(shelves.map((s) => s.toJson()).toList());
      await _prefs?.setString(_shelvesCacheKey(cacheKey), jsonStr);
    } catch (_) {}
  }

  /// Restores all Home feed sections (Quick Picks + Featured & Trending + Albums + More For You)
  /// synchronously from disk so fresh app launches render in one initial frame.
  static ({
    List<Song> songs,
    List<BrowseMediaItem> browseItems,
    List<PersonalizedShelf> personalizedShelves,
    DateTime? timestamp,
  }) getCachedHomeFeed(String cacheKey, {String? browseFallbackKey}) {
    final songs = getCachedFeed(cacheKey);
    var browse = getCachedBrowseItems(cacheKey);
    if (browse.isEmpty && browseFallbackKey != null && browseFallbackKey.isNotEmpty) {
      browse = getCachedBrowseItems(browseFallbackKey);
    }
    final shelves = getCachedPersonalizedShelves(cacheKey);
    return (
      songs: songs,
      browseItems: browse,
      personalizedShelves: shelves,
      timestamp: getCachedFeedTimestamp(cacheKey),
    );
  }

  /// Persists all Home feed sections together in disk cache.
  static Future<void> saveCachedHomeFeed(
    String cacheKey, {
    required List<Song> songs,
    required List<BrowseMediaItem> browseItems,
    List<PersonalizedShelf> personalizedShelves = const [],
    String? browseFallbackKey,
  }) async {
    await Future.wait([
      if (songs.isNotEmpty) saveCachedFeed(cacheKey, songs),
      if (browseItems.isNotEmpty) saveCachedBrowseItems(cacheKey, browseItems),
      if (browseItems.isNotEmpty &&
          browseFallbackKey != null &&
          browseFallbackKey.isNotEmpty)
        saveCachedBrowseItems(browseFallbackKey, browseItems),
      if (personalizedShelves.isNotEmpty)
        saveCachedPersonalizedShelves(cacheKey, personalizedShelves),
    ]);
  }

  /// Restores cached Podcasts feed (shows + episodes) for [langKey].
  static ({List<BrowseMediaItem> shows, List<Song> episodes, DateTime? timestamp})
      getCachedPodcasts(String langKey) {
    final raw = _prefs?.getString(_podcastCacheKey(langKey));
    final ms = _prefs?.getInt(_podcastCacheTimestampKey(langKey));
    final timestamp = ms != null ? DateTime.fromMillisecondsSinceEpoch(ms) : null;
    if (raw == null || raw.isEmpty) {
      return (shows: const [], episodes: const [], timestamp: timestamp);
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final shows = (decoded['shows'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => BrowseMediaItem.fromJson(Map<String, dynamic>.from(e)))
            .where((b) => b.type == 'podcast')
            .toList();
        final episodes = (decoded['episodes'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => Song.fromJson(Map<String, dynamic>.from(e)))
            .where((s) => s.isPodcast)
            .toList();
        return (shows: shows, episodes: episodes, timestamp: timestamp);
      }
    } catch (_) {}
    return (shows: const [], episodes: const [], timestamp: timestamp);
  }

  /// Persists Podcasts feed (shows + episodes) together in disk cache.
  static Future<void> saveCachedPodcasts(
    String langKey, {
    required List<BrowseMediaItem> shows,
    required List<Song> episodes,
  }) async {
    try {
      final jsonStr = jsonEncode({
        'shows': shows.map((s) => s.toJson()).toList(),
        'episodes': episodes.map((e) => e.toJson()).toList(),
      });
      await _prefs?.setString(_podcastCacheKey(langKey), jsonStr);
      await _prefs?.setInt(
        _podcastCacheTimestampKey(langKey),
        DateTime.now().millisecondsSinceEpoch,
      );
    } catch (_) {}
  }

  // --- Search History ---
  static List<String> getSearchHistory() {
    return _prefs?.getStringList(_searchHistoryKey) ?? [];
  }

  static Future<void> addSearchHistory(String query) async {
    final clean = query.trim();
    if (clean.isEmpty) return;

    final list = getSearchHistory();
    list.removeWhere((item) => item.toLowerCase() == clean.toLowerCase());
    list.insert(0, clean);
    if (list.length > 25) {
      list.removeRange(25, list.length);
    }
    await _prefs?.setStringList(_searchHistoryKey, list);
  }

  static Future<void> removeSearchHistory(String query) async {
    final list = getSearchHistory();
    list.removeWhere((item) => item.toLowerCase() == query.trim().toLowerCase());
    await _prefs?.setStringList(_searchHistoryKey, list);
  }

  static Future<void> clearSearchHistory() async {
    await _prefs?.remove(_searchHistoryKey);
  }

  // --- Persistent Offline Downloads Index ---
  static String? _downloadedTracksCacheRaw;
  static Map<String, Map<String, dynamic>> _downloadedTracksCache = const {};

  static Map<String, Map<String, dynamic>> _decodedDownloadedTracks() {
    final raw = _prefs?.getString(_downloadedTracksKey);
    if (raw == null || raw.isEmpty) {
      _downloadedTracksCacheRaw = raw;
      _downloadedTracksCache = const {};
      return _downloadedTracksCache;
    }
    if (raw == _downloadedTracksCacheRaw) {
      return _downloadedTracksCache;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final result = <String, Map<String, dynamic>>{};
        for (final entry in decoded.entries) {
          if (entry.value is Map) {
            result[entry.key.toString()] = Map<String, dynamic>.unmodifiable(
              Map<String, dynamic>.from(entry.value as Map),
            );
          }
        }
        _downloadedTracksCacheRaw = raw;
        _downloadedTracksCache = Map<String, Map<String, dynamic>>.unmodifiable(result);
        return _downloadedTracksCache;
      }
    } catch (_) {}
    _downloadedTracksCacheRaw = null;
    _downloadedTracksCache = const {};
    return _downloadedTracksCache;
  }

  /// O(1) read-only lookup for a single persisted download record without full JSON decoding.
  static Map<String, dynamic>? getDownloadedTrackRecord(String songId) {
    return _decodedDownloadedTracks()[songId];
  }

  static Map<String, Map<String, dynamic>> getDownloadedTracks() {
    final cached = _decodedDownloadedTracks();
    if (cached.isEmpty) return {};
    return {
      for (final entry in cached.entries)
        entry.key: Map<String, dynamic>.from(entry.value),
    };
  }

  static Future<void> _writeDownloadedTracksMap(
    Map<String, Map<String, dynamic>> map,
  ) async {
    final encoded = jsonEncode(map);
    _downloadedTracksCacheRaw = encoded;
    _downloadedTracksCache = Map<String, Map<String, dynamic>>.unmodifiable({
      for (final entry in map.entries)
        entry.key: Map<String, dynamic>.unmodifiable(
          Map<String, dynamic>.from(entry.value),
        ),
    });
    await _prefs?.setString(_downloadedTracksKey, encoded);
  }

  static Future<void> saveDownloadedTrackRecord({
    required String songId,
    required String contentUri,
    required String displayName,
    required String title,
    required String artist,
    String? thumbnailUrl,
    String? localThumbnailPath,
    int? durationSeconds,
    String? album,
    String? artistId,
    String? filePath,
  }) async {
    final map = getDownloadedTracks();
    final cleanArtist = normalizeArtistString(
      artist,
      fallback: 'Unknown Artist',
    );
    map[songId] = {
      'contentUri': contentUri,
      'displayName': displayName,
      'title': title,
      'artist': cleanArtist,
      if (thumbnailUrl != null && thumbnailUrl.isNotEmpty)
        'thumbnailUrl': thumbnailUrl,
      if (localThumbnailPath != null && localThumbnailPath.isNotEmpty)
        'localThumbnailPath': localThumbnailPath,
      if (durationSeconds != null && durationSeconds > 0)
        'duration': durationSeconds,
      if (album != null && album.isNotEmpty) 'album': album,
      if (artistId != null && artistId.isNotEmpty) 'artistId': artistId,
      if (filePath != null && filePath.isNotEmpty) 'filePath': filePath,
      'savedAtMs': DateTime.now().millisecondsSinceEpoch,
    };
    await _writeDownloadedTracksMap(map);
  }

  static Future<void> removeDownloadedTrackRecord(String songId) async {
    final map = getDownloadedTracks();
    if (map.remove(songId) != null) {
      await _writeDownloadedTracksMap(map);
    }
  }

  static Future<void> replaceDownloadedTrackRecords(
    Map<String, Map<String, dynamic>> records,
  ) async {
    await _writeDownloadedTracksMap(records);
  }
}
