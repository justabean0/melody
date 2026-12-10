import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart';
import 'package:melody/models/song.dart';
import 'package:melody/services/anti_bot_service.dart';
import 'package:melody/services/audio_cache_service.dart';
import 'package:melody/services/audio_service.dart';
import 'package:melody/services/database_service.dart';
import 'package:melody/services/download_service.dart';
import 'package:melody/services/innertube_service.dart';
import 'package:melody/services/local_audio_service.dart';
import 'package:melody/services/log_service.dart';
import 'package:melody/services/native_extractor_service.dart';
import 'package:melody/services/recommendation_service.dart';
import 'package:melody/services/stream_resolver_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _RegressionTestAudioPlayer extends Fake implements AudioPlayer {
  final _stateController = StreamController<PlayerState>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();
  final _bufferedController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration?>.broadcast();
  final _playbackEventController = StreamController<PlaybackEvent>.broadcast();

  final List<AudioSource> loadedSources = [];
  int stopCalls = 0;
  int pauseCalls = 0;
  int playCalls = 0;
  int setAudioSourceCalls = 0;
  bool failNextPlayWithException = false;
  Duration _position = Duration.zero;
  Duration _bufferedPosition = Duration.zero;
  ProcessingState _processingState = ProcessingState.idle;
  bool _playing = false;

  void emitPosition(Duration pos) {
    _position = pos;
    _positionController.add(pos);
  }

  void emitBuffered(Duration buf) {
    _bufferedPosition = buf;
    _bufferedController.add(buf);
  }

  void emitState(bool playing, ProcessingState state) {
    _playing = playing;
    _processingState = state;
    _stateController.add(PlayerState(playing, state));
  }

  void emitError(Object err) {
    _stateController.addError(err);
  }

  Future<void> closeStreams() async {
    await _stateController.close();
    await _positionController.close();
    await _bufferedController.close();
    await _durationController.close();
    await _playbackEventController.close();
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
  Stream<PlaybackEvent> get playbackEventStream =>
      _playbackEventController.stream;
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
    setAudioSourceCalls++;
    loadedSources.add(source);
    _position = initialPosition ?? Duration.zero;
    _bufferedPosition = const Duration(seconds: 5);
    _bufferedController.add(_bufferedPosition);
    _durationController.add(const Duration(seconds: 240));
    emitState(false, ProcessingState.ready);
    return const Duration(seconds: 240);
  }

  @override
  Future<void> play() async {
    playCalls++;
    if (failNextPlayWithException) {
      failNextPlayWithException = false;
      throw PlayerException(999, 'Source error', null);
    }
    emitState(true, ProcessingState.ready);
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    emitState(false, _processingState);
  }

  @override
  Future<void> stop() async {
    stopCalls++;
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

Map<String, dynamic> _searchJson(List<Song> songs) {
  return {
    'contents': {
      'tabbedSearchResultsRenderer': {
        'tabs': [
          {
            'tabRenderer': {
              'content': {
                'sectionListRenderer': {
                  'contents': [
                    {
                      'musicShelfRenderer': {
                        'contents': songs
                            .map((s) => {
                                  'musicResponsiveListItemRenderer': {
                                    'playlistItemData': {'videoId': s.id},
                                    'flexColumns': [
                                      {
                                        'musicResponsiveListItemFlexColumnRenderer':
                                            {
                                          'text': {
                                            'runs': [
                                              {'text': s.title}
                                            ]
                                          }
                                        }
                                      },
                                      {
                                        'musicResponsiveListItemFlexColumnRenderer':
                                            {
                                          'text': {
                                            'runs': [
                                              {'text': s.artist},
                                              {'text': ' • '},
                                              {'text': '3:20'},
                                            ]
                                          }
                                        }
                                      }
                                    ],
                                  }
                                })
                            .toList(),
                      }
                    }
                  ]
                }
              }
            }
          }
        ]
      }
    }
  };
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
    InnerTubeService.clientOverride = null;
    InnerTubeService.clearQuickPicksCache();
    RecommendationService.clearCache();
    NativeExtractorService.testResolver = null;
    NativeExtractorService.testQualityResolver = null;
    LocalAudioService().reset();
    DownloadService().reset();
    LogService.resetForTesting();
    LogService.init();

    SharedPreferences.setMockInitialValues({});
    memoryDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    DatabaseService.setDatabaseForTesting(memoryDb);
    await DatabaseService.init();

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.ryanheise.audio_session'),
      (call) async => null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.melody.music/playback'),
      (call) async => null,
    );
  });

  tearDown(() async {
    StreamResolverService.clientOverride = null;
    InnerTubeService.clientOverride = null;
    NativeExtractorService.testResolver = null;
    LogService.resetForTesting();
    DatabaseService.setDatabaseForTesting(null);
    await memoryDb?.close();
    memoryDb = null;
  });

  group('1. Loopback Proxy No-Double-Proxy Headers', () {
    test('AudioSource for loopback 127.0.0.1 proxy URL omits headers while remote HTTPS retains User-Agent', () async {
      final player = _RegressionTestAudioPlayer();
      final audioService = MelodyAudioService.forTesting(player: player);
      audioService.init();

      const song = Song(
        id: 'loop_vid_1',
        title: 'Uska Hi Banana',
        artist: 'Arijit Singh',
        duration: 240,
        thumbnailUrl: '',
      );

      final prevHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final tempDir = await Directory.systemTemp.createTemp('melody_loopback_');
      addTearDown(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await AudioCacheService.dispose();
        if (await tempDir.exists()) {
          try {
            await tempDir.delete(recursive: true);
          } catch (_) {}
        }
        HttpOverrides.global = prevHttpOverrides;
      });

      final fullAudio = List<int>.generate(260000, (i) => i % 251);
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => upstream.close(force: true));
      upstream.listen((req) async {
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
        }
      });

      await AudioCacheService.initForTesting(baseDir: tempDir);
      final remoteUrl =
          'http://127.0.0.1:${upstream.port}/videoplayback?itag=251&clen=${fullAudio.length}';
      await AudioCacheService.prefetchHead(song.id, remoteUrl);

      final proxyUrl = AudioCacheService.getPlayableUrl(song.id, remoteUrl);
      expect(proxyUrl, startsWith('http://127.0.0.1:'));

      audioService.streamResolverOverride = (
        videoId, {
        songTitle,
        artist,
        optimistic = true,
        skipCompanionProxy = false,
      }) async =>
          remoteUrl;

      await audioService.playSong(song);
      expect(player.loadedSources, isNotEmpty);
      final loaded = player.loadedSources.first;
      expect(loaded, isA<UriAudioSource>());
      final uriSource = loaded as UriAudioSource;
      expect(uriSource.uri.host, equals('127.0.0.1'));
      expect(uriSource.headers, isNull);

      const remoteSong = Song(
        id: 'remote_vid_1',
        title: 'Remote Track',
        artist: 'Artist',
        duration: 240,
        thumbnailUrl: '',
      );
      audioService.streamResolverOverride = (
        videoId, {
        songTitle,
        artist,
        optimistic = true,
        skipCompanionProxy = false,
      }) async =>
          'https://rr1.googlevideo.com/videoplayback?itag=251';
      await audioService.playSong(remoteSong);
      final remoteLoaded = player.loadedSources.last;
      expect(remoteLoaded, isA<UriAudioSource>());
      expect(
        (remoteLoaded as UriAudioSource).headers?['User-Agent'],
        isNotEmpty,
      );

      final remoteSource = audioService.createAudioSourceForTesting(
        'https://rr1.googlevideo.com/videoplayback?itag=251',
      );
      expect(remoteSource, isA<UriAudioSource>());
      expect(
        (remoteSource as UriAudioSource).headers?['User-Agent'],
        isNotEmpty,
      );
      final localhostSource = audioService.createAudioSourceForTesting(
        'http://localhost:8080/stream?id=abc',
      );
      expect((localhostSource as UriAudioSource).headers, isNull);

      audioService.dispose();
    });
  });

  group('2. AudioCacheService Range Clamping, Tail EOF & 416 Recovery', () {
    test('Handles inflated clen vs real Content-Range, tail seeks near EOF, clean 416, and continuous streaming past 128KB head', () async {
      final prevHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final tempDir = await Directory.systemTemp.createTemp('melody_416_fix_');
      addTearDown(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await AudioCacheService.dispose();
        if (await tempDir.exists()) {
          try {
            await tempDir.delete(recursive: true);
          } catch (_) {}
        }
        HttpOverrides.global = prevHttpOverrides;
      });

      // Simulate real WebM Opus byte length (e.g. 298,535 bytes) while URL clen
      // is slightly inflated by 1,465 bytes (300,000), reproducing the 3549932-3551396 bug!
      final realAudio = List<int>.generate(298535, (i) => (i * 7) % 251);
      const inflatedClen = 300000;
      int upstream416Count = 0;

      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => upstream.close(force: true));

      upstream.listen((req) async {
        final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
        if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
          final parts = rangeHeader.substring(6).split('-');
          final start = int.parse(parts[0]);
          if (start >= realAudio.length) {
            upstream416Count++;
            req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes */${realAudio.length}',
            );
            await req.response.close();
            return;
          }
          final reqEnd = parts[1].isNotEmpty
              ? int.parse(parts[1])
              : realAudio.length - 1;
          final end =
              reqEnd >= realAudio.length ? realAudio.length - 1 : reqEnd;
          final slice = realAudio.sublist(start, end + 1);
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.contentType = ContentType('audio', 'webm');
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-$end/${realAudio.length}',
          );
          req.response.headers.contentLength = slice.length;
          req.response.add(slice);
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType('audio', 'webm');
          req.response.headers.contentLength = realAudio.length;
          req.response.add(realAudio);
          await req.response.close();
        }
      });

      await AudioCacheService.initForTesting(baseDir: tempDir);
      final webmUrl =
          'http://127.0.0.1:${upstream.port}/videoplayback?itag=251&clen=$inflatedClen';

      await AudioCacheService.prefetchHead('opus_tail_1', webmUrl);
      final proxyUrl = AudioCacheService.getPlayableUrl('opus_tail_1', webmUrl);
      expect(proxyUrl, startsWith('http://127.0.0.1:'));

      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      // 1. Full open-ended Range GET bytes=0- must stream all 298,535 bytes cleanly
      //    with zero Upstream 416 errors and matching Content-Length.
      final req = await client.getUrl(Uri.parse(proxyUrl));
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
      final res = await req.close().timeout(const Duration(seconds: 5));
      expect(res.statusCode, equals(HttpStatus.partialContent));
      expect(
        res.headers.value(HttpHeaders.contentRangeHeader),
        equals('bytes 0-${realAudio.length - 1}/${realAudio.length}'),
      );
      expect(res.contentLength, equals(realAudio.length));
      final received = await res.fold<List<int>>([], (acc, c) => acc..addAll(c));
      expect(received.length, equals(realAudio.length));
      expect(received, equals(realAudio));
      expect(upstream416Count, equals(0));

      // 2. Tail range request near EOF (clamped end) must return exact bytes
      final tailStart = realAudio.length - 1465;
      final tailReq = await client.getUrl(Uri.parse(proxyUrl));
      tailReq.headers.set(
        HttpHeaders.rangeHeader,
        'bytes=$tailStart-${inflatedClen - 1}',
      );
      final tailRes = await tailReq.close().timeout(const Duration(seconds: 5));
      expect(tailRes.statusCode, equals(HttpStatus.partialContent));
      expect(
        tailRes.headers.value(HttpHeaders.contentRangeHeader),
        equals('bytes $tailStart-${realAudio.length - 1}/${realAudio.length}'),
      );
      final tailBytes =
          await tailRes.fold<List<int>>([], (acc, c) => acc..addAll(c));
      expect(tailBytes, equals(realAudio.sublist(tailStart)));

      // 3. Out-of-bounds range request must return clean 416 BEFORE sending 206 headers
      final oobReq = await client.getUrl(Uri.parse(proxyUrl));
      oobReq.headers.set(HttpHeaders.rangeHeader, 'bytes=${realAudio.length}-');
      final oobRes = await oobReq.close().timeout(const Duration(seconds: 5));
      expect(oobRes.statusCode, equals(HttpStatus.requestedRangeNotSatisfiable));
      expect(
        oobRes.headers.value(HttpHeaders.contentRangeHeader),
        equals('bytes */${realAudio.length}'),
      );
      await oobRes.drain<void>();
    });

    test('Re-resolves fresh stream mid-stream when upstream returns 403 after 128KB head cache', () async {
      final prevHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final tempDir = await Directory.systemTemp.createTemp('melody_403_mid_');
      addTearDown(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await AudioCacheService.dispose();
        if (await tempDir.exists()) {
          try {
            await tempDir.delete(recursive: true);
          } catch (_) {}
        }
        HttpOverrides.global = prevHttpOverrides;
      });

      final fullAudio = List<int>.generate(280000, (i) => (i * 3) % 251);
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => upstream.close(force: true));

      bool expiredHit = false;
      upstream.listen((req) async {
        final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
        final parts = rangeHeader!.substring(6).split('-');
        final start = int.parse(parts[0]);
        final reqEnd =
            parts[1].isNotEmpty ? int.parse(parts[1]) : fullAudio.length - 1;
        final end = reqEnd >= fullAudio.length ? fullAudio.length - 1 : reqEnd;

        if (req.uri.path == '/expired' && start >= AudioCacheService.headChunkSize) {
          expiredHit = true;
          req.response.statusCode = HttpStatus.forbidden;
          await req.response.close();
          return;
        }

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
      });

      await AudioCacheService.initForTesting(baseDir: tempDir);
      final expiredUrl =
          'http://127.0.0.1:${upstream.port}/expired?itag=251&clen=${fullAudio.length}';
      final freshUrl =
          'http://127.0.0.1:${upstream.port}/fresh?itag=251&clen=${fullAudio.length}';

      await AudioCacheService.prefetchHead('mid_403_vid', expiredUrl);
      StreamResolverService.saveToCacheForTesting('mid_403_vid', 'High', freshUrl);
      // Point stream resolver override via StreamResolverService cache after invalidate?
      // When AudioCacheService invalidates cache, NativeExtractorService is tier 1, so hook it:
      NativeExtractorService.testResolver = (videoId) async => NativeAudioStream(
            url: freshUrl,
            itag: 251,
            mimeType: 'audio/webm',
          );

      final proxyUrl = AudioCacheService.getPlayableUrl('mid_403_vid', expiredUrl);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.getUrl(Uri.parse(proxyUrl));
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
      final res = await req.close().timeout(const Duration(seconds: 5));
      expect(res.statusCode, equals(HttpStatus.partialContent));
      final received = await res.fold<List<int>>([], (acc, c) => acc..addAll(c));
      expect(expiredHit, isTrue);
      expect(received, equals(fullAudio));
    });

    test('Re-resolves fresh stream mid-stream when upstream returns premature 416 before EOF', () async {
      final prevHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final tempDir = await Directory.systemTemp.createTemp('melody_416_mid_');
      addTearDown(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await AudioCacheService.dispose();
        if (await tempDir.exists()) {
          try {
            await tempDir.delete(recursive: true);
          } catch (_) {}
        }
        HttpOverrides.global = prevHttpOverrides;
      });

      final fullAudio = List<int>.generate(280000, (i) => (i * 5) % 251);
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => upstream.close(force: true));

      bool premature416Hit = false;
      upstream.listen((req) async {
        final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
        final parts = rangeHeader!.substring(6).split('-');
        final start = int.parse(parts[0]);
        final reqEnd =
            parts[1].isNotEmpty ? int.parse(parts[1]) : fullAudio.length - 1;
        final end = reqEnd >= fullAudio.length ? fullAudio.length - 1 : reqEnd;

        if (req.uri.path == '/stale_416' && start >= AudioCacheService.headChunkSize) {
          premature416Hit = true;
          req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */*');
          await req.response.close();
          return;
        }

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
      });

      await AudioCacheService.initForTesting(baseDir: tempDir);
      final staleUrl =
          'http://127.0.0.1:${upstream.port}/stale_416?itag=251&clen=${fullAudio.length}';
      final freshUrl =
          'http://127.0.0.1:${upstream.port}/fresh_416?itag=251&clen=${fullAudio.length}';

      await AudioCacheService.prefetchHead('mid_416_vid', staleUrl);
      NativeExtractorService.testResolver = (videoId) async => NativeAudioStream(
            url: freshUrl,
            itag: 251,
            mimeType: 'audio/webm',
          );

      final proxyUrl = AudioCacheService.getPlayableUrl('mid_416_vid', staleUrl);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.getUrl(Uri.parse(proxyUrl));
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
      final res = await req.close().timeout(const Duration(seconds: 5));
      expect(res.statusCode, equals(HttpStatus.partialContent));
      final received = await res.fold<List<int>>([], (acc, c) => acc..addAll(c));
      expect(premature416Hit, isTrue);
      expect(received, equals(fullAudio));
    });
  });

  group('3. Download While Playing Never Freezes or Resets to 0:00', () {
    test('Downloading currently playing track preserves active playback, and mid-stream error recovers at active position', () async {
      final player = _RegressionTestAudioPlayer();
      final localAudio = LocalAudioService.forTesting();
      final tempDir = await Directory.systemTemp.createTemp('melody_dl_play_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel(LocalAudioService.channelName),
        (call) async {
          if (call.method == 'saveTrackToMediaStore') {
            return {
              'contentUri': 'content://media/external/audio/media/991',
              'displayName': 'Uska Hi Banana - Arijit Singh.m4a',
              'relativePath': 'Music/Melody/',
            };
          }
          if (call.method == 'scanLocalAudio') {
            return <Map<String, dynamic>>[];
          }
          if (call.method == 'isUriReadable') {
            return true;
          }
          return null;
        },
      );

      final dlBytes = List<int>.generate(1024, (i) => i % 251);
      final mockDlClient = MockClient.streaming((request, bodyStream) async {
        return http.StreamedResponse(
          Stream.value(dlBytes),
          200,
          contentLength: dlBytes.length,
        );
      });

      final downloadService = DownloadService.forTesting(
        httpClient: mockDlClient,
        localAudioService: localAudio,
        streamResolver: (song) async => const DownloadStreamSelection(
          url: 'https://rr1.googlevideo.com/videoplayback?itag=140',
          mimeType: 'audio/mp4',
          extension: 'm4a',
          itag: 140,
        ),
        tempDirectory: tempDir,
        useDefaultPipeline: true,
      );

      final audioService = MelodyAudioService.forTesting(
        player: player,
        localAudioService: localAudio,
        downloadService: downloadService,
      );
      audioService.init();

      final resolverCalls = <bool>[];
      audioService.streamResolverOverride = (
        videoId, {
        songTitle,
        artist,
        optimistic = true,
        skipCompanionProxy = false,
      }) async {
        resolverCalls.add(skipCompanionProxy);
        return 'https://rr2.googlevideo.com/videoplayback?itag=251&t=${resolverCalls.length}';
      };

      const activeSong = Song(
        id: 'hmsebjbRb1k',
        title: 'Uska Hi Banana',
        artist: 'Arijit Singh',
        duration: 240,
        thumbnailUrl: '',
      );

      await audioService.playSong(activeSong);
      player.emitPosition(const Duration(seconds: 25));
      await Future<void>.delayed(Duration.zero);

      expect(audioService.isPlaying, isTrue);
      expect(audioService.position, equals(const Duration(seconds: 25)));
      final initialStopCalls = player.stopCalls;
      final initialPauseCalls = player.pauseCalls;
      final initialSourceCalls = player.setAudioSourceCalls;

      // Download the currently playing track while it plays at 0:25
      final dlResult = await downloadService.downloadSong(activeSong);
      expect(dlResult.status, equals(DownloadStatus.downloaded));

      // Active playback must NEVER be stopped, paused, reloaded, or reset to 0:00
      expect(audioService.isPlaying, isTrue);
      expect(audioService.currentSong?.id, equals('hmsebjbRb1k'));
      expect(audioService.position, equals(const Duration(seconds: 25)));
      expect(player.stopCalls, equals(initialStopCalls));
      expect(player.pauseCalls, equals(initialPauseCalls));
      expect(player.setAudioSourceCalls, equals(initialSourceCalls));

      // Now simulate a mid-stream error on the active remote stream AFTER download
      // completed (so local index now has a match, even though current playback
      // started remotely). Recovery MUST still trigger at 0:25 instead of stalling!
      player.emitError(PlayerException(999, 'Headers already sent', null));
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(player.setAudioSourceCalls, greaterThan(initialSourceCalls));
      expect(audioService.isPlaying, isTrue);
      expect(audioService.position, equals(const Duration(seconds: 25)));

      final remoteSource = audioService.createAudioSourceForTesting(
        'https://rr1.googlevideo.com/videoplayback?itag=251',
      );
      expect(remoteSource, isA<UriAudioSource>());
      expect(
        (remoteSource as UriAudioSource).headers?['User-Agent'],
        isNotEmpty,
      );
      final localhostSource = audioService.createAudioSourceForTesting(
        'http://localhost:8080/stream?id=abc',
      );
      expect((localhostSource as UriAudioSource).headers, isNull);

      audioService.dispose();
    });
  });

  group('4. Quick Picks 3-Language Cold Start Does Not Self-Trip AntiBotService', () {
    test('3-language cold start fires internal searches without tripping burst guard, deduplicates safe-proxy logs, and preserves 403/429 bot detection', () async {
      await DatabaseService.setMusicLanguages(const ['English', 'Hindi', 'Bengali']);

      // Seed a couple of taste tracks so Task 2 + Task 3 + More For You all run
      await DatabaseService.recordTrackPlaybackSignal(
        song: const Song(
          id: 'seed_1',
          title: 'Seed Track 1',
          artist: 'Artist One',
          duration: 210,
          thumbnailUrl: '',
        ),
        listenedSeconds: 200,
        trackDurationSeconds: 210,
        completed: true,
        sessionKey: 'qp_cold_1',
      );
      await DatabaseService.recordTrackPlaybackSignal(
        song: const Song(
          id: 'seed_2',
          title: 'Seed Track 2',
          artist: 'Artist Two',
          duration: 200,
          thumbnailUrl: '',
        ),
        listenedSeconds: 190,
        trackDurationSeconds: 200,
        completed: true,
        sessionKey: 'qp_cold_2',
      );

      int searchRequestCount = 0;
      InnerTubeService.clientOverride = MockClient((request) async {
        if (request.url.path.contains('sw.js_data')) {
          return http.Response(")]}'\n[[[\"visitor_cold\"]]]", 200);
        }
        if (request.url.path.contains('search')) {
          searchRequestCount++;
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final q = (body['query'] as String? ?? 'q').replaceAll(' ', '_');
          if (q.contains('playlist')) {
            return http.Response.bytes(
              utf8.encode(jsonEncode({
                'contents': {
                  'tabbedSearchResultsRenderer': {
                    'tabs': [
                      {
                        'tabRenderer': {
                          'content': {
                            'sectionListRenderer': {
                              'contents': [
                                {
                                  'musicShelfRenderer': {
                                    'contents': [
                                      {
                                        'musicResponsiveListItemRenderer': {
                                          'navigationEndpoint': {
                                            'browseEndpoint': {
                                              'browseId': 'VLPL_$searchRequestCount',
                                            }
                                          },
                                          'flexColumns': [
                                            {
                                              'musicResponsiveListItemFlexColumnRenderer': {
                                                'text': {
                                                  'runs': [
                                                    {'text': 'Hits Playlist $q'}
                                                  ]
                                                }
                                              }
                                            },
                                            {
                                              'musicResponsiveListItemFlexColumnRenderer': {
                                                'text': {
                                                  'runs': [
                                                    {'text': 'Playlist'}
                                                  ]
                                                }
                                              }
                                            },
                                          ],
                                        }
                                      }
                                    ],
                                  }
                                }
                              ]
                            }
                          }
                        }
                      }
                    ]
                  }
                }
              })),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response.bytes(
            utf8.encode(jsonEncode(_searchJson(List.generate(
              10,
              (i) => Song(
                id: 's_${searchRequestCount}_$i',
                title: 'Track $q $i',
                artist: 'Artist $i',
                duration: 200,
                thumbnailUrl: '',
              ),
            )))),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('{}', 200);
      });

      final results = await Future.wait([
        InnerTubeService.getQuickPicks(
          languages: const ['English', 'Hindi', 'Bengali'],
          forceRefresh: true,
        ),
        RecommendationService.getFeaturedBrowseItems(
          languages: const ['English', 'Hindi', 'Bengali'],
          forceRefresh: true,
        ),
        RecommendationService.getMoreForYouShelves(
          languages: const ['English', 'Hindi', 'Bengali'],
          forceRefresh: true,
        ),
      ]);

      expect((results[0] as List<Song>), isNotEmpty);
      expect(searchRequestCount, greaterThanOrEqualTo(8));
      expect(AntiBotService.isSafeModeActive, isFalse);
      expect(AntiBotService.activeReason, isNull);

      // Now verify real HTTP 429 STILL trips AntiBotService and safe-proxy log is deduplicated
      InnerTubeService.clientOverride = MockClient((request) async {
        if (request.url.path.contains('sw.js_data')) {
          return http.Response(")]}'\n[[[\"visitor_cold\"]]]", 200);
        }
        if (request.url.host == 'yt.chocolatemoo53.com') {
          return http.Response(
            jsonEncode([
              {
                'videoId': 'safe_1',
                'title': 'Safe Result',
                'author': 'Artist',
                'lengthSeconds': 200,
              }
            ]),
            200,
          );
        }
        return http.Response('Too Many Requests', 429);
      });

      await InnerTubeService.search('test 429');
      expect(AntiBotService.isSafeModeActive, isTrue);

      await InnerTubeService.search('safe call 1');
      await InnerTubeService.search('safe call 2');
      await InnerTubeService.search('safe call 3');

      final safeProxyLogs = LogService.logs
          .where((e) => e.message.contains('Routing search via safe proxy'))
          .toList();
      expect(safeProxyLogs.length, equals(1));
    });
  });
}
