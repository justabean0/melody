import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:melody/models/lyrics.dart';
import 'package:melody/models/song.dart';
import 'package:melody/providers/library_provider.dart';
import 'package:melody/providers/playback_provider.dart';
import 'package:melody/providers/theme_provider.dart';
import 'package:melody/services/audio_service.dart';
import 'package:melody/services/database_service.dart';
import 'package:melody/services/download_service.dart';
import 'package:melody/services/local_audio_service.dart';
import 'package:melody/ui/screens/library_screen.dart';
import 'package:melody/ui/screens/liked_songs_screen.dart';
import 'package:melody/ui/screens/playlist_detail_screen.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _MockPlaybackProvider extends ChangeNotifier implements PlaybackProvider {
  @override
  Song? get currentSong => null;
  @override
  List<Song> get queue => const [];
  @override
  int get currentIndex => 0;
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
  }) async {}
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
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    DatabaseService.setDatabaseForTesting(db);
    await DatabaseService.init();
  });

  tearDown(() {
    DatabaseService.setDatabaseForTesting(null);
  });

  Widget wrapOledApp({
    required WidgetTester tester,
    required Widget child,
    LibraryProvider? libraryProvider,
    double textScale = 1.4,
    Size size = const Size(360, 780),
  }) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final tp = ThemeProvider();
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<ThemeProvider>.value(value: tp),
        ChangeNotifierProvider<LibraryProvider>.value(
          value: libraryProvider ?? LibraryProvider(),
        ),
        ChangeNotifierProvider<PlaybackProvider>.value(
          value: _MockPlaybackProvider(),
        ),
      ],
      child: MaterialApp(
        theme: tp.lightTheme,
        darkTheme: tp.darkTheme,
        themeMode: ThemeMode.dark,
        builder: (context, widget) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
          ),
          child: widget!,
        ),
        home: child,
      ),
    );
  }

  group('Full-Screen Custom Playlists & Downloads', () {
    testWidgets(
      'Tapping a custom playlist opens full-screen PlaylistDetailScreen with OLED Black surface and Play All / Delete support',
      (tester) async {
        await DatabaseService.createPlaylist('Night Drive');
        final pl = DatabaseService.getPlaylists().single;
        const s1 = Song(
          id: 'vid_1',
          title: 'Track One',
          artist: 'Artist A',
          duration: 185,
          thumbnailUrl: '',
        );
        await DatabaseService.addSongToPlaylist(pl.id, s1);

        final library = LibraryProvider();
        await tester.pumpWidget(
          wrapOledApp(
            tester: tester,
            libraryProvider: library,
            child: const LibraryScreen(),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('library_tab_playlists')));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Night Drive'));
        await tester.pumpAndSettle();

        expect(find.byType(PlaylistDetailScreen), findsOneWidget);
        expect(find.byType(BottomSheet), findsNothing);
        expect(find.byKey(const Key('playlist_detail_play_all_button')), findsOneWidget);
        expect(find.text('1 song'), findsOneWidget);
        expect(tester.takeException(), isNull);

        final scaffold = tester.widget<Scaffold>(
          find.descendant(
            of: find.byType(PlaylistDetailScreen),
            matching: find.byType(Scaffold),
          ),
        );
        expect(scaffold.backgroundColor ?? Theme.of(tester.element(find.byType(PlaylistDetailScreen))).colorScheme.surface, const Color(0xFF000000));

        // Delete Playlist from AppBar menu pops back cleanly
        await tester.tap(find.byKey(const Key('playlist_detail_menu_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('playlist_detail_delete_menu_item')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();

        expect(find.byType(PlaylistDetailScreen), findsNothing);
        expect(DatabaseService.getPlaylists(), isEmpty);
      },
    );

    testWidgets(
      'LikedSongsScreen supports individual Download / Remove Download and bulk Download All with progress',
      (tester) async {
        const s1 = Song(
          id: 'fav_dl_1',
          title: 'Fav One',
          artist: 'Artist 1',
          duration: 200,
          thumbnailUrl: '',
        );
        const s2 = Song(
          id: 'fav_dl_2',
          title: 'Fav Two',
          artist: 'Artist 2',
          duration: 210,
          thumbnailUrl: '',
        );
        await DatabaseService.toggleLike(s2);
        await DatabaseService.toggleLike(s1);

        final completers = <String, Completer<String?>>{};
        final downloadService = DownloadService.forTesting(
          downloader: (song, onProgress) async {
            final c = Completer<String?>();
            completers[song.id] = c;
            onProgress(0.5);
            return c.future;
          },
        );
        addTearDown(downloadService.dispose);

        final library = LibraryProvider();
        await tester.pumpWidget(
          wrapOledApp(
            tester: tester,
            libraryProvider: library,
            child: LikedSongsScreen(downloadService: downloadService),
          ),
        );
        await tester.pumpAndSettle();

        // Individual download via Track options menu
        await tester.tap(find.byTooltip('Track options').first);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('song_tile_download_menu_item_fav_dl_1')));
        await tester.pump();

        expect(
          find.byKey(const Key('song_tile_downloading_indicator_fav_dl_1')),
          findsOneWidget,
        );
        completers['fav_dl_1']!.complete('content://media/external/audio/media/101');
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('song_tile_downloaded_icon_fav_dl_1')),
          findsOneWidget,
        );
        expect(find.text('2 songs • 1 offline'), findsOneWidget);

        // Bulk Download All only downloads remaining track (fav_dl_2)
        await tester.tap(find.byKey(const Key('liked_songs_menu_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('liked_songs_download_all_menu_item')));
        await tester.pump();

        expect(find.byKey(const Key('playlist_bulk_download_banner')), findsOneWidget);
        expect(completers.containsKey('fav_dl_2'), isTrue);
        completers['fav_dl_2']!.complete('content://media/external/audio/media/102');
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('playlist_bulk_download_banner')), findsNothing);
        expect(find.text('2 songs • 2 offline'), findsOneWidget);

        // Remove individual download from Track options
        await tester.tap(find.byTooltip('Track options').first);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('song_tile_download_menu_item_fav_dl_1')));
        await tester.pumpAndSettle();

        expect(find.text('2 songs • 1 offline'), findsOneWidget);
        expect(
          find.byKey(const Key('song_tile_downloaded_icon_fav_dl_1')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'PlaylistDetailScreen supports individual Download and bulk Download All cancellation',
      (tester) async {
        await DatabaseService.createPlaylist('Workout');
        final pl = DatabaseService.getPlaylists().single;
        const s1 = Song(
          id: 'pl_dl_1',
          title: 'Pump It',
          artist: 'Artist X',
          duration: 190,
          thumbnailUrl: '',
        );
        const s2 = Song(
          id: 'pl_dl_2',
          title: 'Run Fast',
          artist: 'Artist Y',
          duration: 215,
          thumbnailUrl: '',
        );
        await DatabaseService.addSongToPlaylist(pl.id, s1);
        await DatabaseService.addSongToPlaylist(pl.id, s2);

        final completers = <String, Completer<String?>>{};
        final downloadService = DownloadService.forTesting(
          downloader: (song, onProgress) {
            final c = Completer<String?>();
            completers[song.id] = c;
            onProgress(0.3);
            return c.future;
          },
        );
        addTearDown(downloadService.dispose);

        final library = LibraryProvider();
        await tester.pumpWidget(
          wrapOledApp(
            tester: tester,
            libraryProvider: library,
            child: PlaylistDetailScreen(
              playlistId: pl.id,
              initialPlaylist: library.playlists.single,
              downloadService: downloadService,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('playlist_detail_menu_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('playlist_detail_download_all_menu_item')));
        await tester.pump();

        expect(find.byKey(const Key('playlist_bulk_download_banner')), findsOneWidget);
        await tester.tap(find.byKey(const Key('playlist_bulk_download_cancel_button')));
        await tester.pump();

        for (final c in completers.values) {
          if (!c.isCompleted) {
            c.complete('content://media/external/audio/media/201');
          }
        }
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('playlist_bulk_download_banner')), findsNothing);
        expect(find.textContaining('Download cancelled'), findsOneWidget);
      },
    );

    test(
      'DownloadService.removeDownload evicts scanned Music/Melody track from LocalAudioService and skips in-flight tracks in downloadSongs',
      () async {
        final localAudio = LocalAudioService.forTesting();
        const song = Song(
          id: 'vid_rm_1',
          title: 'Pal Pal',
          artist: 'Afusic',
          thumbnailUrl: '',
        );
        localAudio.setTracksForTesting([
          const LocalAudioTrack(
            id: '101',
            contentUri: 'content://media/external/audio/media/101',
            title: 'Pal Pal',
            artist: 'Afusic',
            displayName: 'Pal Pal - Afusic.m4a',
            isMelodyDownload: true,
            videoId: 'vid_rm_1',
          ),
        ]);

        final downloadService = DownloadService.forTesting(
          localAudioService: localAudio,
        );
        addTearDown(() {
          downloadService.dispose();
          localAudio.dispose();
        });

        expect(downloadService.isSongDownloaded(song), isTrue);

        var notified = false;
        downloadService.addListener(() => notified = true);
        await downloadService.removeDownload('vid_rm_1');

        expect(notified, isTrue);
        expect(localAudio.tracks, isEmpty);
        expect(downloadService.isSongDownloaded(song), isFalse);

        // In-flight downloading track is skipped rather than counted as failed
        final inFlightCompleter = Completer<String?>();
        final activeDl = DownloadService.forTesting(
          downloader: (_, __) => inFlightCompleter.future,
        );
        addTearDown(activeDl.dispose);
        unawaited(activeDl.downloadSong(song));
        final bulkRes = await activeDl.downloadSongs([song]);
        expect(bulkRes.failed, 0);
        inFlightCompleter.complete(null);
      },
    );
  });
}
