import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart';
import 'package:melody/models/search_result.dart';
import 'package:melody/models/song.dart';
import 'package:melody/providers/search_provider.dart';
import 'package:melody/services/anti_bot_service.dart';
import 'package:melody/services/audio_service.dart';
import 'package:melody/services/database_service.dart';
import 'package:melody/services/download_service.dart';
import 'package:melody/services/innertube_service.dart';
import 'package:melody/services/local_audio_service.dart';
import 'package:melody/services/native_extractor_service.dart';
import 'package:melody/services/stream_resolver_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakePlayer extends Fake implements AudioPlayer {
  final _stateController = StreamController<PlayerState>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();
  final _bufferedController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration?>.broadcast();

  Duration _position = Duration.zero;
  ProcessingState _processingState = ProcessingState.idle;
  bool _playing = false;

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
  Future<void> seek(Duration? position, {int? index}) async {}
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Future<void> setSkipSilenceEnabled(bool skipSilenceEnabled) async {}
  @override
  Future<void> dispose() async => closeStreams();
}

Map<String, dynamic> _richSearchResponse(String songId, String title) {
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
                        'contents': [
                          {
                            'musicResponsiveListItemRenderer': {
                              'playlistItemData': {'videoId': songId},
                              'flexColumns': [
                                {
                                  'musicResponsiveListItemFlexColumnRenderer': {
                                    'text': {
                                      'runs': [
                                        {'text': title}
                                      ]
                                    }
                                  }
                                },
                                {
                                  'musicResponsiveListItemFlexColumnRenderer': {
                                    'text': {
                                      'runs': [
                                        {'text': 'Song'},
                                        {'text': ' • '},
                                        {'text': 'Arijit Singh'},
                                        {'text': ' • '},
                                        {'text': '4:20'},
                                      ]
                                    }
                                  }
                                },
                              ],
                              'thumbnail': {
                                'musicThumbnailRenderer': {
                                  'thumbnail': {
                                    'thumbnails': [
                                      {'url': 'https://i.ytimg.com/vi/$songId/hqdefault.jpg'}
                                    ]
                                  }
                                }
                              },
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
    StreamResolverService.resetInstancesForTesting();
    StreamResolverService.clientOverride = null;
    InnerTubeService.clientOverride = null;
    InnerTubeService.visitorData = 'test_visitor';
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
    StreamResolverService.clientOverride = null;
    StreamResolverService.clearCache();
    StreamResolverService.resetInstancesForTesting();
    InnerTubeService.clientOverride = null;
    InnerTubeService.visitorData = null;
    NativeExtractorService.testResolver = null;
    NativeExtractorService.testQualityResolver = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel(LocalAudioService.channelName),
      null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.melody.music/playback'),
      null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.ryanheise.audio_session'),
      null,
    );
    LocalAudioService().reset();
    DownloadService().reset();
    DatabaseService.setDatabaseForTesting(null);
    DatabaseService.setPrefsForTesting(null);
    await memoryDb?.close();
    memoryDb = null;
  });

  group('Bug 1: Notification & Local Downloaded Track Artwork Integrity', () {
    test(
      'Melody download never leaks shared folder albumArtUri and resolves its own cached thumbnail',
      () async {
        // Two Melody downloads share Music/Melody/ and MediaStore returned the same colliding album_id=99
        await DatabaseService.saveDownloadedTrackRecord(
          songId: 'apna_id',
          contentUri: 'content://media/external/audio/media/201',
          displayName: 'Apna Bana Le - Arijit Singh.m4a',
          title: 'Apna Bana Le',
          artist: 'Arijit Singh',
          thumbnailUrl: 'https://i.ytimg.com/vi/apna_id/hqdefault.jpg',
          durationSeconds: 261,
        );
        // Second downloaded track has missing thumbnailUrl in legacy record (or unmatched),
        // while MediaStore gives colliding albumart/99 (Apna Bana Le's folder poster).
        await DatabaseService.saveDownloadedTrackRecord(
          songId: 'hmsebjbRb1k',
          contentUri: 'content://media/external/audio/media/202',
          displayName: 'Uska Hi Banana - Arijit Singh.m4a',
          title: 'Uska Hi Banana',
          artist: 'Arijit Singh',
          thumbnailUrl: '',
          durationSeconds: 327,
        );

        const channel = MethodChannel(LocalAudioService.channelName);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'scanLocalAudio') {
            return [
              {
                'id': '201',
                'contentUri': 'content://media/external/audio/media/201',
                'title': 'Apna Bana Le',
                'artist': 'Arijit Singh',
                'durationMs': 261000,
                'dateAdded': 1700000100,
                'relativePath': 'Music/Melody/',
                'displayName': 'Apna Bana Le - Arijit Singh.m4a',
                'isMelodyDownload': true,
                'albumArtUri': 'content://media/external/audio/albumart/99',
              },
              {
                'id': '202',
                'contentUri': 'content://media/external/audio/media/202',
                'title': 'Uska Hi Banana',
                'artist': 'Arijit Singh',
                'durationMs': 327000,
                'dateAdded': 1700000200,
                'relativePath': 'Music/Melody/',
                'displayName': 'Uska Hi Banana - Arijit Singh.m4a',
                'isMelodyDownload': true,
                'albumArtUri': 'content://media/external/audio/albumart/99',
              },
            ];
          }
          return null;
        });

        final localAudio = LocalAudioService.forTesting(channel: channel);
        final scanned = await localAudio.scanLocalAudio();
        expect(scanned.length, equals(2));

        final uskaTrack = scanned.firstWhere((t) => t.id == '202');
        final uskaSong = uskaTrack.toSong();
        expect(uskaSong.id, equals('hmsebjbRb1k'));
        // Must NEVER fall back to colliding shared MediaStore albumart/99
        expect(uskaSong.thumbnailUrl, isNot(contains('albumart/99')));
        expect(uskaSong.thumbnailUrl, isEmpty);
      },
    );

    test(
      'DownloadService caches per-videoId artwork locally and MelodyAudioService forwards trackId, localUri, and localThumbnailPath to showNotification',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('melody_art_dl_');
        final artDir = await Directory.systemTemp.createTemp('melody_art_cache_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
          if (await artDir.exists()) await artDir.delete(recursive: true);
        });

        const localAudioChannel = MethodChannel(LocalAudioService.channelName);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(localAudioChannel, (call) async {
          if (call.method == 'saveTrackToMediaStore') {
            return {
              'contentUri': 'content://media/external/audio/media/301',
              'displayName': 'Uska Hi Banana - Arijit Singh.m4a',
              'relativePath': 'Music/Melody/',
            };
          }
          if (call.method == 'scanLocalAudio') return <Map<String, dynamic>>[];
          if (call.method == 'isUriReadable') return true;
          return null;
        });

        final notifPayloads = <Map<dynamic, dynamic>>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          const MethodChannel('com.melody.music/playback'),
          (call) async {
            if (call.method == 'showNotification') {
              notifPayloads.add(Map<dynamic, dynamic>.from(call.arguments as Map));
            }
            return true;
          },
        );

        final audioBytes = List<int>.generate(256, (i) => i % 251);
        final artBytes = <int>[0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10];
        final mockClient = MockClient.streaming((req, _) async {
          if (req.url.toString().contains('hmsebjbRb1k.jpg')) {
            return http.StreamedResponse(
              Stream.value(artBytes),
              200,
              headers: {'content-type': 'image/jpeg'},
            );
          }
          return http.StreamedResponse(
            Stream.value(audioBytes),
            200,
            contentLength: audioBytes.length,
          );
        });

        final localAudio = LocalAudioService.forTesting(channel: localAudioChannel);
        final downloadService = DownloadService.forTesting(
          httpClient: mockClient,
          localAudioService: localAudio,
          tempDirectory: tempDir,
          thumbnailDirectory: artDir,
          streamResolver: (_) async => const DownloadStreamSelection(
            url: 'https://cdn.example/uska.m4a',
            mimeType: 'audio/mp4',
            extension: 'm4a',
          ),
          useDefaultPipeline: true,
        );

        const uskaSong = Song(
          id: 'hmsebjbRb1k',
          title: 'Uska Hi Banana',
          artist: 'Arijit Singh',
          duration: 327,
          thumbnailUrl: 'https://i.ytimg.com/vi/hmsebjbRb1k.jpg',
        );

        final dl = await downloadService.downloadSong(uskaSong);
        expect(dl.status, equals(DownloadStatus.downloaded));

        final cachedArtPath = downloadService.cachedLocalThumbnailPathFor(uskaSong);
        expect(cachedArtPath, isNotNull);
        expect(File(cachedArtPath!).existsSync(), isTrue);

        final player = _FakePlayer();
        final audioService = MelodyAudioService.forTesting(
          player: player,
          localAudioService: localAudio,
          downloadService: downloadService,
        );
        audioService.init();

        await audioService.playSong(uskaSong);
        expect(notifPayloads, isNotEmpty);
        final lastNotif = notifPayloads.last;
        expect(lastNotif['trackId'], equals('hmsebjbRb1k'));
        expect(lastNotif['localUri'], equals('content://media/external/audio/media/301'));
        expect(lastNotif['localThumbnailPath'], equals(cachedArtPath));

        audioService.dispose();
      },
    );
  });

  group('Bug 2A: Decouple Search From Stream /player UNPLAYABLE', () {
    test(
      'Speculative preWarm /player UNPLAYABLE does NOT trip Search Safe Mode or block direct InnerTube search',
      () async {
        int safeProxySearchCalls = 0;
        int directSearchCalls = 0;

        final mockClient = MockClient((request) async {
          final url = request.url.toString();
          if (url.contains('youtubei/v1/player')) {
            return http.Response(
              jsonEncode({
                'playabilityStatus': {
                  'status': 'UNPLAYABLE',
                  'reason': 'This video is not playable on VISIONOS',
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (url.contains('yt.chocolatemoo53.com/api/v1/search')) {
            safeProxySearchCalls++;
            return http.Response('Internal Server Error', 500);
          }
          if (url.contains('yt.chocolatemoo53.com')) {
            return http.Response('Internal Server Error', 500);
          }
          if (url.contains('music.youtube.com/youtubei/v1/search')) {
            directSearchCalls++;
            return http.Response(
              jsonEncode(_richSearchResponse('hmsebjbRb1k', 'Uska Hi Banana')),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('{}', 404);
        });

        InnerTubeService.clientOverride = mockClient;
        StreamResolverService.clientOverride = mockClient;

        // 4s after launch: speculative preWarm fails with VISIONOS /player UNPLAYABLE
        StreamResolverService.preWarm('ge4M2dVBgTw', client: mockClient);
        await Future<void>.delayed(const Duration(milliseconds: 80));

        // Search must NOT be diverted to Safe Mode!
        expect(AntiBotService.isSearchSafeModeActive, isFalse);

        final res = await InnerTubeService.search('uska hi banana');
        expect(directSearchCalls, equals(1));
        expect(safeProxySearchCalls, equals(0));
        expect(res.songs.map((s) => s.id), contains('hmsebjbRb1k'));
      },
    );

    test(
      'User-initiated /player LOGIN_REQUIRED only scopes stream fast-path, never Search/Browse',
      () async {
        final mockClient = MockClient((request) async {
          final url = request.url.toString();
          if (url.contains('youtubei/v1/player')) {
            return http.Response(
              jsonEncode({
                'playabilityStatus': {'status': 'LOGIN_REQUIRED'},
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (url.contains('/api/v1/videos/')) {
            return http.Response(
              jsonEncode({
                'adaptiveFormats': [
                  {
                    'type': 'audio/mp4',
                    'bitrate': 128000,
                    'url': 'https://yt.chocolatemoo53.com/videoplayback?id=ok',
                  }
                ]
              }),
              200,
            );
          }
          if (url.contains('videoplayback?id=ok')) {
            return http.Response('', 200, headers: {'content-type': 'audio/mp4'});
          }
          if (url.contains('music.youtube.com/youtubei/v1/search')) {
            return http.Response(
              jsonEncode(_richSearchResponse('hmsebjbRb1k', 'Uska Hi Banana')),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('{}', 404);
        });

        InnerTubeService.clientOverride = mockClient;
        final streamUrl = await StreamResolverService.resolveAudioStreamUrl(
          'login_req_vid',
          client: mockClient,
        );
        expect(streamUrl, contains('videoplayback?id=ok'));
        expect(AntiBotService.isStreamSafeModeActive, isTrue);
        expect(AntiBotService.isSearchSafeModeActive, isFalse);

        final searchRes = await InnerTubeService.search('uska hi banana');
        expect(searchRes.songs, isNotEmpty);
        expect(searchRes.songs.first.id, equals('hmsebjbRb1k'));
      },
    );
  });

  group('Bug 2B: Safe Path Search Fallback & IP-bound Proxy Skip', () {
    test(
      'When Search Safe Mode is active and proxy fails, returns 0 results, or pool is demoted, Search falls back to direct InnerTube /search',
      () async {
        int proxyCalls = 0;
        int directCalls = 0;

        InnerTubeService.clientOverride = MockClient((request) async {
          final url = request.url.toString();
          if (url.contains('yt.chocolatemoo53.com/api/v1/search')) {
            proxyCalls++;
            return http.Response('[]', 200);
          }
          if (url.contains('music.youtube.com/youtubei/v1/search')) {
            directCalls++;
            return http.Response(
              jsonEncode(_richSearchResponse('hmsebjbRb1k', 'Uska Hi Banana')),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('{}', 404);
        });

        AntiBotService.tripSearchBotDetected('Search HTTP 429');
        expect(AntiBotService.isSearchSafeModeActive, isTrue);

        // First search: proxy returns 0 results -> demotes proxy and falls back to direct InnerTube
        final res1 = await InnerTubeService.search(
          'uska hi banana',
          filter: SearchFilter.all,
        );
        expect(proxyCalls, equals(1));
        expect(directCalls, equals(1));
        expect(res1.songs.map((s) => s.id), contains('hmsebjbRb1k'));

        // Second search: proxy is already demoted/cooled down -> skips dead proxy and calls direct directly
        final res2 = await InnerTubeService.search(
          'apna bana le',
          filter: SearchFilter.all,
        );
        expect(proxyCalls, equals(1));
        expect(directCalls, equals(2));
        expect(res2.songs, isNotEmpty);
      },
    );

    test(
      'StreamResolverService stops probing same failing host / IP-bound googlevideo after first 403 instead of burning 5 sequential probes',
      () async {
        int probeCount = 0;
        final mockClient = MockClient((request) async {
          final url = request.url.toString();
          if (url.contains('youtubei/v1/player')) {
            return http.Response(
              jsonEncode({
                'playabilityStatus': {'status': 'LOGIN_REQUIRED'},
              }),
              200,
            );
          }
          if (url.contains('/api/v1/videos/ip_bound_vid')) {
            return http.Response(
              jsonEncode({
                'adaptiveFormats': [
                  {
                    'type': 'audio/mp4',
                    'bitrate': 128000,
                    'url': 'https://rr1.googlevideo.com/videoplayback?expire=9999999999&id=g1',
                  },
                  {
                    'type': 'audio/webm',
                    'bitrate': 160000,
                    'url': 'https://rr2.googlevideo.com/videoplayback?expire=9999999999&id=g2',
                  },
                  {
                    'type': 'audio/mp4',
                    'bitrate': 128000,
                    'url': 'https://yt.chocolatemoo53.com/videoplayback?id=p1',
                  },
                  {
                    'type': 'audio/webm',
                    'bitrate': 160000,
                    'url': 'https://yt.chocolatemoo53.com/videoplayback?id=p2',
                  },
                  {
                    'type': 'audio/webm',
                    'bitrate': 64000,
                    'url': 'https://yt.chocolatemoo53.com/videoplayback?id=p3',
                  },
                ],
                'formatStreams': [
                  {
                    'type': 'audio/mp4',
                    'url': 'https://yt.chocolatemoo53.com/videoplayback?id=f1',
                  },
                ],
              }),
              200,
            );
          }
          if (url.contains('videoplayback')) {
            probeCount++;
            return http.Response('Forbidden', 403);
          }
          return http.Response('{}', 404);
        });

        await expectLater(
          () => StreamResolverService.resolveAudioStreamUrl(
            'ip_bound_vid',
            client: mockClient,
          ),
          throwsA(isA<Exception>()),
        );

        // Should probe at most once for googlevideo IP-bound group + once for yt.chocolatemoo53.com (2 total), NOT 6!
        expect(probeCount, lessThanOrEqualTo(2));
      },
    );
  });

  group('Bug 2C: SearchProvider Typing & Backspacing Burst Prevention', () {
    test(
      'Typing and backspacing only fetch suggestions, never auto-trigger /search or trip AntiBot',
      () async {
        final searchedQueries = <String>[];
        final suggestionQueries = <String>[];
        InnerTubeService.clientOverride = MockClient((request) async {
          if (request.url.path.endsWith('/youtubei/v1/search')) {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            searchedQueries.add(body['query']?.toString() ?? '');
            return http.Response(
              jsonEncode(_richSearchResponse('hmsebjbRb1k', 'Uska Hi Banana')),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (request.url.path.endsWith('/music/get_search_suggestions')) {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            suggestionQueries.add(body['input']?.toString() ?? '');
          }
          return http.Response('{"contents":[]}', 200);
        });

        final provider = SearchProvider();
        addTearDown(provider.dispose);

        final edits = [
          'uaka',
          'uska',
          'usk',
          'us',
          'uska',
          'uska hi',
          'uska hi bana',
        ];
        for (final edit in edits) {
          provider.onQueryChanged(edit);
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }

        // Wait past legacy 1.2s debounce window — typing must NEVER auto-submit /search
        await Future<void>.delayed(const Duration(milliseconds: 1400));
        expect(searchedQueries, isEmpty);
        expect(provider.hasSearched, isFalse);
        expect(suggestionQueries, isNotEmpty);
        expect(AntiBotService.isSearchSafeModeActive, isFalse);

        // Explicit submit runs /search once
        await provider.performSearch('uska hi bana');
        expect(searchedQueries, equals(['uska hi bana']));
        expect(provider.hasSearched, isTrue);

        // Backspacing while editing resets back to suggestions without firing /search
        provider.onQueryChanged('uska hi');
        await Future<void>.delayed(const Duration(milliseconds: 1400));
        expect(provider.hasSearched, isFalse);
        expect(searchedQueries, equals(['uska hi bana']));
      },
    );

    test(
      'Explicit submit deduplicates an identical in-flight search request',
      () async {
        int searchCalls = 0;
        final responseCompleter = Completer<http.Response>();
        InnerTubeService.clientOverride = MockClient((request) async {
          if (request.url.path.endsWith('/youtubei/v1/search')) {
            searchCalls++;
            return responseCompleter.future;
          }
          return http.Response('{"contents":[]}', 200);
        });

        final provider = SearchProvider();
        addTearDown(provider.dispose);

        final f1 = provider.performSearch('uska hi bana', recordHistory: false);
        await Future<void>.delayed(Duration.zero);
        final f2 = provider.performSearch('uska hi bana', recordHistory: true);

        responseCompleter.complete(
          http.Response(
            jsonEncode(_richSearchResponse('hmsebjbRb1k', 'Uska Hi Banana')),
            200,
            headers: {'content-type': 'application/json'},
          ),
        );
        await Future.wait([f1, f2]);

        expect(searchCalls, equals(1));
        expect(provider.results.songs.map((s) => s.id), contains('hmsebjbRb1k'));
        expect(DatabaseService.getSearchHistory(), equals(['uska hi bana']));
      },
    );
  });
}
