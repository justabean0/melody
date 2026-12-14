import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:melody/main.dart';
import 'package:melody/models/song.dart';
import 'package:melody/providers/library_provider.dart';
import 'package:melody/providers/playback_provider.dart';
import 'package:melody/providers/search_provider.dart';
import 'package:melody/providers/theme_provider.dart';
import 'package:melody/services/audio_cache_service.dart';
import 'package:melody/services/audio_service.dart';
import 'package:melody/services/database_service.dart';
import 'package:melody/services/download_service.dart';
import 'package:melody/services/local_audio_service.dart';
import 'package:melody/ui/screens/liked_songs_screen.dart';
import 'package:melody/ui/screens/player_screen.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _AuditFakeAudioPlayer extends Fake implements AudioPlayer {
  final _stateController = StreamController<PlayerState>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();
  final _bufferedController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration?>.broadcast();

  Duration _position = Duration.zero;
  ProcessingState _processingState = ProcessingState.idle;
  bool _playing = false;
  final List<Duration?> seekCalls = [];
  int playCalls = 0;

  void setCompletedAt(Duration pos) {
    _position = pos;
    _playing = false;
    _processingState = ProcessingState.completed;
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
  Duration get bufferedPosition => Duration.zero;
  @override
  ProcessingState get processingState => _processingState;
  @override
  bool get playing => _playing;
  @override
  double get speed => 1.0;

  @override
  Future<Duration?> setAudioSource(
    AudioSource source, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
  }) async {
    _position = initialPosition ?? Duration.zero;
    _processingState = ProcessingState.ready;
    _durationController.add(const Duration(seconds: 240));
    _stateController.add(PlayerState(_playing, ProcessingState.ready));
    return const Duration(seconds: 240);
  }

  @override
  Future<void> play() async {
    playCalls++;
    if (_processingState == ProcessingState.completed) {
      _playing = false;
      _stateController.add(PlayerState(false, ProcessingState.completed));
      return;
    }
    _playing = true;
    _stateController.add(PlayerState(true, _processingState));
  }

  @override
  Future<void> pause() async {
    _playing = false;
    _stateController.add(PlayerState(false, _processingState));
  }

  @override
  Future<void> stop() async {
    _playing = false;
    _processingState = ProcessingState.idle;
    _stateController.add(PlayerState(false, ProcessingState.idle));
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    seekCalls.add(position);
    _position = position ?? Duration.zero;
    if (_processingState == ProcessingState.completed &&
        _position == Duration.zero) {
      _processingState = ProcessingState.ready;
    }
    _positionController.add(_position);
  }

  @override
  Future<void> setSpeed(double speed) async {}

  @override
  Future<void> setSkipSilenceEnabled(bool skipSilenceEnabled) async {}

  @override
  Future<void> dispose() async => closeStreams();
}

class _DirectHttpOverrides extends HttpOverrides {}

class _SeekDelayPlaybackProvider extends PlaybackProvider {
  _SeekDelayPlaybackProvider({
    required super.audioService,
    required this.seekCompleter,
  }) : super(restoreSession: false);

  final Completer<void> seekCompleter;

  @override
  Future<void> seek(Duration position) => seekCompleter.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Database? memoryDb;

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'melody_language_onboarding_done': true,
      'melody_music_languages': ['English'],
      'melody_auto_check_updates': false,
    });
    const playbackChannel = MethodChannel('com.melody.music/playback');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(playbackChannel, (_) async => true);
    memoryDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    DatabaseService.setDatabaseForTesting(memoryDb);
    await DatabaseService.init();
  });

  tearDown(() async {
    const playbackChannel = MethodChannel('com.melody.music/playback');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(playbackChannel, null);
    await memoryDb?.close();
    memoryDb = null;
    DatabaseService.setDatabaseForTesting(null);
  });

  group('Audit bugfix regressions', () {
    testWidgets(
      'MelodyApp avoids mounting duplicate overlay/lifecycle observers around MainScaffold',
      (tester) async {
        const batteryChannel = MethodChannel('com.melody.music/battery');
        const updaterChannel = MethodChannel('com.melody.music/updater');
        const localAudioChannel = MethodChannel(LocalAudioService.channelName);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(batteryChannel, (call) async {
          if (call.method == 'getBackgroundPlaybackEnabled') return false;
          if (call.method == 'isIgnoringBatteryOptimizations') return true;
          return null;
        });
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(updaterChannel, (call) async {
          if (call.method == 'getAppVersion') {
            return {'versionName': '1.2.6', 'versionCode': 22};
          }
          return null;
        });
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(localAudioChannel, (call) async {
          if (call.method == 'getAudioPermissionStatus') {
            return {'granted': false, 'permanentlyDenied': false};
          }
          return [];
        });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(batteryChannel, null);
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(updaterChannel, null);
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(localAudioChannel, null);
        });

        final fakePlayer = _AuditFakeAudioPlayer();
        final audioService = MelodyAudioService.forTesting(player: fakePlayer);
        final playbackProvider = PlaybackProvider(
          audioService: audioService,
          restoreSession: false,
        );
        final libraryProvider = LibraryProvider();
        final themeProvider = ThemeProvider();
        final searchProvider = SearchProvider();
        addTearDown(() {
          playbackProvider.dispose();
          libraryProvider.dispose();
          themeProvider.dispose();
          searchProvider.dispose();
        });

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: themeProvider),
              ChangeNotifierProvider.value(value: libraryProvider),
              ChangeNotifierProvider.value(value: playbackProvider),
              ChangeNotifierProvider.value(value: searchProvider),
            ],
            child: const MelodyApp(),
          ),
        );
        await tester.pump();

        expect(
          find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_SystemUiOverlaySync',
          ),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 12));
      },
    );

    test(
      'DownloadService throttles progress notifications, increments completedTransitionEpoch once, and cleans orphaned melody_art thumbnails on reconcile',
      () async {
        final thumbDir = await Directory.systemTemp.createTemp('melody_art_reconcile_');
        addTearDown(() async {
          if (await thumbDir.exists()) {
            await thumbDir.delete(recursive: true);
          }
        });

        final orphanThumb = File('${thumbDir.path}/vid_orphan.img')
          ..writeAsBytesSync([1, 2, 3]);
        final keptThumb = File('${thumbDir.path}/vid_kept.img')
          ..writeAsBytesSync([4, 5, 6]);

        await DatabaseService.saveDownloadedTrackRecord(
          songId: 'vid_orphan',
          contentUri: 'content://media/external/audio/media/501',
          displayName: 'Orphan - Artist.m4a',
          title: 'Orphan',
          artist: 'Artist',
          localThumbnailPath: orphanThumb.path,
        );
        await DatabaseService.saveDownloadedTrackRecord(
          songId: 'vid_kept',
          contentUri: 'content://media/external/audio/media/502',
          displayName: 'Kept - Artist.m4a',
          title: 'Kept',
          artist: 'Artist',
          localThumbnailPath: keptThumb.path,
        );

        expect(
          DatabaseService.getDownloadedTrackRecord('vid_orphan')?['title'],
          'Orphan',
        );

        const channel = MethodChannel(LocalAudioService.channelName);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'scanLocalAudio') {
            return [
              {
                'id': '502',
                'contentUri': 'content://media/external/audio/media/502',
                'title': 'Kept',
                'artist': 'Artist',
                'durationMs': 180000,
                'dateAdded': 1,
                'relativePath': 'Music/Melody/',
                'displayName': 'Kept - Artist.m4a',
                'isMelodyDownload': true,
              },
            ];
          }
          return null;
        });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final localAudio = LocalAudioService.forTesting(channel: channel);
        int notifyCount = 0;
        final downloadService = DownloadService.forTesting(
          localAudioService: localAudio,
          thumbnailDirectory: thumbDir,
          downloader: (song, onProgress) async {
            for (int i = 1; i <= 100; i++) {
              onProgress(i / 100.0);
            }
            return 'content://media/external/audio/media/503';
          },
        );
        addTearDown(() {
          downloadService.dispose();
          localAudio.dispose();
        });

        await downloadService.reconcileWithMediaStore();
        expect(await orphanThumb.exists(), isFalse);
        expect(await keptThumb.exists(), isTrue);
        expect(DatabaseService.getDownloadedTrackRecord('vid_orphan'), isNull);
        expect(DatabaseService.getDownloadedTrackRecord('vid_kept'), isNotNull);

        final initialEpoch = downloadService.completedTransitionEpoch;
        downloadService.addListener(() => notifyCount++);

        const newSong = Song(
          id: 'vid_new_503',
          title: 'Throttle Test',
          artist: 'Artist',
          thumbnailUrl: '',
        );
        final res = await downloadService.downloadSong(newSong);
        expect(res.status, DownloadStatus.downloaded);
        expect(
          downloadService.completedTransitionEpoch,
          initialEpoch + 1,
        );
        // 100 raw progress ticks should be throttled (~50 notifications instead of 102)
        expect(notifyCount, lessThan(65));
      },
    );

    test(
      'LocalAudioService coalesces concurrent full scans without clobbering isScanning',
      () async {
        int fullScans = 0;
        final completer = Completer<List<dynamic>>();
        const channel = MethodChannel(LocalAudioService.channelName);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'scanLocalAudio') {
            final args = Map<String, dynamic>.from(call.arguments as Map);
            if (args['melodyOnly'] == true) {
              return <dynamic>[];
            }
            fullScans++;
            return completer.future;
          }
          return null;
        });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final localAudio = LocalAudioService.forTesting(channel: channel);
        addTearDown(localAudio.dispose);

        final scan1 = localAudio.scanLocalAudio(melodyOnly: false);
        final scan2 = localAudio.scanLocalAudio(melodyOnly: false);
        expect(localAudio.isScanning, isTrue);

        // Concurrent melodyOnly scan must not clear isScanning for the active full scan
        await localAudio.scanLocalAudio(melodyOnly: true);
        expect(localAudio.isScanning, isTrue);

        completer.complete([
          {
            'id': '10',
            'contentUri': 'content://media/external/audio/media/10',
            'title': 'Song',
            'artist': 'Artist',
            'durationMs': 120000,
            'dateAdded': 1,
            'relativePath': 'Music/',
            'displayName': 'Song - Artist.mp3',
            'isMelodyDownload': false,
          },
        ]);

        final results = await Future.wait([scan1, scan2]);
        expect(fullScans, 1);
        expect(results[0].length, 1);
        expect(results[1].length, 1);
        expect(localAudio.isScanning, isFalse);
      },
    );

    testWidgets(
      'LikedSongsScreen does not rebuild SongTile rows on mid-download progress ticks',
      (tester) async {
        const song1 = Song(
          id: 'liked_1',
          title: 'Track One',
          artist: 'Artist A',
          thumbnailUrl: '',
        );
        const song2 = Song(
          id: 'liked_2',
          title: 'Track Two',
          artist: 'Artist B',
          thumbnailUrl: '',
        );
        await DatabaseService.toggleLike(song1);
        await DatabaseService.toggleLike(song2);

        final fakePlayer = _AuditFakeAudioPlayer();
        final audioService = MelodyAudioService.forTesting(player: fakePlayer);
        final playbackProvider = PlaybackProvider(
          audioService: audioService,
          restoreSession: false,
        );
        final libraryProvider = LibraryProvider();
        final completer = Completer<String?>();
        void Function(double)? captureProgress;
        final downloadService = DownloadService.forTesting(
          downloader: (song, onProgress) {
            captureProgress = onProgress;
            return completer.future;
          },
        );
        addTearDown(() {
          if (!completer.isCompleted) completer.complete(null);
          playbackProvider.dispose();
          libraryProvider.dispose();
          downloadService.dispose();
        });

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: libraryProvider),
              ChangeNotifierProvider.value(value: playbackProvider),
            ],
            child: MaterialApp(
              home: LikedSongsScreen(downloadService: downloadService),
            ),
          ),
        );
        await tester.pump();

        final listFinder = find.byType(ListView);
        final listElementBefore = tester.element(listFinder);

        unawaited(downloadService.downloadSong(song1));
        await tester.pump();
        captureProgress?.call(0.25);
        await tester.pump();
        captureProgress?.call(0.55);
        await tester.pump();

        // The ListView itself was not rebuilt by outer Scaffold ListenableBuilder
        expect(identical(tester.element(listFinder), listElementBefore), isTrue);
      },
    );

    test(
      'AudioCacheService preserves percent-encoded query params without double-decoding',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('melody_cache_url_');
        addTearDown(() async {
          await AudioCacheService.dispose();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        String? seenRawQuery;
        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => upstream.close(force: true));
        final payload = List<int>.filled(4096, 7);
        upstream.listen((req) async {
          seenRawQuery = req.uri.query;
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.contentType = ContentType('audio', 'webm');
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes 0-${payload.length - 1}/${payload.length}',
          );
          req.response.headers.contentLength = payload.length;
          req.response.add(payload);
          await req.response.close();
        });

        await HttpOverrides.runWithHttpOverrides(() async {
          await AudioCacheService.initForTesting(baseDir: tempDir);
          final remoteUrl =
              'http://127.0.0.1:${upstream.port}/videoplayback?sparams=clen%2Cdur&mime=audio%2Fwebm&itag=251&clen=${payload.length}';
          await AudioCacheService.prefetchHead('enc_vid_1', remoteUrl);
          expect(seenRawQuery, contains('sparams=clen%2Cdur'));
          expect(seenRawQuery, contains('mime=audio%2Fwebm'));

          // Evict head so proxy hits passthrough branch and forwards remoteUri directly
          await AudioCacheService.evict('enc_vid_1');
          seenRawQuery = null;

          final client = http.Client();
          try {
            final proxyUrl =
                'http://127.0.0.1:${AudioCacheService.proxyPort}/stream?id=enc_vid_1&url=${Uri.encodeComponent(remoteUrl)}';
            final res = await client.get(Uri.parse(proxyUrl));
            expect(res.statusCode, 200);
            expect(seenRawQuery, contains('sparams=clen%2Cdur'));
            expect(seenRawQuery, contains('mime=audio%2Fwebm'));
          } finally {
            client.close();
          }
        }, _DirectHttpOverrides());
      },
    );

    test(
      'MelodyAudioService resume from completed seeks to zero and removeFromQueue emptying queue clears currentSong',
      () async {
        final fakePlayer = _AuditFakeAudioPlayer();
        final audioService = MelodyAudioService.forTesting(player: fakePlayer);
        audioService.init();
        addTearDown(audioService.dispose);

        const song = Song(
          id: 'vid_comp_1',
          title: 'Completed Song',
          artist: 'Artist',
          duration: 180,
          thumbnailUrl: '',
        );
        audioService.seedQueueForTesting([song], currentIndex: 0);
        fakePlayer.setCompletedAt(const Duration(seconds: 180));

        await audioService.resume();
        expect(fakePlayer.seekCalls, contains(Duration.zero));
        expect(fakePlayer.playCalls, 1);
        expect(audioService.isPlaying, isTrue);

        final songEvents = <Song?>[];
        final sub = audioService.onSongChange.listen(songEvents.add);
        addTearDown(sub.cancel);

        audioService.removeFromQueue(0);
        await Future<void>.delayed(Duration.zero);
        expect(audioService.currentSong, isNull);
        expect(audioService.currentIndex, -1);
        expect(audioService.isPlaying, isFalse);
        expect(audioService.position, Duration.zero);
        expect(audioService.duration, Duration.zero);
        expect(songEvents, contains(null));
      },
    );

    testWidgets(
      'PlayerScreen seekbar holds released drag position until async seek completes',
      (tester) async {
        final fakePlayer = _AuditFakeAudioPlayer();
        final audioService = MelodyAudioService.forTesting(player: fakePlayer);
        const song = Song(
          id: 'vid_seek_1',
          title: 'Seek Track',
          artist: 'Artist',
          duration: 200,
          thumbnailUrl: '',
        );
        audioService.seedQueueForTesting([song], currentIndex: 0);

        final seekCompleter = Completer<void>();
        final playback = _SeekDelayPlaybackProvider(
          audioService: audioService,
          seekCompleter: seekCompleter,
        );
        final library = LibraryProvider();
        final themeProvider = ThemeProvider();
        addTearDown(() {
          if (!seekCompleter.isCompleted) seekCompleter.complete();
          playback.dispose();
          library.dispose();
          themeProvider.dispose();
        });

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<ThemeProvider>.value(value: themeProvider),
              ChangeNotifierProvider<LibraryProvider>.value(value: library),
              ChangeNotifierProvider<PlaybackProvider>.value(value: playback),
            ],
            child: const MaterialApp(home: PlayerScreen()),
          ),
        );
        await tester.pump();

        final sliderFinder = find.byType(Slider);
        expect(sliderFinder, findsOneWidget);
        final slider = tester.widget<Slider>(sliderFinder);
        slider.onChanged?.call(100000.0);
        await tester.pump();
        slider.onChangeEnd?.call(100000.0);
        await tester.pump();

        // While seekCompleter is still pending, Slider must hold 100000.0 instead of snapping to 0.0
        expect(tester.widget<Slider>(sliderFinder).value, 100000.0);

        seekCompleter.complete();
        await tester.pump();
        await tester.pump();
        expect(tester.widget<Slider>(sliderFinder).value, 0.0);
      },
    );
  });
}
