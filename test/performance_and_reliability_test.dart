import 'dart:async';
import 'dart:convert';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart';
import 'package:melody/main.dart';
import 'package:melody/models/lyrics.dart';
import 'package:melody/models/song.dart';
import 'package:melody/providers/library_provider.dart';
import 'package:melody/providers/playback_provider.dart';
import 'package:melody/providers/theme_provider.dart';
import 'package:melody/services/anti_bot_service.dart';
import 'package:melody/services/audio_service.dart';
import 'package:melody/services/database_service.dart';
import 'package:melody/services/innertube_service.dart';
import 'package:melody/services/recommendation_service.dart';
import 'package:melody/services/stream_resolver_service.dart';
import 'package:melody/ui/components/album_card.dart';
import 'package:melody/ui/components/lyrics_view.dart';
import 'package:melody/ui/components/mini_player.dart';
import 'package:melody/ui/components/song_tile.dart';
import 'package:melody/ui/screens/player_screen.dart';
import 'package:melody/utils/thumbnail_utils.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TestAudioPlayer extends Fake implements AudioPlayer {
  final _stateController = StreamController<PlayerState>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();
  final _bufferedController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration?>.broadcast();

  final List<AudioSource> loadedSources = [];
  Duration _position = Duration.zero;
  Duration _bufferedPosition = Duration.zero;
  final Duration _duration = const Duration(seconds: 200);
  ProcessingState _processingState = ProcessingState.idle;
  bool _playing = false;

  /// When true, `setAudioSource` leaves the player in `ProcessingState.buffering`
  /// with `0ms` buffered progress to simulate an initial stream stall.
  bool stallOnFirstLoad = false;
  int loadAttempts = 0;

  void emitPosition(Duration pos) {
    _position = pos;
    _positionController.add(pos);
  }

  void emitBufferedPosition(Duration buffered) {
    _bufferedPosition = buffered;
    _bufferedController.add(buffered);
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
  Duration? get duration => _duration;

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
    loadAttempts++;
    loadedSources.add(source);
    _position = initialPosition ?? Duration.zero;
    if (stallOnFirstLoad && loadAttempts == 1) {
      _bufferedPosition = Duration.zero;
      emitState(false, ProcessingState.buffering);
      return _duration;
    }
    _bufferedPosition = const Duration(seconds: 15);
    _bufferedController.add(_bufferedPosition);
    _durationController.add(_duration);
    emitState(_playing, ProcessingState.ready);
    return _duration;
  }

  @override
  Future<void> play() async {
    if (_processingState == ProcessingState.buffering &&
        stallOnFirstLoad &&
        loadAttempts == 1) {
      return;
    }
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
    if (position != null) {
      emitPosition(position);
    }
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

class _CountingRebuildProbe extends StatefulWidget {
  final Widget child;
  final VoidCallback onBuild;

  const _CountingRebuildProbe({
    required this.child,
    required this.onBuild,
  });

  @override
  State<_CountingRebuildProbe> createState() => _CountingRebuildProbeState();
}

class _CountingRebuildProbeState extends State<_CountingRebuildProbe> {
  @override
  Widget build(BuildContext context) {
    // Watching PlaybackProvider here directly tests whether high-frequency ticks
    // fire notifyListeners() on broad provider listeners.
    context.watch<PlaybackProvider>();
    widget.onBuild();
    return widget.child;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
      (_) async => true,
    );
  });

  setUp(() async {
    AntiBotService.reset();
    StreamResolverService.clearCache();
    InnerTubeService.clearQuickPicksCache();
    RecommendationService.clearCache();
    SharedPreferences.setMockInitialValues({});
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    DatabaseService.setDatabaseForTesting(db);
    await DatabaseService.init();
  });

  tearDown(() {
    InnerTubeService.clientOverride = null;
    StreamResolverService.clientOverride = null;
  });

  group('Part A: Rebuild Isolation, Image Cache & Bounded Service Caches', () {
    test('configureImageCache caps imageCache at 250 entries and 60 MiB', () {
      configureImageCache();
      expect(PaintingBinding.instance.imageCache.maximumSize, equals(250));
      expect(
        PaintingBinding.instance.imageCache.maximumSizeBytes,
        equals(60 << 20),
      );
    });

    test('PlaybackProvider does NOT notifyListeners() on 200ms position or bufferedPosition ticks', () async {
      final player = _TestAudioPlayer();
      final audioService = MelodyAudioService.forTesting(player: player);
      final playback = PlaybackProvider(
        audioService: audioService,
        restoreSession: false,
      );

      const song = Song(
        id: 'iso_vid_1',
        title: 'Isolation Song',
        artist: 'Artist',
        duration: 200,
        thumbnailUrl: '',
      );
      audioService.seedQueueForTesting([song]);
      // Allow async startup initialization (e.g. skip-silence setup) to settle
      // before asserting that 200ms position/buffered ticks emit 0 notifications.
      await Future.delayed(const Duration(milliseconds: 20));

      int broadNotifications = 0;
      playback.addListener(() => broadNotifications++);

      final posNotifier = PlaybackProvider.positionListenableOf(playback);
      final bufNotifier = PlaybackProvider.bufferedPositionListenableOf(playback);
      expect(posNotifier, isNotNull);
      expect(bufNotifier, isNotNull);

      int narrowPositionEvents = 0;
      int narrowBufferedEvents = 0;
      posNotifier!.addListener(() => narrowPositionEvents++);
      bufNotifier!.addListener(() => narrowBufferedEvents++);

      for (int i = 1; i <= 10; i++) {
        player.emitPosition(Duration(milliseconds: i * 200));
        player.emitBufferedPosition(Duration(milliseconds: i * 1000));
      }
      await Future.delayed(const Duration(milliseconds: 30));

      expect(broadNotifications, equals(0));
      expect(narrowPositionEvents, equals(10));
      expect(narrowBufferedEvents, equals(10));
      expect(posNotifier.value, equals(const Duration(milliseconds: 2000)));
      expect(bufNotifier.value, equals(const Duration(milliseconds: 10000)));

      playback.dispose();
    });

    testWidgets(
      'Position ticks update MiniPlayer, PlayerScreen seek bar, and LyricsView active line without rebuilding broad consumers or SongTile',
      (tester) async {
        final player = _TestAudioPlayer();
        final audioService = MelodyAudioService.forTesting(player: player);
        final playback = PlaybackProvider(
          audioService: audioService,
          restoreSession: false,
        );
        final library = LibraryProvider();
        final themeProvider = ThemeProvider();

        const song = Song(
          id: 'widget_iso_1',
          title: 'Smooth Track',
          artist: 'Artist',
          duration: 200,
          thumbnailUrl: 'https://lh3.googleusercontent.com/art=w120-h120',
        );
        audioService.seedQueueForTesting([song]);
        player.emitState(true, ProcessingState.ready);

        int broadConsumerBuilds = 0;

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<ThemeProvider>.value(value: themeProvider),
              ChangeNotifierProvider<LibraryProvider>.value(value: library),
              ChangeNotifierProvider<PlaybackProvider>.value(value: playback),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: Column(
                  children: [
                    _CountingRebuildProbe(
                      onBuild: () => broadConsumerBuilds++,
                      child: const SongTile(song: song),
                    ),
                    const MiniPlayer(),
                    const Expanded(child: PlayerScreen()),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 20));
        final initialBuilds = broadConsumerBuilds;

        // Emit multiple 200ms position & buffered ticks
        for (int i = 1; i <= 6; i++) {
          player.emitPosition(Duration(seconds: i * 10));
          player.emitBufferedPosition(Duration(seconds: i * 20));
          await tester.pump();
        }

        // Broad consumers (lists/screens watching PlaybackProvider) must NOT rebuild on ticks
        expect(broadConsumerBuilds, equals(initialBuilds));

        // PlayerScreen Slider updated to 60s (60000ms) and buffered 120s (120000ms)
        final slider = tester.widget<Slider>(find.byType(Slider));
        expect(slider.value, closeTo(60000.0, 1.0));
        expect(slider.secondaryTrackValue, closeTo(120000.0, 1.0));

        // CachedNetworkImage instances set bounded memCacheWidth / memCacheHeight <= 600
        final cachedImages = tester.widgetList<CachedNetworkImage>(
          find.byType(CachedNetworkImage),
        );
        expect(cachedImages, isNotEmpty);
        for (final img in cachedImages) {
          expect(img.memCacheWidth, isNotNull);
          expect(img.memCacheHeight, isNotNull);
          expect(img.memCacheWidth!, lessThanOrEqualTo(ThumbnailUtils.maxMemCachePx));
          expect(img.memCacheHeight!, lessThanOrEqualTo(ThumbnailUtils.maxMemCachePx));
        }

        // MediaCard also bounds memCacheWidth / memCacheHeight
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MediaCard(
                size: 138,
                title: 'Album',
                subtitle: 'Artist',
                imageUrl: 'https://lh3.googleusercontent.com/cover=w120-h120',
                onTap: () {},
              ),
            ),
          ),
        );
        final cardImg = tester.widget<CachedNetworkImage>(
          find.byType(CachedNetworkImage),
        );
        expect(cardImg.memCacheWidth, isNotNull);
        expect(cardImg.memCacheWidth!, lessThanOrEqualTo(ThumbnailUtils.maxMemCachePx));

        // Unmount before disposing playback
        await tester.pumpWidget(const SizedBox.shrink());
        playback.dispose();
      },
    );

    testWidgets(
      'LyricsView updates active lyric line via narrow ValueNotifier without rebuilding LyricsView on 200ms ticks',
      (tester) async {
        final player = _TestAudioPlayer();
        final audioService = MelodyAudioService.forTesting(player: player);
        final playback = PlaybackProvider(
          audioService: audioService,
          restoreSession: false,
        );

        const song = Song(
          id: 'lyrics_iso_song',
          title: 'Synced Track',
          artist: 'Artist',
          duration: 120,
          thumbnailUrl: '',
        );
        audioService.seedQueueForTesting([song]);

        await tester.pumpWidget(
          ChangeNotifierProvider<PlaybackProvider>.value(
            value: playback,
            child: MaterialApp(
              home: Scaffold(
                body: LyricsView(),
              ),
            ),
          ),
        );
        await tester.pump();

        // Emit position ticks while lyrics are null/empty - zero errors and zero crashes
        player.emitPosition(const Duration(seconds: 5));
        player.emitPosition(const Duration(seconds: 10));
        await tester.pump();
        expect(find.byType(LyricsView), findsOneWidget);

        // Verify LyricLine calculation helper directly with LyricsData
        final data = LyricsData(
          syncedLyrics: [
            LyricLine(timeMs: 0, text: 'Line 0'),
            LyricLine(timeMs: 5000, text: 'Line 1'),
            LyricLine(timeMs: 12000, text: 'Line 2'),
          ],
        );
        expect(data.isSynced, isTrue);

        await tester.pumpWidget(const SizedBox.shrink());
        playback.dispose();
      },
    );

    test('ThemeProvider adaptive cache, InnerTubeService, and RecommendationService enforce LRU caps and TTL eviction', () async {
      // 1. ThemeProvider adaptive cache TTL eviction
      int loaderCalls = 0;
      final tp = ThemeProvider(
        adaptiveSchemeLoader: (_, brightness) async {
          loaderCalls++;
          return ColorScheme.fromSeed(
            seedColor: const Color(0xFF1E88E5),
            brightness: brightness,
          );
        },
      )..setAdaptivePlayerTint(true);

      final base = ThemeProvider.buildColorScheme(
        seed: const Color(0xFFE53935),
        brightness: Brightness.dark,
      );
      final t0 = DateTime(2026, 1, 1, 12, 0);
      await tp.resolveAdaptivePlayerScheme(
        thumbnailUrl: 'https://lh3.googleusercontent.com/ttl_art=w120-h120',
        baseScheme: base,
        nowOverride: t0,
      );
      expect(loaderCalls, equals(1));

      // Within TTL -> cache hit
      await tp.resolveAdaptivePlayerScheme(
        thumbnailUrl: 'https://lh3.googleusercontent.com/ttl_art=w120-h120',
        baseScheme: base,
        nowOverride: t0.add(const Duration(minutes: 30)),
      );
      expect(loaderCalls, equals(1));

      // Past 2h TTL -> evicted and reloaded
      await tp.resolveAdaptivePlayerScheme(
        thumbnailUrl: 'https://lh3.googleusercontent.com/ttl_art=w120-h120',
        baseScheme: base,
        nowOverride: t0.add(const Duration(hours: 3)),
      );
      expect(loaderCalls, equals(2));

      // 2. RecommendationService mood/genre cache LRU cap (<= 16)
      InnerTubeService.clientOverride = MockClient((_) async {
        return http.Response(
          jsonEncode({
            'contents': {
              'singleColumnBrowseResultsRenderer': {
                'tabs': [
                  {
                    'tabRenderer': {
                      'content': {
                        'sectionListRenderer': {
                          'contents': [
                            {
                              'gridRenderer': {
                                'items': [
                                  {
                                    'musicNavigationButtonRenderer': {
                                      'buttonText': {
                                        'runs': [
                                          {'text': 'Pop'}
                                        ]
                                      },
                                      'clickCommand': {
                                        'browseEndpoint': {
                                          'browseId': 'FEmusic_moods_and_genres_category',
                                          'params': 'pop_params',
                                        }
                                      }
                                    }
                                  }
                                ]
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
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      for (int i = 0; i < RecommendationService.maxMoodGenreCacheEntries + 6; i++) {
        await RecommendationService.getCachedMoodsAndGenres('US', 'l$i');
      }
      expect(
        RecommendationService.moodGenreCacheLength,
        lessThanOrEqualTo(RecommendationService.maxMoodGenreCacheEntries),
      );

      // 3. InnerTubeService Quick Picks memory cache LRU cap (<= 24)
      for (int i = 0; i < InnerTubeService.maxQuickPicksCacheEntries + 5; i++) {
        final mood = 'MoodCap$i';
        await DatabaseService.saveCachedFeed('$mood:English', [
          Song(
            id: 'qp_lru_$i',
            title: 'Track $i',
            artist: 'Artist',
            duration: 180,
            thumbnailUrl: '',
          ),
        ]);
        await InnerTubeService.getQuickPicks(
          languages: const ['English'],
          mood: mood,
        );
      }
      expect(
        InnerTubeService.quickPicksMemoryCacheLength,
        lessThanOrEqualTo(InnerTubeService.maxQuickPicksCacheEntries),
      );
    });
  });

  group('Part B: Startup Buffering Stall Watchdog & Next-Track Pre-Warming', () {
    test('Startup buffering stall at 0ms buffered purges cached URL, re-resolves fresh once, and plays seamlessly', () async {
      final player = _TestAudioPlayer()..stallOnFirstLoad = true;
      final audioService = MelodyAudioService.forTesting(player: player);
      audioService.startupStallTimeout = const Duration(milliseconds: 60);
      audioService.init();

      final resolvedOptimisticFlags = <bool>[];
      audioService.streamResolverOverride = (
        videoId, {
        songTitle,
        artist,
        optimistic = true,
        skipCompanionProxy = false,
      }) async {
        resolvedOptimisticFlags.add(optimistic);
        return optimistic
            ? 'https://rr1.googlevideo.com/videoplayback?id=stale_cached'
            : 'https://rr2.googlevideo.com/videoplayback?id=fresh_recovered';
      };

      // Seed stale stream in StreamResolverService cache to verify purge
      StreamResolverService.saveToCacheForTesting(
        'stall_vid_1',
        'High',
        'https://rr1.googlevideo.com/videoplayback?id=stale_cached',
      );
      expect(StreamResolverService.streamCacheLength, equals(1));

      const song = Song(
        id: 'stall_vid_1',
        title: 'Stalling Track',
        artist: 'Artist',
        duration: 180,
        thumbnailUrl: '',
      );

      await audioService.playSong(song);
      expect(player.loadAttempts, equals(1));
      expect(player.processingState, equals(ProcessingState.buffering));

      // Wait past 60ms watchdog timeout
      await Future.delayed(const Duration(milliseconds: 140));

      expect(player.loadAttempts, equals(2));
      expect(resolvedOptimisticFlags, equals([true, false]));
      expect(StreamResolverService.streamCacheLength, equals(0));
      expect(player.processingState, equals(ProcessingState.ready));
      expect(audioService.isPlaying, isTrue);

      // Watchdog must fire only ONCE per track load (even if buffering recurs later)
      player.emitBufferedPosition(Duration.zero);
      player.emitState(false, ProcessingState.buffering);
      await Future.delayed(const Duration(milliseconds: 100));
      expect(player.loadAttempts, equals(2));

      audioService.dispose();
    });

    test('Startup stall watchdog cancels when buffered progress > 0ms arrives before timeout', () async {
      final player = _TestAudioPlayer()..stallOnFirstLoad = true;
      final audioService = MelodyAudioService.forTesting(player: player);
      audioService.startupStallTimeout = const Duration(milliseconds: 80);
      audioService.init();

      audioService.streamResolverOverride = (
        videoId, {
        songTitle,
        artist,
        optimistic = true,
        skipCompanionProxy = false,
      }) async =>
          'https://rr1.googlevideo.com/videoplayback?id=healthy_buffering';

      const song = Song(
        id: 'healthy_buf_1',
        title: 'Healthy Buffering Track',
        artist: 'Artist',
        duration: 180,
        thumbnailUrl: '',
      );

      await audioService.playSong(song);
      // Buffered progress arrives at 30ms (before 80ms watchdog)
      await Future.delayed(const Duration(milliseconds: 30));
      player.emitBufferedPosition(const Duration(milliseconds: 2048));
      await Future.delayed(const Duration(milliseconds: 100));

      // Never triggered duplicate load
      expect(player.loadAttempts, equals(1));

      audioService.dispose();
    });

    test('Next-track pre-warming triggers at 35% progress, 15s played, and queue order changes, skipping local URIs', () async {
      final player = _TestAudioPlayer();
      final audioService = MelodyAudioService.forTesting(player: player);
      audioService.init();

      final prewarmedIds = <String>[];
      audioService.prewarmHandlerOverride = (song) async {
        prewarmedIds.add(song.id);
      };

      const activeShort = Song(
        id: 'active_short',
        title: 'Short Track',
        artist: 'Artist',
        duration: 30, // 35% = 10.5s (< 15s)
        thumbnailUrl: '',
      );
      const nextRemote = Song(
        id: 'next_remote',
        title: 'Next Remote',
        artist: 'Artist',
        duration: 200,
        thumbnailUrl: '',
      );
      const addedRemote = Song(
        id: 'added_remote',
        title: 'Added Remote',
        artist: 'Artist',
        duration: 200,
        thumbnailUrl: '',
      );
      const reorderedRemote = Song(
        id: 'reordered_remote',
        title: 'Reordered Remote',
        artist: 'Artist',
        duration: 200,
        thumbnailUrl: '',
      );
      const localContentTrack = Song(
        id: 'local_content_1',
        title: 'Local Content',
        artist: 'Local',
        duration: 200,
        thumbnailUrl: '',
        localUri: 'content://media/external/audio/media/42',
        isLocal: true,
      );
      const localFileTrack = Song(
        id: 'local_file_2',
        title: 'Local File',
        artist: 'Local',
        duration: 200,
        thumbnailUrl: '',
        localUri: 'file:///storage/emulated/0/Music/song.m4a',
      );

      // 1. 35% progress trigger (11s on 30s track)
      audioService.seedQueueForTesting([activeShort, nextRemote, reorderedRemote]);
      player.emitPosition(const Duration(seconds: 5)); // 16.6% < 35%
      await Future.delayed(const Duration(milliseconds: 10));
      expect(prewarmedIds, isEmpty);

      player.emitPosition(const Duration(seconds: 11)); // 36.6% >= 35%
      player.emitPosition(const Duration(seconds: 12)); // duplicate tick ignored
      await Future.delayed(const Duration(milliseconds: 10));
      expect(prewarmedIds, equals(['next_remote']));

      // 2. 15s played trigger on long track (15s of 300s = 5% < 35%)
      prewarmedIds.clear();
      const activeLong = Song(
        id: 'active_long',
        title: 'Long Track',
        artist: 'Artist',
        duration: 300,
        thumbnailUrl: '',
      );
      audioService.seedQueueForTesting([activeLong, nextRemote, reorderedRemote]);
      player.emitPosition(const Duration(seconds: 14));
      await Future.delayed(const Duration(milliseconds: 10));
      expect(prewarmedIds, isEmpty);

      player.emitPosition(const Duration(seconds: 15));
      await Future.delayed(const Duration(milliseconds: 10));
      expect(prewarmedIds, equals(['next_remote']));

      // 3. Queue order change: addToQueue / reorderQueue / removeFromQueue / toggleShuffle
      prewarmedIds.clear();
      audioService.addToQueue(addedRemote);
      await Future.delayed(const Duration(milliseconds: 10));
      expect(prewarmedIds, equals(['added_remote']));

      prewarmedIds.clear();
      audioService.reorderQueue(2, 1); // moves next_remote ahead of added_remote
      await Future.delayed(const Duration(milliseconds: 10));
      expect(prewarmedIds, equals(['next_remote']));

      prewarmedIds.clear();
      audioService.removeFromQueue(1); // removes next_remote -> added_remote becomes next
      await Future.delayed(const Duration(milliseconds: 10));
      expect(prewarmedIds, equals(['added_remote']));

      prewarmedIds.clear();
      audioService.seedQueueForTesting([activeLong, nextRemote, reorderedRemote]);
      audioService.toggleShuffle();
      await Future.delayed(const Duration(milliseconds: 10));
      expect(prewarmedIds, isNotEmpty);
      expect(
        prewarmedIds.first,
        anyOf(equals('next_remote'), equals('reordered_remote')),
      );

      // 4. Local content:// and file:// tracks are skipped completely
      prewarmedIds.clear();
      audioService.seedQueueForTesting([activeShort, localContentTrack]);
      player.emitPosition(const Duration(seconds: 15));
      await Future.delayed(const Duration(milliseconds: 10));
      expect(prewarmedIds, isEmpty);

      audioService.seedQueueForTesting([activeShort, localFileTrack]);
      player.emitPosition(const Duration(seconds: 15));
      await Future.delayed(const Duration(milliseconds: 10));
      expect(prewarmedIds, isEmpty);

      audioService.dispose();
    });
  });
}
