import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:melody/models/browse_result.dart';
import 'package:melody/models/search_result.dart';
import 'package:melody/models/song.dart';
import 'package:melody/services/database_service.dart';
import 'package:melody/services/playlist_import_service.dart';
import 'package:melody/services/playlist_transfer_service.dart';
import 'package:melody/utils/artist_utils.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Uint8List _buildStoredZip(Map<String, Uint8List> entries) {
  final fileData = BytesBuilder(copy: false);
  final centralDir = BytesBuilder(copy: false);

  for (final entry in entries.entries) {
    final nameBytes = utf8.encode(entry.key);
    final raw = entry.value;
    final localOffset = fileData.length;

    final lh = ByteData(30);
    lh.setUint32(0, 0x04034b50, Endian.little);
    lh.setUint16(4, 20, Endian.little);
    lh.setUint16(6, 0, Endian.little);
    lh.setUint16(8, 0, Endian.little);
    lh.setUint16(10, 0, Endian.little);
    lh.setUint16(12, 0, Endian.little);
    lh.setUint32(14, 0, Endian.little);
    lh.setUint32(18, raw.length, Endian.little);
    lh.setUint32(22, raw.length, Endian.little);
    lh.setUint16(26, nameBytes.length, Endian.little);
    lh.setUint16(28, 0, Endian.little);
    fileData.add(lh.buffer.asUint8List());
    fileData.add(nameBytes);
    fileData.add(raw);

    final cd = ByteData(46);
    cd.setUint32(0, 0x02014b50, Endian.little);
    cd.setUint16(4, 20, Endian.little);
    cd.setUint16(6, 20, Endian.little);
    cd.setUint16(8, 0, Endian.little);
    cd.setUint16(10, 0, Endian.little);
    cd.setUint16(12, 0, Endian.little);
    cd.setUint16(14, 0, Endian.little);
    cd.setUint32(16, 0, Endian.little);
    cd.setUint32(20, raw.length, Endian.little);
    cd.setUint32(24, raw.length, Endian.little);
    cd.setUint16(28, nameBytes.length, Endian.little);
    cd.setUint16(30, 0, Endian.little);
    cd.setUint16(32, 0, Endian.little);
    cd.setUint16(34, 0, Endian.little);
    cd.setUint16(36, 0, Endian.little);
    cd.setUint32(38, 0, Endian.little);
    cd.setUint32(42, localOffset, Endian.little);
    centralDir.add(cd.buffer.asUint8List());
    centralDir.add(nameBytes);
  }

  final cdOffset = fileData.length;
  final cdBytes = centralDir.takeBytes();

  final eocd = ByteData(22);
  eocd.setUint32(0, 0x06054b50, Endian.little);
  eocd.setUint16(4, 0, Endian.little);
  eocd.setUint16(6, 0, Endian.little);
  eocd.setUint16(8, entries.length, Endian.little);
  eocd.setUint16(10, entries.length, Endian.little);
  eocd.setUint32(12, cdBytes.length, Endian.little);
  eocd.setUint32(16, cdOffset, Endian.little);
  eocd.setUint16(20, 0, Endian.little);

  final out = BytesBuilder(copy: false);
  out.add(fileData.takeBytes());
  out.add(cdBytes);
  out.add(eocd.buffer.asUint8List());
  return out.takeBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempRoot;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    DatabaseService.setDatabaseForTesting(db);
    await DatabaseService.init();
    tempRoot = await Directory.systemTemp.createTemp('melody_norm_test_');
  });

  tearDown(() async {
    PlaylistTransferService().dispose();
    DatabaseService.setDatabaseForTesting(null);
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  group('normalizeArtistString', () {
    test('normalizes semicolon-separated artists into clean comma-space format', () {
      expect(
        normalizeArtistString('Afusic;AliSoomroMusic'),
        'Afusic, AliSoomroMusic',
      );
      expect(
        normalizeArtistString('Jaz Dhami ; Yo Yo Honey Singh'),
        'Jaz Dhami, Yo Yo Honey Singh',
      );
      expect(
        normalizeArtistString('Sayeed Quadri;Mustafa Zahid;Pritam'),
        'Sayeed Quadri, Mustafa Zahid, Pritam',
      );
      expect(
        normalizeArtistString('Krsna;Dhanda Nyoliwala'),
        'Krsna, Dhanda Nyoliwala',
      );
    });

    test('collapses repeated separators and whitespace and deduplicates case-insensitively', () {
      expect(
        normalizeArtistString('  Pritam ;; ;   Arijit   Singh ; pritam ; ARIJIT SINGH ; Shreya Ghoshal ; '),
        'Pritam, Arijit Singh, Shreya Ghoshal',
      );
      expect(
        normalizeArtistString('Artist A, Artist B; artist a'),
        'Artist A, Artist B',
      );
      expect(normalizeArtistString('  ;;; ,  '), '');
      expect(
        normalizeArtistString(';;;', fallback: 'Unknown Artist'),
        'Unknown Artist',
      );
    });
  });

  group('isCanonicalFavouritePlaylistTitle', () {
    test('matches canonical liked/favourite variants case-insensitively', () {
      expect(isCanonicalFavouritePlaylistTitle('Liked music'), isTrue);
      expect(isCanonicalFavouritePlaylistTitle('  liked   music  '), isTrue);
      expect(isCanonicalFavouritePlaylistTitle('Liked Songs'), isTrue);
      expect(isCanonicalFavouritePlaylistTitle('Favourite Songs'), isTrue);
      expect(isCanonicalFavouritePlaylistTitle('Favorite Songs'), isTrue);
      expect(isCanonicalFavouritePlaylistTitle('Favourites'), isTrue);
      expect(isCanonicalFavouritePlaylistTitle('Favorites'), isTrue);
    });

    test('does not match non-canonical custom playlists', () {
      expect(isCanonicalFavouritePlaylistTitle('Spotify Favorites'), isFalse);
      expect(isCanonicalFavouritePlaylistTitle('Late Night Mix'), isFalse);
      expect(isCanonicalFavouritePlaylistTitle(''), isFalse);
    });
  });

  group('Startup Idempotent Migration', () {
    test('repairs semicolon artists across all stores and merges canonical liked playlists without duplicates', () async {
      final likedWithSemicolons = [
        const Song(
          id: 'vid_1',
          title: 'Pal Pal',
          artist: 'Afusic;AliSoomroMusic',
          thumbnailUrl: 'https://i.ytimg.com/vi/vid_1/hqdefault.jpg',
        ),
        const Song(
          id: 'vid_2',
          title: 'Tum Hi Ho',
          artist: 'Pritam; Arijit Singh; pritam',
          thumbnailUrl: 'https://i.ytimg.com/vi/vid_2/hqdefault.jpg',
        ),
      ];

      final legacyPlaylists = [
        const Playlist(
          id: 'pl_liked_music',
          title: 'Liked music',
          thumbnailUrl: '',
          songCount: 3,
          songs: [
            Song(
              id: 'vid_1',
              title: 'Pal Pal',
              artist: 'Afusic;AliSoomroMusic',
              thumbnailUrl: 'https://i.ytimg.com/vi/vid_1/hqdefault.jpg',
            ),
            Song(
              id: 'alt_vid_2',
              title: '  tum   hi ho ',
              artist: 'Pritam;Arijit Singh',
              thumbnailUrl: 'https://i.ytimg.com/vi/alt_vid_2/hqdefault.jpg',
            ),
            Song(
              id: 'vid_3',
              title: 'Sahiba',
              artist: 'Aditya Rikhari;Anuv Jain',
              thumbnailUrl: 'https://i.ytimg.com/vi/vid_3/hqdefault.jpg',
            ),
          ],
        ),
        const Playlist(
          id: 'pl_liked_songs',
          title: 'Liked Songs',
          thumbnailUrl: '',
          songCount: 2,
          songs: [
            Song(
              id: 'vid_3',
              title: 'Sahiba',
              artist: 'Aditya Rikhari;Anuv Jain',
              thumbnailUrl: 'https://i.ytimg.com/vi/vid_3/hqdefault.jpg',
            ),
            Song(
              id: 'vid_4',
              title: 'No Cap',
              artist: 'Krsna;Dhanda Nyoliwala',
              thumbnailUrl: 'https://i.ytimg.com/vi/vid_4/hqdefault.jpg',
            ),
          ],
        ),
        const Playlist(
          id: 'pl_custom',
          title: 'Road Trip',
          thumbnailUrl: '',
          songCount: 1,
          songs: [
            Song(
              id: 'vid_5',
              title: 'Jhol',
              artist: 'Maanu;Annural Khalid',
              thumbnailUrl: 'https://i.ytimg.com/vi/vid_5/hqdefault.jpg',
            ),
          ],
        ),
      ];

      final historySongs = [
        const Song(
          id: 'vid_hist',
          title: 'High Heels',
          artist: 'Jaz Dhami;Yo Yo Honey Singh',
          thumbnailUrl: 'https://i.ytimg.com/vi/vid_hist/hqdefault.jpg',
        ),
      ];

      SharedPreferences.setMockInitialValues({
        'melody_favorites': likedWithSemicolons.map((s) => jsonEncode(s.toJson())).toList(),
        'melody_playlists': legacyPlaylists.map((pl) => jsonEncode(pl.toJson())).toList(),
        'melody_history': historySongs.map((s) => jsonEncode(s.toJson())).toList(),
        'melody_downloaded_tracks_v1': jsonEncode({
          'vid_1': {
            'contentUri': 'content://media/external/audio/media/42',
            'displayName': 'Pal Pal.m4a',
            'title': 'Pal Pal',
            'artist': 'Afusic;AliSoomroMusic',
          },
        }),
      });

      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      DatabaseService.setDatabaseForTesting(db);
      await DatabaseService.init();

      await db.insert('listening_logs', {
        'session_key': 'log_semicolon_1',
        'song_id': 'vid_log',
        'title': 'Toh Phir Aao',
        'artist': 'Sayeed Quadri;Mustafa Zahid;Pritam',
        'thumbnail_url': 'https://i.ytimg.com/vi/vid_log/hqdefault.jpg',
        'duration_seconds': 180,
        'played_at_ms': 1700000000000,
      });
      await db.insert('taste_signals', {
        'session_key': 'sig_semicolon_1',
        'song_id': 'vid_sig',
        'title': 'Khatta Flow',
        'artist': 'Krsna;Seedhe Maut',
        'thumbnail_url': 'https://i.ytimg.com/vi/vid_sig/hqdefault.jpg',
        'track_duration_seconds': 190,
        'listened_seconds': 170,
        'signal_type': 'play',
        'completed': 1,
        'is_early_skip': 0,
        'is_podcast': 0,
        'timestamp_ms': 1700000001000,
      });

      // Run migration on init() and verify idempotency with a second init()
      await DatabaseService.init();
      await DatabaseService.init();

      final liked = DatabaseService.getLikedSongs();
      expect(liked.map((s) => s.id).toList(), ['vid_1', 'vid_2', 'vid_3', 'vid_4']);
      expect(liked[0].artist, 'Afusic, AliSoomroMusic');
      expect(liked[1].artist, 'Pritam, Arijit Singh');
      expect(liked[2].artist, 'Aditya Rikhari, Anuv Jain');
      expect(liked[3].artist, 'Krsna, Dhanda Nyoliwala');

      final playlists = DatabaseService.getPlaylists();
      expect(playlists.length, 1);
      expect(playlists.single.title, 'Road Trip');
      expect(playlists.single.songs.single.artist, 'Maanu, Annural Khalid');

      final history = DatabaseService.getHistory();
      expect(history.single.artist, 'Jaz Dhami, Yo Yo Honey Singh');

      final downloads = DatabaseService.getDownloadedTracks();
      expect(downloads['vid_1']?['artist'], 'Afusic, AliSoomroMusic');

      final logs = DatabaseService.getRecentPlayLogs();
      expect(logs.single.artist, 'Sayeed Quadri, Mustafa Zahid, Pritam');

      final signals = DatabaseService.getTasteSignals();
      expect(signals.single.artist, 'Krsna, Seedhe Maut');
    });

    test('preserves two distinct explicitly-liked videoIds sharing title and artist while deduplicating incoming Liked music', () async {
      final likedExplicit = [
        const Song(
          id: 'vid_orig',
          title: 'Tum Hi Ho',
          artist: 'Arijit Singh',
          thumbnailUrl: '',
        ),
        const Song(
          id: 'vid_live',
          title: 'Tum Hi Ho',
          artist: 'Arijit Singh',
          thumbnailUrl: '',
        ),
      ];
      final playlists = [
        const Playlist(
          id: 'pl_liked_music',
          title: 'Liked music',
          thumbnailUrl: '',
          songCount: 1,
          songs: [
            Song(
              id: 'vid_other_dup',
              title: 'Tum Hi Ho',
              artist: 'Arijit Singh',
              thumbnailUrl: '',
            ),
          ],
        ),
      ];

      SharedPreferences.setMockInitialValues({
        'melody_favorites': likedExplicit.map((s) => jsonEncode(s.toJson())).toList(),
        'melody_playlists': playlists.map((pl) => jsonEncode(pl.toJson())).toList(),
      });

      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      DatabaseService.setDatabaseForTesting(db);
      await DatabaseService.init();

      expect(
        DatabaseService.getLikedSongs().map((s) => s.id).toList(),
        ['vid_orig', 'vid_live'],
      );
      expect(DatabaseService.getPlaylists(), isEmpty);
    });
  });

  group('Importers & Transfer Artist Cleanup + Liked Routing', () {
    test('Song.fromJson normalizes semicolon-delimited artists', () {
      final song = Song.fromJson({
        'id': 'abc12345678',
        'title': 'Test Song',
        'artist': 'Afusic;AliSoomroMusic;afusic',
        'thumbnailUrl': '',
      });
      expect(song.artist, 'Afusic, AliSoomroMusic');
    });

    test('melody.json backup normalizes artists and routes Liked music playlist into Favourite Songs', () async {
      await DatabaseService.toggleLike(
        const Song(
          id: 'dQw4w9WgXcQ',
          title: 'Pal Pal',
          artist: 'Afusic, AliSoomroMusic',
          thumbnailUrl: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg',
        ),
      );

      final backupJson = jsonEncode({
        'schemaVersion': 1,
        'app': 'Melody',
        'exportedAt': '2026-12-01T00:00:00Z',
        'favorites': [
          {
            'videoId': 'kJQP7kiw5Fk',
            'title': 'Toh Phir Aao',
            'artist': 'Sayeed Quadri;Mustafa Zahid;Pritam',
            'duration': 240,
          },
        ],
        'playlists': [
          {
            'title': 'Liked music',
            'songs': [
              {
                'videoId': 'dupId123456',
                'title': 'Pal Pal',
                'artist': 'Afusic;AliSoomroMusic',
                'duration': 200,
              },
              {
                'videoId': 'fJ9rUzIMcZQ',
                'title': 'High Heels',
                'artist': 'Jaz Dhami;Yo Yo Honey Singh',
                'duration': 210,
              },
            ],
          },
          {
            'title': 'Gym Mix',
            'songs': [
              {
                'videoId': '34Na4j8AVgA',
                'title': 'No Cap',
                'artist': 'Krsna;Dhanda Nyoliwala',
                'duration': 185,
              },
            ],
          },
        ],
      });

      final service = PlaylistImportService();
      final result = await service.importMelodyJsonString(backupJson);

      expect(result.favoritesAdded, 2);
      expect(result.playlistsCreated, 1);
      expect(result.skippedDuplicates, 1);

      final liked = DatabaseService.getLikedSongs();
      expect(liked.map((s) => s.id).toList(), ['dQw4w9WgXcQ', 'kJQP7kiw5Fk', 'fJ9rUzIMcZQ']);
      expect(liked[1].artist, 'Sayeed Quadri, Mustafa Zahid, Pritam');
      expect(liked[2].artist, 'Jaz Dhami, Yo Yo Honey Singh');

      final playlists = DatabaseService.getPlaylists();
      expect(playlists.map((pl) => pl.title).toList(), ['Gym Mix']);
      expect(playlists.single.songs.single.artist, 'Krsna, Dhanda Nyoliwala');
    });

    test('ViMusic .db normalizes artists and routes Liked music playlist into Favourite Songs', () async {
      final dbPath = p.join(tempRoot.path, 'vimusic.db');
      final db = await databaseFactoryFfi.openDatabase(dbPath);
      await db.execute('''
        CREATE TABLE song (
          id TEXT PRIMARY KEY,
          title TEXT NOT NULL,
          artistsText TEXT,
          durationText TEXT,
          thumbnailUrl TEXT,
          likedAt INTEGER
        )
      ''');
      await db.execute('CREATE TABLE playlist (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
      await db.execute('CREATE TABLE songplaylistmap (songId TEXT, playlistId INTEGER, position INTEGER)');

      await db.insert('song', {
        'id': 'dQw4w9WgXcQ',
        'title': 'Pal Pal',
        'artistsText': 'Afusic;AliSoomroMusic',
        'durationText': '3:20',
      });
      await db.insert('song', {
        'id': 'kJQP7kiw5Fk',
        'title': 'High Heels',
        'artistsText': 'Jaz Dhami;Yo Yo Honey Singh',
        'durationText': '3:45',
      });
      await db.insert('playlist', {'id': 1, 'name': 'Liked music'});
      await db.insert('playlist', {'id': 2, 'name': 'Drive'});
      await db.insert('songplaylistmap', {'songId': 'dQw4w9WgXcQ', 'playlistId': 1, 'position': 0});
      await db.insert('songplaylistmap', {'songId': 'kJQP7kiw5Fk', 'playlistId': 2, 'position': 0});
      await db.close();

      final service = PlaylistImportService();
      final result = await service.importFromFile(File(dbPath));

      expect(result.favoritesAdded, 1);
      expect(result.playlistsCreated, 1);
      expect(DatabaseService.getLikedSongs().single.artist, 'Afusic, AliSoomroMusic');
      expect(DatabaseService.getPlaylists().single.title, 'Drive');
      expect(DatabaseService.getPlaylists().single.songs.single.artist, 'Jaz Dhami, Yo Yo Honey Singh');
    });

    test('InnerTune .backup ZIP normalizes inline artists and routes Liked Songs into Favourite Songs', () async {
      final dbPath = p.join(tempRoot.path, 'song.db');
      final db = await databaseFactoryFfi.openDatabase(dbPath);
      await db.execute('''
        CREATE TABLE song (
          id TEXT PRIMARY KEY,
          title TEXT NOT NULL,
          artistsText TEXT,
          duration INTEGER,
          liked INTEGER
        )
      ''');
      await db.execute('CREATE TABLE playlist (id TEXT PRIMARY KEY, name TEXT NOT NULL)');
      await db.execute('CREATE TABLE playlist_song_map (playlistId TEXT, songId TEXT, position INTEGER)');

      await db.insert('song', {
        'id': 'fJ9rUzIMcZQ',
        'title': 'Toh Phir Aao',
        'artistsText': 'Sayeed Quadri;Mustafa Zahid;Pritam',
        'duration': 310,
        'liked': 0,
      });
      await db.insert('playlist', {'id': 'p1', 'name': 'Liked Songs'});
      await db.insert('playlist_song_map', {'playlistId': 'p1', 'songId': 'fJ9rUzIMcZQ', 'position': 0});
      await db.close();

      final zipBytes = _buildStoredZip({'song.db': await File(dbPath).readAsBytes()});
      final backupFile = File(p.join(tempRoot.path, 'innertune.backup'));
      await backupFile.writeAsBytes(zipBytes);

      final service = PlaylistImportService(tempDirectory: tempRoot);
      final result = await service.importFromFile(backupFile);

      expect(result.favoritesAdded, 1);
      expect(result.playlistsCreated, 0);
      expect(DatabaseService.getPlaylists(), isEmpty);
      expect(
        DatabaseService.getLikedSongs().single.artist,
        'Sayeed Quadri, Mustafa Zahid, Pritam',
      );
    });

    test('M3U, CSV, and YouTube playlist imports normalize semicolon artists and route canonical liked names', () async {
      final service = PlaylistImportService(
        searchTrack: (_) async => const SearchResult(),
        playlistFetcher: (playlistId) async => const PlaylistBrowseResult(
          browseId: 'VLPLtest',
          playlistId: 'PLtest',
          title: 'Liked music',
          thumbnailUrl: '',
          songCount: 1,
          songs: [
            Song(
              id: '34Na4j8AVgA',
              title: 'Starboy',
              artist: 'The Weeknd;Daft Punk',
              thumbnailUrl: '',
            ),
          ],
        ),
      );

      final m3uResult = await service.importM3uString('''
#EXTM3U
#PLAYLIST:Liked Songs
#EXTINF:200,Krsna;Dhanda Nyoliwala - No Cap
https://music.youtube.com/watch?v=dQw4w9WgXcQ
''');
      expect(m3uResult.favoritesAdded, 1);
      expect(m3uResult.playlistsCreated, 0);

      final csvResult = await service.importCsvString('''
PlaylistName,MediaId,Title,Artists,Duration
Favorites,kJQP7kiw5Fk,Pal Pal,Afusic;AliSoomroMusic;afusic,195
''');
      expect(csvResult.favoritesAdded, 1);
      expect(csvResult.playlistsCreated, 0);

      final ytResult = await service.importFromYouTubeUrl(
        'https://music.youtube.com/playlist?list=PLtest',
      );
      expect(ytResult.favoritesAdded, 1);
      expect(ytResult.playlistsCreated, 0);

      final liked = DatabaseService.getLikedSongs();
      expect(liked.length, 3);
      expect(liked[0].artist, 'Krsna, Dhanda Nyoliwala');
      expect(liked[1].artist, 'Afusic, AliSoomroMusic');
      expect(liked[2].artist, 'The Weeknd, Daft Punk');
      expect(DatabaseService.getPlaylists(), isEmpty);
    });

    test('PlaylistTransferService exports normalized comma-space artists', () async {
      await DatabaseService.toggleLike(
        const Song(
          id: 'dQw4w9WgXcQ',
          title: 'Pal Pal',
          artist: 'Afusic;AliSoomroMusic',
          thumbnailUrl: '',
        ),
      );
      final transfer = PlaylistTransferService();
      final m3u = transfer.buildM3u(
        playlistTitle: 'Test',
        songs: [
          const Song(
            id: 'dQw4w9WgXcQ',
            title: 'Pal Pal',
            artist: 'Afusic;AliSoomroMusic',
            thumbnailUrl: '',
          ),
        ],
      );
      final csv = transfer.buildCsv(
        playlistTitle: 'Test',
        songs: [
          const Song(
            id: 'dQw4w9WgXcQ',
            title: 'Pal Pal',
            artist: 'Afusic;AliSoomroMusic',
            thumbnailUrl: '',
          ),
        ],
      );
      final backup = transfer.buildFullBackupJson();
      expect(m3u, contains('Afusic, AliSoomroMusic - Pal Pal'));
      expect(csv, contains('"Afusic, AliSoomroMusic"'));
      expect(backup, contains('Afusic, AliSoomroMusic'));
      expect(backup, isNot(contains('Afusic;AliSoomroMusic')));
    });
  });
}
