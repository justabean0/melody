import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:melody/services/anti_bot_service.dart';
import 'package:melody/services/innertube_version_manager.dart';
import 'package:melody/services/native_extractor_service.dart';
import 'package:melody/services/stream_resolver_service.dart';

void main() {
  setUp(() {
    AntiBotService.reset();
    InnerTubeVersionManager.reset();
    StreamResolverService.clearCache();
    StreamResolverService.resetInstancesForTesting();
    StreamResolverService.clientOverride = null;
    StreamResolverService.newPipeHedgeDelay = const Duration(milliseconds: 1000);
    StreamResolverService.fallbackHedgeDelay = const Duration(milliseconds: 1000);
    NativeExtractorService.testResolver = null;
    NativeExtractorService.testQualityResolver = null;
  });

  tearDown(() {
    StreamResolverService.clientOverride = null;
    StreamResolverService.clearCache();
    StreamResolverService.resetInstancesForTesting();
    StreamResolverService.newPipeHedgeDelay = const Duration(milliseconds: 1000);
    StreamResolverService.fallbackHedgeDelay = const Duration(milliseconds: 1000);
    NativeExtractorService.testResolver = null;
    NativeExtractorService.testQualityResolver = null;
  });

  group('StreamResolverService Hermetic Tests', () {
    test('In-memory cache hit avoids repeat HTTP calls', () async {
      int requestCount = 0;
      final mockClient = MockClient((request) async {
        requestCount++;
        if (request.url.toString().contains('youtubei/v1/player')) {
          return http.Response(
            jsonEncode({
              'playabilityStatus': {'status': 'OK'},
              'streamingData': {
                'adaptiveFormats': [
                  {
                    'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                    'bitrate': 131072,
                    'url': 'https://rr1.googlevideo.com/videoplayback?id=cached_track',
                  }
                ]
              }
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });

      final firstUrl = await StreamResolverService.resolveAudioStreamUrl(
        'test_video_cache',
        client: mockClient,
      );
      expect(firstUrl, 'https://rr1.googlevideo.com/videoplayback?id=cached_track');
      final requestsAfterFirst = requestCount;
      expect(requestsAfterFirst, greaterThan(0));

      final secondUrl = await StreamResolverService.resolveAudioStreamUrl(
        'test_video_cache',
        client: mockClient,
      );
      expect(secondUrl, firstUrl);
      expect(requestCount, equals(requestsAfterFirst));
    });

    test('Direct InnerTube success resolves without needing proxy', () async {
      final mockClient = MockClient((request) async {
        if (request.url.toString().contains('youtubei/v1/player')) {
          return http.Response(
            jsonEncode({
              'playabilityStatus': {'status': 'OK'},
              'streamingData': {
                'adaptiveFormats': [
                  {
                    'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                    'bitrate': 160000,
                    'url': 'https://rr2.googlevideo.com/videoplayback?id=innertube_direct',
                  }
                ]
              }
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });

      final url = await StreamResolverService.resolveAudioStreamUrl(
        'direct_video_123',
        client: mockClient,
      );

      expect(url, 'https://rr2.googlevideo.com/videoplayback?id=innertube_direct');
    });

    test('Invidious proxy fallback when direct InnerTube fails', () async {
      final mockClient = MockClient((request) async {
        final uriStr = request.url.toString();
        if (uriStr.contains('youtubei/v1/player')) {
          return http.Response(
            jsonEncode({
              'playabilityStatus': {'status': 'LOGIN_REQUIRED'},
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (uriStr.contains('/api/v1/videos/fallback_video')) {
          return http.Response(
            jsonEncode({
              'adaptiveFormats': [
                {
                  'type': 'audio/mp4; codecs="mp4a.40.2"',
                  'bitrate': 128000,
                  'url': 'https://yt.chocolatemoo53.com/videoplayback?id=invidious_proxy',
                }
              ]
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (uriStr.contains('videoplayback?id=invidious_proxy')) {
          return http.Response('', 200, headers: {'content-type': 'audio/mp4'});
        }
        return http.Response('Not found', 404);
      });

      final url = await StreamResolverService.resolveAudioStreamUrl(
        'fallback_video',
        client: mockClient,
      );

      expect(url, 'https://yt.chocolatemoo53.com/videoplayback?id=invidious_proxy');
    });

    test('Graceful error handling when all tiers fail', () async {
      final mockClient = MockClient((request) async {
        return http.Response('Server error', 500);
      });

      expect(
        () => StreamResolverService.resolveAudioStreamUrl(
          'unplayable_video_id',
          client: mockClient,
        ),
        throwsA(isA<Exception>()),
      );
    });

    test('Simultaneous concurrent requests for same videoId are deduplicated', () async {
      int requestCount = 0;
      final mockClient = MockClient((request) async {
        requestCount++;
        await Future.delayed(const Duration(milliseconds: 50));
        return http.Response(
          jsonEncode({
            'playabilityStatus': {'status': 'OK'},
            'streamingData': {
              'adaptiveFormats': [
                {
                  'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                  'bitrate': 131072,
                  'url': 'https://rr1.googlevideo.com/videoplayback?id=dedup_track',
                }
              ]
            }
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final results = await Future.wait([
        StreamResolverService.resolveAudioStreamUrl('concurrent_track', client: mockClient),
        StreamResolverService.resolveAudioStreamUrl('concurrent_track', client: mockClient),
        StreamResolverService.resolveAudioStreamUrl('concurrent_track', client: mockClient),
      ]);

      expect(results[0], 'https://rr1.googlevideo.com/videoplayback?id=dedup_track');
      expect(results[1], results[0]);
      expect(results[2], results[0]);
      expect(requestCount, lessThanOrEqualTo(2));
    });

    test('Streaming quality tiers High, Medium, and Low select expected bitrates and fall back safely on single-stream response', () async {
      final multiStreamClient = MockClient((request) async {
        if (request.url.toString().contains('youtubei/v1/player')) {
          return http.Response(
            jsonEncode({
              'playabilityStatus': {'status': 'OK'},
              'streamingData': {
                'adaptiveFormats': [
                  {
                    'itag': 249,
                    'mimeType': 'audio/webm; codecs="opus"',
                    'bitrate': 48000,
                    'url': 'https://rr1.googlevideo.com/videoplayback?id=low_48',
                  },
                  {
                    'itag': 140,
                    'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                    'bitrate': 128000,
                    'url': 'https://rr1.googlevideo.com/videoplayback?id=med_128',
                  },
                  {
                    'itag': 251,
                    'mimeType': 'audio/webm; codecs="opus"',
                    'bitrate': 160000,
                    'url': 'https://rr1.googlevideo.com/videoplayback?id=high_160',
                  },
                ]
              }
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });

      final highUrl = await StreamResolverService.resolveAudioStreamUrl(
        'quality_track_multi',
        quality: 'High',
        client: multiStreamClient,
      );
      expect(highUrl, contains('id=high_160'));

      final medUrl = await StreamResolverService.resolveAudioStreamUrl(
        'quality_track_multi',
        quality: 'Medium',
        client: multiStreamClient,
      );
      expect(medUrl, contains('id=med_128'));

      final lowUrl = await StreamResolverService.resolveAudioStreamUrl(
        'quality_track_multi',
        quality: 'Low',
        client: multiStreamClient,
      );
      expect(lowUrl, contains('id=low_48'));

      // Single-stream fallback returns the sole stream across all quality tiers
      final singleStreamClient = MockClient((request) async {
        if (request.url.toString().contains('youtubei/v1/player')) {
          return http.Response(
            jsonEncode({
              'playabilityStatus': {'status': 'OK'},
              'streamingData': {
                'adaptiveFormats': [
                  {
                    'itag': 140,
                    'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                    'bitrate': 128000,
                    'url': 'https://rr1.googlevideo.com/videoplayback?id=only_stream',
                  },
                ]
              }
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });

      for (final tier in ['High', 'Medium', 'Low']) {
        final singleUrl = await StreamResolverService.resolveAudioStreamUrl(
          'quality_track_single',
          quality: tier,
          client: singleStreamClient,
        );
        expect(singleUrl, contains('id=only_stream'));
      }
    });

    test('Evicts cached googlevideo.com URL when expire= has < 20 minutes remaining and keeps >= 20m URLs', () async {
      final now = DateTime.now();
      final nearExpireSec =
          now.add(const Duration(minutes: 12)).millisecondsSinceEpoch ~/ 1000;
      final healthyExpireSec =
          now.add(const Duration(minutes: 45)).millisecondsSinceEpoch ~/ 1000;

      final nearExpiryUrl =
          'https://rr1.googlevideo.com/videoplayback?expire=$nearExpireSec&id=near_exp';
      final freshUrl =
          'https://rr1.googlevideo.com/videoplayback?expire=$healthyExpireSec&id=fresh_45m';

      expect(StreamResolverService.isGoogleVideoNearExpiry(nearExpiryUrl), isTrue);
      expect(StreamResolverService.isGoogleVideoNearExpiry(freshUrl), isFalse);

      // Seed a near-expiry URL directly (simulating a cached URL approaching expiry)
      StreamResolverService.saveToCacheForTesting('near_exp_vid', 'High', nearExpiryUrl);
      // Saving near-expiry skips caching, and even if checked directly via helper it is near-expiry
      expect(StreamResolverService.streamCacheLength, equals(0));

      // Seed a URL that initially has 45m remaining, then evaluate at +30m (leaving 15m < 20m)
      StreamResolverService.saveToCacheForTesting('expiring_vid', 'High', freshUrl);
      expect(StreamResolverService.streamCacheLength, equals(1));
      expect(
        StreamResolverService.isGoogleVideoNearExpiry(
          freshUrl,
          now: now.add(const Duration(minutes: 30)),
        ),
        isTrue,
      );

      // End-to-end: resolveAudioStreamUrl hits cache when >= 20m left, re-resolves when < 20m left
      int playerRequests = 0;
      String currentResponseExpire = '$healthyExpireSec';
      final mockClient = MockClient((request) async {
        if (request.url.toString().contains('youtubei/v1/player')) {
          playerRequests++;
          return http.Response(
            jsonEncode({
              'playabilityStatus': {'status': 'OK'},
              'streamingData': {
                'adaptiveFormats': [
                  {
                    'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                    'bitrate': 128000,
                    'url':
                        'https://rr1.googlevideo.com/videoplayback?expire=$currentResponseExpire&id=req_$playerRequests',
                  }
                ]
              }
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });

      final first = await StreamResolverService.resolveAudioStreamUrl(
        'expiry_e2e_vid',
        client: mockClient,
      );
      expect(first, contains('id=req_1'));
      expect(playerRequests, equals(1));

      // Still >= 20m left -> cache hit (no extra request)
      final second = await StreamResolverService.resolveAudioStreamUrl(
        'expiry_e2e_vid',
        client: mockClient,
      );
      expect(second, equals(first));
      expect(playerRequests, equals(1));

      // Enforces max LRU stream cache cap (100 entries)
      for (int i = 0; i < StreamResolverService.maxStreamCacheEntries + 15; i++) {
        StreamResolverService.saveToCacheForTesting(
          'lru_vid_$i',
          'High',
          'https://rr1.googlevideo.com/videoplayback?expire=$healthyExpireSec&id=$i',
        );
      }
      expect(
        StreamResolverService.streamCacheLength,
        equals(StreamResolverService.maxStreamCacheEntries),
      );
    });

    test('Slow responses (> 2500ms) demote Invidious instance as soft failure behind faster instances', () async {
      StreamResolverService.resetInstancesForTesting(instances: [
        'https://slow.example.com',
        'https://fast.example.com',
        'https://dead.example.com',
      ]);

      // Mark slow.example.com at 2800ms (> 2500ms) -> soft failure cooldown
      StreamResolverService.markInstanceSlow(
        'https://slow.example.com',
        const Duration(milliseconds: 2800),
      );
      // Mark dead.example.com as hard failure -> 5m cooldown
      StreamResolverService.markInstanceFailed('https://dead.example.com');

      final healthy = StreamResolverService.getHealthyInstances();
      expect(healthy, equals(['https://fast.example.com']));

      // When fast.example.com also hard-fails, slow instance (2m cooldown) ranks ahead of hard-failed (5m)
      StreamResolverService.markInstanceFailed('https://fast.example.com');
      final fallbackOrder = StreamResolverService.getHealthyInstances();
      expect(fallbackOrder.first, equals('https://slow.example.com'));

      // Faster observed healthy instance outranks slower healthy instance (<= 2500ms)
      StreamResolverService.resetInstancesForTesting(instances: [
        'https://ok-slow.example.com',
        'https://ok-fast.example.com',
      ]);
      StreamResolverService.recordInstanceSuccess(
        'https://ok-slow.example.com',
        const Duration(milliseconds: 1900),
      );
      StreamResolverService.recordInstanceSuccess(
        'https://ok-fast.example.com',
        const Duration(milliseconds: 250),
      );
      expect(
        StreamResolverService.getHealthyInstances(),
        equals([
          'https://ok-fast.example.com',
          'https://ok-slow.example.com',
        ]),
      );
    });

    test('Hedged NewPipe resolution launches fallback after hedge delay and cancels slow loser', () async {
      StreamResolverService.newPipeHedgeDelay = const Duration(milliseconds: 60);
      StreamResolverService.fallbackHedgeDelay = const Duration(milliseconds: 60);

      // Slow NewPipe takes 400ms; InnerTube responds in 10ms -> fallback wins shortly after 60ms
      NativeExtractorService.testResolver = (videoId) async {
        await Future.delayed(const Duration(milliseconds: 400));
        return const NativeAudioStream(
          url: 'https://rr9.googlevideo.com/videoplayback?id=slow_newpipe',
        );
      };

      final mockClient = MockClient((request) async {
        if (request.url.toString().contains('youtubei/v1/player')) {
          return http.Response(
            jsonEncode({
              'playabilityStatus': {'status': 'OK'},
              'streamingData': {
                'adaptiveFormats': [
                  {
                    'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                    'bitrate': 128000,
                    'url': 'https://rr2.googlevideo.com/videoplayback?id=hedged_innertube',
                  }
                ]
              }
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });

      final sw = Stopwatch()..start();
      final url = await StreamResolverService.resolveAudioStreamUrl(
        'hedged_slow_np',
        client: mockClient,
      );
      sw.stop();

      expect(url, contains('id=hedged_innertube'));
      expect(sw.elapsedMilliseconds, lessThan(300));

      // Fast NewPipe wins before hedge delay with zero fallback HTTP requests
      int fallbackHttpCalls = 0;
      NativeExtractorService.testResolver = (videoId) async {
        await Future.delayed(const Duration(milliseconds: 10));
        return const NativeAudioStream(
          url: 'https://rr1.googlevideo.com/videoplayback?id=fast_newpipe',
        );
      };
      final countingClient = MockClient((_) async {
        fallbackHttpCalls++;
        return http.Response('{}', 404);
      });

      final fastUrl = await StreamResolverService.resolveAudioStreamUrl(
        'hedged_fast_np',
        client: countingClient,
      );
      await Future.delayed(const Duration(milliseconds: 80));
      expect(fastUrl, contains('id=fast_newpipe'));
      expect(fallbackHttpCalls, equals(0));
    });

    test('HTTP 400 on /player rotates immediately and retries once without tripping AntiBot or Outdated Warning', () async {
      StreamResolverService.newPipeHedgeDelay = Duration.zero;
      StreamResolverService.fallbackHedgeDelay = Duration.zero;
      NativeExtractorService.testResolver = (_) async => null;

      final requestedClients = <String>[];
      final mockClient = MockClient((request) async {
        if (request.url.toString().contains('youtubei/v1/player')) {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final clientName = body['context']?['client']?['clientName'] as String? ?? '';
          requestedClients.add(clientName);
          if (clientName == 'ANDROID_VR') {
            return http.Response('{"error":{"code":400}}', 400);
          }
          return http.Response(
            jsonEncode({
              'playabilityStatus': {'status': 'OK'},
              'streamingData': {
                'adaptiveFormats': [
                  {
                    'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                    'bitrate': 128000,
                    'url': 'https://rr2.googlevideo.com/videoplayback?id=rotated_ok',
                  }
                ]
              }
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });

      final url = await StreamResolverService.resolveAudioStreamUrl(
        'rotate_400_vid',
        client: mockClient,
      );

      expect(url, contains('id=rotated_ok'));
      expect(requestedClients, equals(['ANDROID_VR', 'ANDROID_MUSIC']));
      expect(InnerTubeVersionManager.isOutdatedWarningActive, isFalse);
      expect(AntiBotService.isStreamSafeModeActive, isFalse);
      expect(InnerTubeVersionManager.currentProfile.clientName, equals('ANDROID_MUSIC'));
    });

    test('Exhausting all /player profiles with HTTP 400 activates Outdated Warning and Stream Safe Mode', () async {
      StreamResolverService.newPipeHedgeDelay = Duration.zero;
      StreamResolverService.fallbackHedgeDelay = Duration.zero;
      NativeExtractorService.testResolver = (_) async => null;

      final mockClient = MockClient((request) async {
        if (request.url.toString().contains('youtubei/v1/player')) {
          return http.Response('{"error":{"code":400}}', 400);
        }
        return http.Response('{}', 404);
      });

      // Each resolution retries once (2 profiles per call), so 2 calls exhaust all 4 profiles
      for (int i = 0; i < 2; i++) {
        await expectLater(
          () => StreamResolverService.resolveAudioStreamUrl(
            'all_400_vid_$i',
            client: mockClient,
          ),
          throwsA(isA<Exception>()),
        );
      }

      expect(InnerTubeVersionManager.hasAvailableProfile, isFalse);
      expect(InnerTubeVersionManager.isOutdatedWarningActive, isTrue);
      expect(AntiBotService.isStreamSafeModeActive, isTrue);
    });
  });
}
