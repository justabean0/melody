import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:melody/config/build_flags.dart';
import 'package:melody/models/lyrics.dart';
import 'package:melody/models/song.dart';
import 'package:melody/providers/library_provider.dart';
import 'package:melody/providers/playback_provider.dart';
import 'package:melody/providers/theme_provider.dart';
import 'package:melody/services/audio_service.dart';
import 'package:melody/services/database_service.dart';
import 'package:melody/services/log_service.dart';
import 'package:melody/services/update_service.dart';
import 'package:melody/ui/screens/diagnostics_screen.dart';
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
        'versionName': '1.2.4',
        'versionCode': 20,
        'packageName': 'com.melody.music',
        'isDebug': false,
      },
    );
  });

  Database? testDb;

  setUp(() async {
    LogService.debugOverrideDiagnosticsEnabled = null;
    LogService.setVerboseCaptureEnabled(false);
    LogService.clear();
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
    LogService.resetForTesting();
    DatabaseService.setDatabaseForTesting(null);
    await testDb?.close();
    testDb = null;
  });

  group('Unified Diagnostics Gating & Lightweight Ring Buffer', () {
    test('diagnostics are enabled unconditionally and lightweight mode avoids debugPrint spam until verbose capture is toggled', () async {
      LogService.init();
      LogService.clear();
      addTearDown(LogService.resetForTesting);

      expect(kIsDiagnosticsEnabled, isTrue);
      expect(LogService.isDiagnosticsEnabled, isTrue);
      expect(LogService.verboseCaptureEnabled, isFalse);
      expect(DatabaseService.getVerboseDiagnostics(), isFalse);

      // Lightweight default: debug() and debugPrint() do not flood logs
      LogService.debug('Verbose debug trace', tag: 'AudioService');
      debugPrint('AudioService: noisy debugPrint line');
      expect(LogService.logs, isEmpty);

      // Breadcrumbs and errors still record in lightweight mode
      LogService.recordBreadcrumb('Play tapped', category: 'playback');
      LogService.error('Stream failed', tag: 'AudioPlayer');
      expect(LogService.breadcrumbs.length, equals(1));
      expect(LogService.logs.length, equals(1));

      // Enabling verbose capture persists and captures debug + debugPrint
      await DatabaseService.setVerboseDiagnostics(true);
      expect(DatabaseService.getVerboseDiagnostics(), isTrue);
      expect(LogService.verboseCaptureEnabled, isTrue);

      LogService.debug('Captured debug trace', tag: 'StreamResolver');
      debugPrint('AudioService: captured verbose debugPrint');
      expect(LogService.logs.length, equals(3));
    });

    testWidgets('Settings exposes Diagnostics card with verbose toggle and navigates to DiagnosticsScreen', (tester) async {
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

      await tester.scrollUntilVisible(
        find.text('DIAGNOSTICS & DEBUGGING'),
        240,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('DIAGNOSTICS & DEBUGGING'), findsOneWidget);

      final verboseSwitch = find.byKey(const Key('settings_verbose_diagnostics_switch'));
      await tester.scrollUntilVisible(
        verboseSwitch,
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(verboseSwitch);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(verboseSwitch).value, isFalse);

      await tester.tap(verboseSwitch);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(verboseSwitch).value, isTrue);
      expect(DatabaseService.getVerboseDiagnostics(), isTrue);

      final openLogsTile = find.byKey(const Key('settings_diagnostics_screen_tile'));
      await tester.scrollUntilVisible(
        openLogsTile,
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(openLogsTile);
      await tester.pumpAndSettle();
      await tester.tap(openLogsTile);
      await tester.pumpAndSettle();

      expect(find.byType(DiagnosticsScreen), findsOneWidget);
      expect(find.text('Diagnostics & Logs'), findsOneWidget);
      expect(find.text('Copy to Clipboard'), findsOneWidget);
      expect(find.text('Send / Share File'), findsOneWidget);
      expect(find.text('Diagnostics are disabled in standard release builds.'), findsNothing);
    });
  });

  group('Unified Build, Release Script & UpdateService', () {
    test('UpdateService.checkForUpdate resolves single app-release.apk asset cleanly even in debug mode', () async {
      UpdateService.clientOverride = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'tag_name': 'v9.9.9',
            'name': 'Melody v9.9.9',
            'body': 'Unified release',
            'html_url': 'https://github.com/justabean0/melody/releases/tag/v9.9.9',
            'assets': [
              {
                'name': 'app-release.apk',
                'browser_download_url':
                    'https://github.com/justabean0/melody/releases/download/v9.9.9/app-release.apk',
                'size': 32000000,
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      addTearDown(() => UpdateService.clientOverride = null);

      final info = await UpdateService.checkForUpdate(
        customSourceUrl: 'https://api.github.com/repos/justabean0/melody/releases/latest',
      );
      expect(info, isNotNull);
      expect(info!.hasUpdate, isTrue);
      expect(
        info.downloadUrl,
        equals('https://github.com/justabean0/melody/releases/download/v9.9.9/app-release.apk'),
      );
      expect(info.apkSize, equals(32000000));
    });

    test('android/app/build.gradle removes diag/standard productFlavors and preserves com.melody.music', () {
      final gradle = File('android/app/build.gradle').readAsStringSync();
      expect(gradle, contains('applicationId = "com.melody.music"'));
      expect(gradle, contains('resValue "string", "app_name", "Melody"'));
      expect(gradle, isNot(contains('productFlavors')));
      expect(gradle, isNot(contains('flavorDimensions')));
      expect(gradle, isNot(contains('diag {')));
      expect(gradle, isNot(contains('applicationIdSuffix')));
      expect(gradle, isNot(contains('com.melody.music.debug')));
    });

    test('scripts/publish_update.ps1 and build_apks.bat target single unified release APK and script is UTF-8 without BOM', () {
      final scriptFile = File('scripts/publish_update.ps1');
      final scriptBytes = scriptFile.readAsBytesSync();
      // No UTF-8 BOM (EF BB BF)
      expect(
        scriptBytes.length >= 3 &&
            scriptBytes[0] == 0xEF &&
            scriptBytes[1] == 0xBB &&
            scriptBytes[2] == 0xBF,
        isFalse,
      );
      final script = utf8.decode(scriptBytes);
      expect(script, contains('flutter build apk --release'));
      expect(script, contains('app-release.apk'));
      expect(script, isNot(contains('--flavor')));
      expect(script, isNot(contains('melody-debug.apk')));
      expect(script, isNot(contains('com.melody.music.debug')));
      expect(script, isNot(contains('ENABLE_DIAGNOSTICS')));

      final bat = File('build_apks.bat').readAsStringSync();
      expect(bat, contains('flutter build apk --release'));
      expect(bat, isNot(contains('com.melody.music.debug')));
      expect(bat, isNot(contains('Melody-Debug.apk')));
    });
  });
}
