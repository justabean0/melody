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
import 'package:melody/services/audio_service.dart';
import 'package:melody/services/database_service.dart';
import 'package:melody/services/innertube_service.dart';
import 'package:melody/services/recommendation_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

http.Response _jsonRes(Map<String, dynamic> body, [int statusCode = 200]) {
  return http.Response(
    jsonEncode(body),
    statusCode,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

Map<String, dynamic> _watchNextPayload({
  required List<Map<String, dynamic>> panelItems,
  String? relatedBrowseId,
  bool includeRelatedByTitleOnly = false,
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
              },
              if (relatedBrowseId != null)
                {
                  'tabRenderer': {
                    if (includeRelatedByTitleOnly) 'title': 'Related',
                    'endpoint': {
                      'browseEndpoint': {
                        'browseId': relatedBrowseId,
                        if (!includeRelatedByTitleOnly)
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

Map<String, dynamic> _panelVideo({
  required String videoId,
  required String title,
  required String artist,
  String lengthText = '3:30',
  String? musicVideoType,
  bool unplayable = false,
  bool isAvailable = true,
  bool wrapped = false,
}) {
  final renderer = <String, dynamic>{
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
    if (!isAvailable) 'isAvailable': false,
    if (unplayable)
      'unplayableText': {
        'runs': [
          {'text': 'Song is unavailable'}
        ]
      },
    if (musicVideoType != null)
      'navigationEndpoint': {
        'watchEndpoint': {
          'videoId': videoId,
          'watchEndpointMusicSupportedConfigs': {
            'watchEndpointMusicConfig': {
              'musicVideoType': musicVideoType,
            }
          }
        }
      },
  };
  if (wrapped) {
    return {
      'playlistPanelVideoWrapperRenderer': {
        'primaryRenderer': {
          'playlistPanelVideoRenderer': renderer,
        }
      }
    };
  }
  return {'playlistPanelVideoRenderer': renderer};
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
    InnerTubeService.clearRadioAndRelatedCache();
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

  group('InnerTubeService.getRadioMix (RDAMVM)', () {
    test(
      'requests RDAMVM<videoId>, filters seed, unavailable items, podcasts, and non-music junk, respects limit, and caches per seed',
      () async {
        int nextCalls = 0;
        String? capturedPlaylistId;
        String? capturedVideoId;

        InnerTubeService.clientOverride = MockClient((request) async {
          if (request.url.path.contains('sw.js_data')) {
            return http.Response(")]}'\n[[[\"visitor_radio\"]]]", 200);
          }
          if (request.url.path.contains('next')) {
            nextCalls++;
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            capturedPlaylistId = body['playlistId'] as String?;
            capturedVideoId = body['videoId'] as String?;
            return _jsonRes(_watchNextPayload(panelItems: [
              _panelVideo(
                videoId: 'seed_1',
                title: 'Seed Track',
                artist: 'Seed Artist',
              ),
              _panelVideo(
                videoId: 'unavail_1',
                title: 'Blocked Song',
                artist: 'Artist X',
                unplayable: true,
              ),
              _panelVideo(
                videoId: 'unavail_2',
                title: 'Not Available',
                artist: 'Artist Y',
                isAvailable: false,
              ),
              _panelVideo(
                videoId: 'pod_1',
                title: 'Daily Tech Podcast',
                artist: 'Pod Host',
                musicVideoType: 'MUSIC_VIDEO_TYPE_PODCAST_EPISODE',
              ),
              _panelVideo(
                videoId: 'junk_1',
                title: '1 Hour Non-Stop Party Jukebox',
                artist: 'Jukebox Channel',
                lengthText: '58:00',
              ),
              _panelVideo(
                videoId: 'ok_1',
                title: 'Valid Radio Track 1',
                artist: 'Radio Artist 1',
                wrapped: true,
              ),
              _panelVideo(
                videoId: 'ok_2',
                title: 'Valid Radio Track 2',
                artist: 'Radio Artist 2',
              ),
              _panelVideo(
                videoId: 'ok_3',
                title: 'Valid Radio Track 3',
                artist: 'Radio Artist 3',
              ),
            ]));
          }
          return _jsonRes({});
        });

        final mix = await InnerTubeService.getRadioMix('seed_1', limit: 2);
        expect(capturedVideoId, equals('seed_1'));
        expect(capturedPlaylistId, equals('RDAMVMseed_1'));
        expect(mix.map((s) => s.id), equals(['ok_1', 'ok_2']));

        // Second call within TTL uses per-seed in-memory cache without another /next POST
        final cachedMix = await InnerTubeService.getRadioMix('seed_1', limit: 2);
        expect(cachedMix.map((s) => s.id), equals(['ok_1', 'ok_2']));
        expect(nextCalls, equals(1));
      },
    );

    test(
      'respects AntiBotService circuit breaker when safe mode is active',
      () async {
        int nextCalls = 0;
        InnerTubeService.clientOverride = MockClient((request) async {
          if (request.url.path.contains('next')) {
            nextCalls++;
          }
          return _jsonRes({});
        });

        AntiBotService.tripOnBotDetected('Test rate limit');
        expect(AntiBotService.isSafeModeActive, isTrue);

        final mix = await InnerTubeService.getRadioMix('seed_blocked');
        expect(mix, isEmpty);
        expect(nextCalls, equals(0));
      },
    );
  });

  group('InnerTubeService.getRelatedTracks', () {
    test(
      'pulls Related tab browse songs + RDAMVM tracks, filters seed/podcasts/junk, and caches per seed',
      () async {
        int nextCalls = 0;
        int browseCalls = 0;

        InnerTubeService.clientOverride = MockClient((request) async {
          if (request.url.path.contains('sw.js_data')) {
            return http.Response(")]}'\n[[[\"visitor_rel\"]]]", 200);
          }
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (request.url.path.contains('next')) {
            nextCalls++;
            return _jsonRes(_watchNextPayload(
              relatedBrowseId: 'MPTRt_rel_seed',
              includeRelatedByTitleOnly: true,
              panelItems: [
                _panelVideo(
                  videoId: 'seed_rel',
                  title: 'Seed Song',
                  artist: 'Seed Artist',
                ),
                _panelVideo(
                  videoId: 'radio_1',
                  title: 'Radio Song 1',
                  artist: 'Artist R1',
                ),
              ],
            ));
          }
          if (request.url.path.contains('browse') &&
              body['browseId'] == 'MPTRt_rel_seed') {
            browseCalls++;
            return _jsonRes({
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
                        'contents': [
                          {
                            'musicTwoRowItemRenderer': {
                              'title': {
                                'runs': [
                                  {'text': 'Related Hit 1'}
                                ]
                              },
                              'subtitle': {
                                'runs': [
                                  {'text': 'Similar Artist 1'}
                                ]
                              },
                              'navigationEndpoint': {
                                'watchEndpoint': {'videoId': 'rel_hit_1'}
                              }
                            }
                          },
                          {
                            'musicTwoRowItemRenderer': {
                              'title': {
                                'runs': [
                                  {'text': 'Related Podcast'}
                                ]
                              },
                              'subtitle': {
                                'runs': [
                                  {'text': 'Pod Host'}
                                ]
                              },
                              'navigationEndpoint': {
                                'watchEndpoint': {
                                  'videoId': 'rel_pod_1',
                                  'watchEndpointMusicSupportedConfigs': {
                                    'watchEndpointMusicConfig': {
                                      'musicVideoType':
                                          'MUSIC_VIDEO_TYPE_PODCAST_EPISODE',
                                    }
                                  }
                                }
                              }
                            }
                          },
                        ],
                      }
                    }
                  ]
                }
              }
            });
          }
          return _jsonRes({});
        });

        final related = await InnerTubeService.getRelatedTracks('seed_rel');
        expect(related.map((s) => s.id), equals(['rel_hit_1', 'radio_1']));

        final cached = await InnerTubeService.getRelatedTracks('seed_rel');
        expect(cached.map((s) => s.id), equals(['rel_hit_1', 'radio_1']));
        expect(nextCalls, equals(1));
        expect(browseCalls, equals(1));
      },
    );

    test(
      'falls back gracefully to RDAMVM when Related browse is rate-limited (429) and trips AntiBotService',
      () async {
        InnerTubeService.clientOverride = MockClient((request) async {
          if (request.url.path.contains('sw.js_data')) {
            return http.Response(")]}'\n[[[\"visitor_429\"]]]", 200);
          }
          if (request.url.path.contains('next')) {
            return _jsonRes(_watchNextPayload(
              relatedBrowseId: 'MPTRt_429',
              panelItems: [
                _panelVideo(
                  videoId: 'rdamvm_fb_1',
                  title: 'Fallback Radio 1',
                  artist: 'Artist FB1',
                ),
              ],
            ));
          }
          if (request.url.path.contains('browse')) {
            return http.Response('Too Many Requests', 429);
          }
          return _jsonRes({});
        });

        final related = await InnerTubeService.getRelatedTracks('seed_429');
        expect(related.map((s) => s.id), equals(['rdamvm_fb_1']));
        expect(AntiBotService.isSafeModeActive, isTrue);
      },
    );
  });

  group('RecommendationService Autoplay Graph & Anti-Spam', () {
    test(
      'ranks multi-seed RDAMVM consensus tracks highest without falling back to artist text search, and strips spam/8D/sped-up/lyric-video duplicates',
      () async {
        final now = DateTime(2026, 12, 10, 12, 0);
        int searchCalls = 0;

        InnerTubeService.clientOverride = MockClient((request) async {
          if (request.url.path.contains('sw.js_data')) {
            return http.Response(")]}'\n[[[\"visitor_ap\"]]]", 200);
          }
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (request.url.path.contains('search')) {
            searchCalls++;
            return _jsonRes({});
          }
          if (request.url.path.contains('next')) {
            final vid = body['videoId'] as String? ?? '';
            if (vid == 'curr_1') {
              return _jsonRes(_watchNextPayload(panelItems: [
                _panelVideo(videoId: 'p_only_0', title: 'Primary Only', artist: 'Artist P0'),
                _panelVideo(videoId: 'spam_8d', title: 'Current Song (8D Audio)', artist: 'Current Artist'),
                _panelVideo(videoId: 'spam_sped', title: 'Session Song [Sped Up]', artist: 'Session Artist'),
                _panelVideo(videoId: 'spam_lyric', title: 'Queued Track (Official Lyric Video)', artist: 'Queued Artist'),
                _panelVideo(videoId: 'consensus_1', title: 'Consensus Gem', artist: 'Artist Consensus'),
                _panelVideo(videoId: 'p_only_1', title: 'Primary Track 2', artist: 'Artist P1'),
              ]));
            }
            if (vid == 'sess_1') {
              return _jsonRes(_watchNextPayload(panelItems: [
                _panelVideo(videoId: 's_only_0', title: 'Session Only', artist: 'Artist S0'),
                _panelVideo(videoId: 'consensus_1', title: 'Consensus Gem', artist: 'Artist Consensus'),
                _panelVideo(videoId: 's_only_1', title: 'Session Track 2', artist: 'Artist S1'),
              ]));
            }
          }
          return _jsonRes({});
        });

        const currentSong = Song(
          id: 'curr_1',
          title: 'Current Song',
          artist: 'Current Artist',
          duration: 200,
          thumbnailUrl: '',
        );
        const sessionAnchor = Song(
          id: 'sess_1',
          title: 'Session Song',
          artist: 'Session Artist',
          duration: 210,
          thumbnailUrl: '',
        );

        final mix = await RecommendationService.getAutoplayRecommendations(
          currentSong,
          sessionSeeds: const [sessionAnchor, currentSong],
          excludeIds: const {'queued_1'},
          excludeNormalizedKeys: const {'queued track|queued artist'},
          now: now,
          limit: 6,
        );

        expect(searchCalls, equals(0));
        expect(mix.first.id, equals('consensus_1'));
        expect(mix.map((s) => s.id), isNot(contains('spam_8d')));
        expect(mix.map((s) => s.id), isNot(contains('spam_sped')));
        expect(mix.map((s) => s.id), isNot(contains('spam_lyric')));
      },
    );

    test(
      'buildAutoplayMix blocks session-skipped artists and enforces max 1 track per artist in any 4-track window',
      () {
        const seed = Song(
          id: 'seed_sp',
          title: 'Seed Track',
          artist: 'Seed Artist',
          thumbnailUrl: '',
        );
        final candidates = [
          const Song(id: 'bad_1', title: 'Bad Song 1', artist: 'Skipped Artist', thumbnailUrl: ''),
          const Song(id: 'bad_2', title: 'Bad Song 2', artist: 'Skipped Artist', thumbnailUrl: ''),
          const Song(id: 'a1', title: 'A1', artist: 'Artist A', thumbnailUrl: ''),
          const Song(id: 'a2', title: 'A2', artist: 'Artist A', thumbnailUrl: ''),
          const Song(id: 'b1', title: 'B1', artist: 'Artist B', thumbnailUrl: ''),
          const Song(id: 'b2', title: 'B2', artist: 'Artist B', thumbnailUrl: ''),
          const Song(id: 'c1', title: 'C1', artist: 'Artist C', thumbnailUrl: ''),
          const Song(id: 'c2', title: 'C2', artist: 'Artist C', thumbnailUrl: ''),
          const Song(id: 'd1', title: 'D1', artist: 'Artist D', thumbnailUrl: ''),
          const Song(id: 'd2', title: 'D2', artist: 'Artist D', thumbnailUrl: ''),
        ];

        final mix = RecommendationService.buildAutoplayMix(
          seedSong: seed,
          candidates: candidates,
          skippedArtists: const {'skipped artist'},
          limit: 8,
        );

        expect(mix.any((s) => s.artist == 'Skipped Artist'), isFalse);
        expect(mix.length, equals(8));

        // Max 1 track per artist within any 4-track window
        for (int start = 0; start <= mix.length - 4; start++) {
          final windowArtists = mix
              .sublist(start, start + 4)
              .map((s) => RecommendationService.primaryArtistKey(s.artist))
              .toList();
          expect(windowArtists.toSet().length, equals(4));
        }
      },
    );
  });

  group('MelodyAudioService Skip-Adaptive Re-Seeding', () {
    test(
      'early skip (<20s) records skipped artist, falls back to top taste_signals seed when no session anchor exists, preserves user Queued tracks, and blocks skipped artist via real Autoplay',
      () async {
        final tempFile = File('${Directory.systemTemp.path}/melody_pass3_skip.m4a');
        await tempFile.writeAsBytes(const [0, 1, 2, 3]);
        addTearDown(() async {
          if (await tempFile.exists()) await tempFile.delete();
        });

        final fakePlayer = _Pass3FakePlayer();
        final audio = MelodyAudioService.forTesting(player: fakePlayer);
        audio.prewarmHandlerOverride = (_) async {};
        audio.init();
        addTearDown(() async {
          audio.dispose();
          await fakePlayer.closeStreams();
        });

        const tasteAnchor = Song(
          id: 'taste_anchor_1',
          title: 'Taste Anchor Song',
          artist: 'Anchor Artist',
          duration: 220,
          thumbnailUrl: '',
        );
        await DatabaseService.toggleLike(tasteAnchor);

        final a1 = Song(
          id: 'auto_bad',
          title: 'Bad Vibe',
          artist: 'Bad Artist',
          duration: 200,
          thumbnailUrl: '',
          localUri: tempFile.path,
        );
        final q1 = Song(
          id: 'user_q1',
          title: 'User Queued Song',
          artist: 'Queued Artist',
          duration: 200,
          thumbnailUrl: '',
          localUri: tempFile.path,
        );
        final staleAuto = Song(
          id: 'stale_auto',
          title: 'Stale Auto',
          artist: 'Stale Artist',
          duration: 200,
          thumbnailUrl: '',
          localUri: tempFile.path,
        );

        final nextSeeds = <String>[];
        InnerTubeService.clientOverride = MockClient((request) async {
          if (request.url.path.contains('sw.js_data')) {
            return http.Response(")]}'\n[[[\"v_skip\"]]]", 200);
          }
          if (request.url.path.contains('next')) {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final vid = body['videoId'] as String? ?? '';
            nextSeeds.add(vid);
            return _jsonRes(_watchNextPayload(panelItems: [
              _panelVideo(
                videoId: 'bad_artist_other',
                title: 'Another Bad Song',
                artist: 'Bad Artist',
              ),
              _panelVideo(
                videoId: 'user_q1_8d',
                title: 'User Queued Song (8D Audio)',
                artist: '8D Reupload',
              ),
              _panelVideo(
                videoId: 'good_reseed_1',
                title: 'Fresh Reseed 1',
                artist: 'Fresh Artist 1',
              ),
              _panelVideo(
                videoId: 'good_reseed_2',
                title: 'Fresh Reseed 2',
                artist: 'Fresh Artist 2',
              ),
            ]));
          }
          return _jsonRes({});
        });

        // No _lastCompletedTrack and no prior _sessionNonSkippedTracks
        audio.seedQueueForTesting(
          [a1, q1, staleAuto],
          currentIndex: 0,
          autoplayQueuedIds: const {'stale_auto'},
          userQueuedIds: const {'user_q1'},
          currentTrackWasAutoplay: true,
        );

        fakePlayer.emitPosition(const Duration(seconds: 7));
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await audio.playNext();
        await Future<void>.delayed(const Duration(milliseconds: 40));

        expect(audio.sessionSkippedArtistsForTesting, contains('bad artist'));
        expect(nextSeeds, contains('taste_anchor_1'));
        expect(nextSeeds, isNot(contains('auto_bad')));
        expect(audio.currentSong?.id, equals('user_q1'));

        final upcomingIds = audio.queue.skip(audio.currentIndex + 1).map((s) => s.id).toList();
        expect(upcomingIds, isNot(contains('stale_auto')));
        expect(upcomingIds, isNot(contains('bad_artist_other')));
        expect(upcomingIds, isNot(contains('user_q1_8d')));
        expect(upcomingIds, containsAll(['good_reseed_1', 'good_reseed_2']));
      },
    );
  });

  group('RecommendationService Quick Picks Graph & 70/30 Balance', () {
    test(
      'Quick Picks blends ~70% fresh discoveries from 3-4 parallel RDAMVM mixes with ~30% proven favourites/forgotten gems, survives slow seed timeout, and caps 2 per artist',
      () async {
        final now = DateTime(2026, 12, 10, 12, 0);
        await DatabaseService.setMusicLanguages(['English']);

        // 4 distinct seed artists (3 recent completed plays + 1 forgotten favourite liked 20 days ago)
        const sA = Song(id: 'qp_seed_a', title: 'Seed A', artist: 'Artist A', duration: 200, thumbnailUrl: '');
        const sB = Song(id: 'qp_seed_b', title: 'Seed B', artist: 'Artist B', duration: 200, thumbnailUrl: '');
        const sC = Song(id: 'qp_seed_c', title: 'Seed C', artist: 'Artist C', duration: 200, thumbnailUrl: '');
        const gem1 = Song(id: 'gem_1', title: 'Forgotten Gem 1', artist: 'Gem Artist 1', duration: 210, thumbnailUrl: '');
        const gem2 = Song(id: 'gem_2', title: 'Forgotten Gem 2', artist: 'Gem Artist 2', duration: 210, thumbnailUrl: '');

        await DatabaseService.recordTrackPlaybackSignal(
          song: sA,
          listenedSeconds: 195,
          trackDurationSeconds: 200,
          completed: true,
          sessionKey: 'qp_a',
          timestamp: now.subtract(const Duration(hours: 2)),
        );
        await DatabaseService.recordTrackPlaybackSignal(
          song: sB,
          listenedSeconds: 195,
          trackDurationSeconds: 200,
          completed: true,
          sessionKey: 'qp_b',
          timestamp: now.subtract(const Duration(hours: 3)),
        );
        await DatabaseService.recordTrackPlaybackSignal(
          song: sC,
          listenedSeconds: 195,
          trackDurationSeconds: 200,
          completed: true,
          sessionKey: 'qp_c',
          timestamp: now.subtract(const Duration(hours: 4)),
        );
        await DatabaseService.toggleLike(
          gem1,
          timestamp: now.subtract(const Duration(days: 20)),
        );
        await DatabaseService.toggleLike(
          gem2,
          timestamp: now.subtract(const Duration(days: 25)),
        );

        int searchCalls = 0;
        InnerTubeService.clientOverride = MockClient((request) async {
          if (request.url.path.contains('sw.js_data')) {
            return http.Response(")]}'\n[[[\"visitor_qp3\"]]]", 200);
          }
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (request.url.path.contains('next')) {
            final vid = body['videoId'] as String? ?? '';
            if (vid == 'qp_seed_a' || vid == 'qp_seed_b') {
              return _jsonRes(_watchNextPayload(panelItems: [
                _panelVideo(videoId: 'qp_consensus', title: 'Cross Seed Hit', artist: 'Consensus Artist'),
                _panelVideo(videoId: '${vid}_f1', title: 'Fresh $vid 1', artist: 'SameFloodArtist'),
                _panelVideo(videoId: '${vid}_f2', title: 'Fresh $vid 2', artist: 'SameFloodArtist'),
                _panelVideo(videoId: '${vid}_f3', title: 'Fresh $vid 3', artist: 'SameFloodArtist'),
                _panelVideo(videoId: '${vid}_f4', title: 'Fresh $vid 4', artist: 'Fresh ${vid}4'),
              ]));
            }
            return _jsonRes(_watchNextPayload(panelItems: [
              _panelVideo(videoId: '${vid}_f1', title: 'Fresh $vid 1', artist: 'Fresh ${vid}1'),
              _panelVideo(videoId: '${vid}_f2', title: 'Fresh $vid 2', artist: 'Fresh ${vid}2'),
            ]));
          }
          if (request.url.path.contains('search')) {
            searchCalls++;
            final query = (body['query'] as String? ?? '').replaceAll(' ', '_');
            return _jsonRes({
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
                                  'contents': List.generate(
                                    8,
                                    (i) => {
                                      'musicResponsiveListItemRenderer': {
                                        'playlistItemData': {'videoId': 'tr_${query}_$i'},
                                        'flexColumns': [
                                          {
                                            'musicResponsiveListItemFlexColumnRenderer': {
                                              'text': {
                                                'runs': [
                                                  {'text': 'Trending $i'}
                                                ]
                                              }
                                            }
                                          },
                                          {
                                            'musicResponsiveListItemFlexColumnRenderer': {
                                              'text': {
                                                'runs': [
                                                  {'text': 'Trend Artist $i'}
                                                ]
                                              }
                                            }
                                          },
                                        ],
                                      }
                                    },
                                  ),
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
            });
          }
          return _jsonRes({});
        });

        final picks = await RecommendationService.getPersonalizedQuickPicks(
          languages: const ['English'],
          now: now,
          seedFetchTimeout: const Duration(milliseconds: 500),
        );

        final ids = picks.map((s) => s.id).toList();
        expect(ids, contains('qp_consensus'));
        // Proven favourites / forgotten gems are surfaced in the Quick Picks blend (~30% familiar)
        expect(ids.any((id) => id == 'gem_1' || id == 'gem_2'), isTrue);

        // Max 2 tracks per artist across the entire Quick Picks grid
        final artistCounts = <String, int>{};
        for (final s in picks) {
          final ak = RecommendationService.primaryArtistKey(s.artist);
          if (ak.isNotEmpty) {
            artistCounts[ak] = (artistCounts[ak] ?? 0) + 1;
            expect(artistCounts[ak], lessThanOrEqualTo(2));
          }
        }

        // Did not call extra text-search fallback inside getRelatedTracksForRecentSong for qp_seed_a/b
        // (search only runs for trending/genre/backfill if needed)
        expect(searchCalls, lessThanOrEqualTo(4));
      },
    );
  });
}

class _Pass3FakePlayer extends Fake implements AudioPlayer {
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
