import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:melody/models/browse_result.dart';
import 'package:melody/models/lyrics.dart';
import 'package:melody/models/search_result.dart';
import 'package:melody/models/song.dart';
import 'package:melody/providers/library_provider.dart';
import 'package:melody/providers/playback_provider.dart';
import 'package:melody/providers/theme_provider.dart';
import 'package:melody/services/audio_service.dart';
import 'package:melody/services/database_service.dart';
import 'package:melody/services/playlist_import_service.dart';
import 'package:melody/services/playlist_transfer_service.dart';
import 'package:melody/ui/components/playlist_transfer_dialogs.dart';
import 'package:melody/ui/screens/library_screen.dart';
import 'package:melody/ui/screens/liked_songs_screen.dart';
import 'package:melody/ui/screens/settings_screen.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TestPlaybackProvider extends ChangeNotifier implements PlaybackProvider {
  @override
  Song? get currentSong => null;
  @override
  List<Song> get queue => const [];
  @override
  int get currentIndex => 0;
  @override
  bool get isPlaying => false;
  @override
  bool get isLoading => false;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get duration => Duration.zero;
  @override
  MelodyLoopMode get loopMode => MelodyLoopMode.off;
  @override
  bool get isShuffle => false;
  @override
  LyricsData? get lyrics => null;
  @override
  bool get isLoadingLyrics => false;
  @override
  int get activeLyricIndex => -1;
  @override
  Future<void> playSong(
    Song song, {
    List<Song>? contextQueue,
    int? startIndex,
  }) async {}
  @override
  Future<void> togglePlayPause() async {}
  @override
  Future<void> playNext() async {}
  @override
  Future<void> playPrevious() async {}
  @override
  Future<void> seek(Duration position) async {}
  @override
  void toggleShuffle() {}
  @override
  void cycleLoopMode() {}
  @override
  void setPlaybackSpeed(double speed) {}
  @override
  void addToQueue(Song song) {}
  @override
  void playNextInQueue(Song song) {}
  @override
  void removeFromQueue(int index) {}
  @override
  void clearQueue() {}
}

/// Builds a real standard ZIP archive (`PK\x03\x04`, `PK\x01\x02`, `PK\x05\x06`)
/// using `ZLibEncoder(raw: true)` (deflate) or stored (method 0).
Uint8List _buildZipArchive(
  Map<String, Uint8List> entries, {
  bool compress = true,
}) {
  final fileData = BytesBuilder(copy: false);
  final centralDir = BytesBuilder(copy: false);
  final encoder = ZLibEncoder(raw: true);

  for (final entry in entries.entries) {
    final nameBytes = utf8.encode(entry.key);
    final raw = entry.value;
    final payload = compress ? Uint8List.fromList(encoder.convert(raw)) : raw;
    final method = compress ? 8 : 0;
    final localOffset = fileData.length;

    // Local File Header (30 bytes)
    final lh = ByteData(30);
    lh.setUint32(0, 0x04034b50, Endian.little);
    lh.setUint16(4, 20, Endian.little);
    lh.setUint16(6, 0, Endian.little);
    lh.setUint16(8, method, Endian.little);
    lh.setUint16(10, 0, Endian.little);
    lh.setUint16(12, 0, Endian.little);
    lh.setUint32(14, 0, Endian.little);
    lh.setUint32(18, payload.length, Endian.little);
    lh.setUint32(22, raw.length, Endian.little);
    lh.setUint16(26, nameBytes.length, Endian.little);
    lh.setUint16(28, 0, Endian.little);

    fileData.add(lh.buffer.asUint8List());
    fileData.add(nameBytes);
    fileData.add(payload);

    // Central Directory Header (46 bytes)
    final cd = ByteData(46);
    cd.setUint32(0, 0x02014b50, Endian.little);
    cd.setUint16(4, 20, Endian.little);
    cd.setUint16(6, 20, Endian.little);
    cd.setUint16(8, 0, Endian.little);
    cd.setUint16(10, method, Endian.little);
    cd.setUint16(12, 0, Endian.little);
    cd.setUint16(14, 0, Endian.little);
    cd.setUint32(16, 0, Endian.little);
    cd.setUint32(20, payload.length, Endian.little);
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

  // End of Central Directory (22 bytes)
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
    tempRoot = await Directory.systemTemp.createTemp('melody_transfer_test_');
  });

  tearDown(() async {
    PlaylistTransferService().dispose();
    DatabaseService.setDatabaseForTesting(null);
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  Widget wrapApp({
    required WidgetTester tester,
    required Widget child,
    LibraryProvider? libraryProvider,
    ThemeProvider? themeProvider,
    double textScale = 1.0,
    Size size = const Size(360, 780),
  }) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final tp = themeProvider ?? ThemeProvider();
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<ThemeProvider>.value(value: tp),
        ChangeNotifierProvider<LibraryProvider>.value(
          value: libraryProvider ?? LibraryProvider(),
        ),
        ChangeNotifierProvider<PlaybackProvider>.value(
          value: _TestPlaybackProvider(),
        ),
      ],
      child: MaterialApp(
        theme: tp.lightTheme,
        darkTheme: tp.darkTheme,
        themeMode: tp.themeMode,
        builder: (context, widget) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
          ),
          child: widget!,
        ),
        home: child,
      ),
    );
  }

  group('Melody Backup (.melody.json) Export & Import Round-Trip', () {
    test(
      'exports schemaVersion: 1 JSON, restores after clean wipe, and deduplicates on re-import',
      () async {
        const song1 = Song(
          id: 'dQw4w9WgXcQ',
          title: 'Never Gonna Give You Up',
          artist: 'Rick Astley',
          artistId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
          album: 'Whenever You Need Somebody',
          duration: 213,
          thumbnailUrl: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg',
        );
        const song2 = Song(
          id: 'kJQP7kiw5Fk',
          title: 'Despacito',
          artist: 'Luis Fonsi',
          duration: 282,
          thumbnailUrl: 'https://i.ytimg.com/vi/kJQP7kiw5Fk/hqdefault.jpg',
        );
        const song3 = Song(
          id: 'fJ9rUzIMcZQ',
          title: 'Bohemian Rhapsody',
          artist: 'Queen',
          duration: 354,
          thumbnailUrl: 'https://i.ytimg.com/vi/fJ9rUzIMcZQ/hqdefault.jpg',
        );

        await DatabaseService.toggleLike(
          song1,
          timestamp: DateTime.utc(2026, 5, 1, 12, 0),
        );
        await DatabaseService.createPlaylist('Road Trip', description: 'Cruising');
        final plId = DatabaseService.getPlaylists().first.id;
        await DatabaseService.addSongToPlaylist(plId, song2);
        await DatabaseService.addSongToPlaylist(plId, song3);

        final transfer = PlaylistTransferService.forTesting();
        final backupJson = transfer.buildFullBackupJson(
          exportedAt: DateTime.utc(2026, 5, 2, 10, 30),
        );
        final decoded = jsonDecode(backupJson) as Map<String, dynamic>;
        expect(decoded['schemaVersion'], equals(1));
        expect((decoded['favorites'] as List).length, equals(1));
        expect(decoded['favorites'][0]['videoId'], equals('dQw4w9WgXcQ'));
        expect(decoded['favorites'][0]['title'], equals('Never Gonna Give You Up'));
        expect(decoded['favorites'][0]['artist'], equals('Rick Astley'));
        expect(decoded['favorites'][0]['duration'], equals(213));
        expect(decoded['favorites'][0]['createdAt'], isNotEmpty);
        expect((decoded['playlists'] as List).length, equals(1));
        expect(decoded['playlists'][0]['title'], equals('Road Trip'));
        expect((decoded['playlists'][0]['songs'] as List).length, equals(2));

        // Simulate app uninstall + fresh install
        SharedPreferences.setMockInitialValues({});
        await DatabaseService.init(dbName: inMemoryDatabasePath);
        expect(DatabaseService.getLikedSongs(), isEmpty);
        expect(DatabaseService.getPlaylists(), isEmpty);

        final importer = PlaylistImportService(tempDirectory: tempRoot);
        final backupFile = File(p.join(tempRoot.path, 'backup.melody.json'));
        await backupFile.writeAsString(backupJson);

        final firstImport = await importer.importFromFile(backupFile);
        expect(firstImport.format, equals(ImportSourceFormat.melodyBackup));
        expect(firstImport.playlistsCreated, equals(1));
        expect(firstImport.tracksAdded, equals(2));
        expect(firstImport.favoritesAdded, equals(1));
        expect(firstImport.skippedDuplicates, equals(0));

        expect(DatabaseService.getLikedSongs().map((s) => s.id), ['dQw4w9WgXcQ']);
        final restoredPlaylists = DatabaseService.getPlaylists();
        expect(restoredPlaylists.length, equals(1));
        expect(restoredPlaylists.first.title, equals('Road Trip'));
        expect(
          restoredPlaylists.first.songs.map((s) => s.id),
          ['kJQP7kiw5Fk', 'fJ9rUzIMcZQ'],
        );

        // Re-import the same backup -> 0 added, all duplicates suppressed
        final duplicateImport = await importer.importFromFile(backupFile);
        expect(duplicateImport.playlistsCreated, equals(0));
        expect(duplicateImport.playlistsMerged, equals(0));
        expect(duplicateImport.tracksAdded, equals(0));
        expect(duplicateImport.favoritesAdded, equals(0));
        expect(duplicateImport.skippedDuplicates, equals(3));

        // Import overlapping backup with 1 new track into existing playlist
        final overlappingBackup = jsonEncode({
          'schemaVersion': 1,
          'favorites': [
            {
              'videoId': 'dQw4w9WgXcQ',
              'title': 'Never Gonna Give You Up',
              'artist': 'Rick Astley',
              'duration': 213,
              'thumbnailUrl': '',
            },
            {
              'videoId': '3JZ_D3ELwOQ',
              'title': 'New Liked Track',
              'artist': 'New Artist',
              'duration': 180,
              'thumbnailUrl': '',
            },
          ],
          'playlists': [
            {
              'title': 'road trip', // case-insensitive match
              'songs': [
                {
                  'videoId': 'kJQP7kiw5Fk',
                  'title': 'Despacito',
                  'artist': 'Luis Fonsi',
                  'duration': 282,
                  'thumbnailUrl': '',
                },
                {
                  'videoId': '9bZkp7q19f0',
                  'title': 'Gangnam Style',
                  'artist': 'PSY',
                  'duration': 252,
                  'thumbnailUrl': '',
                },
              ],
            },
          ],
        });
        final overlapResult =
            await importer.importMelodyJsonString(overlappingBackup);
        expect(overlapResult.playlistsCreated, equals(0));
        expect(overlapResult.playlistsMerged, equals(1));
        expect(overlapResult.tracksAdded, equals(1));
        expect(overlapResult.favoritesAdded, equals(1));
        expect(overlapResult.skippedDuplicates, equals(2));
        expect(DatabaseService.getPlaylists().length, equals(1));
        expect(
          DatabaseService.getPlaylists().first.songs.map((s) => s.id),
          ['kJQP7kiw5Fk', 'fJ9rUzIMcZQ', '9bZkp7q19f0'],
        );
      },
    );

    test(
      'builds .m3u and .csv exports accurately and wires SAF + MediaStore channels',
      () async {
        const tracks = [
          Song(
            id: 'dQw4w9WgXcQ',
            title: 'Song, "One"',
            artist: 'Artist & Co',
            duration: 213,
            thumbnailUrl: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg',
          ),
        ];

        const channel = MethodChannel('com.melody.music/test_transfer_channel');
        final calls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'createDocument') {
            return {
              'saved': true,
              'cancelled': false,
              'uri': 'content://com.android.providers.downloads/document/1',
              'displayName': call.arguments['suggestedName'],
            };
          }
          if (call.method == 'mirrorBackupToDocuments') {
            return {
              'mirrored': true,
              'relativePath': 'Documents/Melody/melody_playlists_backup.json',
            };
          }
          return null;
        });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final transfer = PlaylistTransferService.forTesting(channel: channel);

        final m3uText = transfer.buildM3u(
          playlistTitle: 'My Mix',
          songs: tracks,
        );
        expect(m3uText, contains('#EXTM3U'));
        expect(m3uText, contains('#EXTINF:213,Artist & Co - Song, "One"'));
        expect(m3uText, contains('https://music.youtube.com/watch?v=dQw4w9WgXcQ'));

        final csvText = transfer.buildCsv(
          playlistTitle: 'My, Mix',
          songs: tracks,
        );
        expect(
          csvText,
          startsWith('PlaylistName,MediaId,Title,Artists,Duration,ThumbnailUrl'),
        );
        expect(csvText, contains('"My, Mix",dQw4w9WgXcQ,"Song, ""One""",Artist & Co,213,'));

        final m3uRes = await transfer.exportPlaylist(
          playlistTitle: 'My Mix',
          songs: tracks,
          format: PlaylistExportFormat.m3u,
        );
        expect(m3uRes.saved, isTrue);
        expect(m3uRes.displayName, equals('My Mix.m3u'));

        final csvRes = await transfer.exportPlaylist(
          playlistTitle: 'My Mix',
          songs: tracks,
          format: PlaylistExportFormat.csv,
        );
        expect(csvRes.saved, isTrue);
        expect(csvRes.displayName, equals('My Mix.csv'));

        await DatabaseService.toggleLike(tracks.first);
        await DatabaseService.setAutoBackupEnabled(true);
        final mirrorRes = await transfer.mirrorBackupIfEnabled();
        expect(mirrorRes.mirrored, isTrue);
        expect(DatabaseService.getLastAutoBackupAt(), isNotNull);
        expect(
          calls.where((c) => c.method == 'mirrorBackupToDocuments').length,
          equals(1),
        );
      },
    );
  });

  group('ViMusic / ViTune / RiMusic SQLite (.db) Import', () {
    test(
      'opens .db read-only, imports ordered playlists and Song.likedAt IS NOT NULL',
      () async {
        final dbPath = p.join(tempRoot.path, 'vimusic_backup.db');
        final db = await openDatabase(
          dbPath,
          version: 1,
          singleInstance: false,
          onCreate: (db, _) async {
            await db.execute(
              'CREATE TABLE Playlist (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, browseId TEXT)',
            );
            await db.execute(
              'CREATE TABLE Song (id TEXT PRIMARY KEY, title TEXT NOT NULL, artistsText TEXT, durationText TEXT, thumbnailUrl TEXT, likedAt INTEGER)',
            );
            await db.execute(
              'CREATE TABLE SongPlaylistMap (songId TEXT NOT NULL, playlistId INTEGER NOT NULL, position INTEGER NOT NULL, PRIMARY KEY (songId, playlistId))',
            );
          },
        );

        await db.insert('Playlist', {'id': 1, 'name': 'ViMusic Chill'});
        await db.insert('Playlist', {'id': 2, 'name': 'Focus Beats'});

        await db.insert('Song', {
          'id': 'viTrack00001',
          'title': 'Midnight Rain',
          'artistsText': 'Taylor Swift',
          'durationText': '2:54',
          'thumbnailUrl': 'https://i.ytimg.com/vi/viTrack00001/hqdefault.jpg',
          'likedAt': 1700000001000,
        });
        await db.insert('Song', {
          'id': 'viTrack00002',
          'title': 'Long Jam',
          'artistsText': 'Daft Punk',
          'durationText': '1:02:05',
          'thumbnailUrl': '',
          'likedAt': null,
        });
        await db.insert('Song', {
          'id': 'viTrack00003',
          'title': 'Liked Only Song',
          'artistsText': 'Adele',
          'durationText': '4:45',
          'thumbnailUrl': '',
          'likedAt': 1700000005000,
        });
        // RiMusic uses likedAt = -1 as a dislike sentinel
        await db.insert('Song', {
          'id': 'viTrack00004',
          'title': 'Disliked Track',
          'artistsText': 'Nobody',
          'durationText': '3:00',
          'thumbnailUrl': '',
          'likedAt': -1,
        });

        await db.insert('SongPlaylistMap', {
          'songId': 'viTrack00002',
          'playlistId': 1,
          'position': 0,
        });
        await db.insert('SongPlaylistMap', {
          'songId': 'viTrack00001',
          'playlistId': 1,
          'position': 1,
        });
        await db.insert('SongPlaylistMap', {
          'songId': 'viTrack00001',
          'playlistId': 2,
          'position': 0,
        });
        await db.close();

        final importer = PlaylistImportService(tempDirectory: tempRoot);
        final res = await importer.importFromFile(File(dbPath));

        expect(res.format, equals(ImportSourceFormat.viMusicDb));
        expect(res.playlistsCreated, equals(2));
        expect(res.tracksAdded, equals(3));
        expect(res.favoritesAdded, equals(2));

        final playlists = DatabaseService.getPlaylists();
        expect(playlists.map((pl) => pl.title), ['ViMusic Chill', 'Focus Beats']);
        expect(
          playlists.first.songs.map((s) => s.id),
          ['viTrack00002', 'viTrack00001'],
        );
        expect(playlists.first.songs[0].duration, equals(3725));
        expect(playlists.first.songs[1].duration, equals(174));

        final likedIds = DatabaseService.getLikedSongs().map((s) => s.id).toSet();
        expect(likedIds, {'viTrack00001', 'viTrack00003'});
        expect(likedIds.contains('viTrack00004'), isFalse);
      },
    );
  });

  group('Muzza / InnerTune / OuterTune / Metrolist (.backup ZIP & song.db)', () {
    test(
      'detects PK\\x03\\x04 ZIP magic bytes, extracts song.db, joins artists, imports liked=1, and cleans temp files',
      () async {
        final songDbPath = p.join(tempRoot.path, 'source_song.db');
        final db = await openDatabase(
          songDbPath,
          version: 1,
          singleInstance: false,
          onCreate: (db, _) async {
            await db.execute(
              'CREATE TABLE song (id TEXT PRIMARY KEY, title TEXT NOT NULL, duration INTEGER NOT NULL, thumbnailUrl TEXT, liked INTEGER NOT NULL)',
            );
            await db.execute(
              'CREATE TABLE artist (id TEXT PRIMARY KEY, name TEXT NOT NULL)',
            );
            await db.execute(
              'CREATE TABLE song_artist_map (songId TEXT NOT NULL, artistId TEXT NOT NULL, position INTEGER NOT NULL)',
            );
            await db.execute(
              'CREATE TABLE playlist (id TEXT PRIMARY KEY, name TEXT NOT NULL)',
            );
            await db.execute(
              'CREATE TABLE playlist_song_map (id INTEGER PRIMARY KEY AUTOINCREMENT, playlistId TEXT NOT NULL, songId TEXT NOT NULL, position INTEGER NOT NULL)',
            );
          },
        );

        await db.insert('artist', {'id': 'art_1', 'name': 'The Weeknd'});
        await db.insert('artist', {'id': 'art_2', 'name': 'Daft Punk'});
        await db.insert('song', {
          'id': '34Na4j8AVgA',
          'title': 'Starboy',
          'duration': 230,
          'thumbnailUrl': 'https://i.ytimg.com/vi/34Na4j8AVgA/hqdefault.jpg',
          'liked': 1,
        });
        await db.insert('song', {
          'id': 'inTrack0002',
          'title': 'Instant Crush',
          'duration': 337,
          'thumbnailUrl': '',
          'liked': 0,
        });
        await db.insert('song_artist_map', {
          'songId': '34Na4j8AVgA',
          'artistId': 'art_1',
          'position': 0,
        });
        await db.insert('song_artist_map', {
          'songId': '34Na4j8AVgA',
          'artistId': 'art_2',
          'position': 1,
        });
        await db.insert('song_artist_map', {
          'songId': 'inTrack0002',
          'artistId': 'art_2',
          'position': 0,
        });
        await db.insert('playlist', {'id': 'in_pl_1', 'name': 'Synthwave Mix'});
        await db.insert('playlist_song_map', {
          'playlistId': 'in_pl_1',
          'songId': '34Na4j8AVgA',
          'position': 0,
        });
        await db.insert('playlist_song_map', {
          'playlistId': 'in_pl_1',
          'songId': 'inTrack0002',
          'position': 1,
        });
        await db.close();

        final dbBytes = await File(songDbPath).readAsBytes();
        final zipBytes = _buildZipArchive(
          {
            'settings.preferences_pb': Uint8List.fromList([1, 2, 3]),
            'song.db': dbBytes,
          },
          compress: true,
        );
        final backupFile = File(p.join(tempRoot.path, 'InnerTune_2026.backup'));
        await backupFile.writeAsBytes(zipBytes);

        final importer = PlaylistImportService(tempDirectory: tempRoot);
        final res = await importer.importFromFile(backupFile);

        expect(res.format, equals(ImportSourceFormat.innerTuneBackup));
        expect(res.playlistsCreated, equals(1));
        expect(res.tracksAdded, equals(2));
        expect(res.favoritesAdded, equals(1));

        final playlists = DatabaseService.getPlaylists();
        expect(playlists.first.title, equals('Synthwave Mix'));
        expect(playlists.first.songs.first.id, equals('34Na4j8AVgA'));
        expect(
          playlists.first.songs.first.artist,
          equals('The Weeknd, Daft Punk'),
        );
        expect(playlists.first.songs[1].artist, equals('Daft Punk'));
        expect(DatabaseService.getLikedSongs().map((s) => s.id), ['34Na4j8AVgA']);

        // Verify temp extracted song.db was cleaned up in finally
        final importCacheDir = Directory(p.join(tempRoot.path, 'playlist_import'));
        if (await importCacheDir.exists()) {
          expect(await importCacheDir.list().toList(), isEmpty);
        }
      },
    );

    test(
      'deletes extracted temp song.db in finally even when SQLite DB is corrupted',
      () async {
        final corruptedDb = Uint8List.fromList(utf8.encode('not a sqlite db'));
        final zipBytes = _buildZipArchive({'song.db': corruptedDb}, compress: false);
        final backupFile = File(p.join(tempRoot.path, 'corrupted.backup'));
        await backupFile.writeAsBytes(zipBytes);

        final importer = PlaylistImportService(tempDirectory: tempRoot);
        await expectLater(
          importer.importFromFile(backupFile),
          throwsA(isA<PlaylistImportException>()),
        );

        final importCacheDir = Directory(p.join(tempRoot.path, 'playlist_import'));
        if (await importCacheDir.exists()) {
          expect(await importCacheDir.list().toList(), isEmpty);
        }
      },
    );
  });

  group('M3U & CSV Import (with and without videoId)', () {
    test(
      'imports M3U with valid videoIds directly without making search network calls',
      () async {
        var searchCalls = 0;
        final importer = PlaylistImportService(
          tempDirectory: tempRoot,
          searchTrack: (_) async {
            searchCalls++;
            return const SearchResult();
          },
        );

        const m3uContent = '''
#EXTM3U
#PLAYLIST:Direct YouTube Mix
#EXTINF:213,Rick Astley - Never Gonna Give You Up
https://music.youtube.com/watch?v=dQw4w9WgXcQ&feature=share
#EXTINF:252,PSY - Gangnam Style
https://youtu.be/9bZkp7q19f0
''';
        final res = await importer.importM3uString(m3uContent);
        expect(res.format, equals(ImportSourceFormat.m3u));
        expect(searchCalls, equals(0));
        expect(res.playlistsCreated, equals(1));
        expect(res.tracksAdded, equals(2));

        final pl = DatabaseService.getPlaylists().first;
        expect(pl.title, equals('Direct YouTube Mix'));
        expect(pl.songs.map((s) => s.id), ['dQw4w9WgXcQ', '9bZkp7q19f0']);
        expect(pl.songs.first.artist, equals('Rick Astley'));
        expect(pl.songs.first.title, equals('Never Gonna Give You Up'));
      },
    );

    test(
      'resolves M3U and Spotify Exportify CSV tracks without videoId via bounded concurrency and reports matched vs skipped',
      () async {
        var inFlight = 0;
        var maxInFlight = 0;
        var seq = 0;
        final queries = <String>[];

        final importer = PlaylistImportService(
          tempDirectory: tempRoot,
          searchTrack: (query) async {
            final myIdx = ++seq;
            inFlight++;
            maxInFlight = math.max(maxInFlight, inFlight);
            queries.add(query);
            await Future<void>.delayed(const Duration(milliseconds: 20));
            inFlight--;
            if (query.toLowerCase().contains('unknown')) {
              return const SearchResult();
            }
            final id = 'ytRes00000$myIdx'.substring(0, 11);
            return SearchResult(
              songs: [
                Song(
                  id: id,
                  title: query,
                  artist: 'Resolved Artist',
                  duration: 200,
                  thumbnailUrl: 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
                ),
              ],
            );
          },
        );

        const exportifyCsv = '''
Track Name,Artist Name(s),Album Name,Duration (ms),Track URI
"Blinding Lights","The Weeknd","After Hours",200000,spotify:track:0VjIjW4GlUZAMYd2vXMi3b
"Levitating","Dua Lipa; DaBaby","Future Nostalgia",203000,spotify:track:463CkQjx2Zk1yXoBuierM9
"Totally Unknown Track","Missing Artist","Unknown",180000,spotify:track:0000000000000000000000
"Heat Waves","Glass Animals","Dreamland",238000,spotify:track:3USxtqRwSYz57Ewm6wWRMp
"Believer","Imagine Dragons","Evolve",204000,spotify:track:0pqnGHJpmGLHTifx13yL1P
''';

        final progressUpdates = <ImportProgress>[];
        final csvRes = await importer.importCsvString(
          exportifyCsv,
          defaultPlaylistName: 'Spotify Favorites',
          onProgress: progressUpdates.add,
        );

        expect(csvRes.format, equals(ImportSourceFormat.csv));
        expect(maxInFlight, lessThanOrEqualTo(PlaylistImportService.maxConcurrentSearches));
        expect(csvRes.playlistsCreated, equals(1));
        expect(csvRes.tracksAdded, equals(4));
        expect(csvRes.skippedUnmatched, equals(1));
        expect(
          csvRes.unmatchedTrackLabels,
          equals(['Totally Unknown Track — Missing Artist']),
        );
        expect(progressUpdates.last.processed, equals(5));
        expect(progressUpdates.last.matched, equals(4));
        expect(progressUpdates.last.skipped, equals(1));

        // Direct RiMusic/Metrolist multi-playlist CSV with MediaId requires 0 searches
        final beforeSearchCount = queries.length;
        const rimusicCsv = '''
PlaylistName,MediaId,Title,Artists,Duration,ThumbnailUrl
"Workout, Mix",dQw4w9WgXcQ,"Power Track","Artist A",185,https://example.com/1.jpg
"Chill Vibes",kJQP7kiw5Fk,"Calm Track","Artist B",3:10,
''';
        final directCsvRes = await importer.importCsvString(rimusicCsv);
        expect(queries.length, equals(beforeSearchCount));
        expect(directCsvRes.playlistsCreated, equals(2));
        expect(directCsvRes.tracksAdded, equals(2));
        expect(
          DatabaseService.getPlaylists()
              .firstWhere((pl) => pl.title == 'Chill Vibes')
              .songs
              .first
              .duration,
          equals(190),
        );

        // Plain M3U without videoIds resolves via InnerTube search
        const plainM3u = '''
#EXTM3U
#PLAYLIST:Local Folder Mix
#EXTINF:210,Coldplay - Yellow
/storage/emulated/0/Music/Coldplay - Yellow.mp3
#EXTINF:195,Unknown Band - Missing Song
/storage/emulated/0/Music/Missing Song.mp3
''';
        final plainM3uRes = await importer.importM3uString(plainM3u);
        expect(plainM3uRes.playlistsCreated, equals(1));
        expect(plainM3uRes.tracksAdded, equals(1));
        expect(plainM3uRes.skippedUnmatched, equals(1));
      },
    );

    test(
      'supports cancelling in-flight track resolution cleanly without saving partial playlists',
      () async {
        final token = ImportCancellationToken();
        var calls = 0;
        final importer = PlaylistImportService(
          tempDirectory: tempRoot,
          searchTrack: (query) async {
            calls++;
            if (calls == 1) {
              token.cancel();
            }
            await Future<void>.delayed(const Duration(milliseconds: 10));
            return const SearchResult(
              songs: [
                Song(
                  id: 'dQw4w9WgXcQ',
                  title: 'Track',
                  artist: 'Artist',
                  thumbnailUrl: '',
                ),
              ],
            );
          },
        );

        const m3u = '''
#EXTM3U
#EXTINF:200,Artist A - Song 1
/music/1.mp3
#EXTINF:200,Artist B - Song 2
/music/2.mp3
''';
        final res = await importer.importM3uString(
          m3u,
          cancellationToken: token,
        );
        expect(res.cancelled, isTrue);
        expect(DatabaseService.getPlaylists(), isEmpty);
      },
    );
  });

  group('YouTube / YT Music Playlist URL Import & Error Handling', () {
    test('parses YouTube & YT Music playlist URLs and imports local playlist', () async {
      expect(
        PlaylistImportService.extractYouTubePlaylistId(
          'https://music.youtube.com/playlist?list=PL1234567890abcdef&si=xyz',
        ),
        equals('PL1234567890abcdef'),
      );
      expect(
        PlaylistImportService.extractYouTubePlaylistId(
          'https://www.youtube.com/playlist?list=RDCLAK5uy_kset8DisdE7LSD4TNjU',
        ),
        equals('RDCLAK5uy_kset8DisdE7LSD4TNjU'),
      );
      expect(
        PlaylistImportService.extractYouTubePlaylistId('https://spotify.com/playlist/123'),
        isNull,
      );

      final importer = PlaylistImportService(
        tempDirectory: tempRoot,
        playlistFetcher: (playlistId) async {
          return PlaylistBrowseResult(
            browseId: 'VL$playlistId',
            playlistId: playlistId,
            title: 'YT Coding Mix',
            author: 'YT Creator',
            thumbnailUrl: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg',
            songCount: 2,
            songs: const [
              Song(
                id: 'dQw4w9WgXcQ',
                title: 'Track One',
                artist: 'Artist One',
                duration: 210,
                thumbnailUrl: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg',
              ),
              Song(
                id: '9bZkp7q19f0',
                title: 'Track Two',
                artist: 'Artist Two',
                duration: 250,
                thumbnailUrl: 'https://i.ytimg.com/vi/9bZkp7q19f0/hqdefault.jpg',
              ),
            ],
          );
        },
      );

      final res = await importer.importFromYouTubeUrl(
        'https://music.youtube.com/playlist?list=PLabcdef123456',
      );
      expect(res.format, equals(ImportSourceFormat.youtubePlaylist));
      expect(res.playlistsCreated, equals(1));
      expect(res.tracksAdded, equals(2));

      final playlists = DatabaseService.getPlaylists();
      expect(playlists.first.title, equals('YT Coding Mix'));
      expect(playlists.first.songs.length, equals(2));
    });

    test('rejects corrupted files cleanly with PlaylistImportException', () async {
      final importer = PlaylistImportService(tempDirectory: tempRoot);

      final badJson = File(p.join(tempRoot.path, 'broken.melody.json'));
      await badJson.writeAsString('{not valid json');
      await expectLater(
        importer.importFromFile(badJson),
        throwsA(isA<PlaylistImportException>()),
      );

      final unsupportedSchema = File(p.join(tempRoot.path, 'future.melody.json'));
      await unsupportedSchema.writeAsString(jsonEncode({'schemaVersion': 99}));
      await expectLater(
        importer.importFromFile(unsupportedSchema),
        throwsA(isA<PlaylistImportException>()),
      );

      final badBackup = File(p.join(tempRoot.path, 'corrupt.backup'));
      await badBackup.writeAsBytes([1, 2, 3, 4, 5]);
      await expectLater(
        importer.importFromFile(badBackup),
        throwsA(isA<PlaylistImportException>()),
      );

      await expectLater(
        importer.importFromYouTubeUrl('https://example.com/not-youtube'),
        throwsA(isA<PlaylistImportException>()),
      );
    });

    test('extractYouTubePlaylistId handles youtube.com, music.youtube.com, and youtu.be URLs cleanly', () {
      expect(
        PlaylistImportService.extractYouTubePlaylistId(
          'https://www.youtube.com/playlist?list=PLweb12345',
        ),
        equals('PLweb12345'),
      );
      expect(
        PlaylistImportService.extractYouTubePlaylistId(
          'https://music.youtube.com/playlist?list=PLmusic67890',
        ),
        equals('PLmusic67890'),
      );
      expect(
        PlaylistImportService.extractYouTubePlaylistId(
          'https://youtu.be/dQw4w9WgXcQ?list=PLshort999',
        ),
        equals('PLshort999'),
      );
      expect(
        PlaylistImportService.extractYouTubePlaylistId(
          'youtu.be/dQw4w9WgXcQ?list=PLnoscheme',
        ),
        equals('PLnoscheme'),
      );
      expect(
        PlaylistImportService.extractYouTubePlaylistId(
          'https://youtube.com/watch?v=dQw4w9WgXcQ',
        ),
        isNull,
      );
      expect(
        PlaylistImportService.extractYouTubePlaylistId(
          'https://youtube.com/playlist?list=',
        ),
        isNull,
      );
    });
  });

  group('Material 3 UI Integration (Settings, Library, LikedSongs)', () {
    testWidgets(
      'SettingsScreen displays Backup & Restore card with OLED Black compatibility at 360dp / 1.4x',
      (tester) async {
        final tp = ThemeProvider()..setSurfaceStyle(ThemeSurfaceStyle.oledBlack);
        tp.setThemeMode(ThemeMode.dark);

        await tester.pumpWidget(
          wrapApp(
            tester: tester,
            themeProvider: tp,
            textScale: 1.4,
            child: const SettingsScreen(),
          ),
        );
        await tester.pumpAndSettle();

        final backupHeader = find.text('BACKUP & RESTORE');
        await tester.scrollUntilVisible(
          backupHeader,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        expect(backupHeader, findsOneWidget);
        expect(find.byKey(const Key('settings_export_backup_tile')), findsOneWidget);
        expect(find.byKey(const Key('settings_import_playlists_tile')), findsOneWidget);
        expect(find.byKey(const Key('settings_auto_backup_switch')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Library Playlists exposes unified Import Playlists, Export Playlist on Favourite Songs and custom playlists, and imports YT URL through UI',
      (tester) async {
        await DatabaseService.toggleLike(
          const Song(
            id: 'dQw4w9WgXcQ',
            title: 'Fav Track',
            artist: 'Fav Artist',
            duration: 200,
            thumbnailUrl: '',
          ),
        );
        await DatabaseService.createPlaylist('Study Mix');

        final library = LibraryProvider();
        await tester.pumpWidget(
          wrapApp(
            tester: tester,
            child: const LibraryScreen(),
            libraryProvider: library,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('library_tab_playlists')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('library_import_playlists_button')), findsOneWidget);
        expect(
          tester.getSize(find.byKey(const Key('library_import_playlists_button'))).height,
          greaterThanOrEqualTo(48.0),
        );

        // Open Favourite Songs menu -> shows Export Playlist option
        await tester.tap(find.byKey(const Key('favourite_songs_menu_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('favourite_songs_export_menu_item')), findsOneWidget);
        await tester.tap(find.byKey(const Key('favourite_songs_export_menu_item')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('export_playlist_sheet')), findsOneWidget);
        expect(find.byKey(const Key('export_format_m3u')), findsOneWidget);
        expect(find.byKey(const Key('export_format_csv')), findsOneWidget);

        // Dismiss export sheet
        Navigator.of(tester.element(find.byKey(const Key('export_playlist_sheet')))).pop();
        await tester.pumpAndSettle();

        // Open custom playlist popup menu -> contains Export Playlist
        await tester.tap(find.byIcon(Icons.more_vert_rounded));
        await tester.pumpAndSettle();
        expect(find.text('Export Playlist'), findsOneWidget);
        Navigator.of(tester.element(find.text('Export Playlist'))).pop();
        await tester.pumpAndSettle();

        // Test unified Import Playlists sheet + URL flow + Summary Dialog
        final fakeImporter = PlaylistImportService(
          tempDirectory: tempRoot,
          playlistFetcher: (playlistId) async => PlaylistBrowseResult(
            browseId: 'VL$playlistId',
            playlistId: playlistId,
            title: 'Imported Focus',
            thumbnailUrl: '',
            songCount: 1,
            songs: const [
              Song(
                id: 'kJQP7kiw5Fk',
                title: 'Focus Track',
                artist: 'Focus Artist',
                duration: 180,
                thumbnailUrl: '',
              ),
            ],
          ),
        );

        PlaylistTransferUi.showImportPlaylistsSheet(
          tester.element(find.byType(LibraryScreen)),
          importService: fakeImporter,
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('import_from_file_tile')), findsOneWidget);
        expect(find.byKey(const Key('import_from_url_tile')), findsOneWidget);
        await tester.tap(find.byKey(const Key('import_from_url_tile')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('youtube_playlist_url_field')),
          'https://music.youtube.com/playlist?list=PLfocus12345',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('youtube_playlist_import_submit')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('import_summary_dialog')), findsOneWidget);
        expect(find.text('Import Complete'), findsOneWidget);
        expect(find.text('Playlists created'), findsOneWidget);
        await tester.tap(find.byKey(const Key('import_summary_done_button')));
        await tester.pumpAndSettle();

        expect(find.text('Imported Focus'), findsOneWidget);
      },
    );

    testWidgets('LikedSongsScreen AppBar menu offers Export Playlist', (tester) async {
      await DatabaseService.toggleLike(
        const Song(
          id: 'dQw4w9WgXcQ',
          title: 'Liked Song 1',
          artist: 'Artist 1',
          duration: 180,
          thumbnailUrl: '',
        ),
      );
      await tester.pumpWidget(
        wrapApp(
          tester: tester,
          child: const LikedSongsScreen(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('liked_songs_menu_button')));
      await tester.pumpAndSettle();
      expect(find.text('Export Playlist'), findsOneWidget);
      await tester.tap(find.text('Export Playlist'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('export_playlist_sheet')), findsOneWidget);
    });

    testWidgets(
      'Library empty state exposes Import Playlists and full-screen PlaylistDetailScreen exposes Export Playlist',
      (tester) async {
        final library = LibraryProvider();
        await tester.pumpWidget(
          wrapApp(
            tester: tester,
            child: const LibraryScreen(),
            libraryProvider: library,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('library_tab_playlists')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('library_empty_import_playlists_button')),
          findsOneWidget,
        );

        await library.createPlaylist('Weekend Chill');
        await tester.pumpAndSettle();

        await tester.tap(find.text('Weekend Chill'));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('playlist_detail_menu_button')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('playlist_detail_menu_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('playlist_detail_export_menu_item')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('export_playlist_sheet')), findsOneWidget);
      },
    );

    testWidgets(
      'YouTube Playlist URL dialog validates missing list= inline and invokes PlaylistImportService after Navigator.pop',
      (tester) async {
        final fetchedIds = <String>[];
        final fakeImporter = PlaylistImportService(
          tempDirectory: tempRoot,
          playlistFetcher: (playlistId) async {
            fetchedIds.add(playlistId);
            return PlaylistBrowseResult(
              browseId: 'VL$playlistId',
              playlistId: playlistId,
              title: 'Shortlink Mix',
              thumbnailUrl: '',
              songCount: 1,
              songs: const [
                Song(
                  id: 'dQw4w9WgXcQ',
                  title: 'Shortlink Track',
                  artist: 'Artist S',
                  duration: 210,
                  thumbnailUrl: '',
                ),
              ],
            );
          },
        );

        final library = LibraryProvider();
        await tester.pumpWidget(
          wrapApp(
            tester: tester,
            child: const LibraryScreen(),
            libraryProvider: library,
          ),
        );
        await tester.pumpAndSettle();

        PlaylistTransferUi.showImportPlaylistsSheet(
          tester.element(find.byType(LibraryScreen)),
          importService: fakeImporter,
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('import_from_url_tile')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('youtube_playlist_url_dialog')), findsOneWidget);

        // Tapping Import with empty text shows inline validation without dismissing
        await tester.tap(find.byKey(const Key('youtube_playlist_import_submit')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('youtube_playlist_url_dialog')), findsOneWidget);
        expect(
          find.textContaining('list='),
          findsWidgets,
        );
        expect(fetchedIds, isEmpty);

        // Entering a URL without list= shows inline validation and does not invoke import
        await tester.enterText(
          find.byKey(const Key('youtube_playlist_url_field')),
          'https://youtube.com/watch?v=dQw4w9WgXcQ',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('youtube_playlist_import_submit')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('youtube_playlist_url_dialog')), findsOneWidget);
        expect(
          find.textContaining('No valid list= playlist ID found'),
          findsOneWidget,
        );
        expect(fetchedIds, isEmpty);

        // Entering a valid youtu.be playlist URL pops the dialog and invokes PlaylistImportService
        await tester.enterText(
          find.byKey(const Key('youtube_playlist_url_field')),
          'https://youtu.be/dQw4w9WgXcQ?list=PLyoutuBe12345',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('youtube_playlist_import_submit')));
        await tester.pumpAndSettle();

        expect(fetchedIds, equals(['PLyoutuBe12345']));
        expect(find.byKey(const Key('import_summary_dialog')), findsOneWidget);
        expect(find.text('Import Complete'), findsOneWidget);
        await tester.tap(find.byKey(const Key('import_summary_done_button')));
        await tester.pumpAndSettle();
        expect(DatabaseService.getPlaylists().any((p) => p.title == 'Shortlink Mix'), isTrue);
      },
    );
  });
}
