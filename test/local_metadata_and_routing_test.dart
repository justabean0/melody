import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:melody/models/song.dart';
import 'package:melody/services/anti_bot_service.dart';
import 'package:melody/services/audio_cache_service.dart';
import 'package:melody/services/audio_service.dart';
import 'package:melody/services/database_service.dart';
import 'package:melody/services/download_service.dart';
import 'package:melody/services/local_audio_service.dart';
import 'package:melody/services/native_extractor_service.dart';
import 'package:melody/services/stream_resolver_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _RoutingTestAudioPlayer extends Fake implements AudioPlayer {
  final _stateController = StreamController<PlayerState>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();
  final _bufferedController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration?>.broadcast();

  final List<AudioSource> loadedSources = [];
  Duration _position = Duration.zero;
  Duration _bufferedPosition = Duration.zero;
  ProcessingState _processingState = ProcessingState.idle;
  bool _playing = false;

  void emitPosition(Duration pos) {
    _position = pos;
    _positionController.add(pos);
  }

  void emitState(bool playing, ProcessingState state) {
    _playing = playing;
    _processingState = state;
    _stateController.add(PlayerState(playing, state));
  }

  Future<void> closeStreams() async {
    await _stateController.close();
    await _positionController.close();
    await _bufferedController.close();
    await _durationController.close();
  }

  @override
  Stream<PlayerState> get playerStateStream => _stateController.stream;
  @override
  Stream<Duration> get positionStream => _positionController.stream;
  @override
  Stream<Duration> get bufferedPositionStream => _bufferedController.stream;
  @override
  Stream<Duration?> get durationStream => _durationController.stream;
  @override
  Duration get position => _position;
  @override
  Duration get bufferedPosition => _bufferedPosition;
  @override
  ProcessingState get processingState => _processingState;
  @override
  bool get playing => _playing;

  @override
  Future<Duration?> setAudioSource(
    AudioSource source, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
  }) async {
    loadedSources.add(source);
    _position = initialPosition ?? Duration.zero;
    _bufferedPosition = const Duration(seconds: 15);
    _bufferedController.add(_bufferedPosition);
    _durationController.add(const Duration(seconds: 185));
    emitState(false, ProcessingState.ready);
    return const Duration(seconds: 185);
  }

  @override
  Future<void> play() async {
    emitState(true, ProcessingState.ready);
  }

  @override
  Future<void> pause() async {
    emitState(false, _processingState);
  }

  @override
  Future<void> stop() async {
    emitState(false, ProcessingState.idle);
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    if (position != null) emitPosition(position);
  }

  @override
  Future<void> setSpeed(double speed) async {}

  @override
  Future<void> setSkipSilenceEnabled(bool skipSilenceEnabled) async {}

  @override
  Future<void> dispose() async {
    await closeStreams();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Database? memoryDb;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    AntiBotService.reset();
    StreamResolverService.clearCache();
    StreamResolverService.clientOverride = null;
    NativeExtractorService.testResolver = null;
    NativeExtractorService.testQualityResolver = null;
    LocalAudioService().reset();
    DownloadService().reset();

    SharedPreferences.setMockInitialValues({});
    memoryDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    DatabaseService.setDatabaseForTesting(memoryDb);
    await DatabaseService.init();

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.ryanheise.audio_session'),
      (_) async => null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.melody.music/playback'),
      (_) async => true,
    );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel(LocalAudioService.channelName),
      null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.ryanheise.audio_session'),
      null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.melody.music/playback'),
      null,
    );
    LocalAudioService().reset();
    DownloadService().reset();
    DatabaseService.setDatabaseForTesting(null);
    DatabaseService.setPrefsForTesting(null);
    await memoryDb?.close();
    memoryDb = null;
  });

  group('Task 1: Local Metadata Parser, Download Cross-Reference & History Backfill', () {
    test('parseTitleArtist extracts Title and Artist cleanly and strips audio extensions', () {
      expect(
        LocalAudioService.parseTitleArtist('Fairy - John Michael Howell.m4a'),
        equals((title: 'Fairy', artist: 'John Michael Howell')),
      );
      expect(
        LocalAudioService.parseTitleArtist('Mr. Brightside - The Killers.mp3'),
        equals((title: 'Mr. Brightside', artist: 'The Killers')),
      );
      expect(
        LocalAudioService.parseTitleArtist('Part 1 - Intro - Some Artist.opus'),
        equals((title: 'Part 1 - Intro', artist: 'Some Artist')),
      );
      expect(
        LocalAudioService.parseTitleArtist('Voice Memo 01.webm'),
        equals((title: 'Voice Memo 01', artist: 'Unknown Artist')),
      );
      expect(
        LocalAudioService.parseTitleArtist('Fairy - John Michael Howell'),
        equals((title: 'Fairy', artist: 'John Michael Howell')),
      );
    });

    test('scanLocalAudio cross-references persisted download metadata and parses non-Melody fallback filenames', () async {
      await DatabaseService.saveDownloadedTrackRecord(
        songId: 'yt_fairy_01',
        contentUri: 'content://media/external/audio/media/501',
        displayName: 'Fairy - John Michael Howell.m4a',
        title: 'Fairy',
        artist: 'John Michael Howell',
        thumbnailUrl: 'https://i.ytimg.com/vi/yt_fairy_01/hqdefault.jpg',
        durationSeconds: 185,
      );

      const channel = MethodChannel(LocalAudioService.channelName);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'scanLocalAudio') {
          return [
            // Case 1: Melody download whose MediaStore tags degraded to Unknown Artist
            {
              'id': '501',
              'contentUri': 'content://media/external/audio/media/501',
              'title': 'Fairy - John Michael Howell',
              'artist': 'Unknown Artist',
              'durationMs': 0,
              'dateAdded': 1700000200,
              'relativePath': 'Music/Melody/',
              'displayName': 'Fairy - John Michael Howell.m4a',
              'isMelodyDownload': true,
              'albumArtUri': null,
            },
            // Case 2: Non-Melody local file with <unknown> artist in MediaStore
            {
              'id': '502',
              'contentUri': 'content://media/external/audio/media/502',
              'title': 'Midnight Rain - Taylor Swift',
              'artist': 'Unknown Artist',
              'durationMs': 175000,
              'dateAdded': 1700000100,
              'relativePath': 'Download/',
              'displayName': 'Midnight Rain - Taylor Swift.mp3',
              'isMelodyDownload': false,
              'albumArtUri': null,
            },
          ];
        }
        return null;
      });

      final localAudio = LocalAudioService.forTesting(channel: channel);
      final scanned = await localAudio.scanLocalAudio();
      expect(scanned.length, equals(2));

      final downloadedTrack = scanned.first;
      expect(downloadedTrack.title, equals('Fairy'));
      expect(downloadedTrack.artist, equals('John Michael Howell'));
      expect(downloadedTrack.videoId, equals('yt_fairy_01'));
      expect(
        downloadedTrack.thumbnailUrl,
        equals('https://i.ytimg.com/vi/yt_fairy_01/hqdefault.jpg'),
      );
      final downloadedSong = downloadedTrack.toSong();
      expect(downloadedSong.id, equals('yt_fairy_01'));
      expect(downloadedSong.artist, equals('John Michael Howell'));
      expect(downloadedSong.hasRemoteThumbnail, isTrue);
      expect(downloadedSong.duration, equals(185));
      expect(downloadedSong.localUri, equals('content://media/external/audio/media/501'));

      final localFallbackTrack = scanned[1];
      expect(localFallbackTrack.title, equals('Midnight Rain'));
      expect(localFallbackTrack.artist, equals('Taylor Swift'));
      final localFallbackSong = localFallbackTrack.toSong();
      expect(localFallbackSong.id, equals('local_502'));
      expect(localFallbackSong.artist, equals('Taylor Swift'));
    });

    test('repairBadMetadataHistory backfills Unknown Artist and <unknown> rows in history, listening_logs, and taste_signals', () async {
      await DatabaseService.saveDownloadedTrackRecord(
        songId: 'yt_fairy_01',
        contentUri: 'content://media/external/audio/media/501',
        displayName: 'Fairy - John Michael Howell.m4a',
        title: 'Fairy',
        artist: 'John Michael Howell',
        thumbnailUrl: 'https://i.ytimg.com/vi/yt_fairy_01/hqdefault.jpg',
        durationSeconds: 185,
      );

      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('melody_history', [
        jsonEncode(const Song(
          id: 'local_501',
          title: 'Fairy - John Michael Howell',
          artist: 'Unknown Artist',
          thumbnailUrl: '',
          localUri: 'content://media/external/audio/media/501',
          isLocal: true,
        ).toJson()),
        jsonEncode(const Song(
          id: 'local_700',
          title: 'Midnight Rain - Taylor Swift.mp3',
          artist: '<unknown>',
          thumbnailUrl: '',
          localUri: 'content://media/external/audio/media/700',
          isLocal: true,
        ).toJson()),
      ]);

      await memoryDb!.insert('listening_logs', {
        'session_key': 'bad_log_1',
        'song_id': 'local_501',
        'title': 'Fairy - John Michael Howell',
        'artist': 'Unknown Artist',
        'thumbnail_url': '',
        'duration_seconds': 45,
        'played_at_ms': 1700000000000,
      });

      await memoryDb!.insert('taste_signals', {
        'session_key': 'bad_sig_1',
        'song_id': 'local_700',
        'title': 'Midnight Rain - Taylor Swift.mp3',
        'artist': '<unknown>',
        'thumbnail_url': '',
        'track_duration_seconds': 175,
        'listened_seconds': 100,
        'signal_type': 'play',
        'completed': 0,
        'is_early_skip': 0,
        'is_podcast': 0,
        'timestamp_ms': 1700000000000,
      });

      final repairedCount = await DatabaseService.repairBadMetadataHistory();
      expect(repairedCount, greaterThan(0));

      final history = DatabaseService.getHistory();
      expect(history.length, equals(2));
      expect(history[0].id, equals('yt_fairy_01'));
      expect(history[0].title, equals('Fairy'));
      expect(history[0].artist, equals('John Michael Howell'));
      expect(
        history[0].thumbnailUrl,
        equals('https://i.ytimg.com/vi/yt_fairy_01/hqdefault.jpg'),
      );

      expect(history[1].title, equals('Midnight Rain'));
      expect(history[1].artist, equals('Taylor Swift'));

      final logs = await DatabaseService.loadRecentPlayLogs();
      expect(logs.single.songId, equals('yt_fairy_01'));
      expect(logs.single.title, equals('Fairy'));
      expect(logs.single.artist, equals('John Michael Howell'));
      expect(
        logs.single.thumbnailUrl,
        equals('https://i.ytimg.com/vi/yt_fairy_01/hqdefault.jpg'),
      );

      final signals = DatabaseService.getTasteSignals();
      expect(signals.single.title, equals('Midnight Rain'));
      expect(signals.single.artist, equals('Taylor Swift'));
    });
  });

  group('Task 3: Zero-Delay Local-First Playback Routing', () {
    test('O(1) local index matches by videoId and conservative normalized title|artist without false positives', () async {
      await DatabaseService.saveDownloadedTrackRecord(
        songId: 'yt_dl_1',
        contentUri: 'content://media/external/audio/media/801',
        displayName: 'Starboy - The Weeknd.m4a',
        title: 'Starboy',
        artist: 'The Weeknd',
        thumbnailUrl: 'https://i.ytimg.com/vi/yt_dl_1/hqdefault.jpg',
        durationSeconds: 230,
      );

      const channel = MethodChannel(LocalAudioService.channelName);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'scanLocalAudio') {
          return [
            {
              'id': '801',
              'contentUri': 'content://media/external/audio/media/801',
              'title': 'Starboy',
              'artist': 'The Weeknd',
              'durationMs': 230000,
              'dateAdded': 1700000200,
              'relativePath': 'Music/Melody/',
              'displayName': 'Starboy - The Weeknd.m4a',
              'isMelodyDownload': true,
            },
            {
              'id': '802',
              'contentUri': 'content://media/external/audio/media/802',
              'title': 'Blinding Lights (Official Audio)',
              'artist': 'The Weeknd',
              'durationMs': 200000,
              'dateAdded': 1700000100,
              'relativePath': 'Music/',
              'displayName': 'Blinding Lights (Official Audio) - The Weeknd.mp3',
              'isMelodyDownload': false,
            },
            {
              'id': '803',
              'contentUri': 'content://media/external/audio/media/803',
              'title': 'Mystery Track',
              'artist': 'Unknown Artist',
              'durationMs': 180000,
              'dateAdded': 1700000050,
              'relativePath': 'Music/',
              'displayName': 'Mystery Track.mp3',
              'isMelodyDownload': false,
            },
          ];
        }
        return null;
      });

      final localAudio = LocalAudioService.forTesting(channel: channel);
      await localAudio.scanLocalAudio();

      // Primary match by videoId
      final dlHit = localAudio.lookupMatch(const Song(
        id: 'yt_dl_1',
        title: 'Completely Different Online Title',
        artist: 'Other',
        thumbnailUrl: 'https://example.com/art.jpg',
      ));
      expect(dlHit, isNotNull);
      expect(dlHit!.contentUri, equals('content://media/external/audio/media/801'));

      // Secondary match by conservative title|artist
      final localHit = localAudio.lookupMatch(const Song(
        id: 'yt_online_blinding',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        duration: 202,
        thumbnailUrl: 'https://example.com/bl.jpg',
      ));
      expect(localHit, isNotNull);
      expect(localHit!.contentUri, equals('content://media/external/audio/media/802'));

      // Must NOT match remix / slowed / live variants to studio track
      final remixMiss = localAudio.lookupMatch(const Song(
        id: 'yt_online_blinding_remix',
        title: 'Blinding Lights (Remix)',
        artist: 'The Weeknd',
        duration: 200,
        thumbnailUrl: '',
      ));
      expect(remixMiss, isNull);

      // Must NOT match when duration differs by > 15s
      final durationMiss = localAudio.lookupMatch(const Song(
        id: 'yt_online_blinding_short',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        duration: 45,
        thumbnailUrl: '',
      ));
      expect(durationMiss, isNull);

      // Must NOT match Unknown Artist
      final unknownMiss = localAudio.lookupMatch(const Song(
        id: 'yt_mystery',
        title: 'Mystery Track',
        artist: 'Unknown Artist',
        duration: 180,
        thumbnailUrl: '',
      ));
      expect(unknownMiss, isNull);
    });

    test('MelodyAudioService routes online song to local file when matched, preserves online metadata, and skips StreamResolver', () async {
      final tempDir = await Directory.systemTemp.createTemp('melody_local_first_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      final localFile = File('${tempDir.path}/fairy.m4a');
      await localFile.writeAsBytes(List<int>.filled(4096, 7));

      final player = _RoutingTestAudioPlayer();
      final localAudio = LocalAudioService.forTesting();
      localAudio.setTracksForTesting([
        LocalAudioTrack(
          id: '901',
          contentUri: Uri.file(localFile.path).toString(),
          title: 'Fairy',
          artist: 'John Michael Howell',
          durationMs: 185000,
          isMelodyDownload: true,
          videoId: 'yt_fairy_901',
          thumbnailUrl: 'https://i.ytimg.com/vi/yt_fairy_901/hqdefault.jpg',
        ),
      ]);

      final audioService = MelodyAudioService.forTesting(
        player: player,
        localAudioService: localAudio,
      );
      audioService.init();

      int resolverCalls = 0;
      audioService.streamResolverOverride = (
        videoId, {
        songTitle,
        artist,
        optimistic = true,
        skipCompanionProxy = false,
      }) async {
        resolverCalls++;
        return 'https://example.com/remote.m4a';
      };

      const onlineSong = Song(
        id: 'yt_fairy_901',
        title: 'Fairy',
        artist: 'John Michael Howell',
        artistId: 'UC_JMH',
        album: 'Single',
        duration: 185,
        thumbnailUrl: 'https://lh3.googleusercontent.com/rich_online_art=w544',
      );

      await audioService.playSong(onlineSong);

      expect(resolverCalls, equals(0));
      expect(player.loadedSources.length, equals(1));
      final loaded = player.loadedSources.single as UriAudioSource;
      expect(loaded.uri.toString(), equals(Uri.file(localFile.path).toString()));

      // Rich online Song metadata must be preserved!
      expect(audioService.currentSong?.id, equals('yt_fairy_901'));
      expect(
        audioService.currentSong?.thumbnailUrl,
        equals('https://lh3.googleusercontent.com/rich_online_art=w544'),
      );
      expect(audioService.currentSong?.artistId, equals('UC_JMH'));

      // Check listening stats & taste signals preserve online metadata
      await Future<void>.delayed(Duration.zero);
      player.emitPosition(const Duration(seconds: 2));
      await Future<void>.delayed(Duration.zero);
      player.emitPosition(const Duration(seconds: 4));
      await Future<void>.delayed(Duration.zero);
      await audioService.pause();
      await Future<void>.delayed(const Duration(milliseconds: 25));

      final logs = DatabaseService.getRecentPlayLogs();
      expect(logs.single.songId, equals('yt_fairy_901'));
      expect(
        logs.single.thumbnailUrl,
        equals('https://lh3.googleusercontent.com/rich_online_art=w544'),
      );

      await Future<void>.delayed(const Duration(milliseconds: 20));
      audioService.dispose();
    });

    test('MelodyAudioService evicts stale local match and falls through immediately to online streaming when file is missing', () async {
      final tempDir = await Directory.systemTemp.createTemp('melody_stale_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      final missingFile = File('${tempDir.path}/deleted_track.m4a');
      final missingUri = Uri.file(missingFile.path).toString();

      final player = _RoutingTestAudioPlayer();
      final localAudio = LocalAudioService.forTesting();
      localAudio.setTracksForTesting([
        LocalAudioTrack(
          id: '999',
          contentUri: missingUri,
          title: 'Deleted Track',
          artist: 'Artist',
          durationMs: 200000,
          isMelodyDownload: true,
          videoId: 'yt_deleted_999',
        ),
      ]);

      final audioService = MelodyAudioService.forTesting(
        player: player,
        localAudioService: localAudio,
      );
      audioService.init();

      int resolverCalls = 0;
      audioService.streamResolverOverride = (
        videoId, {
        songTitle,
        artist,
        optimistic = true,
        skipCompanionProxy = false,
      }) async {
        resolverCalls++;
        return 'https://example.com/fallback_online.m4a';
      };

      const onlineSong = Song(
        id: 'yt_deleted_999',
        title: 'Deleted Track',
        artist: 'Artist',
        duration: 200,
        thumbnailUrl: 'https://example.com/art.jpg',
      );

      expect(localAudio.lookupMatch(onlineSong), isNotNull);
      await audioService.playSong(onlineSong);

      // Stale entry must be evicted and online resolver called immediately
      expect(localAudio.lookupMatch(onlineSong), isNull);
      expect(resolverCalls, equals(1));
      expect(player.loadedSources.length, equals(1));
      final loaded = player.loadedSources.single as UriAudioSource;
      expect(
        loaded.uri.toString(),
        equals('https://example.com/fallback_online.m4a'),
      );

      audioService.dispose();
    });

    test('Cache miss incurs zero platform channel or disk scans on playSong()', () async {
      int localChannelCalls = 0;
      const channel = MethodChannel(LocalAudioService.channelName);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        localChannelCalls++;
        return null;
      });

      final localAudio = LocalAudioService.forTesting(channel: channel);
      final player = _RoutingTestAudioPlayer();
      final audioService = MelodyAudioService.forTesting(
        player: player,
        localAudioService: localAudio,
      );
      audioService.init();

      audioService.streamResolverOverride = (
        videoId, {
        songTitle,
        artist,
        optimistic = true,
        skipCompanionProxy = false,
      }) async =>
          'https://example.com/online_only.m4a';

      const onlineSong = Song(
        id: 'yt_online_only',
        title: 'Online Only Song',
        artist: 'Online Artist',
        duration: 210,
        thumbnailUrl: 'https://example.com/art.jpg',
      );

      await audioService.playSong(onlineSong);

      expect(localChannelCalls, equals(0));
      expect(player.loadedSources.length, equals(1));

      await Future<void>.delayed(const Duration(milliseconds: 20));
      audioService.dispose();
    });
  });

  group('Task 2: AudioCacheService Head Proxy Validation & Streaming', () {
    test('AudioCacheService validates itag match, serves HTTP 200 for non-Range GET with matching Content-Type, and caps 200 OK head reads', () async {
      final prevHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevHttpOverrides);

      final tempDir = await Directory.systemTemp.createTemp('melody_head_proxy_');
      addTearDown(() async {
        await AudioCacheService.dispose();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final fullAudio = List<int>.generate(300000, (i) => i % 251);
      final upstreamServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => upstreamServer.close(force: true));

      upstreamServer.listen((req) async {
        if (req.uri.path == '/html_error') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.html;
          req.response.write('<html>${'error ' * 400}</html>');
          await req.response.close();
          return;
        }
        if (req.uri.path == '/no_range') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType('audio', 'mp4');
          req.response.headers.contentLength = fullAudio.length;
          req.response.add(fullAudio);
          await req.response.close();
          return;
        }

        final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
        if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
          final parts = rangeHeader.substring(6).split('-');
          final start = int.parse(parts[0]);
          if (start >= fullAudio.length) {
            req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes */${fullAudio.length}',
            );
            await req.response.close();
            return;
          }
          final reqEnd = parts[1].isNotEmpty
              ? int.parse(parts[1])
              : fullAudio.length - 1;
          final end = reqEnd >= fullAudio.length ? fullAudio.length - 1 : reqEnd;
          final slice = fullAudio.sublist(start, end + 1);
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.contentType = ContentType('audio', 'webm');
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-$end/${fullAudio.length}',
          );
          req.response.headers.contentLength = slice.length;
          req.response.add(slice);
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType('audio', 'webm');
          req.response.headers.contentLength = fullAudio.length;
          req.response.add(fullAudio);
          await req.response.close();
        }
      });

      await AudioCacheService.initForTesting(baseDir: tempDir);
      final webmUrl =
          'http://127.0.0.1:${upstreamServer.port}/videoplayback?itag=251&clen=${fullAudio.length}';
      final m4aUrl =
          'http://127.0.0.1:${upstreamServer.port}/videoplayback?itag=140&clen=${fullAudio.length}';

      await AudioCacheService.prefetchHead('head_vid_1', webmUrl);
      expect(AudioCacheService.hasCachedHead('head_vid_1'), isTrue);

      // Mismatched itag must NOT reuse WebM head for M4A stream
      expect(
        AudioCacheService.getPlayableUrl('head_vid_1', m4aUrl),
        equals(m4aUrl),
      );

      // Matching itag routes through loopback proxy
      final proxyUrl = AudioCacheService.getPlayableUrl('head_vid_1', webmUrl);
      expect(proxyUrl, startsWith('http://127.0.0.1:'));

      // Non-Range GET must return 200 OK (not 206), audio/webm Content-Type, and exact full bytes
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.getUrl(Uri.parse(proxyUrl));
      final res = await req.close().timeout(const Duration(seconds: 4));
      expect(res.statusCode, equals(HttpStatus.ok));
      expect(res.headers.contentType?.mimeType, equals('audio/webm'));
      final received = await res.fold<List<int>>([], (acc, chunk) {
        acc.addAll(chunk);
        return acc;
      });
      expect(received, equals(fullAudio));

      // Range GET bytes=0- must return 206 Partial Content and exact full bytes
      final rangeReq = await client.getUrl(Uri.parse(proxyUrl));
      rangeReq.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
      final rangeRes = await rangeReq.close().timeout(const Duration(seconds: 4));
      expect(rangeRes.statusCode, equals(HttpStatus.partialContent));
      final rangeReceived = await rangeRes.fold<List<int>>([], (acc, chunk) {
        acc.addAll(chunk);
        return acc;
      });
      expect(rangeReceived, equals(fullAudio));

      // Non-Range upstream 200 OK must cap cached head file at strictly headChunkSize (128 KB)
      final noRangeUrl = 'http://127.0.0.1:${upstreamServer.port}/no_range?itag=140';
      await AudioCacheService.prefetchHead('head_vid_cap', noRangeUrl);
      expect(AudioCacheService.hasCachedHead('head_vid_cap'), isTrue);
      final cappedFile = File('${tempDir.path}/melody_heads/head_vid_cap.head');
      expect(await cappedFile.length(), equals(AudioCacheService.headChunkSize));

      // HTML error response must be rejected and not cached
      final htmlUrl = 'http://127.0.0.1:${upstreamServer.port}/html_error';
      await AudioCacheService.prefetchHead('head_vid_html', htmlUrl);
      expect(AudioCacheService.hasCachedHead('head_vid_html'), isFalse);
    });
  });
}
