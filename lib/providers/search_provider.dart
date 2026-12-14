import 'dart:async';
import 'package:flutter/material.dart';
import '../models/search_result.dart';
import '../services/database_service.dart';
import '../services/innertube_service.dart';
import '../services/log_service.dart';

class SearchProvider extends ChangeNotifier {
  static const Duration defaultLiveSearchDebounce = Duration(milliseconds: 1200);

  final Duration liveSearchDebounce;
  Timer? _liveSearchTimer;

  int _searchRequestToken = 0;
  int get searchRequestToken => _searchRequestToken;

  String _query = '';
  String get query => _query;

  SearchFilter _filter = SearchFilter.all;
  SearchFilter get filter => _filter;

  List<String> _suggestions = [];
  List<String> get suggestions => _suggestions;

  List<String> _history = [];
  List<String> get history => _history;

  SearchResult _results = const SearchResult();
  SearchResult get results => _results;

  bool _isLoading = false;
  bool get isLoading => _isLoading;

  bool _hasSearched = false;
  bool get hasSearched => _hasSearched;

  bool _isDisposed = false;
  String? _inflightSearchKey;
  Future<SearchResult>? _inflightSearchFuture;

  SearchProvider({
    this.liveSearchDebounce = defaultLiveSearchDebounce,
  }) {
    _loadHistory();
  }

  @override
  void dispose() {
    _isDisposed = true;
    _liveSearchTimer?.cancel();
    _liveSearchTimer = null;
    _inflightSearchKey = null;
    _inflightSearchFuture = null;
    _searchRequestToken++;
    super.dispose();
  }

  void _loadHistory() {
    _history = DatabaseService.getSearchHistory();
  }

  List<String> getMatchingHistory([String? filterQuery]) {
    final q = (filterQuery ?? _query).trim().toLowerCase();
    if (q.isEmpty) return _history;
    return _history.where((item) => item.toLowerCase().contains(q)).toList();
  }

  void setFilter(SearchFilter f) {
    _liveSearchTimer?.cancel();
    _filter = f;
    _isLoading = false;
    _inflightSearchKey = null;
    _inflightSearchFuture = null;
    _searchRequestToken++;
    notifyListeners();
  }

  void onQueryChanged(String text) async {
    final previousClean = _query.trim();
    _liveSearchTimer?.cancel();
    _query = text;
    final token = ++_searchRequestToken;
    final clean = text.trim();
    if (clean.isEmpty) {
      _suggestions = [];
      _results = const SearchResult();
      _hasSearched = false;
      _isLoading = false;
      _inflightSearchKey = null;
      _inflightSearchFuture = null;
      notifyListeners();
      return;
    }

    if ((_hasSearched || _isLoading) && clean == previousClean) {
      return;
    }

    if (_hasSearched || _isLoading) {
      _hasSearched = false;
      _isLoading = false;
      _inflightSearchKey = null;
      _inflightSearchFuture = null;
      notifyListeners();
    }

    final isDeleting = clean.length < previousClean.length;
    if (!isDeleting && clean.length >= 3) {
      _liveSearchTimer = Timer(liveSearchDebounce, () {
        if (_isDisposed || token != _searchRequestToken) return;
        unawaited(performSearch(clean, recordHistory: false));
      });
    }

    final list = await InnerTubeService.getSearchSuggestions(text);
    if (_isDisposed || token != _searchRequestToken) return;
    if (_query == text) {
      // Exclude items that are already in matching search history to prevent duplicates
      final historyMatches = getMatchingHistory(text).map((h) => h.toLowerCase()).toSet();
      _suggestions = list.where((s) => !historyMatches.contains(s.toLowerCase())).toList();
      notifyListeners();
    }
  }

  Future<void> performSearch(
    String query, {
    bool recordHistory = true,
  }) async {
    _liveSearchTimer?.cancel();
    final clean = query.trim();
    if (clean.isEmpty) return;

    final activeFilter = _filter;
    final searchKey = '${activeFilter.name}|$clean';
    final existingFuture =
        (_inflightSearchKey == searchKey) ? _inflightSearchFuture : null;

    final token = ++_searchRequestToken;

    _query = clean;
    _isLoading = true;
    _hasSearched = true;
    _suggestions = [];

    LogService.recordBreadcrumb(
      'Search performed: "$clean" (${activeFilter.name})',
      category: 'search',
    );

    if (recordHistory) {
      // Save to persistent search history immediately
      await DatabaseService.addSearchHistory(clean);
      if (_isDisposed || token != _searchRequestToken) return;
      _history = DatabaseService.getSearchHistory();
    }
    notifyListeners();

    final searchFuture = existingFuture ??
        InnerTubeService.search(clean, filter: activeFilter);
    if (existingFuture == null) {
      _inflightSearchKey = searchKey;
      _inflightSearchFuture = searchFuture;
    }

    try {
      final res = await searchFuture;
      if (_isDisposed || token != _searchRequestToken) return;
      _results = res;
    } catch (_) {
      if (_isDisposed || token != _searchRequestToken) return;
      _results = const SearchResult();
    } finally {
      if (identical(_inflightSearchFuture, searchFuture)) {
        _inflightSearchKey = null;
        _inflightSearchFuture = null;
      }
      if (!_isDisposed && token == _searchRequestToken) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> removeFromHistory(String item) async {
    await DatabaseService.removeSearchHistory(item);
    _history = DatabaseService.getSearchHistory();
    notifyListeners();
  }

  Future<void> clearHistory() async {
    await DatabaseService.clearSearchHistory();
    _history = [];
    notifyListeners();
  }

  void clearSearch() {
    clear();
  }

  void clear() {
    _liveSearchTimer?.cancel();
    _liveSearchTimer = null;
    _searchRequestToken++;
    _query = '';
    _suggestions = [];
    _results = const SearchResult();
    _hasSearched = false;
    _isLoading = false;
    notifyListeners();
  }

  @visibleForTesting
  void setResultsForTesting(SearchResult results) {
    _results = results;
    _hasSearched = true;
    _isLoading = false;
    notifyListeners();
  }
}
