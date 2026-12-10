import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart';
import 'package:melody/models/browse_result.dart';
import 'package:melody/models/lyrics.dart';
import 'package:melody/models/search_result.dart';
import 'package:melody/models/song.dart';
import 'package:melody/providers/library_provider.dart';
import 'package:melody/providers/playback_provider.dart';
import 'package:melody/providers/search_provider.dart';
import 'package:melody/providers/theme_provider.dart';
import 'package:melody/services/anti_bot_service.dart';
import 'package:melody/services/audio_service.dart';
import 'package:melody/services/database_service.dart';
import 'package:melody/services/download_service.dart';
import 'package:melody/services/innertube_service.dart';
import 'package:melody/services/local_audio_service.dart';
import 'package:melody/services/recommendation_service.dart';
import 'package:melody/ui/screens/home_screen.dart';
import 'package:melody/ui/screens/library_screen.dart';
import 'package:melody/ui/screens/search_screen.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

http.Response _jsonRes(Map<String, dynamic> body, [int statusCode = 200]) {
  return http.Response(
    jsonEncode(body),
    statusCode,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

Map<String, dynamic> _panelVideo({
  required String videoId,
  required String title,
  required String artist,
  String lengthText = '3:15',
}) {
  return {
    'playlistPanelVideoRenderer': {
      'videoId': videoId,
      'title': {
        'runs': [
          {'text': title}
        ]
      },
      'longBylineText': {
        'runs': [
          {'text': artist}
        ]
      },
      'lengthText': {
        'runs': [
          {'text': lengthText}
        ]
      },
      'thumbnail': {
        'thumbnails': [
          {'url': 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg'}
        ]
      },
    }
  };
}

Map<String, dynamic> _watchNextPayload({
  required List<Map<String, dynamic>> panelItems,
}) {
  return {
    'contents': {
      'singleColumnMusicWatchNextResultsRenderer': {
        'tabbedRenderer': {
          'watchNextTabbedResultsRenderer': {
            'tabs': [
              {
                'tabRenderer': {
                  'title': 'Up next',
                  'content': {
                    'musicQueueRenderer': {
                      'content': {
                        'playlistPanelRenderer': {
                          'contents': panelItems,
                        }
                      }
                    }
                  }
                }
              }
            ]
          }
        }
      }
    }
  };
}

class _CapturingPlaybackProvider extends ChangeNotifier
    implements PlaybackProvider {
  int playSongCalls = 0;
  Song? lastSong;
  List<Song>? lastContextQueue;
  int? lastStartIndex;
  List<Song> _queue = [];
  int _currentIndex = 0;

  @override
  Song? get currentSong =>
      (_currentIndex >= 0 && _currentIndex < _queue.length)
          ? _queue[_currentIndex]
          : null;
  @override
  List<Song> get queue => List.unmodifiable(_queue);
  @override
  int get currentIndex => _currentIndex;
  @override
  bool get isPlaying => false;
  @override
  bool get isLoading => false;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get duration => const Duration(seconds: 200);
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
  }) async {
    playSongCalls++;
    lastSong = song;
    lastContextQueue =
        contextQueue != null ? List<Song>.from(contextQueue) : null;
    lastStartIndex = startIndex;
    _queue = contextQueue != null ? List<Song>.from(contextQueue) : [song];
    _currentIndex = startIndex ?? 0;
    notifyListeners();
  }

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

class _FakePlayer extends Fake implements AudioPlayer {
  final _stateController = StreamController<PlayerState>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration?>.broadcast();
  Duration _pos = Duration.zero;
  ProcessingState _processingState = ProcessingState.idle;
  bool _playing = false;

  void emitPosition(Duration pos) {
    _pos = pos;
    _positionController.add(pos);
  }

  Future<void> closeStreams() async {
    await _stateController.close();
    await _positionController.close();
    await _durationController.close();
  }

  @override
  Stream<PlayerState> get playerStateStream => _stateController.stream;
  @override
  Stream<Duration> get positionStream => _positionController.stream;
  @override
  Stream<Duration?> get durationStream => _durationController.stream;
  @override
  Duration get position => _pos;
  @override
  Duration? get duration => const Duration(seconds: 200);
  @override
  ProcessingState get processingState => _processingState;
  @override
  bool get playing => _playing;
  @override
  double get speed => 1.0;
  @override
  bool get skipSilenceEnabled => false;

  @override
  Future<Duration?> setAudioSource(
    AudioSource source, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
  }) async {
    _pos = initialPosition ?? Duration.zero;
    _processingState = ProcessingState.ready;
    _durationController.add(const Duration(seconds: 200));
    _stateController.add(PlayerState(_playing, ProcessingState.ready));
    return const Duration(seconds: 200);
  }

  @override
  Future<void> play() async {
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
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    _pos = position ?? Duration.zero;
    _positionController.add(_pos);
  }

  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Future<void> setSkipSilenceEnabled(bool enabled) async {}
  @override
  Future<void> dispose() async {}
}

Widget _wrapScreen({
  required WidgetTester tester,
  required Widget child,
  required PlaybackProvider playback,
  LibraryProvider? library,
  SearchProvider? search,
}) {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final scheme = ThemeProvider.buildColorScheme(
    seed: const Color(0xFF8E24AA),
    brightness: Brightness.dark,
    pureBlack: true,
  );

  return MultiProvider(
    providers: [
      ChangeNotifierProvider<PlaybackProvider>.value(value: playback),
      ChangeNotifierProvider<LibraryProvider>.value(
        value: library ?? LibraryProvider(),
      ),
      ChangeNotifierProvider<SearchProvider>.value(
        value: search ?? SearchProvider(),
      ),
      ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
      ChangeNotifierProvider<DownloadService>.value(
        value: DownloadService.forTesting(),
      ),
    ],
    child: MaterialApp(
      theme: ThemeData(useMaterial3: true, colorScheme: scheme),
      home: Scaffold(body: child),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database? testDb;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.ryanheise.audio_session'),
      (_) async => null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.melody.music/playback'),
      (_) async => null,
    );
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'melody_auto_check_updates': false,
      'melody_language_onboarding_v2_completed': true,
      'melody_music_languages': ['English'],
    });
    testDb = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    DatabaseService.setDatabaseForTesting(testDb);
    await DatabaseService.init();
    AntiBotService.reset();
    InnerTubeService.clearQuickPicksCache();
    InnerTubeService.clearRadioAndRelatedCache();
    InnerTubeService.visitorData = 'test_visitor';
    InnerTubeService.clientOverride = null;
    RecommendationService.clearCache();
  });

  tearDown(() async {
    InnerTubeService.clientOverride = null;
    DatabaseService.setDatabaseForTesting(null);
    await testDb?.close();
    testDb = null;
  });

  group('Single-song taps do not dump unrelated shelf/history lists into Up Next', () {
    testWidgets(
      'HomeScreen Quick Picks and More For You shelf taps start a single-song queue (contextQueue == null)',
      (tester) async {
        final quickPicks = List.generate(
          20,
          (i) => Song(
            id: 'qp_$i',
            title: i == 0 ? 'One Love' : 'Unrelated Pick $i',
            artist: i == 0 ? 'Shubh' : 'Artist $i',
            duration: 180,
            thumbnailUrl: '',
          ),
        );
        final shelfSongs = List.generate(
          10,
          (i) => Song(
            id: 'shelf_$i',
            title: i == 0 ? 'Shelf Gem' : 'Shelf Other $i',
            artist: 'Shelf Artist $i',
            duration: 190,
            thumbnailUrl: '',
          ),
        );

        await DatabaseService.saveCachedHomeFeed(
          'All:English',
          songs: quickPicks,
          browseItems: const [],
          personalizedShelves: [
            PersonalizedShelf(
              id: 'because_shubh',
              title: 'Because you listen to Shubh',
              subtitle: 'Related artists & deep cuts',
              kind: 'because_artist',
              songs: shelfSongs,
            ),
          ],
          browseFallbackKey: 'lang:English',
        );

        final playback = _CapturingPlaybackProvider();
        await tester.pumpWidget(
          _wrapScreen(
            tester: tester,
            playback: playback,
            child: const HomeScreen(),
          ),
        );
        await tester.pumpAndSettle();

        // Tap single Quick Picks track -> must NOT pass 20-track _quickPicks
        await tester.tap(find.text('One Love'));
        await tester.pump();
        expect(playback.playSongCalls, 1);
        expect(playback.lastSong?.id, 'qp_0');
        expect(playback.lastContextQueue, isNull);
        expect(playback.queue.length, 1);

        // Scroll to More For You shelf and tap a single track -> must NOT pass shelf.songs
        final verticalScrollable = find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .first;
        await tester.scrollUntilVisible(
          find.text('Shelf Gem'),
          250,
          scrollable: verticalScrollable,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Shelf Gem'));
        await tester.pump();
        expect(playback.playSongCalls, 2);
        expect(playback.lastSong?.id, 'shelf_0');
        expect(playback.lastContextQueue, isNull);
        expect(playback.queue.length, 1);
      },
    );

    testWidgets(
      'SearchScreen Songs and Videos taps start a single-song queue (contextQueue == null)',
      (tester) async {
        final searchSongs = List.generate(
          15,
          (i) => Song(
            id: 'sr_s_$i',
            title: i == 0 ? 'One Love Search' : 'Other Search Song $i',
            artist: i == 0 ? 'Shubh' : 'Other Artist $i',
            duration: 185,
            thumbnailUrl: '',
          ),
        );
        final searchVideos = List.generate(
          10,
          (i) => Song(
            id: 'sr_v_$i',
            title: i == 0 ? 'One Love Video' : 'Other Search Video $i',
            artist: i == 0 ? 'Shubh' : 'Video Artist $i',
            duration: 195,
            thumbnailUrl: '',
            isVideo: true,
          ),
        );

        final searchProvider = SearchProvider();
        searchProvider.setResultsForTesting(
          SearchResult(songs: searchSongs, videos: searchVideos),
        );

        final playback = _CapturingPlaybackProvider();
        await tester.pumpWidget(
          _wrapScreen(
            tester: tester,
            playback: playback,
            search: searchProvider,
            child: const SearchScreen(),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('One Love Search'));
        await tester.pump();
        expect(playback.playSongCalls, 1);
        expect(playback.lastSong?.id, 'sr_s_0');
        expect(playback.lastContextQueue, isNull);
        expect(playback.queue.length, 1);

        final verticalScrollable = find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .first;
        await tester.scrollUntilVisible(
          find.text('One Love Video'),
          250,
          scrollable: verticalScrollable,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('One Love Video'));
        await tester.pump();
        expect(playback.playSongCalls, 2);
        expect(playback.lastSong?.id, 'sr_v_0');
        expect(playback.lastContextQueue, isNull);
        expect(playback.queue.length, 1);

        // Drain sqflite_ffi 10s lock timer from unawaited recordSearchSelection
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'LibraryScreen History tap starts a single-song queue (contextQueue == null)',
      (tester) async {
        for (int i = 19; i >= 0; i--) {
          await DatabaseService.addToHistory(
            Song(
              id: 'hist_$i',
              title: i == 0 ? 'One Love History' : 'Old History $i',
              artist: i == 0 ? 'Shubh' : 'History Artist $i',
              duration: 190,
              thumbnailUrl: '',
            ),
          );
        }

        final library = LibraryProvider();
        final playback = _CapturingPlaybackProvider();
        final localAudio = LocalAudioService.forTesting();

        await tester.pumpWidget(
          _wrapScreen(
            tester: tester,
            playback: playback,
            library: library,
            child: LibraryScreen(localAudioService: localAudio),
          ),
        );
        await tester.pumpAndSettle();

        final verticalScrollable = find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .first;
        await tester.scrollUntilVisible(
          find.text('One Love History'),
          250,
          scrollable: verticalScrollable,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('One Love History'));
        await tester.pump();

        expect(playback.playSongCalls, 1);
        expect(playback.lastSong?.id, 'hist_0');
        expect(playback.lastContextQueue, isNull);
        expect(playback.queue.length, 1);
      },
    );
  });

  group('InnerTubeService.getRadioMix RDAMVM payload & automixPreviewVideoRenderer', () {
    test(
      'sends persistent panel & AUTOMIX_SETTING_NORMAL and follows automixPreviewVideoRenderer when initial /next has <= 2 tracks',
      () async {
        final capturedBodies = <Map<String, dynamic>>[];

        InnerTubeService.clientOverride = MockClient((request) async {
          if (request.url.path.contains('sw.js_data')) {
            return http.Response(")]}'\n[[[\"visitor_am\"]]]", 200);
          }
          if (request.url.path.contains('next')) {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            capturedBodies.add(body);

            if (capturedBodies.length == 1) {
              return _jsonRes(_watchNextPayload(panelItems: [
                _panelVideo(
                  videoId: 'one_love_id',
                  title: 'One Love',
                  artist: 'Shubh',
                ),
                {
                  'automixPreviewVideoRenderer': {
                    'content': {
                      'automixPlaylistVideoRenderer': {
                        'navigationEndpoint': {
                          'watchPlaylistEndpoint': {
                            'playlistId': 'RDAMVMone_love_id',
                            'params': 'wAEB8gECKAE%3D',
                          }
                        }
                      }
                    }
                  }
                },
              ]));
            }

            return _jsonRes(_watchNextPayload(panelItems: [
              _panelVideo(
                videoId: 'one_love_id',
                title: 'One Love',
                artist: 'Shubh',
              ),
              _panelVideo(
                videoId: 'punj_1',
                title: 'California Love',
                artist: 'Cheema Y',
              ),
              _panelVideo(
                videoId: 'punj_2',
                title: 'Wakhra Swag',
                artist: 'Navv Inder',
              ),
              _panelVideo(
                videoId: 'punj_3',
                title: '9:45',
                artist: 'Prabh',
              ),
            ]));
          }
          return _jsonRes({});
        });

        final mix = await InnerTubeService.getRadioMix('one_love_id');
        expect(capturedBodies.length, 2);
        expect(capturedBodies[0]['videoId'], 'one_love_id');
        expect(capturedBodies[0]['playlistId'], 'RDAMVMone_love_id');
        expect(capturedBodies[0]['isAudioOnly'], isTrue);
        expect(capturedBodies[0]['enablePersistentPlaylistPanel'], isTrue);
        expect(
          capturedBodies[0]['tunerSettingValue'],
          'AUTOMIX_SETTING_NORMAL',
        );

        expect(capturedBodies[1]['playlistId'], 'RDAMVMone_love_id');
        expect(capturedBodies[1]['params'], 'wAEB8gECKAE%3D');
        expect(mix.map((s) => s.id), equals(['punj_1', 'punj_2', 'punj_3']));
      },
    );
  });

  group('RecommendationService.getAutoplayRecommendations stops cross-vibe hijacking', () {
    test(
      'keeps RDAMVM<currentVideoId> natural rank order and does not fetch unrelated session or global favorite seeds when >= 8 valid tracks exist',
      () async {
        final now = DateTime(2026, 12, 10, 14, 0);
        final requestedNextVideoIds = <String>[];

        const oneLove = Song(
          id: 'one_love',
          title: 'One Love',
          artist: 'Shubh',
          duration: 160,
          thumbnailUrl: '',
        );
        const fortnight = Song(
          id: 'fortnight',
          title: 'Fortnight',
          artist: 'Taylor Swift',
          duration: 228,
          thumbnailUrl: '',
        );
        const mayabini = Song(
          id: 'mayabini',
          title: 'Mayabini',
          artist: 'Zubeen Garg',
          duration: 240,
          thumbnailUrl: '',
        );
        const saiyaara = Song(
          id: 'saiyaara_fav',
          title: 'Saiyaara Reprise',
          artist: 'Faheem Abdullah',
          duration: 210,
          thumbnailUrl: '',
        );

        // Heavily populate global taste_signals & liked songs with unrelated favorites
        await DatabaseService.toggleLike(saiyaara,
            timestamp: now.subtract(const Duration(days: 2)));
        for (int i = 0; i < 6; i++) {
          await DatabaseService.recordTrackPlaybackSignal(
            song: fortnight,
            listenedSeconds: 220,
            trackDurationSeconds: 228,
            completed: true,
            sessionKey: 'fav_fort_$i',
            timestamp: now.subtract(Duration(days: 2 + i)),
          );
        }

        // Also seed a favorite artist appearing near the bottom of One Love's RDAMVM
        // to prove global taste_signals affinity cannot reorder natural RDAMVM order
        const bottomFavArtist = Song(
          id: 'punj_10',
          title: 'Track 10 By Fav',
          artist: 'Taylor Swift',
          duration: 200,
          thumbnailUrl: '',
        );

        final punjabiMix = [
          const Song(
            id: 'punj_1',
            title: 'California Love',
            artist: 'Cheema Y',
            duration: 180,
            thumbnailUrl: '',
          ),
          const Song(
            id: 'punj_2',
            title: 'Wakhra Swag',
            artist: 'Navv Inder',
            duration: 190,
            thumbnailUrl: '',
          ),
          const Song(
            id: 'punj_3',
            title: '9:45',
            artist: 'Prabh',
            duration: 175,
            thumbnailUrl: '',
          ),
          const Song(
            id: 'punj_4',
            title: 'Wavy',
            artist: 'Karan Aujla',
            duration: 165,
            thumbnailUrl: '',
          ),
          const Song(
            id: 'punj_5',
            title: 'Kya Baat Ay',
            artist: 'Harrdy Sandhu',
            duration: 195,
            thumbnailUrl: '',
          ),
          const Song(
            id: 'punj_6',
            title: 'Softly',
            artist: 'Karan Aujla 2',
            duration: 170,
            thumbnailUrl: '',
          ),
          const Song(
            id: 'punj_7',
            title: 'Hass Hass',
            artist: 'Diljit Dosanjh',
            duration: 180,
            thumbnailUrl: '',
          ),
          const Song(
            id: 'punj_8',
            title: 'Lemonade',
            artist: 'Diljit Dosanjh 2',
            duration: 172,
            thumbnailUrl: '',
          ),
          const Song(
            id: 'punj_9',
            title: '295',
            artist: 'Sidhu Moose Wala',
            duration: 240,
            thumbnailUrl: '',
          ),
          bottomFavArtist,
        ];

        InnerTubeService.clientOverride = MockClient((request) async {
          if (request.url.path.contains('sw.js_data')) {
            return http.Response(")]}'\n[[[\"visitor_punj\"]]]", 200);
          }
          if (request.url.path.contains('next')) {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final vid = body['videoId'] as String? ?? '';
            requestedNextVideoIds.add(vid);
            if (vid == 'one_love') {
              return _jsonRes(_watchNextPayload(
                panelItems: punjabiMix
                    .map((s) => _panelVideo(
                          videoId: s.id,
                          title: s.title,
                          artist: s.artist,
                        ))
                    .toList(),
              ));
            }
            // If unrelated seeds were ever queried, they'd inject unrelated songs
            return _jsonRes(_watchNextPayload(panelItems: [
              _panelVideo(
                videoId: 'hijack_snowman',
                title: 'Snowman',
                artist: 'Sia',
              ),
              _panelVideo(
                videoId: 'hijack_pyaar',
                title: 'Pyaar Hota Kayi Baar Hai',
                artist: 'Pritam',
              ),
            ]));
          }
          return _jsonRes({});
        });

        final autoplay = await RecommendationService.getAutoplayRecommendations(
          oneLove,
          sessionSeeds: const [mayabini, fortnight, oneLove],
          now: now,
          limit: 10,
        );

        // Must ONLY query RDAMVM<one_love>, never earlier session or global liked anchors
        expect(requestedNextVideoIds, equals(['one_love']));
        expect(
          autoplay.take(5).map((s) => s.title).toList(),
          equals([
            'California Love',
            'Wakhra Swag',
            '9:45',
            'Wavy',
            'Kya Baat Ay',
          ]),
        );
        expect(autoplay.map((s) => s.id), isNot(contains('hijack_snowman')));
        expect(autoplay.map((s) => s.id), isNot(contains('hijack_pyaar')));
      },
    );

    test(
      'global favorites cannot outrank RDAMVM<currentVideoId> even when < 8 valid tracks trigger secondary fallback',
      () async {
        final now = DateTime(2026, 12, 10, 14, 0);
        const seed = Song(
          id: 'sparse_seed',
          title: 'Sparse Punjabi',
          artist: 'Shubh',
          duration: 180,
          thumbnailUrl: '',
        );
        const globalFav = Song(
          id: 'global_fav_seed',
          title: 'Global Pop Hit',
          artist: 'Pop Star',
          duration: 200,
          thumbnailUrl: '',
        );

        await DatabaseService.toggleLike(globalFav,
            timestamp: now.subtract(const Duration(days: 3)));
        for (int i = 0; i < 8; i++) {
          await DatabaseService.recordTrackPlaybackSignal(
            song: globalFav,
            listenedSeconds: 195,
            trackDurationSeconds: 200,
            completed: true,
            sessionKey: 'pop_aff_$i',
            timestamp: now.subtract(Duration(days: 3 + i)),
          );
        }

        InnerTubeService.clientOverride = MockClient((request) async {
          if (request.url.path.contains('sw.js_data')) {
            return http.Response(")]}'\n[[[\"visitor_sparse\"]]]", 200);
          }
          if (request.url.path.contains('next')) {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final vid = body['videoId'] as String? ?? '';
            if (vid == 'sparse_seed') {
              return _jsonRes(_watchNextPayload(panelItems: [
                _panelVideo(videoId: 'r_1', title: 'Radio 1', artist: 'A1'),
                _panelVideo(videoId: 'r_2', title: 'Radio 2', artist: 'A2'),
                _panelVideo(videoId: 'r_3', title: 'Radio 3', artist: 'A3'),
                _panelVideo(videoId: 'r_4', title: 'Radio 4', artist: 'A4'),
              ]));
            }
            if (vid == 'global_fav_seed') {
              return _jsonRes(_watchNextPayload(panelItems: [
                _panelVideo(
                    videoId: 'fav_hijack_1',
                    title: 'Fav Hijack 1',
                    artist: 'Pop Star'),
                _panelVideo(
                    videoId: 'fav_hijack_2',
                    title: 'Fav Hijack 2',
                    artist: 'Pop Star 2'),
              ]));
            }
          }
          return _jsonRes({});
        });

        final autoplay = await RecommendationService.getAutoplayRecommendations(
          seed,
          now: now,
          limit: 6,
        );

        expect(
          autoplay.take(4).map((s) => s.id).toList(),
          equals(['r_1', 'r_2', 'r_3', 'r_4']),
        );
      },
    );
  });

  group('MelodyAudioService.jumpToQueueIndex matches transport skip & preserves badges', () {
    test(
      'jumpToQueueIndex forward on <20s autoplay triggers early-skip re-seed and preserves Queued/Autoplay badges',
      () async {
        final tempFile = File(
            '${Directory.systemTemp.path}/melody_jump_queue_skip_test.m4a');
        await tempFile.writeAsBytes(const [0, 1, 2, 3]);
        addTearDown(() async {
          if (await tempFile.exists()) await tempFile.delete();
        });

        final fakePlayer = _FakePlayer();
        final audio = MelodyAudioService.forTesting(player: fakePlayer);
        audio.prewarmHandlerOverride = (_) async {};
        audio.init();
        addTearDown(() async {
          audio.dispose();
          await fakePlayer.closeStreams();
        });

        final s0 = Song(
            id: 'j_s0',
            title: 'Anchor Track',
            artist: 'Anchor Artist',
            duration: 200,
            thumbnailUrl: '',
            localUri: tempFile.path);
        final a1 = Song(
            id: 'j_a1',
            title: 'Bad Autoplay',
            artist: 'Bad Artist',
            duration: 200,
            thumbnailUrl: '',
            localUri: tempFile.path);
        final q1 = Song(
            id: 'j_q1',
            title: 'User Queued',
            artist: 'Queue Artist',
            duration: 200,
            thumbnailUrl: '',
            localUri: tempFile.path);
        final a2Stale = Song(
            id: 'j_a2_stale',
            title: 'Stale Autoplay',
            artist: 'Bad Artist 2',
            duration: 200,
            thumbnailUrl: '',
            localUri: tempFile.path);
        const freshR1 = Song(
            id: 'j_fresh_1',
            title: 'Fresh Reseed 1',
            artist: 'Anchor Peer 1',
            duration: 200,
            thumbnailUrl: '');

        final reseedIds = <String>[];
        audio.sessionAutoplayFetcherOverride = (
          seed, {
          sessionSeeds = const [],
          recentArtists = const [],
          excludeIds = const {},
          excludeNormalizedKeys = const {},
        }) async {
          reseedIds.add(seed.id);
          return const [freshR1];
        };

        audio.seedQueueForTesting(
          [s0, a1, q1, a2Stale],
          currentIndex: 1,
          userQueuedIds: const {'j_q1'},
          autoplayQueuedIds: const {'j_a2_stale'},
          lastCompletedTrack: s0,
          currentTrackWasAutoplay: true,
          sessionNonSkippedTracks: [s0, a1],
        );

        fakePlayer.emitPosition(const Duration(seconds: 6));
        await Future<void>.delayed(const Duration(milliseconds: 10));

        // Simulates swiping left on artwork PageView to index 2
        await audio.jumpToQueueIndex(2);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(audio.currentSong?.id, 'j_q1');
        expect(reseedIds, equals(['j_s0']));
        expect(audio.queue.map((s) => s.id), isNot(contains('j_a2_stale')));
        expect(audio.queue.map((s) => s.id), contains('j_fresh_1'));
        expect(audio.isAutoplayQueued('j_fresh_1'), isTrue);

        // Simulates swiping right back to index 0 even when position > 3s
        fakePlayer.emitPosition(const Duration(seconds: 45));
        await audio.jumpToQueueIndex(0);
        expect(audio.currentIndex, 0);
        expect(audio.currentSong?.id, 'j_s0');
        expect(audio.isAutoplayQueued('j_fresh_1'), isTrue);
      },
    );
  });
}
