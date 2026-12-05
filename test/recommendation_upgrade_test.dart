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
import 'package:melody/models/song.dart';
import 'package:melody/providers/library_provider.dart';
import 'package:melody/providers/playback_provider.dart';
import 'package:melody/providers/search_provider.dart';
import 'package:melody/providers/theme_provider.dart';
import 'package:melody/services/anti_bot_service.dart';
import 'package:melody/services/audio_service.dart';
import 'package:melody/services/database_service.dart';
import 'package:melody/services/innertube_service.dart';
import 'package:melody/services/recommendation_service.dart';
import 'package:melody/ui/screens/home_screen.dart';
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

Map<String, dynamic> _watchNextJson({
  required List<Song> queueSongs,
  String? relatedBrowseId,
}) {
  return {
    'contents': {
      'singleColumnMusicWatchNextResultsRenderer': {
        'tabbedRenderer': {
          'watchNextTabbedResultsRenderer': {
            'tabs': [
              {
                'tabRenderer': {
                  'content': {
                    'musicQueueRenderer': {
                      'content': {
                        'playlistPanelRenderer': {
                          'contents': queueSongs
                              .map(
                                (s) => {
                                  'playlistPanelVideoRenderer': {
                                    'videoId': s.id,
                                    'title': {
                                      'runs': [
                                        {'text': s.title}
                                      ]
                                    },
                                    'longBylineText': {
                                      'runs': [
                                        {'text': s.artist}
                                      ]
                                    },
                                  }
                                },
                              )
                              .toList(),
                        }
                      }
                    }
                  }
                }
              },
              if (relatedBrowseId != null)
                {
                  'tabRenderer': {
                    'endpoint': {
                      'browseEndpoint': {
                        'browseId': relatedBrowseId,
                        'browseEndpointContextSupportedConfigs': {
                          'browseEndpointContextMusicConfig': {
                            'pageType': 'MUSIC_PAGE_TYPE_TRACK_RELATED',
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

Map<String, dynamic> _relatedBrowseJson(List<Song> songs) {
  return {
    'contents': {
      'sectionListRenderer': {
        'contents': [
          {
            'musicCarouselShelfRenderer': {
              'header': {
                'musicCarouselShelfBasicHeaderRenderer': {
                  'title': {
                    'runs': [
                      {'text': 'You might also like'}
                    ]
                  }
                }
              },
              'contents': songs
                  .map(
                    (s) => {
                      'musicTwoRowItemRenderer': {
                        'title': {
                          'runs': [
                            {'text': s.title}
                          ]
                        },
                        'subtitle': {
                          'runs': [
                            {'text': s.artist}
                          ]
                        },
                        'navigationEndpoint': {
                          'watchEndpoint': {'videoId': s.id}
                        }
                      }
                    },
                  )
                  .toList(),
            }
          }
        ]
      }
    }
  };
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
                            .map(
                              (s) => {
                                'musicResponsiveListItemRenderer': {
                                  'playlistItemData': {'videoId': s.id},
                                  'flexColumns': [
                                    {
                                      'musicResponsiveListItemFlexColumnRenderer': {
                                        'text': {
                                          'runs': [
                                            {'text': s.title}
                                          ]
                                        }
                                      }
                                    },
                                    {
                                      'musicResponsiveListItemFlexColumnRenderer': {
                                        'text': {
                                          'runs': [
                                            {'text': '${s.artist} • 3:20'}
                                          ]
                                        }
                                      }
                                    },
                                  ],
                                }
                              },
                            )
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

class _FakePlayer extends Fake implements AudioPlayer {
  final _stateController = StreamController<PlayerState>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();
  final _bufferedController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration?>.broadcast();

  Duration _position = Duration.zero;
  Duration _buffered = Duration.zero;
  ProcessingState _processingState = ProcessingState.idle;
  bool _playing = false;

  void emitPosition(Duration pos) {
    _position = pos;
    _positionController.add(pos);
  }

  void emitBuffered(Duration buf) {
    _buffered = buf;
    _bufferedController.add(buf);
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
  Duration get bufferedPosition => _buffered;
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
    _position = initialPosition ?? Duration.zero;
    _buffered = const Duration(seconds: 10);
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
    _position = position ?? Duration.zero;
    _positionController.add(_position);
  }

  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Future<void> setSkipSilenceEnabled(bool enabled) async {}
  @override
  Future<void> dispose() async {
    await closeStreams();
  }
}

class _DummyPlaybackProvider extends ChangeNotifier implements PlaybackProvider {
  Song? lastPlayedSong;
  List<Song>? lastQueue;

  @override
  Song? get currentSong => null;
  @override
  List<Song> get queue => const [];
  @override
  int get currentIndex => -1;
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
  }) async {
    lastPlayedSong = song;
    lastQueue = contextQueue;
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

  Database? testDb;

  setUp(() async {
    AntiBotService.reset();
    InnerTubeService.clearQuickPicksCache();
    RecommendationService.clearCache();
    InnerTubeService.clientOverride = null;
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
  });

  tearDown(() async {
    InnerTubeService.clientOverride = null;
    DatabaseService.setDatabaseForTesting(null);
    await testDb?.close();
    testDb = null;
  });

  group('1. Weighted Taste Profile & Affinity Scorer', () {
    test('scores likes, >=80% completions, replays, search selections, and early-skip penalties accurately', () async {
      final now = DateTime(2026, 12, 5, 12, 0);

      const likedSong = Song(
        id: 't_like',
        title: 'Starboy',
        artist: 'The Weeknd',
        duration: 230,
        thumbnailUrl: '',
      );
      const completedRepeatSong = Song(
        id: 't_repeat',
        title: 'Midnight City',
        artist: 'M83',
        duration: 240,
        thumbnailUrl: '',
      );
      const searchSelectedSong = Song(
        id: 't_search',
        title: 'Instant Crush',
        artist: 'Daft Punk',
        duration: 300,
        thumbnailUrl: '',
      );
      const skippedSong = Song(
        id: 't_skip',
        title: 'Skipped Noise',
        artist: 'Skip Artist',
        duration: 200,
        thumbnailUrl: '',
      );

      await DatabaseService.toggleLike(likedSong, timestamp: now);
      // Two completed plays (>= 80%) on t_repeat -> +3.0 + 1.5 = +4.5
      await DatabaseService.recordTrackPlaybackSignal(
        song: completedRepeatSong,
        listenedSeconds: 210,
        trackDurationSeconds: 240,
        completed: true,
        sessionKey: 'rep_1',
        timestamp: now.subtract(const Duration(minutes: 10)),
      );
      await DatabaseService.recordTrackPlaybackSignal(
        song: completedRepeatSong,
        listenedSeconds: 200,
        trackDurationSeconds: 240,
        completed: true,
        sessionKey: 'rep_2',
        timestamp: now.subtract(const Duration(minutes: 5)),
      );
      // Search selection (+2.0) + 55% listen (+1.5) = +3.5
      await DatabaseService.recordSearchSelection(
        searchSelectedSong,
        timestamp: now.subtract(const Duration(minutes: 3)),
      );
      await DatabaseService.recordTrackPlaybackSignal(
        song: searchSelectedSong,
        listenedSeconds: 165,
        trackDurationSeconds: 300,
        sessionKey: 'srch_1',
        timestamp: now.subtract(const Duration(minutes: 2)),
      );
      // Early skip (< 20s / < 25%) -> -2.5 & artist cooldown
      await DatabaseService.recordTrackPlaybackSignal(
        song: skippedSong,
        listenedSeconds: 12,
        trackDurationSeconds: 200,
        isEarlySkip: true,
        sessionKey: 'skip_1',
        timestamp: now,
      );

      final profile = RecommendationService.computeTasteProfile(now: now);
      expect(profile.trackAffinities['t_like'], closeTo(5.0, 0.05));
      expect(profile.trackAffinities['t_repeat'], closeTo(4.5, 0.05));
      expect(profile.trackAffinities['t_search'], closeTo(3.5, 0.05));
      expect(profile.trackAffinities['t_skip'], closeTo(-2.5, 0.05));

      expect(profile.artistAffinities['skip artist']!, lessThan(0.0));
      expect(profile.skippedSongIds, contains('t_skip'));
      expect(profile.topArtists.first, equals('The Weeknd'));
      expect(profile.topArtists, isNot(contains('Skip Artist')));
      expect(profile.topSeedSongs.map((s) => s.id), isNot(contains('t_skip')));
    });

    test('applies 14-day exponential decay while keeping long-term liked artists anchored', () async {
      final now = DateTime(2026, 12, 5, 12, 0);

      expect(
        RecommendationService.recencyDecay(now, now),
        closeTo(1.0, 0.0001),
      );
      expect(
        RecommendationService.recencyDecay(
          now.subtract(const Duration(days: 14)),
          now,
        ),
        closeTo(0.5, 0.0001),
      );
      expect(
        RecommendationService.recencyDecay(
          now.subtract(const Duration(days: 28)),
          now,
        ),
        closeTo(0.25, 0.0001),
      );

      const oldPlayedSong = Song(
        id: 'old_play',
        title: 'Old Track',
        artist: 'Old Artist',
        duration: 200,
        thumbnailUrl: '',
      );
      const recentPlayedSong = Song(
        id: 'new_play',
        title: 'New Track',
        artist: 'New Artist',
        duration: 200,
        thumbnailUrl: '',
      );
      const oldLikedAnchor = Song(
        id: 'old_like',
        title: 'Timeless Classic',
        artist: 'Anchor Artist',
        duration: 220,
        thumbnailUrl: '',
      );

      await DatabaseService.recordTrackPlaybackSignal(
        song: oldPlayedSong,
        listenedSeconds: 180,
        trackDurationSeconds: 200,
        completed: true,
        sessionKey: 'old_1',
        timestamp: now.subtract(const Duration(days: 28)),
      );
      await DatabaseService.recordTrackPlaybackSignal(
        song: recentPlayedSong,
        listenedSeconds: 180,
        trackDurationSeconds: 200,
        completed: true,
        sessionKey: 'new_1',
        timestamp: now,
      );
      await DatabaseService.toggleLike(
        oldLikedAnchor,
        timestamp: now.subtract(const Duration(days: 42)),
      );

      final profile = RecommendationService.computeTasteProfile(now: now);
      // 28 days = 2 half-lives -> 3.0 * 0.25 = 0.75 vs recent 3.0
      expect(profile.trackAffinities['old_play'], closeTo(0.75, 0.05));
      expect(profile.trackAffinities['new_play'], closeTo(3.0, 0.05));
      // Long-term liked song keeps >= 2.0 anchor floor even at 42 days
      expect(profile.trackAffinities['old_like']!, greaterThanOrEqualTo(2.0));
      expect(profile.artistAffinities['anchor artist']!, greaterThanOrEqualTo(2.0));
      expect(
        profile.forgottenFavoriteSongs.map((s) => s.id),
        contains('old_like'),
      );
    });

    test('language gate blocks unselected language on <25% early skip but unlocks after >=50% play', () async {
      final now = DateTime(2026, 12, 5, 12, 0);
      await DatabaseService.setMusicLanguages(['English']);

      const skippedHindi = Song(
        id: 'hi_skip',
        title: 'Kesariya',
        artist: 'Arijit Singh',
        duration: 250,
        thumbnailUrl: '',
      );
      await DatabaseService.addToHistory(skippedHindi);
      await DatabaseService.recordTrackPlaybackSignal(
        song: skippedHindi,
        listenedSeconds: 10,
        trackDurationSeconds: 250,
        isEarlySkip: true,
        sessionKey: 'hi_s1',
        timestamp: now,
      );

      final nextCalledIds = <String>[];
      InnerTubeService.clientOverride = MockClient((request) async {
        if (request.url.path.contains('sw.js_data')) {
          return http.Response(")]}'\n[[[\"visitor_1\"]]]", 200);
        }
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (request.url.path.contains('next')) {
          nextCalledIds.add(body['videoId'] as String? ?? '');
          return _jsonRes(_watchNextJson(queueSongs: const [
            Song(id: 'hi_rel_bad', title: 'Tum Hi Ho', artist: 'Arijit Singh', thumbnailUrl: ''),
          ]));
        }
        if (request.url.path.contains('search')) {
          return _jsonRes(_searchJson(const [
            Song(id: 'en_base_1', title: 'Levitating', artist: 'Dua Lipa', thumbnailUrl: ''),
            Song(id: 'hi_bleed', title: 'Tum Hi Ho', artist: 'Arijit Singh', thumbnailUrl: ''),
          ]));
        }
        return _jsonRes({});
      });

      final gatedPicks = await RecommendationService.getPersonalizedQuickPicks(
        languages: ['English'],
        now: now,
      );
      expect(nextCalledIds, isNot(contains('hi_skip')));
      expect(gatedPicks.map((s) => s.id), contains('en_base_1'));
      expect(gatedPicks.map((s) => s.id), isNot(contains('hi_bleed')));

      // Now user plays a French song >= 50% (120s of 210s) -> earns French taste!
      const frenchEarned = Song(
        id: 'fr_earned',
        title: 'Dernière Danse',
        artist: 'Indila',
        duration: 210,
        thumbnailUrl: '',
      );
      await DatabaseService.recordTrackPlaybackSignal(
        song: frenchEarned,
        listenedSeconds: 120,
        trackDurationSeconds: 210,
        sessionKey: 'fr_p1',
        timestamp: now,
      );

      final earnedPicks = await RecommendationService.getPersonalizedQuickPicks(
        languages: ['English'],
        now: now,
      );
      expect(nextCalledIds, contains('fr_earned'));
      expect(earnedPicks.map((s) => s.id), contains('hi_rel_bad'));
    });
  });

  group('2. Multi-Cluster Quick Picks & Diversity', () {
    test('selects 3-4 distinct artist seeds and ranks multi-seed overlap, 72h novelty, and skip penalty', () async {
      final now = DateTime(2026, 12, 5, 12, 0);

      // Two songs by Artist A + one each by B, C, D -> seeds must pick 4 distinct artists (never 2 from A)
      final seedsInput = [
        const Song(id: 'a_1', title: 'Alpha 1', artist: 'Artist A', duration: 200, thumbnailUrl: ''),
        const Song(id: 'a_2', title: 'Alpha 2', artist: 'Artist A', duration: 200, thumbnailUrl: ''),
        const Song(id: 'b_1', title: 'Beta 1', artist: 'Artist B', duration: 200, thumbnailUrl: ''),
        const Song(id: 'c_1', title: 'Gamma 1', artist: 'Artist C', duration: 200, thumbnailUrl: ''),
        const Song(id: 'd_1', title: 'Delta 1', artist: 'Artist D', duration: 200, thumbnailUrl: ''),
        const Song(id: 'recent_played', title: 'Played Today', artist: 'Artist E', duration: 200, thumbnailUrl: ''),
        const Song(id: 'recent_skipped', title: 'Skipped Candidate', artist: 'Artist F', duration: 200, thumbnailUrl: ''),
      ];
      for (int i = 0; i < 5; i++) {
        await DatabaseService.recordTrackPlaybackSignal(
          song: seedsInput[i],
          listenedSeconds: 190,
          trackDurationSeconds: 200,
          completed: true,
          sessionKey: 'seed_$i',
          timestamp: now.subtract(Duration(minutes: i + 1)),
        );
      }
      await DatabaseService.recordTrackPlaybackSignal(
        song: seedsInput[5],
        listenedSeconds: 170,
        trackDurationSeconds: 200,
        completed: true,
        sessionKey: 'recent_play',
        timestamp: now.subtract(const Duration(hours: 2)),
      );
      await DatabaseService.recordTrackPlaybackSignal(
        song: seedsInput[6],
        listenedSeconds: 8,
        trackDurationSeconds: 200,
        isEarlySkip: true,
        sessionKey: 'recent_skip',
        timestamp: now.subtract(const Duration(hours: 1)),
      );

      final profile = RecommendationService.computeTasteProfile(now: now);
      final selectedSeeds = RecommendationService.selectDiverseTasteSeeds(
        tasteProfile: profile,
        maxSeeds: 4,
      );
      expect(selectedSeeds.length, equals(4));
      final seedArtists = selectedSeeds
          .map((s) => RecommendationService.primaryArtistKey(s.artist))
          .toSet();
      expect(seedArtists.length, equals(4));

      InnerTubeService.clientOverride = MockClient((request) async {
        if (request.url.path.contains('sw.js_data')) {
          return http.Response(")]}'\n[[[\"visitor_qp\"]]]", 200);
        }
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (request.url.path.contains('browse') &&
            body['browseId'] == 'MPTRt_seed_a1') {
          return _jsonRes(_relatedBrowseJson(const [
            Song(id: 'mptr_overlap', title: 'MPTR Related Hit', artist: 'MPTR Artist', thumbnailUrl: ''),
          ]));
        }
        if (request.url.path.contains('next')) {
          final vid = body['videoId'] as String? ?? '';
          if (vid == 'a_1' || vid == 'b_1') {
            return _jsonRes(_watchNextJson(
              relatedBrowseId: vid == 'a_1' ? 'MPTRt_seed_a1' : null,
              queueSongs: [
                const Song(id: 'recent_skipped', title: 'Skipped Candidate', artist: 'Artist F', thumbnailUrl: ''),
                const Song(id: 'recent_played', title: 'Played Today', artist: 'Artist E', thumbnailUrl: ''),
                const Song(id: 'multi_overlap', title: 'Golden Overlap', artist: 'Overlap Artist', thumbnailUrl: ''),
                Song(id: 'single_${vid}_1', title: 'Single 1 From $vid', artist: 'Unique ${vid}1', thumbnailUrl: ''),
                Song(id: 'single_${vid}_2', title: 'Single 2 From $vid', artist: 'Unique ${vid}2', thumbnailUrl: ''),
                Song(id: 'single_${vid}_3', title: 'Single 3 From $vid', artist: 'Unique ${vid}3', thumbnailUrl: ''),
              ],
            ));
          }
          return _jsonRes(_watchNextJson(queueSongs: List.generate(
            6,
            (i) => Song(
              id: 'single_${vid}_$i',
              title: 'Single $i From $vid',
              artist: 'Unique ${vid}_$i',
              thumbnailUrl: '',
            ),
          )));
        }
        if (request.url.path.contains('search')) {
          final query = (body['query'] as String? ?? '').replaceAll(' ', '_');
          return _jsonRes(_searchJson(List.generate(
            12,
            (i) => Song(
              id: 'eng_${query}_$i',
              title: 'English Hit $i',
              artist: 'Chart Artist $i',
              thumbnailUrl: '',
            ),
          )));
        }
        return _jsonRes({});
      });

      final picks = await RecommendationService.getPersonalizedQuickPicks(
        languages: ['English'],
        now: now,
      );
      final ids = picks.map((s) => s.id).toList();
      expect(ids, contains('multi_overlap'));
      // Overlap pick outranks unplayed single-seed, recently played, and skipped tracks
      final overlapIdx = ids.indexOf('multi_overlap');
      final freshSingleIdx = ids.indexOf('single_a_1_1');
      expect(freshSingleIdx, isNot(-1));
      expect(overlapIdx, lessThan(freshSingleIdx));
      final recentIdx = ids.indexOf('recent_played');
      if (recentIdx != -1) {
        expect(freshSingleIdx, lessThan(recentIdx));
      }
      final skipIdx = ids.indexOf('recent_skipped');
      if (skipIdx != -1) {
        expect(overlapIdx, lessThan(skipIdx));
      }
    });

    test('deduplicates slowed/reverb/remix variants across different uploaders', () {
      const original = Song(
        id: 'orig_1',
        title: 'Night Drive',
        artist: 'Synth Wave',
        thumbnailUrl: '',
      );
      const slowedCrossUploader = Song(
        id: 'slow_1',
        title: 'Night Drive Slowed & Reverb',
        artist: 'Lofi Edits Channel',
        thumbnailUrl: '',
      );
      const remixVariant = Song(
        id: 'rem_1',
        title: 'Night Drive (Club Remix)',
        artist: 'DJ Pulse',
        thumbnailUrl: '',
      );
      const other = Song(
        id: 'oth_1',
        title: 'Daylight Run',
        artist: 'Indie Star',
        thumbnailUrl: '',
      );

      final result = RecommendationService.diversifyAndCapQuickPicks(
        [original, slowedCrossUploader, remixVariant, other],
        maxPerArtist: 2,
      );
      expect(result.map((s) => s.id), equals(['orig_1', 'oth_1']));
    });
  });

  group('3. Personalized More For You Shelves & Instant Render', () {
    test('generates Because you listen to, Mixes & Forgotten Favorites, and Fresh in Language/Genre shelves', () async {
      final now = DateTime(2026, 12, 5, 12, 0);
      await DatabaseService.setMusicLanguages(['English']);

      // Recent #1 & #2 artists
      const weeknd = Song(
        id: 'wk_1',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        duration: 200,
        thumbnailUrl: '',
      );
      const daft = Song(
        id: 'dp_1',
        title: 'Get Lucky',
        artist: 'Daft Punk',
        duration: 240,
        thumbnailUrl: '',
      );
      await DatabaseService.recordTrackPlaybackSignal(
        song: weeknd,
        listenedSeconds: 190,
        trackDurationSeconds: 200,
        completed: true,
        sessionKey: 'wk_s1',
        timestamp: now.subtract(const Duration(hours: 3)),
      );
      await DatabaseService.recordTrackPlaybackSignal(
        song: weeknd,
        listenedSeconds: 190,
        trackDurationSeconds: 200,
        completed: true,
        sessionKey: 'wk_s2',
        timestamp: now.subtract(const Duration(hours: 2)),
      );
      await DatabaseService.recordTrackPlaybackSignal(
        song: daft,
        listenedSeconds: 220,
        trackDurationSeconds: 240,
        completed: true,
        sessionKey: 'dp_s1',
        timestamp: now.subtract(const Duration(hours: 1)),
      );

      // Forgotten favorite liked 21 days ago, never played recently
      const forgotten = Song(
        id: 'forg_1',
        title: 'Electric Feel',
        artist: 'MGMT',
        duration: 229,
        thumbnailUrl: '',
      );
      await DatabaseService.toggleLike(
        forgotten,
        timestamp: now.subtract(const Duration(days: 21)),
      );

      InnerTubeService.clientOverride = MockClient((request) async {
        if (request.url.path.contains('sw.js_data')) {
          return http.Response(")]}'\n[[[\"visitor_mfy\"]]]", 200);
        }
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (request.url.path.contains('next')) {
          final vid = body['videoId'] as String? ?? '';
          if (vid == 'wk_1') {
            return _jsonRes(_watchNextJson(queueSongs: const [
              Song(id: 'wk_rel_1', title: 'After Hours', artist: 'The Weeknd', thumbnailUrl: ''),
              Song(id: 'wk_rel_2', title: 'Moth To A Flame', artist: 'Swedish House Mafia', thumbnailUrl: ''),
            ]));
          }
          if (vid == 'dp_1') {
            return _jsonRes(_watchNextJson(queueSongs: const [
              Song(id: 'dp_rel_1', title: 'Midnight City', artist: 'M83', thumbnailUrl: ''),
            ]));
          }
          if (vid == 'forg_1') {
            return _jsonRes(_watchNextJson(queueSongs: const [
              Song(id: 'forg_sim_1', title: 'Walking On A Dream', artist: 'Empire of the Sun', thumbnailUrl: ''),
            ]));
          }
        }
        if (request.url.path.contains('search')) {
          final q = (body['query'] as String? ?? '').toLowerCase();
          if (q.contains('the weeknd')) {
            return _jsonRes(_searchJson(const [
              Song(id: 'wk_deep_1', title: 'Faith', artist: 'The Weeknd', thumbnailUrl: ''),
            ]));
          }
          if (q.contains('daft punk')) {
            return _jsonRes(_searchJson(const [
              Song(id: 'dp_deep_1', title: 'Voyager', artist: 'Daft Punk', thumbnailUrl: ''),
            ]));
          }
          return _jsonRes(_searchJson(const [
            Song(id: 'fresh_en_1', title: 'Midnight Neon', artist: 'Dua Lipa', thumbnailUrl: ''),
            // Bleed in English Fresh shelf must be blocked by language gate
            Song(id: 'fresh_hi_bleed', title: 'Kesariya (Hindi)', artist: 'Arijit Singh', thumbnailUrl: ''),
          ]));
        }
        return _jsonRes({});
      });

      final shelves = await RecommendationService.getMoreForYouShelves(
        languages: ['English'],
        now: now,
      );

      expect(shelves.length, inInclusiveRange(3, 4));
      final titles = shelves.map((s) => s.title).toList();
      expect(titles.any((t) => t == 'Because you listen to The Weeknd'), isTrue);
      expect(titles.any((t) => t == 'Mixes & Forgotten Favorites'), isTrue);
      expect(titles.any((t) => t.startsWith('Fresh in English')), isTrue);

      final forgottenShelf =
          shelves.firstWhere((s) => s.kind == 'forgotten_favorites');
      expect(
        forgottenShelf.songs.map((s) => s.id),
        containsAll(['forg_1', 'forg_sim_1']),
      );

      final freshShelf =
          shelves.firstWhere((s) => s.kind == 'fresh_language_genre');
      expect(freshShelf.songs.map((s) => s.id), contains('fresh_en_1'));
      expect(freshShelf.songs.map((s) => s.id), isNot(contains('fresh_hi_bleed')));

      // Bounded LRU cache check
      expect(
        RecommendationService.personalizedShelvesCacheLength,
        lessThanOrEqualTo(RecommendationService.maxPersonalizedShelvesCacheEntries),
      );
    });

    testWidgets('HomeScreen restores More For You personalized shelves atomically on frame 1 without overflow at 1.4x', (tester) async {
      final qp = List.generate(
        16,
        (i) => Song(
          id: 'qp_$i',
          title: 'Quick Track $i',
          artist: 'QP Artist $i',
          duration: 200,
          thumbnailUrl: '',
        ),
      );
      const browse = [
        BrowseMediaItem(
          id: 'pl_1',
          title: 'Top Hits',
          subtitle: 'Charts',
          thumbnailUrl: '',
          browseId: 'VL_pl1',
          type: 'playlist',
        ),
      ];
      const shelves = [
        PersonalizedShelf(
          id: 'because_weeknd',
          title: 'Because you listen to The Weeknd',
          subtitle: 'Related artists & deep cuts',
          kind: 'because_artist',
          songs: [
            Song(id: 'sh_1', title: 'After Hours', artist: 'The Weeknd', duration: 240, thumbnailUrl: ''),
          ],
        ),
        PersonalizedShelf(
          id: 'forgotten_favorites',
          title: 'Mixes & Forgotten Favorites',
          subtitle: 'Rediscover favorites & similar tracks',
          kind: 'forgotten_favorites',
          songs: [
            Song(id: 'sh_2', title: 'Electric Feel', artist: 'MGMT', duration: 220, thumbnailUrl: ''),
          ],
        ),
        PersonalizedShelf(
          id: 'fresh_english_pop',
          title: 'Fresh in English Pop',
          subtitle: 'Matched to your listening energy',
          kind: 'fresh_language_genre',
          songs: [
            Song(id: 'sh_3', title: 'Levitating', artist: 'Dua Lipa', duration: 203, thumbnailUrl: ''),
          ],
        ),
      ];

      await DatabaseService.saveCachedHomeFeed(
        'All:English',
        songs: qp,
        browseItems: browse,
        personalizedShelves: shelves,
        browseFallbackKey: 'lang:English',
      );

      final playback = _DummyPlaybackProvider();
      tester.view.physicalSize = const Size(360, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<PlaybackProvider>.value(value: playback),
            ChangeNotifierProvider(create: (_) => LibraryProvider()),
            ChangeNotifierProvider(create: (_) => SearchProvider()),
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
          ],
          child: const MediaQuery(
            data: MediaQueryData(
              size: Size(360, 1400),
              textScaler: TextScaler.linear(1.4),
              disableAnimations: true,
            ),
            child: MaterialApp(home: HomeScreen()),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      expect(find.text('More For You'), findsOneWidget);
      expect(find.text('Because you listen to The Weeknd'), findsOneWidget);
      expect(find.text('Mixes & Forgotten Favorites'), findsOneWidget);

      final homeScrollable = find.descendant(
        of: find.byKey(const ValueKey('home_content')),
        matching: find.byType(Scrollable),
      ).first;
      await tester.scrollUntilVisible(
        find.text('Fresh in English Pop'),
        220,
        scrollable: homeScrollable,
      );
      await tester.pump();
      expect(find.text('Fresh in English Pop'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('After Hours'),
        -220,
        scrollable: homeScrollable,
      );
      await tester.pump();
      await tester.tap(find.text('After Hours'));
      await tester.pump();
      expect(playback.lastPlayedSong?.id, equals('sh_1'));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 11));
    });
  });

  group('4. Autoplay Trajectory, 24h Dedup, 3-Track Spacing & Skip Re-seeding', () {
    test('buildAutoplayMix enforces >= 3-track spacing between same-artist tracks', () {
      const seed = Song(
        id: 'seed_a',
        title: 'Seed Track',
        artist: 'Artist A',
        thumbnailUrl: '',
      );
      final candidates = [
        const Song(id: 'a1', title: 'Track A1', artist: 'Artist A', thumbnailUrl: ''),
        const Song(id: 'a2', title: 'Track A2', artist: 'Artist A', thumbnailUrl: ''),
        const Song(id: 'b1', title: 'Track B1', artist: 'Artist B', thumbnailUrl: ''),
        const Song(id: 'b2', title: 'Track B2', artist: 'Artist B', thumbnailUrl: ''),
        const Song(id: 'c1', title: 'Track C1', artist: 'Artist C', thumbnailUrl: ''),
        const Song(id: 'c2', title: 'Track C2', artist: 'Artist C', thumbnailUrl: ''),
        const Song(id: 'd1', title: 'Track D1', artist: 'Artist D', thumbnailUrl: ''),
        const Song(id: 'd2', title: 'Track D2', artist: 'Artist D', thumbnailUrl: ''),
      ];

      final mix = RecommendationService.buildAutoplayMix(
        seedSong: seed,
        candidates: candidates,
        limit: 8,
      );

      expect(mix.length, equals(8));
      // Seed is at -1, so Artist A cannot appear until index >= 3 (3 tracks between seed and a1)
      final firstAIdx = mix.indexWhere((s) => s.artist == 'Artist A');
      expect(firstAIdx, greaterThanOrEqualTo(3));

      // Every repeated artist across the mix must have >= 3 intervening tracks (j - i >= 4)
      for (int i = 0; i < mix.length; i++) {
        for (int j = i + 1; j < mix.length; j++) {
          if (mix[i].artist == mix[j].artist) {
            expect(
              j - i,
              greaterThanOrEqualTo(4),
              reason: 'Artist ${mix[i].artist} repeated too soon at $i and $j',
            );
          }
        }
      }
    });

    test('getAutoplayRecommendations uses sliding session seeds + liked taste and excludes 24h played tracks', () async {
      final now = DateTime(2026, 12, 5, 12, 0);
      const playedRecently = Song(
        id: 'played_24h',
        title: 'Played 2 Hours Ago',
        artist: 'Artist Z',
        duration: 200,
        thumbnailUrl: '',
      );
      await DatabaseService.recordTrackPlaybackSignal(
        song: playedRecently,
        listenedSeconds: 190,
        trackDurationSeconds: 200,
        completed: true,
        sessionKey: 'recent_24h',
        timestamp: now.subtract(const Duration(hours: 2)),
      );
      await DatabaseService.toggleLike(
        const Song(
          id: 'liked_anchor',
          title: 'Liked Anchor',
          artist: 'Anchor Artist',
          duration: 200,
          thumbnailUrl: '',
        ),
        timestamp: now.subtract(const Duration(days: 5)),
      );

      final nextSeedIds = <String>[];
      InnerTubeService.clientOverride = MockClient((request) async {
        if (request.url.path.contains('sw.js_data')) {
          return http.Response(")]}'\n[[[\"visitor_ap\"]]]", 200);
        }
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (request.url.path.contains('next')) {
          final vid = body['videoId'] as String? ?? '';
          nextSeedIds.add(vid);
          return _jsonRes(_watchNextJson(queueSongs: [
            playedRecently,
            Song(id: 'rec_${vid}_1', title: 'Rec $vid 1', artist: 'Artist ${vid}1', thumbnailUrl: ''),
            Song(id: 'rec_${vid}_2', title: 'Rec $vid 2', artist: 'Artist ${vid}2', thumbnailUrl: ''),
          ]));
        }
        return _jsonRes({});
      });

      const s1 = Song(id: 'sess_1', title: 'Session 1', artist: 'Artist S1', thumbnailUrl: '');
      const s2 = Song(id: 'sess_2', title: 'Session 2', artist: 'Artist S2', thumbnailUrl: '');
      const s3 = Song(id: 'sess_3', title: 'Session 3', artist: 'Artist S3', thumbnailUrl: '');

      final mix = await RecommendationService.getAutoplayRecommendations(
        s3,
        sessionSeeds: const [s1, s2, s3],
        now: now,
      );

      expect(nextSeedIds, containsAll(['sess_3', 'sess_2', 'sess_1', 'liked_anchor']));
      expect(mix.map((s) => s.id), isNot(contains('played_24h')));
      expect(mix.map((s) => s.id), isNot(contains('sess_1')));
      expect(mix.map((s) => s.id), isNot(contains('sess_2')));
      expect(mix.map((s) => s.id), isNot(contains('sess_3')));
    });

    test('early skip (<20s) on autoplayed track records skip, drops stale autoplay, preserves Queued track, re-seeds from last completed track, and pre-warms next', () async {
      final tempFile = File('${Directory.systemTemp.path}/melody_skip_reseed.m4a');
      await tempFile.writeAsBytes(const [0, 1, 2, 3]);
      addTearDown(() async {
        if (await tempFile.exists()) await tempFile.delete();
      });

      final fakePlayer = _FakePlayer();
      final audio = MelodyAudioService.forTesting(player: fakePlayer);
      audio.init();
      addTearDown(() async {
        audio.dispose();
        await fakePlayer.closeStreams();
      });

      final s0 = Song(id: 's0', title: 'Completed Anchor', artist: 'Artist Anchor', duration: 200, thumbnailUrl: '', localUri: tempFile.path);
      final a1 = Song(id: 'a1', title: 'Bad Autoplay 1', artist: 'Artist Bad', duration: 200, thumbnailUrl: '', localUri: tempFile.path);
      final a2Stale = Song(id: 'a2_stale', title: 'Stale Autoplay 2', artist: 'Artist Bad2', duration: 200, thumbnailUrl: '', localUri: tempFile.path);
      final q1User = Song(id: 'q1_user', title: 'User Queued', artist: 'Artist Q', duration: 200, thumbnailUrl: '', localUri: tempFile.path);

      // Remote candidates returned when re-seeding from s0
      const freshB1 = Song(id: 'fresh_b1', title: 'Fresh Pick 1', artist: 'Artist B1', duration: 200, thumbnailUrl: '');
      const freshB2 = Song(id: 'fresh_b2', title: 'Fresh Pick 2', artist: 'Artist B2', duration: 200, thumbnailUrl: '');
      const freshB3 = Song(id: 'fresh_b3', title: 'Fresh Pick 3', artist: 'Artist B3', duration: 200, thumbnailUrl: '');

      final seenSeeds = <String>[];
      final seenExcludes = <Set<String>>[];
      audio.sessionAutoplayFetcherOverride = (
        seed, {
        sessionSeeds = const [],
        recentArtists = const [],
        excludeIds = const {},
        excludeNormalizedKeys = const {},
      }) async {
        seenSeeds.add(seed.id);
        seenExcludes.add(excludeIds);
        if (seed.id == 's0') {
          return const [freshB1, freshB2, freshB3];
        }
        return const [];
      };

      final prewarmedIds = <String>[];
      audio.prewarmHandlerOverride = (song) async {
        prewarmedIds.add(song.id);
      };

      // Setup: s0 was completed, now playing a1 (autoplayed), with q1 (Queued) + a2_stale ahead
      audio.seedQueueForTesting(
        [s0, a1, q1User, a2Stale],
        currentIndex: 1,
        autoplayQueuedIds: const {'a2_stale'},
        userQueuedIds: const {'q1_user'},
        lastCompletedTrack: s0,
        currentTrackWasAutoplay: true,
        sessionNonSkippedTracks: [s0, a1],
      );

      // Listen for 8 seconds (< 20s) then skip!
      fakePlayer.emitPosition(const Duration(seconds: 8));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await audio.playNext();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 1. Negative skip recorded for a1
      final skipSignals = DatabaseService.getTasteSignals()
          .where((e) => e.songId == 'a1' && e.isEarlySkip)
          .toList();
      expect(skipSignals, isNotEmpty);

      // 2. Re-seeded strictly from last completed track s0 (not skipped a1)
      expect(seenSeeds, equals(['s0']));
      expect(seenExcludes.first, containsAll(['a1', 'a2_stale']));

      // 3. Stale autoplay dropped, User Queued q1 preserved at current track, fresh_b1..b3 queued ahead
      expect(audio.currentSong?.id, equals('q1_user'));
      expect(audio.queue.map((s) => s.id), isNot(contains('a2_stale')));
      expect(
        audio.queue.map((s) => s.id),
        containsAllInOrder(['q1_user', 'fresh_b1', 'fresh_b2', 'fresh_b3']),
      );

      // 4. Pre-warmer triggered for the new queue[currentIndex + 1] (fresh_b1)
      expect(prewarmedIds, contains('fresh_b1'));
    });

    test('early skip (<20s) preserves unplayed Autoplay tracks and _autoplayQueuedIds on TimeoutException or empty re-seed, and queue jumps keep badges', () async {
      final tempFile = File('${Directory.systemTemp.path}/melody_skip_timeout.m4a');
      await tempFile.writeAsBytes(const [0, 1, 2, 3]);
      addTearDown(() async {
        if (await tempFile.exists()) await tempFile.delete();
      });

      final fakePlayer = _FakePlayer();
      final audio = MelodyAudioService.forTesting(player: fakePlayer);
      audio.init();
      addTearDown(() async {
        audio.dispose();
        await fakePlayer.closeStreams();
      });

      final s0 = Song(id: 'to_s0', title: 'Anchor', artist: 'Artist 0', duration: 200, thumbnailUrl: '', localUri: tempFile.path);
      final a1 = Song(id: 'to_a1', title: 'Auto 1', artist: 'Artist 1', duration: 200, thumbnailUrl: '', localUri: tempFile.path);
      final a2 = Song(id: 'to_a2', title: 'Auto 2', artist: 'Artist 2', duration: 200, thumbnailUrl: '', localUri: tempFile.path);
      final a3 = Song(id: 'to_a3', title: 'Auto 3', artist: 'Artist 3', duration: 200, thumbnailUrl: '', localUri: tempFile.path);
      final q1 = Song(id: 'to_q1', title: 'User Queued', artist: 'Artist Q', duration: 200, thumbnailUrl: '', localUri: tempFile.path);

      // Case 1: Only Autoplay tracks ahead; re-seed throws TimeoutException
      bool shouldThrowTimeout = true;
      audio.sessionAutoplayFetcherOverride = (
        seed, {
        sessionSeeds = const [],
        recentArtists = const [],
        excludeIds = const {},
        excludeNormalizedKeys = const {},
      }) async {
        if (shouldThrowTimeout) {
          throw TimeoutException('Simulated WatchNext timeout');
        }
        return const [];
      };

      audio.seedQueueForTesting(
        [s0, a1, a2, a3],
        currentIndex: 1,
        autoplayQueuedIds: const {'to_a2', 'to_a3'},
        lastCompletedTrack: s0,
        currentTrackWasAutoplay: true,
        sessionNonSkippedTracks: [s0, a1],
      );

      fakePlayer.emitPosition(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await audio.playNext();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Playback advances to to_a2, and remaining unplayed Autoplay track to_a3 stays queued with badge intact
      expect(audio.currentSong?.id, equals('to_a2'));
      expect(audio.queue.skip(audio.currentIndex + 1).map((s) => s.id), equals(['to_a3']));
      expect(audio.autoplayQueuedIdsForTesting, equals({'to_a3'}));
      expect(audio.isAutoplayQueued('to_a3'), isTrue);

      // Case 2: User-queued + Autoplay tracks ahead; re-seed returns empty []
      shouldThrowTimeout = false;
      audio.seedQueueForTesting(
        [s0, a1, q1, a2, a3],
        currentIndex: 1,
        autoplayQueuedIds: const {'to_a2', 'to_a3'},
        userQueuedIds: const {'to_q1'},
        lastCompletedTrack: s0,
        currentTrackWasAutoplay: true,
        sessionNonSkippedTracks: [s0, a1],
      );

      fakePlayer.emitPosition(const Duration(seconds: 4));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await audio.playNext();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(audio.currentSong?.id, equals('to_q1'));
      expect(audio.queue.skip(audio.currentIndex + 1).map((s) => s.id), equals(['to_a2', 'to_a3']));
      expect(audio.autoplayQueuedIdsForTesting, equals({'to_a2', 'to_a3'}));

      // Case 3: Jumping to an Autoplay track via playSong(contextQueue: audio.queue) preserves remaining Autoplay badges
      audio.seedQueueForTesting(
        [s0, a1, a2, a3],
        currentIndex: 0,
        autoplayQueuedIds: const {'to_a1', 'to_a2', 'to_a3'},
        lastCompletedTrack: s0,
      );
      await audio.playSong(a1, contextQueue: audio.queue, startIndex: 1);
      expect(audio.currentSong?.id, equals('to_a1'));
      expect(audio.autoplayQueuedIdsForTesting, equals({'to_a2', 'to_a3'}));
    });

    test('proactively replenishes autoplay to 3-5 tracks ahead when remaining <= 2', () async {
      final tempFile = File('${Directory.systemTemp.path}/melody_replenish.m4a');
      await tempFile.writeAsBytes(const [0, 1, 2, 3]);
      addTearDown(() async {
        if (await tempFile.exists()) await tempFile.delete();
      });

      final fakePlayer = _FakePlayer();
      final audio = MelodyAudioService.forTesting(player: fakePlayer);
      audio.init();
      addTearDown(() async {
        audio.dispose();
        await fakePlayer.closeStreams();
      });

      final s0 = Song(id: 'rep_s0', title: 'Track 0', artist: 'A0', duration: 200, thumbnailUrl: '', localUri: tempFile.path);
      final s1 = Song(id: 'rep_s1', title: 'Track 1', artist: 'A1', duration: 200, thumbnailUrl: '', localUri: tempFile.path);
      final s2 = Song(id: 'rep_s2', title: 'Track 2', artist: 'A2', duration: 200, thumbnailUrl: '', localUri: tempFile.path);

      int fetchCalls = 0;
      audio.sessionAutoplayFetcherOverride = (
        seed, {
        sessionSeeds = const [],
        recentArtists = const [],
        excludeIds = const {},
        excludeNormalizedKeys = const {},
      }) async {
        fetchCalls++;
        return List.generate(
          8,
          (i) => Song(
            id: 'auto_${fetchCalls}_$i',
            title: 'Auto $i',
            artist: 'Auto Artist $i',
            duration: 200,
            thumbnailUrl: '',
            localUri: tempFile.path,
          ),
        );
      };

      // Queue has [s0, s1, s2]: playing s0 leaves 2 remaining -> triggers replenishment to 5 ahead
      audio.seedQueueForTesting([s0, s1, s2]);
      await audio.handleTrackEndedForTesting(); // advances to s1 (1 remaining <= 2)
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(fetchCalls, greaterThanOrEqualTo(1));
      final upcomingAutoplay = audio.queue
          .skip(audio.currentIndex + 1)
          .where((s) => audio.isAutoplayQueued(s.id))
          .length;
      expect(upcomingAutoplay, inInclusiveRange(3, 5));
    });

    test('SharedPreferences fallback persists taste signals when SQLite is null and caches obey LRU caps', () async {
      DatabaseService.setDatabaseForTesting(null);
      SharedPreferences.setMockInitialValues({});
      await DatabaseService.init();

      const s = Song(
        id: 'sp_fallback_1',
        title: 'Fallback Song',
        artist: 'Fallback Artist',
        duration: 180,
        thumbnailUrl: '',
      );
      await DatabaseService.recordSearchSelection(s);
      await DatabaseService.recordTrackPlaybackSignal(
        song: s,
        listenedSeconds: 160,
        trackDurationSeconds: 180,
        completed: true,
        sessionKey: 'sp_1',
      );
      final signals = DatabaseService.getTasteSignals();
      expect(signals.length, equals(2));
      final profile = RecommendationService.getUserTasteProfile();
      expect(profile.trackAffinities['sp_fallback_1'], closeTo(5.0, 0.05));

      InnerTubeService.clientOverride = MockClient((request) async {
        if (request.url.path.contains('sw.js_data')) {
          return http.Response(")]}'\n[[[\"v\"]]]", 200);
        }
        if (request.url.path.contains('next')) {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final vid = body['videoId'] as String? ?? 'x';
          return _jsonRes(_watchNextJson(queueSongs: List.generate(
            6,
            (j) => Song(
              id: 'rel_cap_${vid}_$j',
              title: 'Related $vid $j',
              artist: 'Rel Artist ${vid}_$j',
              thumbnailUrl: '',
            ),
          )));
        }
        return _jsonRes({});
      });
      for (int i = 0; i < RecommendationService.maxRelatedTracksCacheEntries + 6; i++) {
        await RecommendationService.getRelatedTracksForRecentSong(
          Song(id: 'seed_cap_$i', title: 'Seed $i', artist: 'Artist $i', thumbnailUrl: ''),
        );
      }
      expect(
        RecommendationService.relatedTracksCacheLength,
        lessThanOrEqualTo(RecommendationService.maxRelatedTracksCacheEntries),
      );
      RecommendationService.clearCache();
      expect(RecommendationService.relatedTracksCacheLength, equals(0));
      expect(RecommendationService.personalizedShelvesCacheLength, equals(0));
    });
  });
}
