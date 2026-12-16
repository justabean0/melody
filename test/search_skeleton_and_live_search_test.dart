import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:melody/models/lyrics.dart';
import 'package:melody/models/search_result.dart';
import 'package:melody/models/song.dart';
import 'package:melody/providers/library_provider.dart';
import 'package:melody/providers/playback_provider.dart';
import 'package:melody/providers/search_provider.dart';
import 'package:melody/providers/theme_provider.dart';
import 'package:melody/services/audio_service.dart';
import 'package:melody/services/database_service.dart';
import 'package:melody/services/innertube_service.dart';
import 'package:melody/ui/screens/search_screen.dart';
import 'package:melody/widgets/skeleton_loaders.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TestPlaybackProvider extends ChangeNotifier implements PlaybackProvider {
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

String _emptySearchResponseJson() => jsonEncode({
      'contents': {
        'tabbedSearchResultsRenderer': {
          'tabs': [
            {
              'tabRenderer': {
                'content': {
                  'sectionListRenderer': {'contents': []}
                }
              }
            }
          ]
        }
      }
    });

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
    InnerTubeService.clientOverride = null;
    InnerTubeService.visitorData = 'test_visitor';
  });

  tearDown(() {
    DatabaseService.setDatabaseForTesting(null);
    InnerTubeService.clientOverride = null;
    InnerTubeService.visitorData = null;
  });

  group('Per-Tab Search Skeletons', () {
    testWidgets(
      'SearchResultsSkeleton matches each SearchFilter tab without layout mismatch on OLED Black',
      (tester) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final darkScheme = ThemeProvider.buildColorScheme(
          seed: const Color(0xFF8E24AA),
          brightness: Brightness.dark,
          pureBlack: true,
        );

        Future<void> pumpSkeleton(SearchFilter filter) async {
          await tester.pumpWidget(
            MediaQuery(
              data: const MediaQueryData(
                textScaler: TextScaler.linear(1.4),
                disableAnimations: true,
              ),
              child: MaterialApp(
                theme: ThemeData(useMaterial3: true, colorScheme: darkScheme),
                home: Scaffold(body: SearchResultsSkeleton(filter: filter)),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        Iterable<SkeletonBox> boxesWhere(bool Function(SkeletonBox) test) {
          return tester.widgetList<SkeletonBox>(find.byType(SkeletonBox)).where(test);
        }

        // Songs & Videos: vertical song rows only (48dp art), no 42dp Top Result circle, no 138dp/80dp shelves
        for (final filter in [SearchFilter.songs, SearchFilter.videos]) {
          await pumpSkeleton(filter);
          expect(boxesWhere((b) => b.width == 48 && b.height == 48).length, 8);
          expect(boxesWhere((b) => b.width == 42 && b.height == 42), isEmpty);
          expect(boxesWhere((b) => b.width == 138 && b.height == 138), isEmpty);
          expect(boxesWhere((b) => b.width == 80 && b.height == 80), isEmpty);
        }

        // Albums & Playlists: 138dp square shelf only, no 42dp Top Result, no 48dp song rows
        for (final filter in [SearchFilter.albums, SearchFilter.playlists]) {
          await pumpSkeleton(filter);
          expect(boxesWhere((b) => b.width == 138 && b.height == 138).length, 4);
          expect(boxesWhere((b) => b.width == 48 && b.height == 48), isEmpty);
          expect(boxesWhere((b) => b.width == 42 && b.height == 42), isEmpty);
        }

        // Artists: 80dp circular shelf only
        await pumpSkeleton(SearchFilter.artists);
        expect(
          boxesWhere((b) => b.shape == BoxShape.circle && b.width == 80 && b.height == 80).length,
          5,
        );
        expect(boxesWhere((b) => b.width == 48 && b.height == 48), isEmpty);
        expect(boxesWhere((b) => b.width == 42 && b.height == 42), isEmpty);
      },
    );

    testWidgets(
      'SearchScreen passes selected filter to SearchResultsSkeleton during loading',
      (tester) async {
        final searchCompleter = Completer<http.Response>();
        InnerTubeService.clientOverride = MockClient((request) async {
          if (request.url.path.contains('search')) {
            return searchCompleter.future;
          }
          return http.Response('{}', 200);
        });

        final searchProvider = SearchProvider();
        addTearDown(searchProvider.dispose);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<SearchProvider>.value(value: searchProvider),
              ChangeNotifierProvider<PlaybackProvider>.value(value: _TestPlaybackProvider()),
              ChangeNotifierProvider<LibraryProvider>(create: (_) => LibraryProvider()),
            ],
            child: const MaterialApp(home: SearchScreen()),
          ),
        );

        await tester.tap(find.text('Albums'));
        await tester.pump();
        unawaited(searchProvider.performSearch('Arijit'));
        await tester.pump();

        final skeleton = tester.widget<SearchResultsSkeleton>(
          find.byType(SearchResultsSkeleton),
        );
        expect(skeleton.filter, SearchFilter.albums);

        searchCompleter.complete(
          http.Response(
            _emptySearchResponseJson(),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        );
        await tester.pumpAndSettle();
      },
    );
  });

  group('Submit-Only Search & Suggestions', () {
    testWidgets(
      'Typing fetches suggestions without triggering performSearch, while tapping suggestion, history, or keyboard submit triggers performSearch',
      (tester) async {
        final searchedQueries = <String>[];
        final suggestionQueries = <String>[];
        InnerTubeService.clientOverride = MockClient((request) async {
          if (request.url.path.endsWith('/youtubei/v1/search')) {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            searchedQueries.add(body['query']?.toString() ?? '');
            return http.Response(
              _emptySearchResponseJson(),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (request.url.path.endsWith('/music/get_search_suggestions')) {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final input = body['input']?.toString() ?? '';
            suggestionQueries.add(input);
            return http.Response(
              jsonEncode({
                'contents': [
                  {
                    'searchSuggestionsSectionRenderer': {
                      'contents': [
                        {
                          'searchSuggestionRenderer': {
                            'suggestion': {
                              'runs': [
                                {'text': '$input song'}
                              ]
                            }
                          }
                        }
                      ]
                    }
                  }
                ]
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response('{"contents":[]}', 200);
        });

        final searchProvider = SearchProvider();
        addTearDown(searchProvider.dispose);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<SearchProvider>.value(value: searchProvider),
              ChangeNotifierProvider<PlaybackProvider>.value(value: _TestPlaybackProvider()),
              ChangeNotifierProvider<LibraryProvider>(create: (_) => LibraryProvider()),
            ],
            child: const MaterialApp(home: SearchScreen()),
          ),
        );

        final searchBar = tester.widget<SearchBar>(find.byType(SearchBar));
        expect(searchBar.textInputAction, TextInputAction.search);

        // Typing never triggers performSearch automatically, even past 1.5s
        await tester.enterText(find.byType(SearchBar), 'k');
        await tester.pump();
        await tester.enterText(find.byType(SearchBar), 'ke');
        await tester.pump();
        await tester.enterText(find.byType(SearchBar), 'kesariya');
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 1600));

        expect(searchedQueries, isEmpty);
        expect(searchProvider.hasSearched, isFalse);
        expect(suggestionQueries, contains('kesariya'));
        expect(find.text('kesariya song'), findsOneWidget);

        // Switching filter chips in unsubmitted suggestion state must NOT trigger search
        await tester.tap(find.text('Songs'));
        await tester.pumpAndSettle();
        expect(searchProvider.filter, SearchFilter.songs);
        expect(searchedQueries, isEmpty);
        expect(searchProvider.hasSearched, isFalse);

        // Tapping trailing north_west arrow populates field & refreshes suggestions without searching
        await tester.tap(find.byIcon(Icons.north_west).first);
        await tester.pumpAndSettle();
        expect(searchedQueries, isEmpty);
        expect(searchProvider.hasSearched, isFalse);
        expect(find.text('kesariya song song'), findsOneWidget);

        // Tapping a suggestion row populates field and submits search
        await tester.tap(find.text('kesariya song song'));
        await tester.pumpAndSettle();
        expect(searchedQueries, ['kesariya song song']);
        expect(searchProvider.hasSearched, isTrue);
        expect(DatabaseService.getSearchHistory(), ['kesariya song song']);

        // Switching filter chip AFTER submit triggers search with the new filter
        await tester.tap(find.text('All'));
        await tester.pumpAndSettle();
        expect(searchedQueries, ['kesariya song song', 'kesariya song song']);

        // Editing query switches back to suggestions view and clears previous results without searching
        await tester.enterText(find.byType(SearchBar), 'tum hi ho');
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 1600));
        expect(searchProvider.hasSearched, isFalse);
        expect(searchProvider.results.isEmpty, isTrue);
        expect(searchedQueries.length, 2);

        // Keyboard submit runs performSearch immediately and records history
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(searchedQueries, ['kesariya song song', 'kesariya song song', 'tum hi ho']);
        expect(DatabaseService.getSearchHistory(), ['tum hi ho', 'kesariya song song']);

        // Trailing whitespace on already-submitted query keeps results intact without re-searching
        await tester.enterText(find.byType(SearchBar), 'tum hi ho ');
        await tester.pump(const Duration(milliseconds: 500));
        expect(searchProvider.hasSearched, isTrue);
        expect(searchedQueries.length, 3);

        // Clearing search shows history; tapping a history item submits search
        await tester.tap(find.byIcon(Icons.close_rounded));
        await tester.pumpAndSettle();
        expect(searchProvider.hasSearched, isFalse);
        await tester.tap(find.text('kesariya song song'));
        await tester.pumpAndSettle();
        expect(searchedQueries, [
          'kesariya song song',
          'kesariya song song',
          'tum hi ho',
          'kesariya song song',
        ]);
      },
    );
  });
}
