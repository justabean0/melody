import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:melody/models/lyrics.dart';
import 'package:melody/models/song.dart';
import 'package:melody/providers/library_provider.dart';
import 'package:melody/providers/playback_provider.dart';
import 'package:melody/providers/theme_provider.dart';
import 'package:melody/services/audio_service.dart';
import 'package:melody/services/database_service.dart';
import 'package:melody/services/log_service.dart';
import 'package:melody/services/update_service.dart';
import 'package:melody/ui/components/update_dialog.dart';
import 'package:melody/ui/screens/settings_screen.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _StubPlaybackProvider extends ChangeNotifier implements PlaybackProvider {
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
  Future<void> playSong(Song song, {List<Song>? contextQueue, int? startIndex}) async {}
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
      const MethodChannel('com.melody.music/battery'),
      (call) async => call.method == 'isIgnoringBatteryOptimizations' ? true : null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.melody.music/updater'),
      (call) async => {
        'versionName': '1.2.5',
        'versionCode': 21,
        'packageName': 'com.melody.music',
        'isDebug': false,
      },
    );
  });

  Database? testDb;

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
  });

  tearDown(() async {
    UpdateService.clientOverride = null;
    DatabaseService.setDatabaseForTesting(null);
    await testDb?.close();
    testDb = null;
  });

  group('SemVer Pre-release Comparison', () {
    test('Orders 1.2.5 < 1.2.6-beta.1 < 1.2.6-beta.2 < 1.2.6-beta.10 < 1.2.6', () {
      const ordered = [
        '1.2.5',
        '1.2.6-beta.1',
        '1.2.6-beta.2',
        '1.2.6-beta.10',
        '1.2.6',
      ];
      for (int i = 0; i < ordered.length; i++) {
        for (int j = 0; j < ordered.length; j++) {
          final expectedNewer = j > i;
          expect(
            UpdateService.isNewerVersion(ordered[i], ordered[j]),
            equals(expectedNewer),
            reason: 'Expected isNewerVersion(${ordered[i]}, ${ordered[j]}) == $expectedNewer',
          );
        }
      }
    });

    test('Strips v prefix and +build metadata cleanly during comparison', () {
      expect(UpdateService.isNewerVersion('v1.2.5+21', 'v1.2.6-beta.1+22'), isTrue);
      expect(UpdateService.isNewerVersion('v1.2.6-beta.2+99', '1.2.6-beta.10+1'), isTrue);
      expect(UpdateService.isNewerVersion('v1.2.6-beta.1+99', '1.2.6+22'), isTrue);
      expect(UpdateService.isNewerVersion('v1.2.6+99', '1.2.6'), isFalse);
      expect(UpdateService.isNewerVersion('1.2.6', 'v1.2.6+99'), isFalse);
    });
  });

  group('UpdateService Stable vs Beta Channel', () {
    test('Stable mode queries /releases/latest and selects app-release.apk', () async {
      Uri? requestedUri;
      UpdateService.clientOverride = MockClient((request) async {
        requestedUri = request.url;
        return http.Response(
          jsonEncode({
            'tag_name': 'v99.1.0',
            'name': 'Melody v99.1.0',
            'body': 'Stable release',
            'prerelease': false,
            'draft': false,
            'assets': [
              {
                'name': 'melody-debug.apk',
                'browser_download_url':
                    'https://github.com/justabean0/melody/releases/download/v99.1.0/melody-debug.apk',
                'size': 90000000,
              },
              {
                'name': 'app-release.apk',
                'browser_download_url':
                    'https://github.com/justabean0/melody/releases/download/v99.1.0/app-release.apk',
                'size': 34000000,
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      expect(UpdateService.getBetaUpdatesEnabled(), isFalse);
      final info = await UpdateService.checkForUpdate();
      expect(requestedUri.toString(),
          equals('https://api.github.com/repos/justabean0/melody/releases/latest'));
      expect(info, isNotNull);
      expect(info!.hasUpdate, isTrue);
      expect(info.latestVersion, equals('99.1.0'));
      expect(info.isPrerelease, isFalse);
      expect(
        info.downloadUrl,
        equals('https://github.com/justabean0/melody/releases/download/v99.1.0/app-release.apk'),
      );
    });

    test('Beta mode queries /releases?per_page=10, skips drafts, and picks highest semver', () async {
      Uri? requestedUri;
      UpdateService.clientOverride = MockClient((request) async {
        requestedUri = request.url;
        return http.Response(
          jsonEncode([
            {
              'tag_name': 'v99.2.0-beta.1',
              'name': 'Melody v99.2.0-beta.1',
              'body': 'Draft release',
              'prerelease': true,
              'draft': true,
              'assets': [
                {
                  'name': 'app-release.apk',
                  'browser_download_url':
                      'https://github.com/justabean0/melody/releases/download/v99.2.0-beta.1/app-release.apk',
                  'size': 35000000,
                },
              ],
            },
            {
              'tag_name': 'v99.1.0-beta.2',
              'name': 'Melody v99.1.0-beta.2',
              'body': 'Beta 2',
              'prerelease': true,
              'draft': false,
              'assets': [
                {
                  'name': 'app-release.apk',
                  'browser_download_url':
                      'https://github.com/justabean0/melody/releases/download/v99.1.0-beta.2/app-release.apk',
                  'size': 34500000,
                },
              ],
            },
            {
              'tag_name': 'v99.1.0-beta.10',
              'name': 'Melody v99.1.0-beta.10',
              'body': 'Beta 10',
              'prerelease': true,
              'draft': false,
              'assets': [
                {
                  'name': 'melody-debug.apk',
                  'browser_download_url':
                      'https://github.com/justabean0/melody/releases/download/v99.1.0-beta.10/melody-debug.apk',
                  'size': 90000000,
                },
                {
                  'name': 'app-release.apk',
                  'browser_download_url':
                      'https://github.com/justabean0/melody/releases/download/v99.1.0-beta.10/app-release.apk',
                  'size': 34800000,
                },
              ],
            },
            {
              'tag_name': 'v99.0.0',
              'name': 'Melody v99.0.0',
              'body': 'Stable',
              'prerelease': false,
              'draft': false,
              'assets': [
                {
                  'name': 'app-release.apk',
                  'browser_download_url':
                      'https://github.com/justabean0/melody/releases/download/v99.0.0/app-release.apk',
                  'size': 34000000,
                },
              ],
            },
          ]),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      await UpdateService.setBetaUpdatesEnabled(true);
      final info = await UpdateService.checkForUpdate();
      expect(requestedUri.toString(),
          equals('https://api.github.com/repos/justabean0/melody/releases?per_page=10'));
      expect(info, isNotNull);
      expect(info!.hasUpdate, isTrue);
      expect(info.latestVersion, equals('99.1.0-beta.10'));
      expect(info.isPrerelease, isTrue);
      expect(
        info.downloadUrl,
        equals('https://github.com/justabean0/melody/releases/download/v99.1.0-beta.10/app-release.apk'),
      );
    });

    test('Beta mode selects stable 99.1.0 over 99.1.0-beta.10', () async {
      UpdateService.clientOverride = MockClient((request) async {
        return http.Response(
          jsonEncode([
            {
              'tag_name': 'v99.1.0-beta.10',
              'name': 'Melody v99.1.0-beta.10',
              'prerelease': true,
              'draft': false,
              'assets': [
                {
                  'name': 'app-release.apk',
                  'browser_download_url':
                      'https://github.com/justabean0/melody/releases/download/v99.1.0-beta.10/app-release.apk',
                  'size': 34800000,
                },
              ],
            },
            {
              'tag_name': 'v99.1.0',
              'name': 'Melody v99.1.0',
              'prerelease': false,
              'draft': false,
              'assets': [
                {
                  'name': 'app-release.apk',
                  'browser_download_url':
                      'https://github.com/justabean0/melody/releases/download/v99.1.0/app-release.apk',
                  'size': 35000000,
                },
              ],
            },
          ]),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final info = await UpdateService.checkForUpdate(includeBeta: true);
      expect(info, isNotNull);
      expect(info!.latestVersion, equals('99.1.0'));
      expect(info.isPrerelease, isFalse);
    });
  });

  group('Settings & UpdateDialog Beta UI', () {
    testWidgets('Receive Beta Updates toggle defaults OFF, persists ON/OFF, and shows Beta badge',
        (tester) async {
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
            ChangeNotifierProvider(create: (_) => LibraryProvider()),
            ChangeNotifierProvider<PlaybackProvider>(
              create: (_) => _StubPlaybackProvider(),
            ),
          ],
          child: const MaterialApp(home: SettingsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      final betaSwitchFinder = find.byKey(const Key('settings_beta_updates_switch'));
      await tester.scrollUntilVisible(
        betaSwitchFinder,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('Receive Beta Updates'), findsOneWidget);
      expect(tester.widget<SwitchListTile>(betaSwitchFinder).value, isFalse);
      expect(UpdateService.getBetaUpdatesEnabled(), isFalse);
      expect(find.text('Beta'), findsNothing);

      await tester.tap(betaSwitchFinder);
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(betaSwitchFinder).value, isTrue);
      expect(UpdateService.getBetaUpdatesEnabled(), isTrue);
      expect(find.text('Beta'), findsWidgets);
      expect(LogService.getSystemSummary(), contains('[Beta]'));

      await tester.tap(betaSwitchFinder);
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(betaSwitchFinder).value, isFalse);
      expect(UpdateService.getBetaUpdatesEnabled(), isFalse);
      expect(find.text('Beta'), findsNothing);
    });

    testWidgets('UpdateDialog displays Beta badge for prerelease updates', (tester) async {
      const info = UpdateInfo(
        currentVersion: '1.2.5',
        latestVersion: '1.2.6-beta.1',
        changelog: 'Beta testing',
        downloadUrl: 'https://github.com/justabean0/melody/releases/download/v1.2.6-beta.1/app-release.apk',
        hasUpdate: true,
        releaseName: 'Melody v1.2.6-beta.1',
        isPrerelease: true,
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: UpdateDialog(updateInfo: info),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Beta'), findsOneWidget);
      expect(find.text('v1.2.5 ➔ v1.2.6-beta.1 (Beta)'), findsOneWidget);
    });
  });
}
