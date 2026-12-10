import 'dart:collection';
import 'dart:math' as math;
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../models/browse_result.dart';
import '../models/search_result.dart';
import '../models/song.dart';
import 'database_service.dart';
import 'innertube_service.dart';
import 'log_service.dart';

class LanguageConfig {
  final String language;
  final String gl;
  final String hl;
  final List<String> keywords;
  final bool useCountryCharts;

  const LanguageConfig({
    required this.language,
    required this.gl,
    required this.hl,
    required this.keywords,
    this.useCountryCharts = true,
  });
}

class UserTasteProfile {
  final Map<String, int> genreWeights;
  final List<String> topGenres;
  final List<String> topArtists;
  final Set<String> listenedSongIds;
  final bool hasHistory;
  final Map<String, double> trackAffinities;
  final Map<String, double> artistAffinities;
  final Map<String, String> artistDisplayNames;
  final Map<String, double> weightedGenreScores;
  final List<Song> topSeedSongs;
  final List<Song> forgottenFavoriteSongs;
  final Set<String> skippedSongIds;
  final Map<String, DateTime> lastPlayedAt;
  final Map<String, DateTime> lastSkippedAt;
  final Set<String> earnedSongIds;

  const UserTasteProfile({
    required this.genreWeights,
    required this.topGenres,
    required this.topArtists,
    required this.listenedSongIds,
    required this.hasHistory,
    this.trackAffinities = const {},
    this.artistAffinities = const {},
    this.artistDisplayNames = const {},
    this.weightedGenreScores = const {},
    this.topSeedSongs = const [],
    this.forgottenFavoriteSongs = const [],
    this.skippedSongIds = const {},
    this.lastPlayedAt = const {},
    this.lastSkippedAt = const {},
    this.earnedSongIds = const {},
  });

  String get dominantGenre => topGenres.isNotEmpty ? topGenres.first : 'Pop';
}

class RecommendationService {
  static const int maxMoodGenreCacheEntries = 16;
  static const int maxFeaturedBrowseCacheEntries = 16;
  static const int maxRelatedTracksCacheEntries = 24;
  static const int maxPersonalizedShelvesCacheEntries = 16;
  static const Duration _moodGenreCacheTtl = Duration(minutes: 30);
  static const Duration _browseCacheTtl = Duration(minutes: 10);
  static const Duration _relatedTracksCacheTtl = Duration(minutes: 10);
  static const Duration _shelvesCacheTtl = Duration(minutes: 10);

  static final LinkedHashMap<String, ({List<MoodGenreItem> items, DateTime cachedAt})>
      _moodGenreCache = LinkedHashMap();
  static final LinkedHashMap<String, List<BrowseMediaItem>> _featuredBrowseCache =
      LinkedHashMap();
  static final Map<String, DateTime> _featuredBrowseCacheTime = {};
  static final LinkedHashMap<String, ({List<Song> songs, DateTime cachedAt})>
      _relatedTracksCache = LinkedHashMap();
  static final LinkedHashMap<String, ({List<PersonalizedShelf> shelves, DateTime cachedAt})>
      _personalizedShelvesCache = LinkedHashMap();
  static final Map<String, Future<List<Song>>> _inFlightGenreTracks = {};

  @visibleForTesting
  static int get moodGenreCacheLength => _moodGenreCache.length;

  @visibleForTesting
  static int get featuredBrowseCacheLength => _featuredBrowseCache.length;

  @visibleForTesting
  static int get relatedTracksCacheLength => _relatedTracksCache.length;

  @visibleForTesting
  static int get personalizedShelvesCacheLength =>
      _personalizedShelvesCache.length;

  static const List<String> _englishExcludedHubTerms = [
    'indian',
    'hindi',
    'desi',
    'bollywood',
    'punjabi',
    'tamil',
    'telugu',
    'bengali',
    'bangla',
    'marathi',
    'kannada',
    'malayalam',
    'bhojpuri',
    'gujarati',
    'haryanvi',
    'k-pop',
    'k pop',
    'kpop',
    'j-pop',
    'j pop',
    'jpop',
    'latin',
    'spanish',
    'reggaeton',
    'french',
    'francais',
    'français',
    'chanson',
    'en français',
    'variété',
    'variete',
    'paroles',
    'clip officiel',
    'vidéo officielle',
    'italian',
    'italiano',
    'german',
    'deutsch',
    'portuguese',
    'português',
    'turkish',
    'türkçe',
    'russian',
    'arabic',
    'urdu',
    'african',
    'afrobeat',
    'carnatic',
    'hindustani',
    'i-pop',
    'tollywood',
    'kollywood',
    'mollywood',
    'sandalwood',
    'cafecito',
    'indo-',
  ];

  static final RegExp _devanagariRegex = RegExp(r'[\u0900-\u097F]');
  static final RegExp _nonLatinScriptRegex = RegExp(
    r'[\u0400-\u04FF\u0600-\u06FF\u0900-\u0DFF\u3040-\u30FF\u4E00-\u9FFF\uAC00-\uD7AF]',
  );
  static final RegExp _hindiCueRegex = RegExp(
    r'\b(hindi|bollywood|desi|bhojpuri|haryanvi|t-series|zee music|saiyaara|guzarish|payal|kesariya|satranga|chaleya|tum hi ho|aashiqui|mohabbat|ishq|pyaar|dil|humsafar|sanam|barsaat|tere liye|rabba|zindagi|khuda|arijit|shreya ghoshal|jubin|atif aslam|pritam|neha kakkar|sonu nigam|alka yagnik|udit narayan|armaan malik|darshan raval|mohit chauhan|mohit love|tanishk|b praak|badshah|diljit)\b',
    caseSensitive: false,
  );
  static final RegExp _frenchStrongCueRegex = RegExp(
    r"(?:^|[\s(\[])(?:c'est|j'ai|j'veux|n'est|qu'il|qu'elle|qu'on|l'amour|l'ombre|l'âme|d'un|d'une|aujourd'hui|toujours|jamais|pourquoi|peut-être|dernière|chanson|paroles|clip officiel|vidéo officielle|français|française|cœur|étoile|soleil|maintenant|ensemble)(?:$|[\s)\],.!?:;])",
    caseSensitive: false,
  );
  static final RegExp _frenchAccentRegex = RegExp(r'[àâçéèêëîïôœùûüÿ]', caseSensitive: false);
  static final RegExp _frenchFunctionWordRegex = RegExp(
    r'\b(?:je|tu|nous|vous|mon|ton|son|mes|tes|ses|avec|sans|dans|pour|tout|tous|rien|encore|quand|les|des|une)\b',
    caseSensitive: false,
  );
  static final RegExp _spanishStrongCueRegex = RegExp(
    r'(?:^|[\s(\[])(?:canción|música|corazón|contigo|conmigo|siempre|quien|porque|quiero|ella quiere|quiere beber|una noche|mi gente|baila conmigo|te amo|anuel aa|estoy|para ti|sin ti|te quiero|mi amor|la vida|el amor|una vez|también|video oficial|audio oficial|diablos|neblina|bichote|toco)(?:$|[\s)\],.!?:;])',
    caseSensitive: false,
  );
  static final RegExp _spanishAccentRegex = RegExp(r'[ñ¡¿áéíóú]', caseSensitive: false);
  static final RegExp _spanishFunctionWordRegex = RegExp(
    r'\b(?:que|los|las|por|para|una|del|con|sin|como|pero|más)\b',
    caseSensitive: false,
  );

  /// Detects unmistakable non-English Latin-script tracks (e.g. French or Spanish)
  /// used ONLY to block unseeded chart/hub bleed when English is the entry-gate baseline.
  static bool isLikelyForeignLatinTrack(Song song) {
    final combined = '${song.title} ${song.artist}';
    if (_frenchStrongCueRegex.hasMatch(combined)) return true;
    if (_frenchAccentRegex.hasMatch(combined) &&
        _frenchFunctionWordRegex.hasMatch(combined)) {
      return true;
    }
    if (_spanishStrongCueRegex.hasMatch(combined)) return true;
    if (_spanishAccentRegex.hasMatch(combined) &&
        _spanishFunctionWordRegex.hasMatch(combined)) {
      return true;
    }
    return false;
  }

  static final RegExp _versionMarkerRegex = RegExp(
    r'(?:\(|\[|[-–|]\s*|\s+)(?:official\b|lyrics?\b|audio\b|video\b|live\b|acoustic\b|remix\b|slowed\b|reverb\b|sped\s*up\b|speed\s*up\b|nightcore\b|8d\b|lofi\b|lo-fi\b|instrumental\b|cover\b|version\b|radio\s*edit\b|unplugged\b|karaoke\b|bootleg\b)',
    caseSensitive: false,
  );

  static bool _hasVersionMarker(String title) =>
      _versionMarkerRegex.hasMatch(title);

  /// Normalizes a track title for version deduplication (strips live/acoustic/remix/slowed/reverb/8D/sped-up/lyric-video tags).
  static String normalizeTrackKey(String title) {
    var normalized = title.toLowerCase();
    normalized = normalized.replaceAll(RegExp(r'\([^)]*\)'), ' ');
    normalized = normalized.replaceAll(RegExp(r'\[[^\]]*\]'), ' ');
    normalized = normalized.replaceAll(
      RegExp(
        r'\s*[-–|]\s*(?:official\b|lyrics?\b|audio\b|video\b|live\b|acoustic\b|remix\b|slowed\b|reverb\b|sped\s*up\b|speed\s*up\b|nightcore\b|8d\b|lofi\b|lo-fi\b|instrumental\b|cover\b|version\b|radio\s*edit\b|unplugged\b|karaoke\b|bootleg\b).*$',
      ),
      ' ',
    );
    normalized = normalized.replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ');
    normalized = normalized.replaceAll(RegExp(r'\s+'), ' ').trim();
    normalized = normalized.replaceAll(
      RegExp(
        r'\s+(?:(?:slowed(?:\s*(?:and|n)?\s*reverb)?|reverb|remix|acoustic|sped\s*up|speed\s*up|nightcore|8d(?:\s*audio)?|lofi(?:\s*version)?|lo\s*fi(?:\s*version)?|live(?:\s*version|\s*session)?|instrumental|radio\s*edit|official\s*(?:lyric|audio|video)|lyric\s*video|lyrics)(?:\s+(?:version|mix|edit|audio|video))*)$',
      ),
      '',
    ).trim();
    return normalized;
  }

  /// Extracts a normalized primary artist key for artist-diversity capping.
  static String primaryArtistKey(String artist) {
    final cleaned = InnerTubeService.cleanArtistText(artist);
    if (cleaned.isEmpty) return '';
    final primary = cleaned
        .split(RegExp(r',|&|\bfeat\.?\b|\bft\.?\b', caseSensitive: false))
        .first
        .trim()
        .toLowerCase();
    if (primary.isEmpty || primary == 'unknown' || primary == 'unknown artist') {
      return '';
    }
    return primary;
  }

  static String _normalizedSongSignature(Song song) {
    final titleKey = normalizeTrackKey(song.title);
    final artistKey = primaryArtistKey(song.artist);
    return artistKey.isNotEmpty ? '$titleKey|$artistKey' : titleKey;
  }

  /// Returns true if a title/text carries regional or non-English markers excluded for [config].
  static bool _isExcludedForConfig(String text, LanguageConfig config) {
    if (config.language != 'English') return false;
    final lower = text.toLowerCase();
    for (final term in _englishExcludedHubTerms) {
      if (lower.contains(term)) return true;
    }
    return false;
  }

  /// Detects likely Hindi/Bollywood songs (Devanagari script or unambiguous Hindi cues).
  static bool isLikelyHindiTrack(Song song) {
    final combined = '${song.title} ${song.artist}';
    if (_devanagariRegex.hasMatch(combined)) return true;
    return _hindiCueRegex.hasMatch(combined);
  }

  /// Checks whether a candidate song is a valid single and matches [config]'s language boundaries.
  static bool _isEligibleTrackForConfig(Song song, LanguageConfig config) {
    if (!isSingleSong(song)) return false;
    if (config.language == 'English') {
      final combined = '${song.title} ${song.artist}';
      if (_isExcludedForConfig(combined, config)) return false;
      if (_nonLatinScriptRegex.hasMatch(combined)) return false;
      if (isLikelyHindiTrack(song)) return false;
      if (isLikelyForeignLatinTrack(song)) return false;
    }
    return true;
  }

  /// Matches a Mood & Genre hub cleanly using exact title matching first, then whole-token matching,
  /// preventing regional pop hubs (e.g. "Indian pop", "K-Pop", "Punjabi Pop") from matching English "pop".
  static MoodGenreItem? matchMoodGenreHub(
    List<MoodGenreItem> moodGenres,
    LanguageConfig config,
  ) {
    final eligible = moodGenres
        .where((m) => !_isExcludedForConfig(m.title, config))
        .toList();

    for (final kw in config.keywords) {
      final lowerKw = kw.toLowerCase();
      final exact = eligible.cast<MoodGenreItem?>().firstWhere(
            (m) => m != null && m.title.trim().toLowerCase() == lowerKw,
            orElse: () => null,
          );
      if (exact != null) return exact;
    }

    for (final kw in config.keywords) {
      final lowerKw = kw.toLowerCase();
      final boundary = RegExp('(^|[^a-z0-9])${RegExp.escape(lowerKw)}([^a-z0-9]|\$)');
      final partial = eligible.cast<MoodGenreItem?>().firstWhere(
            (m) => m != null && boundary.hasMatch(m.title.toLowerCase()),
            orElse: () => null,
          );
      if (partial != null) return partial;
    }

    return null;
  }

  /// Clears in-memory caches (useful for testing and language changes)
  static void clearCache() {
    _moodGenreCache.clear();
    _featuredBrowseCache.clear();
    _featuredBrowseCacheTime.clear();
    _relatedTracksCache.clear();
    _personalizedShelvesCache.clear();
    _inFlightGenreTracks.clear();
  }

  /// Maps supported languages to country/language codes and target genre/hub keywords
  static LanguageConfig getLanguageConfig(
    String language, {
    List<String>? allSelectedLanguages,
  }) {
    switch (language) {
      case 'Hindi':
        return const LanguageConfig(
          language: 'Hindi',
          gl: 'IN',
          hl: 'en',
          keywords: ['hindi', 'bollywood', 'desi', 'indian pop'],
          useCountryCharts: true,
        );
      case 'Punjabi':
        return const LanguageConfig(
          language: 'Punjabi',
          gl: 'IN',
          hl: 'en',
          keywords: ['punjabi', 'bhangra', 'desi'],
          useCountryCharts: false,
        );
      case 'Tamil':
        return const LanguageConfig(
          language: 'Tamil',
          gl: 'IN',
          hl: 'en',
          keywords: ['tamil', 'kollywood'],
          useCountryCharts: false,
        );
      case 'Telugu':
        return const LanguageConfig(
          language: 'Telugu',
          gl: 'IN',
          hl: 'en',
          keywords: ['telugu', 'tollywood'],
          useCountryCharts: false,
        );
      case 'Bengali':
        return const LanguageConfig(
          language: 'Bengali',
          gl: 'IN',
          hl: 'en',
          keywords: ['bengali', 'bangla'],
          useCountryCharts: false,
        );
      case 'Marathi':
        return const LanguageConfig(
          language: 'Marathi',
          gl: 'IN',
          hl: 'en',
          keywords: ['marathi'],
          useCountryCharts: false,
        );
      case 'Kannada':
        return const LanguageConfig(
          language: 'Kannada',
          gl: 'IN',
          hl: 'en',
          keywords: ['kannada', 'sandalwood'],
          useCountryCharts: false,
        );
      case 'Malayalam':
        return const LanguageConfig(
          language: 'Malayalam',
          gl: 'IN',
          hl: 'en',
          keywords: ['malayalam', 'mollywood'],
          useCountryCharts: false,
        );
      case 'Bhojpuri':
        return const LanguageConfig(
          language: 'Bhojpuri',
          gl: 'IN',
          hl: 'en',
          keywords: ['bhojpuri', 'desi'],
          useCountryCharts: false,
        );
      case 'Korean':
        return const LanguageConfig(
          language: 'Korean',
          gl: 'KR',
          hl: 'en',
          keywords: ['k-pop', 'korean', 'k pop', 'kpop'],
          useCountryCharts: true,
        );
      case 'Japanese':
        return const LanguageConfig(
          language: 'Japanese',
          gl: 'JP',
          hl: 'en',
          keywords: ['j-pop', 'japanese', 'j pop', 'jpop', 'anime'],
          useCountryCharts: true,
        );
      case 'Spanish':
        return const LanguageConfig(
          language: 'Spanish',
          gl: 'MX',
          hl: 'en',
          keywords: ['latin', 'spanish', 'reggaeton', 'latino'],
          useCountryCharts: true,
        );
      case 'French':
        return const LanguageConfig(
          language: 'French',
          gl: 'FR',
          hl: 'en',
          keywords: ['french', 'francais', 'chanson'],
          useCountryCharts: true,
        );
      case 'Arabic':
        return const LanguageConfig(
          language: 'Arabic',
          gl: 'SA',
          hl: 'en',
          keywords: ['arabic', 'khaleeji', 'tarab'],
          useCountryCharts: true,
        );
      case 'Urdu':
        return const LanguageConfig(
          language: 'Urdu',
          gl: 'PK',
          hl: 'en',
          keywords: ['urdu', 'sufi', 'ghazal', 'coke studio'],
          useCountryCharts: true,
        );
      case 'English':
      default:
        return const LanguageConfig(
          language: 'English',
          gl: 'US',
          hl: 'en',
          keywords: ['pop', 'hits', 'dance', 'rock', 'hip-hop'],
          useCountryCharts: true,
        );
    }
  }

  /// Blacklisted terms indicating compilations, DJ mixes, or multi-hour jukeboxes
  static const List<String> _compilationBlacklist = [
    'jukebox',
    'full album',
    'compilation',
    'non stop',
    'non-stop',
    'nonstop',
    'mashup',
    'dj mix',
    'party mix',
    'megamix',
    'audio jukebox',
    'video jukebox',
    '1 hour',
    '2 hour',
    '3 hour',
    'all songs',
    'top 50',
    'top 100',
    'collection',
    'soundtrack',
    'greatest hits',
    'best songs of',
  ];

  /// Strictly determines if a song is an individual/single track rather than a compilation/jukebox
  static bool isSingleSong(Song song) {
    // Single songs are typically 1 to 12 minutes. Anything > 12 min (720s) or < 60s (if duration is known) is excluded.
    if (song.duration > 720 || (song.duration > 0 && song.duration < 60)) {
      return false;
    }

    final lowerTitle = song.title.toLowerCase();
    for (final kw in _compilationBlacklist) {
      if (lowerTitle.contains(kw)) {
        return false;
      }
    }
    return true;
  }

  /// Categorizes a track into a high-level musical genre
  static String inferGenre(Song song) {
    final text = '${song.title} ${song.artist}'.toLowerCase();

    if (text.contains('lo-fi') ||
        text.contains('lofi') ||
        text.contains('chill') ||
        text.contains('acoustic') ||
        text.contains('ambient') ||
        text.contains('peaceful') ||
        text.contains('sleep')) {
      return 'Chill';
    }
    if (text.contains('love') ||
        text.contains('romantic') ||
        text.contains('romance') ||
        text.contains('dil') ||
        text.contains('pyaar') ||
        text.contains('ishq') ||
        text.contains('heart') ||
        text.contains('humsafar') ||
        text.contains('slow')) {
      return 'Romance';
    }
    if (text.contains('rap') ||
        text.contains('hip hop') ||
        text.contains('hip-hop') ||
        text.contains('trap') ||
        text.contains('drill') ||
        text.contains('flow')) {
      return 'Hip-Hop';
    }
    if (text.contains('party') ||
        text.contains('dance') ||
        text.contains('club') ||
        text.contains('remix') ||
        text.contains('edm') ||
        text.contains('bhangra') ||
        text.contains('dhol')) {
      return 'Party';
    }
    if (text.contains('rock') ||
        text.contains('metal') ||
        text.contains('guitar') ||
        text.contains('punk') ||
        text.contains('band')) {
      return 'Rock';
    }
    if (text.contains('workout') ||
        text.contains('gym') ||
        text.contains('motivation') ||
        text.contains('energy') ||
        text.contains('beast')) {
      return 'Workout';
    }
    if (text.contains('study') ||
        text.contains('focus') ||
        text.contains('instrumental') ||
        text.contains('piano') ||
        text.contains('classical')) {
      return 'Focus';
    }
    if (text.contains('sufi') ||
        text.contains('ghazal') ||
        text.contains('qawwali') ||
        text.contains('folk') ||
        text.contains('indie') ||
        text.contains('unplugged')) {
      return 'Indie';
    }

    return 'Pop';
  }

  /// Exponential recency decay using a 14-day half-life (`0.5^(ageDays / 14)`).
  @visibleForTesting
  static double recencyDecay(
    DateTime eventTime,
    DateTime now, {
    double halfLifeDays = 14.0,
  }) {
    final ageHours = now.difference(eventTime).inMinutes / 60.0;
    if (ageHours <= 0) return 1.0;
    final ageDays = ageHours / 24.0;
    return math.pow(0.5, ageDays / halfLifeDays).toDouble();
  }

  /// Builds a weighted taste profile combining explicit likes (`+5.0`), completed plays
  /// (`>= 80%`, `+3.0`), repeat plays (`+1.5` per replay), manual search selections (`+2.0`),
  /// and early-skip penalties (`< 25%` or `< 20s`, `-2.5` + seed cooldown) with 14-day decay.
  static UserTasteProfile getUserTasteProfile({DateTime? now}) {
    return computeTasteProfile(now: now);
  }

  static UserTasteProfile computeTasteProfile({DateTime? now}) {
    final refNow = now ?? DateTime.now();
    final history =
        DatabaseService.getHistory().where((s) => !s.isPodcast).toList();
    final liked =
        DatabaseService.getLikedSongs().where((s) => !s.isPodcast).toList();
    final likedTimestamps = DatabaseService.getLikedTimestamps();
    final signals = DatabaseService.getTasteSignals(limit: 400)
        .where((s) => !s.isPodcast)
        .toList();

    if (history.isEmpty && liked.isEmpty && signals.isEmpty) {
      return const UserTasteProfile(
        genreWeights: {},
        topGenres: [],
        topArtists: [],
        listenedSongIds: {},
        hasHistory: false,
      );
    }

    final songById = <String, Song>{};
    for (final s in liked) {
      songById.putIfAbsent(s.id, () => s);
    }
    for (final s in history) {
      songById.putIfAbsent(s.id, () => s);
    }
    for (final sig in signals) {
      songById.putIfAbsent(sig.songId, sig.toSong);
    }

    final likedIds = liked.map((s) => s.id).toSet();
    final signalsBySong = <String, List<TasteSignalEntry>>{};
    final hasPlayTelemetry = <String>{};
    for (final sig in signals) {
      signalsBySong.putIfAbsent(sig.songId, () => []).add(sig);
      if (sig.signalType == 'play' || sig.signalType == 'skip') {
        hasPlayTelemetry.add(sig.songId);
      }
    }

    final trackAffinities = <String, double>{};
    final artistAffinities = <String, double>{};
    final artistCooldowns = <String, double>{};
    final artistDisplayNames = <String, String>{};
    final weightedGenres = <String, double>{};
    final lastPlayedAt = <String, DateTime>{};
    final lastSkippedAt = <String, DateTime>{};
    final skippedSongIds = <String>{};
    final earnedSongIds = <String>{};

    void registerArtistName(Song song) {
      final cleanArtist = InnerTubeService.cleanArtistText(song.artist);
      final key = primaryArtistKey(song.artist);
      if (key.isNotEmpty &&
          cleanArtist.isNotEmpty &&
          cleanArtist.toLowerCase() != 'unknown' &&
          cleanArtist.toLowerCase() != 'unknown artist') {
        artistDisplayNames.putIfAbsent(key, () => cleanArtist);
      }
    }

    for (final entry in songById.entries) {
      final songId = entry.key;
      final song = entry.value;
      registerArtistName(song);
      final artistKey = primaryArtistKey(song.artist);
      final genre = inferGenre(song);

      double trackScore = 0.0;
      double artistDelta = 0.0;
      double genreDelta = 0.0;
      bool earned = likedIds.contains(songId);
      int meaningfulPlayCount = 0;
      bool hasCompletedBonus = false;

      final songSignals = signalsBySong[songId];
      if (songSignals != null && songSignals.isNotEmpty) {
        final chronological = List<TasteSignalEntry>.from(songSignals)
          ..sort((a, b) => a.timestamp.compareTo(b.timestamp));

        for (final sig in chronological) {
          final decay = recencyDecay(sig.timestamp, refNow);
          if (sig.signalType == 'search_select') {
            trackScore += 2.0 * decay;
            artistDelta += 1.0 * decay;
            genreDelta += 1.0 * decay;
            continue;
          }

          final effDur = sig.trackDurationSeconds > 0
              ? sig.trackDurationSeconds
              : song.duration;
          final ratio = effDur > 0 ? (sig.listenedSeconds / effDur) : 0.0;
          final isSkip = !sig.completed &&
              (sig.isEarlySkip ||
                  sig.signalType == 'skip' ||
                  sig.listenedSeconds < 20 ||
                  (effDur > 0 && ratio < 0.25));

          if (isSkip) {
            trackScore -= 2.5 * decay;
            if (artistKey.isNotEmpty) {
              artistCooldowns[artistKey] =
                  (artistCooldowns[artistKey] ?? 0.0) + (0.75 * decay);
            }
            skippedSongIds.add(songId);
            final prevSkip = lastSkippedAt[songId];
            if (prevSkip == null || sig.timestamp.isAfter(prevSkip)) {
              lastSkippedAt[songId] = sig.timestamp;
            }
            continue;
          }

          final isCompleted = sig.completed || (effDur > 0 && ratio >= 0.80);
          final isMeaningful = isCompleted ||
              (effDur > 0 && ratio >= 0.50) ||
              (effDur == 0 && sig.listenedSeconds >= 60);

          final prevPlay = lastPlayedAt[songId];
          if (prevPlay == null || sig.timestamp.isAfter(prevPlay)) {
            lastPlayedAt[songId] = sig.timestamp;
          }

          if (isCompleted) {
            meaningfulPlayCount++;
            earned = true;
            final double baseWeight;
            if (meaningfulPlayCount == 1) {
              baseWeight = 3.0;
              hasCompletedBonus = true;
            } else if (!hasCompletedBonus) {
              baseWeight = 3.0; // +1.5 replay + +1.5 completion upgrade
              hasCompletedBonus = true;
            } else {
              baseWeight = 1.5; // +1.5 per replay
            }
            final delta = baseWeight * decay;
            trackScore += delta;
            artistDelta += delta;
            genreDelta += delta;
          } else if (isMeaningful) {
            meaningfulPlayCount++;
            earned = true;
            final delta = 1.5 * decay;
            trackScore += delta;
            artistDelta += delta;
            genreDelta += delta;
          } else {
            // Between 25% and 50% (and >= 20s): mild engagement without unlocking foreign taste
            trackScore += 0.5 * decay;
          }
        }
      }

      // Explicit Like (+5.0 with long-term artist/taste anchor floor)
      if (likedIds.contains(songId)) {
        final likedAt = likedTimestamps[songId];
        final likeDecay =
            likedAt != null ? recencyDecay(likedAt, refNow) : 0.5;
        final likeWeight = 5.0 * (0.4 + 0.6 * likeDecay);
        trackScore += likeWeight;
        artistDelta += likeWeight;
        genreDelta += likeWeight;
        earned = true;
      }

      // Legacy history entries lacking playback telemetry (keeps addToHistory-only flows compatible)
      final histIdx = history.indexWhere((s) => s.id == songId);
      if (histIdx >= 0 && !hasPlayTelemetry.contains(songId)) {
        final legacyDecay =
            math.pow(0.85, histIdx).toDouble().clamp(0.25, 1.0);
        final legacyWeight = 2.0 * legacyDecay;
        trackScore += legacyWeight;
        artistDelta += legacyWeight;
        genreDelta += legacyWeight;
        earned = true;
      }

      if (earned) {
        earnedSongIds.add(songId);
      }

      trackAffinities[songId] = trackScore;
      if (artistKey.isNotEmpty && artistDelta != 0.0) {
        artistAffinities[artistKey] =
            (artistAffinities[artistKey] ?? 0.0) + artistDelta;
      }
      if (genreDelta > 0.0) {
        weightedGenres[genre] = (weightedGenres[genre] ?? 0.0) + genreDelta;
      }
    }

    // Apply early-skip seed cooldowns to artist affinity scores
    for (final entry in artistCooldowns.entries) {
      artistAffinities[entry.key] =
          (artistAffinities[entry.key] ?? 0.0) - entry.value;
    }

    // Only keep tracks with positive earned affinity as seeds
    final topSeedSongs = earnedSongIds
        .map((id) => songById[id])
        .whereType<Song>()
        .where((s) => (trackAffinities[s.id] ?? 0.0) > 0.0)
        .toList()
      ..sort((a, b) {
        final sa = (trackAffinities[a.id] ?? 0.0) +
            ((artistAffinities[primaryArtistKey(a.artist)] ?? 0.0) * 0.25);
        final sb = (trackAffinities[b.id] ?? 0.0) +
            ((artistAffinities[primaryArtistKey(b.artist)] ?? 0.0) * 0.25);
        return sb.compareTo(sa);
      });

    // Identify forgotten favorites: liked or high-affinity songs not played in 14+ days
    const forgottenAge = Duration(days: 14);
    final forgottenFavorites = <Song>[];
    for (final song in songById.values) {
      if (!earnedSongIds.contains(song.id)) continue;
      final aff = trackAffinities[song.id] ?? 0.0;
      final isLiked = likedIds.contains(song.id);
      if (!isLiked && aff < 2.0) continue;
      final lastPlay = lastPlayedAt[song.id];
      final likedAt = likedTimestamps[song.id];
      final stalePlay =
          lastPlay == null || refNow.difference(lastPlay) >= forgottenAge;
      if (!stalePlay) continue;
      // Avoid calling a brand-new today's like "forgotten" unless it was liked >= 14d ago (or un-timestamped older back-catalog)
      final staleLike = !isLiked ||
          likedAt == null ||
          refNow.difference(likedAt) >= forgottenAge;
      if (staleLike || (lastPlay != null && refNow.difference(lastPlay) >= forgottenAge)) {
        forgottenFavorites.add(song);
      }
    }
    forgottenFavorites.sort((a, b) =>
        (trackAffinities[b.id] ?? 0.0).compareTo(trackAffinities[a.id] ?? 0.0));

    final sortedGenreEntries = weightedGenres.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final genreWeightsInt = <String, int>{
      for (final e in sortedGenreEntries) e.key: e.value.round().clamp(1, 10000),
    };

    final sortedArtists = artistAffinities.entries
        .where((e) => e.value > 0.0)
        .toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topArtists = sortedArtists
        .take(8)
        .map((e) => artistDisplayNames[e.key] ?? e.key)
        .toList();

    final listenedIds = <String>{
      ...earnedSongIds,
      ...history.map((s) => s.id),
      ...likedIds,
    };

    return UserTasteProfile(
      genreWeights: genreWeightsInt,
      topGenres: sortedGenreEntries.map((e) => e.key).toList(),
      topArtists: topArtists,
      listenedSongIds: listenedIds,
      hasHistory: topSeedSongs.isNotEmpty ||
          liked.isNotEmpty ||
          history.any((s) => !skippedSongIds.contains(s.id)),
      trackAffinities: Map.unmodifiable(trackAffinities),
      artistAffinities: Map.unmodifiable(artistAffinities),
      artistDisplayNames: Map.unmodifiable(artistDisplayNames),
      weightedGenreScores: Map.unmodifiable(weightedGenres),
      topSeedSongs: List.unmodifiable(topSeedSongs),
      forgottenFavoriteSongs: List.unmodifiable(forgottenFavorites),
      skippedSongIds: Set.unmodifiable(skippedSongIds),
      lastPlayedAt: Map.unmodifiable(lastPlayedAt),
      lastSkippedAt: Map.unmodifiable(lastSkippedAt),
      earnedSongIds: Set.unmodifiable(earnedSongIds),
    );
  }

  static void _pruneMoodGenreCache(DateTime now) {
    _moodGenreCache.removeWhere(
      (_, entry) => now.difference(entry.cachedAt) >= _moodGenreCacheTtl,
    );
  }

  static void _pruneFeaturedBrowseCache(DateTime now) {
    final expiredKeys = _featuredBrowseCache.keys.where((k) {
      final ts = _featuredBrowseCacheTime[k];
      return ts == null || now.difference(ts) >= _browseCacheTtl;
    }).toList();
    for (final k in expiredKeys) {
      _featuredBrowseCache.remove(k);
      _featuredBrowseCacheTime.remove(k);
    }
  }

  static void _saveFeaturedBrowseCache(
    String cacheKey,
    List<BrowseMediaItem> items, {
    required DateTime cachedAt,
  }) {
    _pruneFeaturedBrowseCache(DateTime.now());
    _featuredBrowseCache.remove(cacheKey);
    while (_featuredBrowseCache.length >= maxFeaturedBrowseCacheEntries) {
      final oldestKey = _featuredBrowseCache.keys.first;
      _featuredBrowseCache.remove(oldestKey);
      _featuredBrowseCacheTime.remove(oldestKey);
    }
    _featuredBrowseCache[cacheKey] = List<BrowseMediaItem>.unmodifiable(items);
    _featuredBrowseCacheTime[cacheKey] = cachedAt;
  }

  /// Caches and returns moods and genres for the specified locale
  static Future<List<MoodGenreItem>> getCachedMoodsAndGenres(String gl, String hl) async {
    final key = '$gl:$hl';
    final now = DateTime.now();
    _pruneMoodGenreCache(now);

    final cached = _moodGenreCache.remove(key);
    if (cached != null &&
        cached.items.isNotEmpty &&
        now.difference(cached.cachedAt) < _moodGenreCacheTtl) {
      _moodGenreCache[key] = cached;
      return cached.items;
    }
    try {
      final items = await InnerTubeService.getMoodsAndGenres(gl: gl, hl: hl);
      if (items.isNotEmpty) {
        _pruneMoodGenreCache(DateTime.now());
        _moodGenreCache.remove(key);
        while (_moodGenreCache.length >= maxMoodGenreCacheEntries) {
          _moodGenreCache.remove(_moodGenreCache.keys.first);
        }
        _moodGenreCache[key] = (
          items: List<MoodGenreItem>.unmodifiable(items),
          cachedAt: DateTime.now(),
        );
      }
      return items;
    } catch (_) {
      return const [];
    }
  }

  static void _pruneRelatedTracksCache(DateTime now) {
    _relatedTracksCache.removeWhere(
      (_, entry) => now.difference(entry.cachedAt) >= _relatedTracksCacheTtl,
    );
  }

  static void _prunePersonalizedShelvesCache(DateTime now) {
    _personalizedShelvesCache.removeWhere(
      (_, entry) => now.difference(entry.cachedAt) >= _shelvesCacheTtl,
    );
  }

  /// Fetches similar/related songs for [recentSong] via InnerTube `next` (`RDAMVM`)
  /// and `MPTRt_` related-artist tabs, falling back to artist/genre discovery
  /// search if radio endpoints yield nothing. Cached with LRU + TTL bounds.
  static Future<List<Song>> getRelatedTracksForRecentSong(
    Song recentSong, {
    String? gl,
    String? hl,
  }) async {
    final cacheKey = '${recentSong.id}:${gl ?? ""}:${hl ?? ""}';
    final now = DateTime.now();
    _pruneRelatedTracksCache(now);
    final cached = _relatedTracksCache.remove(cacheKey);
    if (cached != null &&
        cached.songs.isNotEmpty &&
        now.difference(cached.cachedAt) < _relatedTracksCacheTtl) {
      _relatedTracksCache[cacheKey] = cached;
      return cached.songs;
    }

    final seedNormalized = normalizeTrackKey(recentSong.title);
    final seedArtist = primaryArtistKey(recentSong.artist);
    final related = <Song>[];
    final seenIds = <String>{recentSong.id};
    final seenNormalized = <String>{};
    if (seedNormalized.isNotEmpty) {
      seenNormalized.add(seedArtist.isNotEmpty ? '$seedNormalized|$seedArtist' : seedNormalized);
    }

    void collect(Iterable<Song> candidates) {
      for (final s in candidates) {
        if (s.isPodcast || !isSingleSong(s)) continue;
        final sNorm = normalizeTrackKey(s.title);
        if (seedNormalized.isNotEmpty && sNorm == seedNormalized) continue;
        final sig = _normalizedSongSignature(s);
        if (!seenIds.add(s.id)) continue;
        if (sNorm.isNotEmpty && !seenNormalized.add(sig)) continue;
        related.add(s);
      }
    }

    try {
      final graphRelated = await InnerTubeService.getRelatedTracks(
        recentSong.id,
        limit: 20,
        gl: gl,
        hl: hl,
      );
      collect(graphRelated);
    } catch (_) {}

    if (related.length < 3) {
      try {
        final cleanArtist = InnerTubeService.cleanArtistText(recentSong.artist);
        final genre = inferGenre(recentSong);
        final query = (cleanArtist.isNotEmpty &&
                cleanArtist.toLowerCase() != 'unknown' &&
                cleanArtist.toLowerCase() != 'unknown artist')
            ? '$cleanArtist ${genre != 'Pop' ? genre : 'similar'} songs'.trim()
            : '$genre hits songs';
        final res = await InnerTubeService.search(
          query,
          filter: SearchFilter.songs,
          gl: gl,
          hl: hl,
          trackBurst: false,
        );
        collect(res.songs);
      } catch (_) {}
    }

    final result = List<Song>.unmodifiable(related.take(20).toList());
    if (result.isNotEmpty) {
      _pruneRelatedTracksCache(DateTime.now());
      _relatedTracksCache.remove(cacheKey);
      while (_relatedTracksCache.length >= maxRelatedTracksCacheEntries) {
        _relatedTracksCache.remove(_relatedTracksCache.keys.first);
      }
      _relatedTracksCache[cacheKey] = (
        songs: result,
        cachedAt: DateTime.now(),
      );
    }
    return result;
  }

  /// Searches targeted single tracks for a given language and genre,
  /// coalescing concurrent identical requests across Quick Picks & Home shelves.
  static Future<List<Song>> getGenreTracks(
    String language,
    String genre, {
    String? gl,
    String? hl,
  }) async {
    final config = getLanguageConfig(language);
    final effectiveGl = gl ?? config.gl;
    final effectiveHl = hl ?? config.hl;
    final flightKey = '$language|$genre|$effectiveGl|$effectiveHl';
    final inFlight = _inFlightGenreTracks[flightKey];
    if (inFlight != null) {
      return inFlight;
    }

    final future = () async {
      try {
        final res = await InnerTubeService.search(
          '$language $genre',
          filter: SearchFilter.songs,
          gl: effectiveGl,
          hl: effectiveHl,
          trackBurst: false,
        );
        return res.songs
            .where((s) => _isEligibleTrackForConfig(s, config))
            .take(16)
            .toList();
      } catch (_) {
        return const <Song>[];
      } finally {
        _inFlightGenreTracks.remove(flightKey);
      }
    }();
    _inFlightGenreTracks[flightKey] = future;
    return future;
  }

  /// Searches for trending SINGLE songs for specific languages and mood using real InnerTube browse
  static Future<List<Song>> searchTrendingSinglesForLanguages(
    List<String> languages, {
    String mood = 'All',
  }) async {
    final activeLanguages = (languages.isNotEmpty) ? languages : const ['English'];

    // 1. Sync InnerTube locale from primary selected language
    final primaryConfig = getLanguageConfig(
      activeLanguages.first,
      allSelectedLanguages: activeLanguages,
    );
    InnerTubeService.setLocale(gl: primaryConfig.gl, hl: primaryConfig.hl);

    LogService.info(
      'searchTrendingSinglesForLanguages activeLanguages=$activeLanguages mood=$mood primaryGl=${primaryConfig.gl}',
      tag: 'Feed',
    );

    // 2. If a specific mood is requested (not 'All'), query and interleave across up to 3 active languages
    if (mood != 'All') {
      final perLangMoodFutures = activeLanguages.take(3).map((lang) async {
        final config = getLanguageConfig(lang, allSelectedLanguages: activeLanguages);
        final langMoodTracks = <Song>[];
        String matchedHubTitle = 'none';
        String searchQueryUsed = 'none';
        int searchCount = 0;

        if (config.useCountryCharts) {
          try {
            final moodGenres = await getCachedMoodsAndGenres(config.gl, config.hl);
            final moodMatch = moodGenres.cast<MoodGenreItem?>().firstWhere(
                  (m) => m != null && m.title.toLowerCase().contains(mood.toLowerCase()),
                  orElse: () => null,
                );
            if (moodMatch != null) {
              matchedHubTitle = moodMatch.title;
              final hub = await InnerTubeService.browseMoodOrGenre(
                moodMatch.browseId,
                params: moodMatch.params,
                gl: config.gl,
                hl: config.hl,
              );
              langMoodTracks.addAll(
                hub.songs.where((s) => _isEligibleTrackForConfig(s, config)),
              );

              // Only unpack generic mood hub playlists for Hindi (since YouTube Music's mood playlists
              // are heavily IP-geolocated to Bollywood/Indian mixes on Indian IPs regardless of gl).
              if (config.language == 'Hindi' &&
                  langMoodTracks.length < 10 &&
                  hub.playlists.isNotEmpty) {
                for (final pl in hub.playlists.take(2)) {
                  try {
                    final plResult = await InnerTubeService.browsePlaylist(
                      pl.browseId,
                      gl: config.gl,
                      hl: config.hl,
                    );
                    if (plResult != null) {
                      langMoodTracks.addAll(
                        plResult.songs.where((s) => _isEligibleTrackForConfig(s, config)),
                      );
                    }
                  } catch (_) {}
                }
              }
            }
          } catch (_) {}
        }

        // Fallback: search for language + mood songs if hub yielded fewer than 10 tracks
        if (langMoodTracks.length < 10) {
          try {
            searchQueryUsed = '${config.language} $mood songs';
            final searchRes = await InnerTubeService.search(
              searchQueryUsed,
              filter: SearchFilter.songs,
              gl: config.gl,
              hl: config.hl,
              trackBurst: false,
            );
            final eligible = searchRes.songs
                .where((s) => _isEligibleTrackForConfig(s, config))
                .toList();
            searchCount = eligible.length;
            langMoodTracks.addAll(eligible);
          } catch (_) {}
        }

        final seen = <String>{};
        final uniqueLangMood = langMoodTracks.where((s) => seen.add(s.id)).toList();
        final top2 = uniqueLangMood.take(2).map((s) => '"${s.title}" (${s.id})').join(', ');
        LogService.info(
          'lang=${config.language} gl=${config.gl} useCountryCharts=${config.useCountryCharts} mood=$mood hub="$matchedHubTitle" charts=0 search="$searchQueryUsed":$searchCount total=${uniqueLangMood.length} top2=[$top2]',
          tag: 'Feed',
        );
        return uniqueLangMood;
      });

      final perLangMoodResults = await Future.wait(perLangMoodFutures);

      final mergedMoodTracks = <Song>[];
      final maxMoodLen = perLangMoodResults.fold<int>(0, (m, l) => l.length > m ? l.length : m);
      for (int i = 0; i < maxMoodLen; i++) {
        for (final list in perLangMoodResults) {
          if (i < list.length) {
            mergedMoodTracks.add(list[i]);
          }
        }
      }

      final seenMood = <String>{};
      final uniqueMoodTracks = mergedMoodTracks.where((s) => seenMood.add(s.id)).toList();
      if (uniqueMoodTracks.isNotEmpty) {
        return uniqueMoodTracks;
      }
    }

    // 3. For each active language (up to 4), fetch and unpack browse items
    final perLanguageFutures = activeLanguages.take(4).map((lang) async {
      final config = getLanguageConfig(lang, allSelectedLanguages: activeLanguages);
      final langCandidates = <Song>[];
      String matchedHubTitle = 'none';
      int chartCount = 0;
      String searchQueryUsed = 'none';
      int searchCount = 0;

      // A. Match language genre hub
      try {
        final moodGenres = await getCachedMoodsAndGenres(config.gl, config.hl);
        final matchedItem = matchMoodGenreHub(moodGenres, config);

        if (matchedItem != null) {
          matchedHubTitle = matchedItem.title;
          final hubResult = await InnerTubeService.browseMoodOrGenre(
            matchedItem.browseId,
            params: matchedItem.params,
            gl: config.gl,
            hl: config.hl,
          );
          langCandidates.addAll(
            hubResult.songs.where((s) => _isEligibleTrackForConfig(s, config)),
          );

          // Unpack top 1-2 playlists if songs < 16
          if (langCandidates.length < 16 && hubResult.playlists.isNotEmpty) {
            final cleanPlaylists = hubResult.playlists
                .where((pl) => !_isExcludedForConfig(pl.title, config))
                .take(2);
            for (final pl in cleanPlaylists) {
              try {
                final plResult = await InnerTubeService.browsePlaylist(
                  pl.browseId,
                  gl: config.gl,
                  hl: config.hl,
                );
                if (plResult != null) {
                  langCandidates.addAll(
                    plResult.songs.where((s) => _isEligibleTrackForConfig(s, config)),
                  );
                }
              } catch (_) {}
            }
          }
        }
      } catch (_) {}

      // B. Combine with localized charts (ONLY for languages whose country charts match)
      if (config.useCountryCharts) {
        try {
          final charts = await InnerTubeService.getCharts(countryCode: config.gl, hl: config.hl);
          final chartSongs = charts.topSongs
              .where((s) => _isEligibleTrackForConfig(s, config))
              .toList();
          chartCount = chartSongs.length;
          langCandidates.addAll(chartSongs);

          if (langCandidates.length < 10 && charts.playlists.isNotEmpty) {
            final cleanChartPlaylists = charts.playlists
                .where((pl) => !_isExcludedForConfig(pl.title, config))
                .toList();
            if (cleanChartPlaylists.isNotEmpty) {
              try {
                final plResult = await InnerTubeService.browsePlaylist(
                  cleanChartPlaylists.first.browseId,
                  gl: config.gl,
                  hl: config.hl,
                );
                if (plResult != null) {
                  final unpacked = plResult.songs
                      .where((s) => _isEligibleTrackForConfig(s, config))
                      .toList();
                  chartCount += unpacked.length;
                  langCandidates.addAll(unpacked);
                }
              } catch (_) {}
            }
          }
        } catch (_) {}
      }

      // C. Fallback: if candidates < 16 (especially regional Indian languages or sparse/filtered hubs)
      if (langCandidates.length < 16) {
        try {
          searchQueryUsed = config.language == 'English'
              ? 'top english pop songs'
              : '${config.language} top songs';
          final searchRes = await InnerTubeService.search(
            searchQueryUsed,
            filter: SearchFilter.songs,
            gl: config.gl,
            hl: config.hl,
            trackBurst: false,
          );
          final eligible = searchRes.songs
              .where((s) => _isEligibleTrackForConfig(s, config))
              .toList();
          searchCount = eligible.length;
          langCandidates.addAll(eligible);
        } catch (_) {}
      }

      // Deduplicate within this language
      final seenLang = <String>{};
      final uniqueLangSongs = langCandidates.where((s) => seenLang.add(s.id)).toList();
      final top2 = uniqueLangSongs.take(2).map((s) => '"${s.title}" (${s.id})').join(', ');
      LogService.info(
        'lang=${config.language} gl=${config.gl} useCountryCharts=${config.useCountryCharts} mood=$mood hub="$matchedHubTitle" charts=$chartCount search="$searchQueryUsed":$searchCount total=${uniqueLangSongs.length} top2=[$top2]',
        tag: 'Feed',
      );
      return uniqueLangSongs;
    });

    final resultsPerLang = await Future.wait(perLanguageFutures);

    // 4. Interleave songs across selected languages
    final merged = <Song>[];
    final maxLen = resultsPerLang.fold<int>(0, (max, l) => l.length > max ? l.length : max);
    for (int i = 0; i < maxLen; i++) {
      for (final list in resultsPerLang) {
        if (i < list.length) {
          merged.add(list[i]);
        }
      }
    }

    final globalSeen = <String>{};
    return merged.where((s) => globalSeen.add(s.id)).toList();
  }

  /// Fetches featured playlists and albums for the Home screen from real InnerTube data,
  /// backed by both in-memory and disk cache so fresh launches render immediately.
  static Future<List<BrowseMediaItem>> getFeaturedBrowseItems({
    List<String>? languages,
    bool forceRefresh = false,
  }) async {
    final activeLangs = (languages != null && languages.isNotEmpty)
        ? languages
        : DatabaseService.getMusicLanguages();
    final effectiveLangs = activeLangs.isNotEmpty ? activeLangs : const ['English'];
    final cacheKey = effectiveLangs.join(',');
    final diskKey = 'lang:$cacheKey';

    final now = DateTime.now();
    _pruneFeaturedBrowseCache(now);

    if (!forceRefresh) {
      final memTime = _featuredBrowseCacheTime[cacheKey];
      final memFresh =
          memTime != null && now.difference(memTime) < _browseCacheTtl;
      if (memFresh &&
          _featuredBrowseCache.containsKey(cacheKey) &&
          _featuredBrowseCache[cacheKey]!.isNotEmpty) {
        final hit = _featuredBrowseCache.remove(cacheKey)!;
        _featuredBrowseCache[cacheKey] = hit;
        return hit;
      }

      final diskTime = DatabaseService.getCachedBrowseTimestamp(diskKey);
      final diskFresh =
          diskTime != null && now.difference(diskTime) < _browseCacheTtl;
      final diskItems = DatabaseService.getCachedBrowseItems(diskKey);
      if (diskFresh && diskItems.isNotEmpty) {
        _saveFeaturedBrowseCache(cacheKey, diskItems, cachedAt: diskTime);
        return diskItems;
      }
    }

    final items = <BrowseMediaItem>[];
    final seenIds = <String>{};

    void addItem(BrowseMediaItem item) {
      if (item.id.isNotEmpty && item.title.isNotEmpty && seenIds.add(item.id)) {
        items.add(item);
      }
    }

    final primaryConfig = getLanguageConfig(
      effectiveLangs.first,
      allSelectedLanguages: effectiveLangs,
    );

    // 1. Localized charts and explore new releases (general top media)
    // Only query when primaryConfig.useCountryCharts is true (national-majority languages)
    // so regional languages sharing gl: 'IN' (e.g. Bengali, Tamil) never get Hindi charts injected.
    final generalCards = <BrowseMediaItem>[];
    if (primaryConfig.useCountryCharts) {
      try {
        final chartsFuture = InnerTubeService.getCharts(countryCode: primaryConfig.gl, hl: primaryConfig.hl);
        // FEmusic_explore ignores gl on Indian IPs and injects Indian releases, so only query it when gl == 'IN'.
        final exploreFuture = primaryConfig.gl == 'IN'
            ? InnerTubeService.getExplore(gl: primaryConfig.gl, hl: primaryConfig.hl)
            : Future.value(const ExploreResult());
        final results = await Future.wait([chartsFuture, exploreFuture]);
        final charts = results[0] as ChartsResult;
        final explore = results[1] as ExploreResult;

        for (final pl in charts.playlists) {
          if (_isExcludedForConfig(pl.title, primaryConfig)) continue;
          generalCards.add(BrowseMediaItem(
            id: pl.id,
            title: pl.title,
            subtitle: (pl.author != null && pl.author!.isNotEmpty) ? pl.author! : 'Charts',
            thumbnailUrl: pl.thumbnailUrl,
            browseId: pl.browseId,
            type: 'playlist',
          ));
        }

        for (final album in explore.newReleaseAlbums) {
          if (_isExcludedForConfig('${album.title} ${album.artist}', primaryConfig)) continue;
          generalCards.add(BrowseMediaItem(
            id: album.id,
            title: album.title,
            subtitle: album.artist.isNotEmpty ? album.artist : 'New Release',
            thumbnailUrl: album.thumbnailUrl,
            browseId: album.browseId,
            type: 'album',
          ));
        }
      } catch (_) {}
    }

    // 2. Playlists/Albums per selected language (up to 3 in parallel)
    final perLanguageFutures = effectiveLangs.take(3).map((lang) async {
      final config = getLanguageConfig(lang, allSelectedLanguages: effectiveLangs);
      final langCards = <BrowseMediaItem>[];

      // A. Try language genre hub
      try {
        final moodGenres = await getCachedMoodsAndGenres(config.gl, config.hl);
        final match = matchMoodGenreHub(moodGenres, config);

        if (match != null) {
          final hub = await InnerTubeService.browseMoodOrGenre(
            match.browseId,
            params: match.params,
            gl: config.gl,
            hl: config.hl,
          );
          for (final pl in hub.playlists.where((p) => !_isExcludedForConfig(p.title, config)).take(3)) {
            langCards.add(BrowseMediaItem(
              id: pl.id,
              title: pl.title,
              subtitle: (pl.author != null && pl.author!.isNotEmpty) ? pl.author! : lang,
              thumbnailUrl: pl.thumbnailUrl,
              browseId: pl.browseId,
              type: 'playlist',
            ));
          }
          for (final al in hub.albums.where((a) => !_isExcludedForConfig('${a.title} ${a.artist}', config)).take(3)) {
            langCards.add(BrowseMediaItem(
              id: al.id,
              title: al.title,
              subtitle: al.artist.isNotEmpty ? al.artist : lang,
              thumbnailUrl: al.thumbnailUrl,
              browseId: al.browseId,
              type: 'album',
            ));
          }
        }
      } catch (_) {}

      // B. Fallback: if no matching hub (e.g. Bengali) or sparse items, search for playlist hits
      if (langCards.isEmpty) {
        try {
          final searchRes = await InnerTubeService.search(
            '${config.language} hits playlist',
            filter: SearchFilter.playlists,
            gl: config.gl,
            hl: config.hl,
            trackBurst: false,
          );
          for (final pl in searchRes.playlists.where((p) => !_isExcludedForConfig(p.title, config)).take(4)) {
            langCards.add(BrowseMediaItem(
              id: pl.id,
              title: pl.title,
              subtitle: (pl.author != null && pl.author!.isNotEmpty) ? pl.author! : lang,
              thumbnailUrl: pl.thumbnailUrl,
              browseId: pl.browseId,
              type: 'playlist',
            ));
          }
        } catch (_) {}
      }

      return langCards;
    });

    final perLanguageItems = await Future.wait(perLanguageFutures);

    // 3. Assemble and interleave cards across languages (round-robin)
    // Add first 1-2 top general cards (e.g., chart playlist + top new release album)
    if (generalCards.isNotEmpty) {
      addItem(generalCards[0]);
    }
    if (generalCards.length > 1) {
      addItem(generalCards[1]);
    }

    // Interleave language-specific cards so every selected language is well-represented
    final maxPerLang = perLanguageItems.fold<int>(0, (m, l) => l.length > m ? l.length : m);
    for (int i = 0; i < maxPerLang; i++) {
      for (final list in perLanguageItems) {
        if (i < list.length) {
          addItem(list[i]);
        }
      }
    }

    // Append any remaining general chart/release cards
    for (int i = 2; i < generalCards.length; i++) {
      addItem(generalCards[i]);
    }

    if (items.isNotEmpty) {
      _saveFeaturedBrowseCache(cacheKey, items, cachedAt: DateTime.now());
      await DatabaseService.saveCachedBrowseItems(diskKey, items);
      return items;
    }

    final fallbackDisk = DatabaseService.getCachedBrowseItems(diskKey);
    if (fallbackDisk.isNotEmpty) {
      return fallbackDisk;
    }
    return items;
  }

  static ({List<Song> songs, Map<String, String> slotOrigins}) _blendIntoSlotsWithOrigins({
    required List<Song> trendingPool,
    required List<Song> personalizedPool,
    required Set<String> task2HistoryIds,
    required Set<String> task3GenreIds,
  }) {
    final blended = <Song>[];
    final slotOrigins = <String, String>{};
    final usedIds = <String>{};

    void tryAdd(Song song, String origin) {
      if (usedIds.add(song.id)) {
        blended.add(song);
        slotOrigins[song.id] = origin;
      }
    }

    int trendIdx = 0;
    int persIdx = 0;

    void takeTrending(int count) {
      int taken = 0;
      while (taken < count && trendIdx < trendingPool.length) {
        final s = trendingPool[trendIdx++];
        if (!usedIds.contains(s.id)) {
          tryAdd(s, 'trending');
          taken++;
        }
      }
    }

    void takePersonalized(int count) {
      int taken = 0;
      while (taken < count && persIdx < personalizedPool.length) {
        final s = personalizedPool[persIdx++];
        if (!usedIds.contains(s.id)) {
          final origin = task3GenreIds.contains(s.id)
              ? 'personalized:Task3-genre'
              : (task2HistoryIds.contains(s.id)
                  ? 'personalized:Task2-history'
                  : 'personalized');
          tryAdd(s, origin);
          taken++;
        }
      }
    }

    // Slot 1 & 2: Guaranteed fresh trending singles
    takeTrending(2);

    // Slot 3 & 4: Top personalized genre/artist recommendations
    takePersonalized(2);

    // Slot 5 & 6: Additional viral trending hits
    takeTrending(2);

    // Slot 7 & 8: Deep personalized recommendations
    takePersonalized(2);

    // Remaining slots: Alternating between trending and personalized
    while (trendIdx < trendingPool.length || persIdx < personalizedPool.length) {
      takeTrending(1);
      takePersonalized(1);
    }

    return (songs: blended, slotOrigins: slotOrigins);
  }

  /// Interleaves trending singles and personalized songs into dedicated slots
  /// ensuring trending songs are always represented and never crowded out.
  static List<Song> blendIntoSlots({
    required List<Song> trendingPool,
    required List<Song> personalizedPool,
  }) {
    return _blendIntoSlotsWithOrigins(
      trendingPool: trendingPool,
      personalizedPool: personalizedPool,
      task2HistoryIds: const {},
      task3GenreIds: const {},
    ).songs;
  }

  /// Selects up to [maxSeeds] distinct affinity seed tracks spanning different top artists
  /// (never multiple songs by the same artist) from earned taste signals.
  @visibleForTesting
  static List<Song> selectDiverseTasteSeeds({
    required UserTasteProfile tasteProfile,
    Song? activeSong,
    int maxSeeds = 4,
  }) {
    final seeds = <Song>[];
    final usedArtists = <String>{};
    final usedIds = <String>{};

    final orderedCandidates = <Song>[
      if (activeSong != null &&
          !activeSong.isPodcast &&
          tasteProfile.earnedSongIds.contains(activeSong.id) &&
          (tasteProfile.trackAffinities[activeSong.id] ?? 0.0) > 0.0)
        activeSong,
      ...tasteProfile.topSeedSongs,
    ];

    for (final s in orderedCandidates) {
      if (s.isPodcast) continue;
      if (!tasteProfile.earnedSongIds.contains(s.id)) continue;
      if ((tasteProfile.trackAffinities[s.id] ?? 0.0) <= 0.0) continue;
      if (!usedIds.add(s.id)) continue;

      final artistKey = primaryArtistKey(s.artist);
      if (artistKey.isNotEmpty && usedArtists.contains(artistKey)) {
        continue;
      }
      if (artistKey.isNotEmpty) usedArtists.add(artistKey);
      seeds.add(s);
      if (seeds.length >= maxSeeds) break;
    }

    return seeds;
  }

  /// Applies version deduplication (remix/live/slowed/reverb), active-track suppression,
  /// and per-artist capping (`maxPerArtist`, default 2) while preferring broad artist variety.
  @visibleForTesting
  static List<Song> diversifyAndCapQuickPicks(
    List<Song> candidates, {
    Song? activeSong,
    int maxPerArtist = 2,
    int maxCount = 32,
  }) {
    final activeId = activeSong?.id;
    final activeNormTitle = activeSong != null ? normalizeTrackKey(activeSong.title) : '';
    final activeArtist = activeSong != null ? primaryArtistKey(activeSong.artist) : '';

    final cleanTitlesPresent = <String>{
      for (final raw in candidates)
        if (!raw.isPodcast &&
            isSingleSong(raw) &&
            raw.id != activeId &&
            !_hasVersionMarker(raw.title) &&
            normalizeTrackKey(raw.title).isNotEmpty)
          normalizeTrackKey(raw.title),
    };

    final seenIds = <String>{};
    final seenSignatures = <String>{};
    final seenVersionTitles = <String>{};
    final artistCounts = <String, int>{};
    final primaryPass = <Song>[];
    final overflowPass = <Song>[];

    for (final raw in candidates) {
      if (raw.isPodcast || !isSingleSong(raw)) continue;
      if (activeId != null && raw.id == activeId) continue;

      final normTitle = normalizeTrackKey(raw.title);
      final artistKey = primaryArtistKey(raw.artist);
      final hasVersionTag = _hasVersionMarker(raw.title);

      // Prefer clean originals whenever both a clean version and a version-tagged upload exist
      if (hasVersionTag &&
          normTitle.isNotEmpty &&
          cleanTitlesPresent.contains(normTitle)) {
        continue;
      }

      // Prevent revisited/live/remix/slowed/reverb duplicates of the active playing song
      if (activeNormTitle.isNotEmpty &&
          normTitle == activeNormTitle &&
          (hasVersionTag ||
              activeArtist.isEmpty ||
              artistKey.isEmpty ||
              artistKey == activeArtist)) {
        continue;
      }

      if (!seenIds.add(raw.id)) continue;
      final signature = artistKey.isNotEmpty ? '$normTitle|$artistKey' : normTitle;
      if (normTitle.isNotEmpty && !seenSignatures.add(signature)) continue;

      // Suppress remix/live/slowed/reverb versions of any song already included in the list
      if (normTitle.isNotEmpty &&
          hasVersionTag &&
          seenVersionTitles.contains(normTitle)) {
        continue;
      }

      if (artistKey.isEmpty) {
        if (normTitle.isNotEmpty) seenVersionTitles.add(normTitle);
        primaryPass.add(raw);
        continue;
      }

      final currentCount = artistCounts[artistKey] ?? 0;
      if (currentCount >= maxPerArtist) continue;
      artistCounts[artistKey] = currentCount + 1;
      if (normTitle.isNotEmpty) seenVersionTitles.add(normTitle);

      if (currentCount == 0) {
        primaryPass.add(raw);
      } else {
        overflowPass.add(raw);
      }
    }

    final result = <Song>[...primaryPass, ...overflowPass];
    return result.take(maxCount).toList();
  }

  /// Core Recommendation Algorithm: multi-cluster taste intersection across 3-4 distinct
  /// affinity seeds, scoring by artist affinity, multi-seed overlap, 72h novelty boost,
  /// and skip cooldown, while preserving entry-gate language filtering & artist diversity.
  static Future<List<Song>> getPersonalizedQuickPicks({
    List<String>? languages,
    String mood = 'All',
    Song? activeSong,
    DateTime? now,
    Duration seedFetchTimeout = const Duration(seconds: 5),
  }) async {
    final refNow = now ?? DateTime.now();
    final activeLanguages = (languages != null && languages.isNotEmpty)
        ? languages
        : DatabaseService.getMusicLanguages();
    final primaryConfig = getLanguageConfig(
      activeLanguages.first,
      allSelectedLanguages: activeLanguages,
    );

    final tasteProfile = getUserTasteProfile(now: refNow);
    final seeds = tasteProfile.hasHistory
        ? selectDiverseTasteSeeds(
            tasteProfile: tasteProfile,
            activeSong: activeSong,
            maxSeeds: 4,
          )
        : const <Song>[];

    // Task 1: Baseline selected-language trending singles (strict entry-gate)
    final trendingFuture = searchTrendingSinglesForLanguages(
      activeLanguages,
      mood: mood,
    );

    // Task 2: Related/radio tracks fetched in parallel across 3-4 distinct taste seeds (bounded timeout)
    final relatedListsFuture = seeds.isNotEmpty
        ? Future.wait(
            seeds.map(
              (seed) => getRelatedTracksForRecentSong(
                seed,
                gl: primaryConfig.gl,
                hl: primaryConfig.hl,
              ).timeout(seedFetchTimeout, onTimeout: () => const <Song>[]),
            ),
          )
        : Future.value(const <List<Song>>[]);

    // Task 3: Top-genre discovery across up to 3 active languages
    final genreFuture = seeds.isNotEmpty
        ? Future.wait(
            activeLanguages.take(3).map((l) {
              final config = getLanguageConfig(
                l,
                allSelectedLanguages: activeLanguages,
              );
              return getGenreTracks(
                l,
                tasteProfile.dominantGenre,
                gl: config.gl,
                hl: config.hl,
              );
            }),
          ).then((genreResultsList) {
            final mergedGenreTracks = <Song>[];
            final maxG = genreResultsList.fold<int>(
              0,
              (m, l) => l.length > m ? l.length : m,
            );
            for (int i = 0; i < maxG; i++) {
              for (final list in genreResultsList) {
                if (i < list.length) {
                  mergedGenreTracks.add(list[i]);
                }
              }
            }
            return mergedGenreTracks;
          })
        : Future.value(const <Song>[]);

    final trendingResults = await trendingFuture;
    final relatedPerSeed = await relatedListsFuture;
    final genreResults = await genreFuture;

    final trendingPool = <Song>[];
    final seenTrending = <String>{};
    for (final s in trendingResults) {
      if (!s.isPodcast &&
          isSingleSong(s) &&
          !tasteProfile.skippedSongIds.contains(s.id) &&
          seenTrending.add(s.id)) {
        trendingPool.add(s);
      }
    }

    // Track multi-seed overlap and primary cluster provenance
    final seedOverlapIds = <String, Set<int>>{};
    final seedOverlapSigs = <String, Set<int>>{};
    final primaryClusterById = <String, int>{};
    final relatedPool = <Song>[];
    final task2Ids = <String>{};

    for (int clusterIdx = 0; clusterIdx < relatedPerSeed.length; clusterIdx++) {
      for (final s in relatedPerSeed[clusterIdx]) {
        if (s.isPodcast || !isSingleSong(s)) continue;
        task2Ids.add(s.id);
        seedOverlapIds.putIfAbsent(s.id, () => <int>{}).add(clusterIdx);
        final sig = _normalizedSongSignature(s);
        if (sig.isNotEmpty) {
          seedOverlapSigs.putIfAbsent(sig, () => <int>{}).add(clusterIdx);
        }
        primaryClusterById.putIfAbsent(s.id, () => clusterIdx);
        relatedPool.add(s);
      }
    }

    final task3Ids = genreResults.map((s) => s.id).toSet();
    final seedArtistKeys = seeds
        .map((s) => primaryArtistKey(s.artist))
        .where((k) => k.isNotEmpty)
        .toSet();

    // Pool & score candidates across taste clusters
    final candidateMap = <String, Song>{};
    for (final s in [...relatedPool, ...genreResults]) {
      if (!s.isPodcast && isSingleSong(s)) {
        candidateMap.putIfAbsent(s.id, () => s);
      }
    }

    final scored = <String, double>{};
    const noveltyThreshold = Duration(hours: 72);

    for (final song in candidateMap.values) {
      double score = 40.0;
      final songGenre = inferGenre(song);
      final songArtistKey = primaryArtistKey(song.artist);
      final sig = _normalizedSongSignature(song);

      // 1. Similarity overlap across multiple seeds
      final idClusters = seedOverlapIds[song.id]?.length ?? 0;
      final sigClusters = sig.isNotEmpty ? (seedOverlapSigs[sig]?.length ?? 0) : 0;
      final overlapCount = idClusters > sigClusters ? idClusters : sigClusters;
      if (overlapCount >= 2) {
        score += 28.0 + ((overlapCount - 2) * 12.0);
      } else if (task2Ids.contains(song.id)) {
        final isSeedArtist =
            songArtistKey.isNotEmpty && seedArtistKeys.contains(songArtistKey);
        score += isSeedArtist ? 8.0 : 16.0;
      }

      // 2. Artist affinity match from weighted profile
      if (songArtistKey.isNotEmpty) {
        final artistAff = tasteProfile.artistAffinities[songArtistKey] ?? 0.0;
        if (artistAff > 0.0) {
          score += (artistAff * 4.0).clamp(0.0, 28.0);
        } else if (artistAff < 0.0) {
          score += (artistAff * 4.0).clamp(-24.0, 0.0);
        }
      }

      // 3. Genre match & Task 3 genre discovery boost
      final genreScore = tasteProfile.weightedGenreScores[songGenre] ?? 0.0;
      if (genreScore > 0.0) {
        score += (genreScore * 1.5).clamp(4.0, 14.0);
      }
      if (task3Ids.contains(song.id)) {
        score += 8.0;
      }

      // 4. Novelty boost: unplayed (+16) or not played in last 72h (+10); recent play penalty (-22)
      final lastPlay = tasteProfile.lastPlayedAt[song.id];
      if (lastPlay == null && !tasteProfile.listenedSongIds.contains(song.id)) {
        score += 16.0;
      } else if (lastPlay != null &&
          refNow.difference(lastPlay) >= noveltyThreshold) {
        score += 10.0;
      } else {
        score -= 22.0;
      }

      // 5. Penalty for recently skipped tracks & negative track affinity
      final lastSkip = tasteProfile.lastSkippedAt[song.id];
      if (lastSkip != null) {
        score -= refNow.difference(lastSkip) < noveltyThreshold ? 65.0 : 35.0;
      }
      final trackAff = tasteProfile.trackAffinities[song.id] ?? 0.0;
      if (trackAff < 0.0) {
        score += (trackAff * 8.0).clamp(-30.0, 0.0);
      }

      // Prefer clean originals over remix/live/slowed uploads
      if (_hasVersionMarker(song.title)) {
        score -= 8.0;
      }

      scored[song.id] = score;
    }

    // Interleave across taste clusters (fresh multi-seed intersections -> per-seed fresh -> genre -> recent/skipped)
    final intersectionCluster = <Song>[];
    final perSeedBuckets = List<List<Song>>.generate(seeds.length, (_) => <Song>[]);
    final genreBucket = <Song>[];
    final recentlyPlayedBucket = <Song>[];
    final skippedBucket = <Song>[];

    final sortedIds = scored.keys.toList()
      ..sort((a, b) => scored[b]!.compareTo(scored[a]!));

    for (final id in sortedIds) {
      final song = candidateMap[id]!;
      final isSkipped = tasteProfile.lastSkippedAt.containsKey(id) ||
          (tasteProfile.trackAffinities[id] ?? 0.0) < 0.0;
      if (isSkipped) {
        skippedBucket.add(song);
        continue;
      }

      final lastPlay = tasteProfile.lastPlayedAt[id];
      final isRecentlyPlayed = (lastPlay != null &&
              refNow.difference(lastPlay) < noveltyThreshold) ||
          (lastPlay == null && tasteProfile.listenedSongIds.contains(id));
      if (isRecentlyPlayed) {
        recentlyPlayedBucket.add(song);
        continue;
      }

      final sig = _normalizedSongSignature(song);
      final overlap = math.max(
        seedOverlapIds[id]?.length ?? 0,
        sig.isNotEmpty ? (seedOverlapSigs[sig]?.length ?? 0) : 0,
      );
      if (overlap >= 2) {
        intersectionCluster.add(song);
      } else if (primaryClusterById.containsKey(id)) {
        final idx = primaryClusterById[id]!;
        if (idx >= 0 && idx < perSeedBuckets.length) {
          perSeedBuckets[idx].add(song);
        } else {
          genreBucket.add(song);
        }
      } else {
        genreBucket.add(song);
      }
    }

    final freshDiscoveries = <Song>[...intersectionCluster];
    final perSeedTail = <Song>[];
    final maxClusterLen =
        perSeedBuckets.fold<int>(0, (m, l) => l.length > m ? l.length : m);
    for (int i = 0; i < maxClusterLen; i++) {
      for (final bucket in perSeedBuckets) {
        if (i < bucket.length) {
          perSeedTail.add(bucket[i]);
        }
      }
    }
    perSeedTail.addAll(genreBucket);

    // Collect ~30% proven favourites / forgotten gems (not played in last 72h, not skipped)
    final seedIdsSet = seeds.map((s) => s.id).toSet();
    final provenFavouritesBucket = <Song>[];
    final seenFavIds = <String>{};
    for (final fav in [
      ...tasteProfile.forgottenFavoriteSongs,
      ...tasteProfile.topSeedSongs,
    ]) {
      if (fav.isPodcast || !isSingleSong(fav)) continue;
      if (activeSong != null && fav.id == activeSong.id) continue;
      if (tasteProfile.skippedSongIds.contains(fav.id)) continue;
      if ((tasteProfile.trackAffinities[fav.id] ?? 0.0) < 3.0 &&
          !tasteProfile.forgottenFavoriteSongs.any((f) => f.id == fav.id)) {
        continue;
      }
      final lastPlay = tasteProfile.lastPlayedAt[fav.id];
      if (lastPlay != null && refNow.difference(lastPlay) < noveltyThreshold) {
        continue;
      }
      if (seedIdsSet.contains(fav.id) &&
          !tasteProfile.forgottenFavoriteSongs.any((f) => f.id == fav.id)) {
        continue;
      }
      if (seenFavIds.add(fav.id)) {
        provenFavouritesBucket.add(fav);
      }
    }

    // Balance ~70% fresh discoveries (consensus leading) with ~30% proven favourites/forgotten gems
    final personalizedPool = <Song>[...freshDiscoveries];
    int tailIdx = 0;
    int favIdx = 0;
    while (tailIdx < perSeedTail.length || favIdx < provenFavouritesBucket.length) {
      for (int k = 0; k < 2 && tailIdx < perSeedTail.length; k++) {
        personalizedPool.add(perSeedTail[tailIdx++]);
      }
      if (favIdx < provenFavouritesBucket.length) {
        personalizedPool.add(provenFavouritesBucket[favIdx++]);
      }
    }
    personalizedPool.addAll(recentlyPlayedBucket);
    personalizedPool.addAll(skippedBucket);

    final dedupedPersonalized = <Song>[];
    final seenPersonalized = <String>{};
    for (final s in personalizedPool) {
      if (seenPersonalized.add(s.id)) {
        dedupedPersonalized.add(s);
      }
    }

    final blendedResult = _blendIntoSlotsWithOrigins(
      trendingPool: trendingPool,
      personalizedPool: dedupedPersonalized,
      task2HistoryIds: task2Ids,
      task3GenreIds: task3Ids,
    );

    var finalSongs = diversifyAndCapQuickPicks(
      blendedResult.songs,
      activeSong: activeSong,
      maxPerArtist: 2,
      maxCount: 24,
    );

    // Ensure Quick Picks fills at least 4 columns x 4 rows (16 tracks minimum)
    // whenever additional eligible baseline-language tracks are available.
    if (finalSongs.length < 16) {
      final backfillLangs = activeLanguages.take(3).toList();
      final backfillTasks = backfillLangs.map((lang) async {
        final config = getLanguageConfig(lang, allSelectedLanguages: activeLanguages);
        final query = mood != 'All'
            ? '${config.language} $mood songs'
            : (config.language == 'English'
                ? 'top english ${tasteProfile.dominantGenre.toLowerCase()} songs'
                : '${config.language} ${tasteProfile.dominantGenre} hits');
        try {
          final res = await InnerTubeService.search(
            query,
            filter: SearchFilter.songs,
            gl: config.gl,
            hl: config.hl,
            trackBurst: false,
          );
          return res.songs
              .where((s) => _isEligibleTrackForConfig(s, config))
              .toList();
        } catch (_) {
          return <Song>[];
        }
      });

      final backfillLists = await Future.wait(backfillTasks);
      final maxBackfill = backfillLists.fold<int>(
        0,
        (max, list) => list.length > max ? list.length : max,
      );
      final combinedWithBackfill = <Song>[...finalSongs];
      for (int i = 0; i < maxBackfill; i++) {
        for (final list in backfillLists) {
          if (i < list.length) {
            combinedWithBackfill.add(list[i]);
          }
        }
      }
      finalSongs = diversifyAndCapQuickPicks(
        combinedWithBackfill,
        activeSong: activeSong,
        maxPerArtist: 2,
        maxCount: 24,
      );
    }

    final cleanedSongs = finalSongs.map((s) {
      final cleanedArtist = InnerTubeService.cleanArtistText(s.artist);
      if (cleanedArtist.isEmpty || cleanedArtist == s.artist) {
        return s;
      }
      return s.copyWith(artist: cleanedArtist);
    }).toList();

    final historyDesc = seeds.isNotEmpty
        ? seeds.map((s) => '"${s.title}" (${s.id})').join(', ')
        : 'none';
    LogService.info(
      'getPersonalizedQuickPicks activeLanguages=$activeLanguages mood=$mood seeds=[$historyDesc] Task1=${trendingPool.length} Task2=${relatedPool.length} Task3=${genreResults.length} personalized=${dedupedPersonalized.length} final=${cleanedSongs.length}',
      tag: 'Feed',
    );
    final top6Log = cleanedSongs.take(6).toList().asMap().entries.map((entry) {
      final idx = entry.key;
      final s = entry.value;
      final origin = blendedResult.slotOrigins[s.id] ?? 'backfill';
      return '#$idx "${s.title}" (${s.id}) [$origin]';
    }).join(' | ');
    LogService.info(
      'Final Top 6 Quick Picks ($activeLanguages, mood=$mood): $top6Log',
      tag: 'Feed',
    );

    return cleanedSongs;
  }

  /// Generates 3-4 genuinely personalized horizontal shelves for "More For You":
  /// 1. "Because you listen to [Top Artist]" (#1 & optional #2 top artist deep cuts + related artists)
  /// 2. "Mixes & Forgotten Favorites" (older liked/high-affinity tracks >= 14d blended with similar)
  /// 3. "Fresh in [Selected Language / Top Genre]" (language-gated new/trending filtered to taste)
  static Future<List<PersonalizedShelf>> getMoreForYouShelves({
    List<String>? languages,
    String mood = 'All',
    List<Song> excludeQuickPicks = const [],
    DateTime? now,
    bool forceRefresh = false,
  }) async {
    final refNow = now ?? DateTime.now();
    final activeLanguages = (languages != null && languages.isNotEmpty)
        ? languages
        : DatabaseService.getMusicLanguages();
    final effectiveLangs =
        activeLanguages.isNotEmpty ? activeLanguages : const ['English'];
    final primaryLang = effectiveLangs.first;
    final primaryConfig = getLanguageConfig(
      primaryLang,
      allSelectedLanguages: effectiveLangs,
    );

    final tasteProfile = getUserTasteProfile(now: refNow);
    final cacheKey =
        '${DatabaseService.tasteVersion}:$mood:${effectiveLangs.join(",")}';

    _prunePersonalizedShelvesCache(refNow);
    if (!forceRefresh) {
      final cached = _personalizedShelvesCache.remove(cacheKey);
      if (cached != null &&
          cached.shelves.isNotEmpty &&
          refNow.difference(cached.cachedAt) < _shelvesCacheTtl) {
        _personalizedShelvesCache[cacheKey] = cached;
        return cached.shelves;
      }
    }

    final quickPickIds = excludeQuickPicks.map((s) => s.id).toSet();

    List<Song> cleanAndDiversifyShelf(
      List<Song> rawCandidates, {
      int maxPerArtist = 2,
      int maxCount = 14,
      bool deprioritizeQuickPicks = true,
    }) {
      final nonQp = <Song>[];
      final qpFallback = <Song>[];
      for (final s in rawCandidates) {
        if (s.isPodcast || !isSingleSong(s)) continue;
        if (tasteProfile.skippedSongIds.contains(s.id)) continue;
        if (deprioritizeQuickPicks && quickPickIds.contains(s.id)) {
          qpFallback.add(s);
        } else {
          nonQp.add(s);
        }
      }
      var result = diversifyAndCapQuickPicks(
        nonQp,
        maxPerArtist: maxPerArtist,
        maxCount: maxCount,
      );
      if (result.length < 6 && qpFallback.isNotEmpty) {
        result = diversifyAndCapQuickPicks(
          [...result, ...qpFallback],
          maxPerArtist: maxPerArtist,
          maxCount: maxCount,
        );
      }
      return result.map((s) {
        final cleaned = InnerTubeService.cleanArtistText(s.artist);
        return (cleaned.isNotEmpty && cleaned != s.artist)
            ? s.copyWith(artist: cleaned)
            : s;
      }).toList();
    }

    // 1. "Because you listen to [Top Artist]" shelves (#1 and #2 distinct top artists)
    final artistSeedTasks = <Future<PersonalizedShelf?>>[];
    final topArtistKeysUsed = <String>{};
    final artistSeeds = <({String artistName, String artistKey, Song seed})>[];

    for (final artistName in tasteProfile.topArtists) {
      final key = primaryArtistKey(artistName);
      if (key.isEmpty || !topArtistKeysUsed.add(key)) continue;
      final seedSong = tasteProfile.topSeedSongs.cast<Song?>().firstWhere(
            (s) => s != null && primaryArtistKey(s.artist) == key,
            orElse: () => null,
          );
      if (seedSong != null) {
        artistSeeds.add((artistName: artistName, artistKey: key, seed: seedSong));
      }
      if (artistSeeds.length >= 2) break;
    }

    for (final target in artistSeeds) {
      artistSeedTasks.add(() async {
        final candidates = <Song>[];
        try {
          final relFuture = getRelatedTracksForRecentSong(
            target.seed,
            gl: primaryConfig.gl,
            hl: primaryConfig.hl,
          );
          final deepCutsFuture = InnerTubeService.search(
            '${target.artistName} songs',
            filter: SearchFilter.songs,
            gl: primaryConfig.gl,
            hl: primaryConfig.hl,
            trackBurst: false,
          ).then((r) => r.songs).catchError((_) => const <Song>[]);

          final results = await Future.wait([relFuture, deepCutsFuture]);
          final related = results[0];
          final deepCuts = results[1]
              .where((s) => s.id != target.seed.id)
              .toList();

          // Interleave deep cuts by the artist with related-artist discoveries
          final sameArtistCuts = <Song>[];
          final relatedArtistTracks = <Song>[];
          for (final s in [...deepCuts, ...related]) {
            if (primaryArtistKey(s.artist) == target.artistKey) {
              sameArtistCuts.add(s);
            } else {
              relatedArtistTracks.add(s);
            }
          }
          final maxLen = math.max(sameArtistCuts.length, relatedArtistTracks.length);
          for (int i = 0; i < maxLen; i++) {
            if (i < relatedArtistTracks.length) {
              candidates.add(relatedArtistTracks[i]);
            }
            if (i < sameArtistCuts.length && i < 3) {
              candidates.add(sameArtistCuts[i]);
            }
          }
        } catch (_) {}

        final songs = cleanAndDiversifyShelf(
          candidates,
          maxPerArtist: 2,
          maxCount: 14,
        );
        if (songs.isEmpty) return null;
        return PersonalizedShelf(
          id: 'because_${target.artistKey}',
          title: 'Because you listen to ${target.artistName}',
          subtitle: 'Related artists & deep cuts',
          kind: 'because_artist',
          songs: songs,
        );
      }());
    }

    // 2. "Mixes & Forgotten Favorites" shelf
    final forgottenFuture = () async {
      final forgotten = tasteProfile.forgottenFavoriteSongs;
      if (forgotten.isEmpty) return null;

      final diverseForgotten = <Song>[];
      final seenForgottenArtists = <String>{};
      for (final f in forgotten) {
        final ak = primaryArtistKey(f.artist);
        if (ak.isEmpty || seenForgottenArtists.add(ak)) {
          diverseForgotten.add(f);
        }
        if (diverseForgotten.length >= 4) break;
      }
      if (diverseForgotten.isEmpty) {
        diverseForgotten.addAll(forgotten.take(4));
      }

      final relatedLists = await Future.wait(
        diverseForgotten.take(2).map(
              (seed) => getRelatedTracksForRecentSong(
                seed,
                gl: primaryConfig.gl,
                hl: primaryConfig.hl,
              ),
            ),
      );

      final blended = <Song>[];
      final maxLen = math.max(
        diverseForgotten.length,
        relatedLists.fold<int>(0, (m, l) => l.length > m ? l.length : m),
      );
      for (int i = 0; i < maxLen; i++) {
        if (i < diverseForgotten.length) {
          blended.add(diverseForgotten[i]);
        }
        for (final rel in relatedLists) {
          if (i < rel.length) {
            final cand = rel[i];
            final lastPlay = tasteProfile.lastPlayedAt[cand.id];
            if (lastPlay == null ||
                refNow.difference(lastPlay) >= const Duration(days: 14)) {
              blended.add(cand);
            }
          }
        }
      }

      final songs = cleanAndDiversifyShelf(
        blended,
        maxPerArtist: 2,
        maxCount: 14,
        deprioritizeQuickPicks: false,
      );
      if (songs.isEmpty) return null;
      return PersonalizedShelf(
        id: 'forgotten_favorites',
        title: 'Mixes & Forgotten Favorites',
        subtitle: 'Rediscover favorites & similar tracks',
        kind: 'forgotten_favorites',
        songs: songs,
      );
    }();

    // 3. "Fresh in [Selected Language / Top Genre]" shelf (strictly language-gated)
    final targetGenre = tasteProfile.hasHistory && tasteProfile.topGenres.isNotEmpty
        ? tasteProfile.dominantGenre
        : (mood != 'All' ? mood : 'Pop');
    final freshFuture = () async {
      final rawFresh = <Song>[];
      try {
        final langsToQuery = effectiveLangs.take(2).toList();
        final perLangResults = await Future.wait(
          langsToQuery.map((lang) async {
            final config = getLanguageConfig(
              lang,
              allSelectedLanguages: effectiveLangs,
            );
            final genreTracksFuture = getGenreTracks(
              lang,
              targetGenre,
              gl: config.gl,
              hl: config.hl,
            );
            final newTracksFuture = InnerTubeService.search(
              '$lang new $targetGenre songs',
              filter: SearchFilter.songs,
              gl: config.gl,
              hl: config.hl,
              trackBurst: false,
            )
                .then(
                  (r) => r.songs
                      .where((s) => _isEligibleTrackForConfig(s, config))
                      .toList(),
                )
                .catchError((_) => const <Song>[]);
            final res = await Future.wait([genreTracksFuture, newTracksFuture]);
            return [...res[1], ...res[0]];
          }),
        );

        final maxL =
            perLangResults.fold<int>(0, (m, l) => l.length > m ? l.length : m);
        for (int i = 0; i < maxL; i++) {
          for (final l in perLangResults) {
            if (i < l.length) rawFresh.add(l[i]);
          }
        }
      } catch (_) {}

      // Rank candidates to match preferred energy/genre and preferred artists
      final freshScored = <Song, double>{};
      for (final s in rawFresh) {
        if (s.isPodcast || !isSingleSong(s)) continue;
        if (tasteProfile.skippedSongIds.contains(s.id)) continue;
        double score = 30.0;
        final genre = inferGenre(s);
        if (genre == targetGenre) {
          score += 20.0;
        } else if (tasteProfile.weightedGenreScores.containsKey(genre)) {
          score += 10.0;
        }
        final artistKey = primaryArtistKey(s.artist);
        final artistAff = artistKey.isNotEmpty
            ? (tasteProfile.artistAffinities[artistKey] ?? 0.0)
            : 0.0;
        if (artistAff > 0.0) {
          score += (artistAff * 3.0).clamp(0.0, 22.0);
        }
        if (!tasteProfile.listenedSongIds.contains(s.id)) {
          score += 12.0;
        }
        if (quickPickIds.contains(s.id)) {
          score -= 15.0;
        }
        if (_hasVersionMarker(s.title)) {
          score -= 8.0;
        }
        freshScored[s] = score;
      }

      final sortedFresh = freshScored.keys.toList()
        ..sort((a, b) => freshScored[b]!.compareTo(freshScored[a]!));

      final songs = cleanAndDiversifyShelf(
        sortedFresh,
        maxPerArtist: 2,
        maxCount: 14,
      );
      if (songs.isEmpty) return null;
      final shelfTitle = tasteProfile.hasHistory
          ? 'Fresh in $primaryLang $targetGenre'
          : 'Fresh in $primaryLang';
      return PersonalizedShelf(
        id: 'fresh_${primaryLang.toLowerCase()}_${targetGenre.toLowerCase()}',
        title: shelfTitle,
        subtitle: 'Matched to your listening energy',
        kind: 'fresh_language_genre',
        songs: songs,
      );
    }();

    final results = await Future.wait<PersonalizedShelf?>([
      ...artistSeedTasks,
      forgottenFuture,
      freshFuture,
    ]);

    final shelves = results.whereType<PersonalizedShelf>().take(4).toList();
    if (shelves.isNotEmpty) {
      _prunePersonalizedShelvesCache(DateTime.now());
      _personalizedShelvesCache.remove(cacheKey);
      while (_personalizedShelvesCache.length >=
          maxPersonalizedShelvesCacheEntries) {
        _personalizedShelvesCache
            .remove(_personalizedShelvesCache.keys.first);
      }
      _personalizedShelvesCache[cacheKey] = (
        shelves: List<PersonalizedShelf>.unmodifiable(shelves),
        cachedAt: DateTime.now(),
      );
    }

    return shelves;
  }

  /// Fetches strictly podcast shows and episodes respecting selected languages as baseline.
  static Future<({List<BrowseMediaItem> shows, List<Song> episodes})> getPodcastsFeed({
    List<String>? languages,
    bool forceRefresh = false,
  }) async {
    final activeLanguages = (languages != null && languages.isNotEmpty)
        ? languages
        : DatabaseService.getMusicLanguages();
    final effectiveLangs = activeLanguages.isNotEmpty ? activeLanguages : const ['English'];
    final cacheKey = effectiveLangs.join(',');

    if (!forceRefresh) {
      final disk = DatabaseService.getCachedPodcasts(cacheKey);
      final fresh = disk.timestamp != null &&
          DateTime.now().difference(disk.timestamp!) < _browseCacheTtl;
      if (fresh && (disk.shows.isNotEmpty || disk.episodes.isNotEmpty)) {
        return (shows: disk.shows, episodes: disk.episodes);
      }
    }

    final primaryConfig = getLanguageConfig(
      effectiveLangs.first,
      allSelectedLanguages: effectiveLangs,
    );

    bool isEligiblePodcastShow(BrowseMediaItem show, LanguageConfig config) {
      if (show.type != 'podcast' || show.id.isEmpty || show.title.isEmpty) return false;
      if (config.language == 'English') {
        final combined = '${show.title} ${show.subtitle}';
        if (_isExcludedForConfig(combined, config)) return false;
        if (_nonLatinScriptRegex.hasMatch(combined)) return false;
        if (isLikelyForeignLatinTrack(Song(id: show.id, title: show.title, artist: show.subtitle, thumbnailUrl: ''))) {
          return false;
        }
      }
      return true;
    }

    bool isEligiblePodcastEpisode(Song ep, LanguageConfig config) {
      if (!ep.isPodcast || ep.id.isEmpty || ep.title.isEmpty) return false;
      if (config.language == 'English') {
        final combined = '${ep.title} ${ep.artist}';
        if (_isExcludedForConfig(combined, config)) return false;
        if (_nonLatinScriptRegex.hasMatch(combined)) return false;
        if (isLikelyHindiTrack(ep) || isLikelyForeignLatinTrack(ep)) return false;
      }
      return true;
    }

    final browseFuture = primaryConfig.useCountryCharts
        ? InnerTubeService.getPodcastsBrowse(gl: primaryConfig.gl, hl: primaryConfig.hl)
        : Future.value((shows: const <BrowseMediaItem>[], episodes: const <Song>[]));

    final perLangSearchFutures = effectiveLangs.take(3).map((lang) async {
      final config = getLanguageConfig(lang, allSelectedLanguages: effectiveLangs);
      final query = config.language == 'English'
          ? 'popular english podcast'
          : '${config.language} podcast';
      final res = await InnerTubeService.searchPodcasts(
        query,
        gl: config.gl,
        hl: config.hl,
      );
      return (
        config: config,
        shows: res.shows.where((s) => isEligiblePodcastShow(s, config)).toList(),
        episodes: res.episodes.where((e) => isEligiblePodcastEpisode(e, config)).toList(),
      );
    });

    final browseRes = await browseFuture;
    final langSearchRes = await Future.wait(perLangSearchFutures);

    final shows = <BrowseMediaItem>[];
    final seenShows = <String>{};
    final episodes = <Song>[];
    final seenEps = <String>{};

    // Interleave language-targeted shows & episodes first, then browse hub items
    final maxShows = langSearchRes.fold<int>(0, (m, r) => r.shows.length > m ? r.shows.length : m);
    for (int i = 0; i < maxShows; i++) {
      for (final r in langSearchRes) {
        if (i < r.shows.length && seenShows.add(r.shows[i].id)) {
          shows.add(r.shows[i]);
        }
      }
    }
    for (final s in browseRes.shows) {
      if (isEligiblePodcastShow(s, primaryConfig) && seenShows.add(s.id)) {
        shows.add(s);
      }
    }

    final maxEps = langSearchRes.fold<int>(0, (m, r) => r.episodes.length > m ? r.episodes.length : m);
    for (int i = 0; i < maxEps; i++) {
      for (final r in langSearchRes) {
        if (i < r.episodes.length && seenEps.add(r.episodes[i].id)) {
          episodes.add(r.episodes[i]);
        }
      }
    }
    for (final e in browseRes.episodes) {
      if (isEligiblePodcastEpisode(e, primaryConfig) && seenEps.add(e.id)) {
        episodes.add(e);
      }
    }

    if (shows.isNotEmpty || episodes.isNotEmpty) {
      await DatabaseService.saveCachedPodcasts(
        cacheKey,
        shows: shows,
        episodes: episodes,
      );
      return (shows: shows, episodes: episodes);
    }

    final staleDisk = DatabaseService.getCachedPodcasts(cacheKey);
    return (shows: staleDisk.shows, episodes: staleDisk.episodes);
  }

  /// Sequences a balanced autoplay queue from [candidates] seeded by [seedSong]
  /// (and optional [sessionSeeds]), deduplicating against session/24h history and
  /// enforcing a minimum 3-track spacing between tracks by the same artist.
  @visibleForTesting
  static List<Song> buildAutoplayMix({
    required Song seedSong,
    required List<Song> candidates,
    List<Song> sessionSeeds = const [],
    List<String> recentArtists = const [],
    Set<String> excludeIds = const {},
    Set<String> excludeNormalizedKeys = const {},
    Set<String> skippedIds = const {},
    Set<String> skippedArtists = const {},
    int minArtistSpacing = 3,
    int limit = 15,
  }) {
    final seedArtist = primaryArtistKey(seedSong.artist);
    final seedNorm = normalizeTrackKey(seedSong.title);
    final normalizedSkippedArtists = <String>{
      for (final a in skippedArtists)
        if (primaryArtistKey(a).isNotEmpty)
          primaryArtistKey(a)
        else if (a.trim().isNotEmpty)
          a.trim().toLowerCase(),
    };
    final seenIds = <String>{
      seedSong.id,
      ...sessionSeeds.map((s) => s.id),
      ...excludeIds,
      ...skippedIds,
    };
    final seenSignatures = <String>{
      if (seedNorm.isNotEmpty)
        (seedArtist.isNotEmpty ? '$seedNorm|$seedArtist' : seedNorm),
      for (final s in sessionSeeds)
        if (normalizeTrackKey(s.title).isNotEmpty) _normalizedSongSignature(s),
      ...excludeNormalizedKeys,
    };
    final seenVersionTitles = <String>{
      if (seedNorm.isNotEmpty) seedNorm,
      for (final s in sessionSeeds)
        if (normalizeTrackKey(s.title).isNotEmpty) normalizeTrackKey(s.title),
      for (final k in excludeNormalizedKeys)
        if (k.split('|').first.trim().isNotEmpty) k.split('|').first.trim(),
    };

    final sameArtistPool = <Song>[];
    final relatedArtistPool = <Song>[];

    for (final s in candidates) {
      if (s.isPodcast != seedSong.isPodcast) continue;
      if (!seedSong.isPodcast && !isSingleSong(s)) continue;
      if (!seenIds.add(s.id)) continue;

      final normTitle = normalizeTrackKey(s.title);
      final artistKey = primaryArtistKey(s.artist);
      if (artistKey.isNotEmpty && normalizedSkippedArtists.contains(artistKey)) {
        continue;
      }
      if (seedNorm.isNotEmpty && normTitle == seedNorm) continue;
      if (normTitle.isNotEmpty &&
          _hasVersionMarker(s.title) &&
          seenVersionTitles.contains(normTitle)) {
        continue;
      }

      final sig = artistKey.isNotEmpty ? '$normTitle|$artistKey' : normTitle;
      if (normTitle.isNotEmpty && !seenSignatures.add(sig)) continue;
      if (normTitle.isNotEmpty) seenVersionTitles.add(normTitle);

      final cleanedArtist = InnerTubeService.cleanArtistText(s.artist);
      final cleanSong = (cleanedArtist.isNotEmpty && cleanedArtist != s.artist)
          ? s.copyWith(artist: cleanedArtist)
          : s;

      if (seedArtist.isNotEmpty && artistKey == seedArtist) {
        if (sameArtistPool.length < 4) {
          sameArtistPool.add(cleanSong);
        }
      } else {
        relatedArtistPool.add(cleanSong);
      }
    }

    // Track last index where each artist appeared.
    // Recent tail artists sit at negative indices (-1 is immediate predecessor).
    final lastArtistIndex = <String, int>{};
    if (recentArtists.isNotEmpty) {
      final tail = recentArtists.length > minArtistSpacing
          ? recentArtists.sublist(recentArtists.length - minArtistSpacing)
          : recentArtists;
      for (int i = 0; i < tail.length; i++) {
        final ak = primaryArtistKey(tail[i]);
        if (ak.isNotEmpty) {
          lastArtistIndex[ak] = i - tail.length;
        }
      }
    }
    if (seedArtist.isNotEmpty) {
      lastArtistIndex.putIfAbsent(seedArtist, () => -1);
    }

    final mixed = <Song>[];
    final usedIndicesSame = <int>{};
    final usedIndicesRelated = <int>{};

    bool passesSpacing(String artistKey, int currentPos, int requiredGap) {
      if (artistKey.isEmpty || requiredGap <= 0) return true;
      final prev = lastArtistIndex[artistKey];
      if (prev == null) return true;
      return (currentPos - prev) > requiredGap;
    }

    Song? pickNextFrom(
      List<Song> pool,
      Set<int> used,
      int currentPos,
      int requiredGap,
    ) {
      for (int i = 0; i < pool.length; i++) {
        if (used.contains(i)) continue;
        final ak = primaryArtistKey(pool[i].artist);
        if (passesSpacing(ak, currentPos, requiredGap)) {
          used.add(i);
          return pool[i];
        }
      }
      return null;
    }

    final preferRelatedPattern = [true, true, true, false, true, true, false];
    int step = 0;
    while (mixed.length < limit &&
        (usedIndicesRelated.length < relatedArtistPool.length ||
            usedIndicesSame.length < sameArtistPool.length)) {
      final currentPos = mixed.length;
      final preferRelated = step < preferRelatedPattern.length
          ? preferRelatedPattern[step]
          : (step % 4 != 3);
      step++;

      Song? next;
      // Strictly enforce minArtistSpacing (3 tracks between same artist) first
      if (preferRelated) {
        next = pickNextFrom(
                relatedArtistPool, usedIndicesRelated, currentPos, minArtistSpacing) ??
            pickNextFrom(
                sameArtistPool, usedIndicesSame, currentPos, minArtistSpacing);
      } else {
        next = pickNextFrom(
                sameArtistPool, usedIndicesSame, currentPos, minArtistSpacing) ??
            pickNextFrom(
                relatedArtistPool, usedIndicesRelated, currentPos, minArtistSpacing);
      }

      // Only relax spacing below minArtistSpacing if fewer than 3 tracks have been found
      // and the pool lacks enough distinct artists to satisfy full spacing.
      if (next == null && mixed.length < 3) {
        final minGap = mixed.isEmpty ? 0 : 1;
        for (int gap = minArtistSpacing - 1; gap >= minGap && next == null; gap--) {
          next = pickNextFrom(relatedArtistPool, usedIndicesRelated, currentPos, gap) ??
              pickNextFrom(sameArtistPool, usedIndicesSame, currentPos, gap);
        }
      }

      if (next == null) break;
      mixed.add(next);
      final ak = primaryArtistKey(next.artist);
      if (ak.isNotEmpty) {
        lastArtistIndex[ak] = currentPos;
      }
    }

    return mixed;
  }

  /// Fetches smart autoplay recommendations driven by InnerTube's collaborative
  /// `RDAMVM<currentVideoId>` radio in YT Music's natural rank order, with spam dedup,
  /// 24h-history/skipped-artist suppression, and 3-track artist spacing.
  /// Secondary session/liked seeds are only blended if `RDAMVM<currentVideoId>`
  /// returns fewer than 8 valid tracks.
  static Future<List<Song>> getAutoplayRecommendations(
    Song seedSong, {
    List<Song> sessionSeeds = const [],
    List<String> recentArtists = const [],
    Set<String> excludeIds = const {},
    Set<String> excludeNormalizedKeys = const {},
    Set<String> skippedArtists = const {},
    DateTime? now,
    int limit = 15,
  }) async {
    if (seedSong.isPodcast) return const [];
    final refNow = now ?? DateTime.now();
    final tasteProfile = getUserTasteProfile(now: refNow);

    // Exclude anything played within the last 24 hours + skipped tracks
    const dayWindow = Duration(hours: 24);
    final recent24hIds = <String>{
      for (final e in tasteProfile.lastPlayedAt.entries)
        if (refNow.difference(e.value) < dayWindow) e.key,
    };
    final normalizedSkippedArtists = <String>{
      for (final a in skippedArtists)
        if (primaryArtistKey(a).isNotEmpty)
          primaryArtistKey(a)
        else if (a.trim().isNotEmpty)
          a.trim().toLowerCase(),
    };
    final seedNorm = normalizeTrackKey(seedSong.title);
    final seedArtist = primaryArtistKey(seedSong.artist);

    List<Song> primaryResults;
    try {
      primaryResults = await InnerTubeService.getRadioMix(seedSong.id, limit: 25);
    } catch (_) {
      primaryResults = const <Song>[];
    }

    int countValidPrimary(List<Song> candidates) {
      final seenIds = <String>{
        seedSong.id,
        ...excludeIds,
        ...recent24hIds,
        ...tasteProfile.skippedSongIds,
      };
      final seenSigs = <String>{
        if (seedNorm.isNotEmpty)
          (seedArtist.isNotEmpty ? '$seedNorm|$seedArtist' : seedNorm),
        ...excludeNormalizedKeys,
      };
      int count = 0;
      for (final s in candidates) {
        if (s.isPodcast || !isSingleSong(s)) continue;
        if (!seenIds.add(s.id)) continue;
        final normTitle = normalizeTrackKey(s.title);
        final ak = primaryArtistKey(s.artist);
        if (ak.isNotEmpty && normalizedSkippedArtists.contains(ak)) continue;
        if (seedNorm.isNotEmpty && normTitle == seedNorm) continue;
        final sig = ak.isNotEmpty ? '$normTitle|$ak' : normTitle;
        if (normTitle.isNotEmpty && !seenSigs.add(sig)) continue;
        count++;
      }
      return count;
    }

    var primaryValidCount = countValidPrimary(primaryResults);
    if (primaryValidCount < 8 && primaryResults.isNotEmpty) {
      try {
        final related =
            await InnerTubeService.getRelatedTracks(seedSong.id, limit: 25);
        if (related.isNotEmpty) {
          final seenPrimary = primaryResults.map((s) => s.id).toSet();
          primaryResults = [
            ...primaryResults,
            ...related.where((s) => seenPrimary.add(s.id)),
          ];
          primaryValidCount = countValidPrimary(primaryResults);
        }
      } catch (_) {}
    }

    final weightedSources = <({Song song, double weight})>[
      (song: seedSong, weight: primaryValidCount >= 8 ? 1.0 : 0.88),
    ];
    final allBatches = <List<Song>>[primaryResults];

    if (primaryValidCount < 8) {
      final orderedSeeds = <Song>[seedSong];
      final seenSeedIds = <String>{seedSong.id};
      final seenSeedArtists = <String>{
        if (seedArtist.isNotEmpty) seedArtist,
      };
      for (final s in sessionSeeds.reversed) {
        if (s.isPodcast || tasteProfile.skippedSongIds.contains(s.id)) continue;
        if (seenSeedIds.add(s.id)) {
          orderedSeeds.add(s);
        }
        if (orderedSeeds.length >= 5) break;
      }

      Song? longTermLikedAnchor;
      for (final liked in DatabaseService.getLikedSongs()) {
        if (liked.isPodcast) continue;
        if (seenSeedIds.contains(liked.id)) continue;
        final ak = primaryArtistKey(liked.artist);
        if (ak.isNotEmpty && seenSeedArtists.contains(ak)) continue;
        longTermLikedAnchor = liked;
        break;
      }

      final extraDistinctSeeds = <Song>[];
      final fetchedArtists = <String>{
        if (seedArtist.isNotEmpty) seedArtist,
      };
      for (int i = 1; i < orderedSeeds.length; i++) {
        final cand = orderedSeeds[i];
        final ak = primaryArtistKey(cand.artist);
        if (ak.isEmpty || fetchedArtists.add(ak)) {
          extraDistinctSeeds.add(cand);
          final w = extraDistinctSeeds.length == 1
              ? 0.12
              : (extraDistinctSeeds.length == 2 ? 0.07 : 0.05);
          weightedSources.add((song: cand, weight: w));
        }
        if (extraDistinctSeeds.length >= 3) break;
      }
      if (longTermLikedAnchor != null) {
        weightedSources.add((song: longTermLikedAnchor, weight: 0.03));
      }

      final secondaryFutures = weightedSources.skip(1).map((entry) async {
        try {
          return await InnerTubeService.getRadioMix(entry.song.id, limit: 25);
        } catch (_) {
          return const <Song>[];
        }
      }).toList();
      final secondaryResults = await Future.wait(secondaryFutures);
      allBatches.addAll(secondaryResults);
    }

    final totalRadioTracks =
        allBatches.fold<int>(0, (sum, batch) => sum + batch.length);
    if (totalRadioTracks < 4) {
      try {
        final cleanArtist = InnerTubeService.cleanArtistText(seedSong.artist);
        final genre = inferGenre(seedSong);
        final query = (cleanArtist.isNotEmpty &&
                cleanArtist.toLowerCase() != 'unknown' &&
                cleanArtist.toLowerCase() != 'unknown artist')
            ? '$cleanArtist ${genre != 'Pop' ? genre : ''} songs'.trim()
            : '$genre hits songs';
        final searchRes = await InnerTubeService.search(
          query,
          filter: SearchFilter.songs,
          trackBurst: false,
        );
        if (searchRes.songs.isNotEmpty) {
          allBatches[0] = [...allBatches[0], ...searchRes.songs];
        }
      } catch (_) {}
    }

    // Score candidates preserving RDAMVM<currentVideoId> natural rank order
    final candidateMap = <String, Song>{};
    final candidateScores = <String, double>{};
    final seedOverlapIds = <String, Set<int>>{};
    final seedOverlapSigs = <String, Set<int>>{};

    for (int bIdx = 0; bIdx < allBatches.length; bIdx++) {
      final weight = weightedSources[bIdx].weight;
      final batch = allBatches[bIdx];
      for (int pos = 0; pos < batch.length; pos++) {
        final s = batch[pos];
        if (s.isPodcast || !isSingleSong(s)) continue;
        candidateMap.putIfAbsent(s.id, () => s);
        seedOverlapIds.putIfAbsent(s.id, () => <int>{}).add(bIdx);
        final sig = _normalizedSongSignature(s);
        if (sig.isNotEmpty) {
          seedOverlapSigs.putIfAbsent(sig, () => <int>{}).add(bIdx);
        }
        final rankBonus = (1.0 - (pos * 0.025)).clamp(0.4, 1.0);
        candidateScores[s.id] =
            (candidateScores[s.id] ?? 0.0) + (weight * 100.0 * rankBonus);
      }
    }

    for (final entry in candidateMap.entries) {
      final song = entry.value;
      final sig = _normalizedSongSignature(song);
      final overlapCount = math.max(
        seedOverlapIds[entry.key]?.length ?? 0,
        sig.isNotEmpty ? (seedOverlapSigs[sig]?.length ?? 0) : 0,
      );
      if (overlapCount >= 2) {
        candidateScores[entry.key] =
            (candidateScores[entry.key] ?? 0.0) + (12.0 * (overlapCount - 1));
      }

      final ak = primaryArtistKey(song.artist);
      if (ak.isNotEmpty) {
        final artistAff = tasteProfile.artistAffinities[ak] ?? 0.0;
        if (artistAff < 0) {
          candidateScores[entry.key] =
              (candidateScores[entry.key] ?? 0.0) +
                  (artistAff * 2.0).clamp(-20.0, 0.0);
        } else if (artistAff > 0) {
          // Bounded sub-rank tie-breaker (< 1 RDAMVM rank step) so global
          // favorites never hijack RDAMVM<currentVideoId>'s natural order.
          candidateScores[entry.key] =
              (candidateScores[entry.key] ?? 0.0) +
                  (artistAff * 0.15).clamp(0.0, 1.5);
        }
      }
      if (_hasVersionMarker(song.title)) {
        candidateScores[entry.key] = (candidateScores[entry.key] ?? 0.0) - 8.0;
      }
    }

    final sortedCandidates = candidateMap.values.toList()
      ..sort((a, b) =>
          (candidateScores[b.id] ?? 0.0).compareTo(candidateScores[a.id] ?? 0.0));

    return buildAutoplayMix(
      seedSong: seedSong,
      candidates: sortedCandidates,
      sessionSeeds: sessionSeeds.where((s) => s.id != seedSong.id).toList(),
      recentArtists: recentArtists,
      excludeIds: {...excludeIds, ...recent24hIds},
      excludeNormalizedKeys: excludeNormalizedKeys,
      skippedIds: tasteProfile.skippedSongIds,
      skippedArtists: skippedArtists,
      minArtistSpacing: 3,
      limit: limit,
    );
  }
}
