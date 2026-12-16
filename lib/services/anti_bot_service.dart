import 'package:flutter/foundation.dart';

/// Proactive Anti-Bot Shield & Circuit Breaker
///
/// Prevents Google from detecting the user's IP as an automated bot by monitoring
/// burst search and rapid track-skipping frequencies, while isolating stream-player
/// checks (`UNPLAYABLE` / `LOGIN_REQUIRED` on `/player`) from Search/Browse traffic.
class AntiBotService {
  static final List<DateTime> _searchTimestamps = [];
  static final List<DateTime> _playTimestamps = [];

  static DateTime? _searchSafeModeUntil;
  static String? _searchActiveReason;

  static DateTime? _streamSafeModeUntil;
  static String? _streamActiveReason;

  // Search burst thresholds:
  // > 8 searches in 15 seconds, or > 15 searches in 45 seconds
  static const int maxSearchesShortWindow = 8;
  static const Duration searchShortWindow = Duration(seconds: 15);
  static const int maxSearchesLongWindow = 15;
  static const Duration searchLongWindow = Duration(seconds: 45);

  // Play / track-skip burst thresholds:
  // > 12 plays in 15 seconds, or > 20 plays in 30 seconds
  static const int maxPlaysShortWindow = 12;
  static const Duration playShortWindow = Duration(seconds: 15);
  static const int maxPlaysLongWindow = 20;
  static const Duration playLongWindow = Duration(seconds: 30);

  // Combined activity threshold:
  // > 15 combined searches & plays in 15 seconds
  static const int maxCombinedShortWindow = 15;

  // Cooldown durations:
  static const Duration burstCooldown = Duration(seconds: 30);
  static const Duration speculativeStreamCooldown = Duration(minutes: 2);
  static const Duration botDetectedCooldown = Duration(minutes: 15);

  /// Whether Search/Browse Safe Mode is currently active
  static bool get isSearchSafeModeActive {
    if (_searchSafeModeUntil == null) return false;
    final now = DateTime.now();
    if (now.isAfter(_searchSafeModeUntil!)) {
      debugPrint('🛡️ [Anti-Bot Shield]: Search cooldown elapsed. Re-arming direct InnerTube search.');
      _searchSafeModeUntil = null;
      _searchActiveReason = null;
      return false;
    }
    return true;
  }

  /// Whether Stream fast-path Safe Mode is currently active
  static bool get isStreamSafeModeActive {
    if (_streamSafeModeUntil == null) return false;
    final now = DateTime.now();
    if (now.isAfter(_streamSafeModeUntil!)) {
      debugPrint('🛡️ [Anti-Bot Shield]: Stream cooldown elapsed. Re-arming InnerTube player fast path.');
      _streamSafeModeUntil = null;
      _streamActiveReason = null;
      return false;
    }
    return true;
  }

  /// Whether any Safe Mode shield (Search/Browse or Stream) is currently active
  static bool get isSafeModeActive {
    final searchActive = isSearchSafeModeActive;
    final streamActive = isStreamSafeModeActive;
    return searchActive || streamActive;
  }

  /// Reason why Search Safe Mode was activated
  static String? get searchActiveReason =>
      isSearchSafeModeActive ? _searchActiveReason : null;

  /// Reason why Stream Safe Mode was activated
  static String? get streamActiveReason =>
      isStreamSafeModeActive ? _streamActiveReason : null;

  /// Reason why Safe Mode was activated (prefers Search reason if active)
  static String? get activeReason =>
      searchActiveReason ?? streamActiveReason;

  /// Expiration timestamp for Search Safe Mode
  static DateTime? get searchSafeModeUntil =>
      isSearchSafeModeActive ? _searchSafeModeUntil : null;

  /// Expiration timestamp for Stream Safe Mode
  static DateTime? get streamSafeModeUntil =>
      isStreamSafeModeActive ? _streamSafeModeUntil : null;

  /// Expiration timestamp for the currently active Safe Mode window
  static DateTime? get safeModeUntil {
    final sUntil = searchSafeModeUntil;
    final stUntil = streamSafeModeUntil;
    if (sUntil == null) return stUntil;
    if (stUntil == null) return sUntil;
    return sUntil.isAfter(stUntil) ? sUntil : stUntil;
  }

  /// Time remaining before Safe Mode expires
  static Duration? get remainingCooldown {
    final until = safeModeUntil;
    if (until == null) return null;
    final diff = until.difference(DateTime.now());
    return diff.isNegative ? Duration.zero : diff;
  }

  /// Records a search operation and checks if rate thresholds are exceeded
  static void recordSearch({String? query}) {
    final now = DateTime.now();
    _cleanOldTimestamps(_searchTimestamps, searchLongWindow, now);
    _searchTimestamps.add(now);

    final recentShort = _searchTimestamps
        .where((t) => now.difference(t) <= searchShortWindow)
        .length;
    final recentLong = _searchTimestamps.length;

    // Check combined activity in short window
    _cleanOldTimestamps(_playTimestamps, playLongWindow, now);
    final recentPlaysShort = _playTimestamps
        .where((t) => now.difference(t) <= searchShortWindow)
        .length;

    if (recentShort >= maxSearchesShortWindow) {
      _tripSearch(
        burstCooldown,
        'Burst search pattern: $recentShort searches in ${searchShortWindow.inSeconds}s (Threshold: $maxSearchesShortWindow)',
      );
    } else if (recentLong >= maxSearchesLongWindow) {
      _tripSearch(
        burstCooldown,
        'Elevated search volume: $recentLong searches in ${searchLongWindow.inSeconds}s (Threshold: $maxSearchesLongWindow)',
      );
    } else if ((recentShort + recentPlaysShort) >= maxCombinedShortWindow) {
      final reason =
          'Combined burst activity: ${recentShort + recentPlaysShort} actions in ${searchShortWindow.inSeconds}s';
      _tripSearch(burstCooldown, reason);
      _tripStream(burstCooldown, reason);
    }
  }

  /// Records a track play / skip operation and checks if rate thresholds are exceeded
  static void recordPlay({String? videoId}) {
    final now = DateTime.now();
    _cleanOldTimestamps(_playTimestamps, playLongWindow, now);
    _playTimestamps.add(now);

    final recentShort = _playTimestamps
        .where((t) => now.difference(t) <= playShortWindow)
        .length;
    final recentLong = _playTimestamps.length;

    // Check combined activity in short window
    _cleanOldTimestamps(_searchTimestamps, searchLongWindow, now);
    final recentSearchesShort = _searchTimestamps
        .where((t) => now.difference(t) <= playShortWindow)
        .length;

    if (recentShort >= maxPlaysShortWindow) {
      _tripStream(
        burstCooldown,
        'Rapid track skipping: $recentShort plays in ${playShortWindow.inSeconds}s (Threshold: $maxPlaysShortWindow)',
      );
    } else if (recentLong >= maxPlaysLongWindow) {
      _tripStream(
        burstCooldown,
        'High play frequency: $recentLong plays in ${playLongWindow.inSeconds}s (Threshold: $maxPlaysLongWindow)',
      );
    } else if ((recentShort + recentSearchesShort) >= maxCombinedShortWindow) {
      final reason =
          'Combined burst activity: ${recentShort + recentSearchesShort} actions in ${playShortWindow.inSeconds}s';
      _tripSearch(burstCooldown, reason);
      _tripStream(burstCooldown, reason);
    }
  }

  /// Reactively trips Search/Browse Safe Mode on Search/Browse/Next 403 or 429
  static void tripSearchBotDetected(
    String reason, {
    Duration cooldown = botDetectedCooldown,
  }) {
    _tripSearch(cooldown, 'Upstream bot check encountered ($reason)');
  }

  /// Reactively trips Stream fast-path Safe Mode only (never blocks Search/Browse)
  static void tripStreamBotDetected(
    String reason, {
    Duration cooldown = botDetectedCooldown,
  }) {
    _tripStream(cooldown, 'Stream player check encountered ($reason)');
  }

  /// Reactively trips both Search/Browse and Stream Safe Modes
  static void tripOnBotDetected(String reason) {
    final msg = 'Upstream bot check encountered ($reason)';
    _tripSearch(botDetectedCooldown, msg);
    _tripStream(botDetectedCooldown, msg);
  }

  static void _tripSearch(Duration duration, String reason) {
    final target = DateTime.now().add(duration);
    if (_searchSafeModeUntil == null || target.isAfter(_searchSafeModeUntil!)) {
      _searchSafeModeUntil = target;
      _searchActiveReason = reason;
      debugPrint(
        '🛡️ [Anti-Bot Shield ACTIVATED (Search/Browse)]: $reason.\n'
        '   Routing Search/Browse via Safe Path until $_searchSafeModeUntil',
      );
    }
  }

  static void _tripStream(Duration duration, String reason) {
    final target = DateTime.now().add(duration);
    if (_streamSafeModeUntil == null || target.isAfter(_streamSafeModeUntil!)) {
      _streamSafeModeUntil = target;
      _streamActiveReason = reason;
      debugPrint(
        '🛡️ [Anti-Bot Shield ACTIVATED (Stream)]: $reason.\n'
        '   Bypassing InnerTube player fast path until $_streamSafeModeUntil',
      );
    }
  }

  /// Removes timestamps older than the evaluation window
  static void _cleanOldTimestamps(List<DateTime> list, Duration maxAge, DateTime now) {
    list.removeWhere((t) => now.difference(t) > maxAge);
  }

  /// Clears stream fast-path Safe Mode when InnerTube profiles are manually reset.
  static void clearStreamSafeModeIfOutdated() {
    if (_streamActiveReason != null &&
        _streamActiveReason!.contains('Outdated client')) {
      _streamSafeModeUntil = null;
      _streamActiveReason = null;
    }
  }

  /// Resets circuit breaker state (for testing or manual cache clearing)
  static void reset() {
    _searchTimestamps.clear();
    _playTimestamps.clear();
    _searchSafeModeUntil = null;
    _searchActiveReason = null;
    _streamSafeModeUntil = null;
    _streamActiveReason = null;
  }
}
