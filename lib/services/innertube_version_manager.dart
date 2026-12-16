import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'database_service.dart';

/// InnerTube Client Profile configuration
class InnerTubeClientProfile {
  final String clientName;
  final String clientVersion;
  final String userAgent;

  const InnerTubeClientProfile({
    required this.clientName,
    required this.clientVersion,
    required this.userAgent,
  });

  String get key => '${clientName}_$clientVersion';

  Map<String, dynamic> toContextClient() => {
        'clientName': clientName,
        'clientVersion': clientVersion,
        'hl': 'en',
        'gl': 'US',
      };
}

/// InnerTube Client Version Manager
///
/// Monitors client version strings used for InnerTube API calls.
/// YouTube periodically sunsets/deprecates old client versions.
/// This manager:
/// 1. Detects when YouTube rejects or flags a client version string as outdated.
/// 2. Alerts the user & logs diagnostic status ("so that we know about it").
/// 3. Automatically rotates through healthy fallback client profiles.
/// 4. Provides remote sync capability so client version strings can be updated OTA.
class InnerTubeVersionManager {
  static final http.Client _httpClient = http.Client();

  /// Default pool of client profiles (ordered by playback stability)
  static final List<InnerTubeClientProfile> _profiles = [
    const InnerTubeClientProfile(
      clientName: 'ANDROID_VR',
      clientVersion: '1.56.21',
      userAgent:
          'com.google.android.apps.youtube.vr.oculus/1.56.21 (Linux; U; Android 12; en_US) gzip',
    ),
    const InnerTubeClientProfile(
      clientName: 'ANDROID_MUSIC',
      clientVersion: '8.12.53',
      userAgent:
          'com.google.android.apps.youtube.music/8.12.53 (Linux; U; Android 14; en_US) gzip',
    ),
    const InnerTubeClientProfile(
      clientName: 'IOS',
      clientVersion: '20.10.4',
      userAgent:
          'com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)',
    ),
    const InnerTubeClientProfile(
      clientName: 'WEB_REMIX',
      clientVersion: '1.20261116.01.00',
      userAgent:
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/129.0.0.0 Safari/537.36',
    ),
  ];

  static int _currentIndex = 0;
  static final Set<String> _deprecatedProfiles = {};
  static bool _isOutdatedWarningActive = false;
  static String? _outdatedReason;
  static DateTime? _lastOutdatedDetectedAt;

  /// ValueNotifier for UI listeners (Home Screen banner, Settings badges)
  static final ValueNotifier<bool> onOutdatedStatusChanged =
      ValueNotifier<bool>(false);

  static bool get isOutdatedWarningActive => _isOutdatedWarningActive;
  static bool get hasOutdatedWarning => _isOutdatedWarningActive;
  static bool get hasAvailableProfile =>
      _profiles.any((p) => !_deprecatedProfiles.contains(p.key));
  static String? get outdatedReason => _outdatedReason;
  static DateTime? get lastOutdatedDetectedAt => _lastOutdatedDetectedAt;

  /// Current active client profile
  static InnerTubeClientProfile get currentProfile {
    // Find first non-deprecated profile
    for (int i = 0; i < _profiles.length; i++) {
      final index = (_currentIndex + i) % _profiles.length;
      final p = _profiles[index];
      if (!_deprecatedProfiles.contains(p.key)) {
        return p;
      }
    }
    // If all deprecated, return first profile while safe path takes over
    return _profiles.first;
  }

  /// List of all profiles and their status
  static List<InnerTubeClientProfile> get allProfiles =>
      List.unmodifiable(_profiles);

  static bool isProfileDeprecated(InnerTubeClientProfile profile) =>
      _deprecatedProfiles.contains(profile.key);

  /// Analyzes an InnerTube response to detect outdated client version strings
  static bool inspectResponseForOutdatedClient({
    required int statusCode,
    Map<String, dynamic>? responseBody,
    String? rawBody,
    InnerTubeClientProfile? profile,
  }) {
    if (statusCode == 400) {
      _reportOutdated(
        'HTTP 400 Bad Request (Invalid or deprecated client version)',
        profile: profile,
      );
      return true;
    }

    if (responseBody != null) {
      final reason =
          responseBody['playabilityStatus']?['reason'] as String? ?? '';
      final lowerReason = reason.toLowerCase();

      if (lowerReason.contains('client version') ||
          lowerReason.contains('version is no longer supported') ||
          lowerReason.contains('update your app') ||
          lowerReason.contains('client_version_deprecated')) {
        _reportOutdated(
          'YouTube deprecation message: "$reason"',
          profile: profile,
        );
        return true;
      }
    }

    if (rawBody != null) {
      final lower = rawBody.toLowerCase();
      if (lower.contains('invalid_client_version') ||
          lower.contains('client_version_deprecated')) {
        _reportOutdated(
          'YouTube rejected client version string',
          profile: profile,
        );
        return true;
      }
    }

    return false;
  }

  /// Marks the rejected profile deprecated and rotates to the next healthy profile.
  /// Only activates the user-facing outdated warning when all profiles are exhausted.
  static void _reportOutdated(
    String reason, {
    InnerTubeClientProfile? profile,
  }) {
    final active = profile ?? currentProfile;
    _deprecatedProfiles.add(active.key);

    final activeIndex = _profiles.indexWhere((p) => p.key == active.key);
    final start = activeIndex >= 0 ? activeIndex : _currentIndex;
    int? nextHealthyIndex;
    for (int i = 1; i <= _profiles.length; i++) {
      final idx = (start + i) % _profiles.length;
      if (!_deprecatedProfiles.contains(_profiles[idx].key)) {
        nextHealthyIndex = idx;
        break;
      }
    }

    if (nextHealthyIndex != null) {
      if (_deprecatedProfiles.contains(_profiles[_currentIndex].key)) {
        _currentIndex = nextHealthyIndex;
      }
      _isOutdatedWarningActive = false;
      onOutdatedStatusChanged.value = false;
      debugPrint(
        '[InnerTubeVersionManager] Profile ${active.clientName} v${active.clientVersion} '
        'rejected ($reason); rotated to ${_profiles[_currentIndex].clientName} '
        'v${_profiles[_currentIndex].clientVersion}.',
      );
      return;
    }

    _isOutdatedWarningActive = true;
    _outdatedReason = reason;
    _lastOutdatedDetectedAt = DateTime.now();

    debugPrint(
      '⚠️ [InnerTubeVersionManager] ALL CLIENT PROFILES EXHAUSTED!\n'
      '   Last Profile: ${active.clientName} v${active.clientVersion}\n'
      '   Reason: $reason',
    );

    onOutdatedStatusChanged.value = true;
  }

  /// Manually dismiss the warning banner for the current session
  static void dismissWarning() {
    _isOutdatedWarningActive = false;
    onOutdatedStatusChanged.value = false;
  }

  /// Resets client version status (re-tests all profiles)
  static void reset() {
    _deprecatedProfiles.clear();
    _isOutdatedWarningActive = false;
    _outdatedReason = null;
    _lastOutdatedDetectedAt = null;
    _currentIndex = 0;
    onOutdatedStatusChanged.value = false;
    debugPrint('InnerTubeVersionManager: Reset to default client profiles.');
  }

  /// Attempts to fetch modern InnerTube client strings from remote update source
  static Future<bool> syncLatestClientVersions() async {
    try {
      final updateSource = DatabaseService.getUpdateSource();
      // If custom source or remote config endpoint exists, query it
      final uri = Uri.parse(updateSource);
      final res = await _httpClient.get(uri).timeout(const Duration(seconds: 4));

      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        if (data is Map && data.containsKey('innertube_client_version')) {
          final newVer = data['innertube_client_version'] as String;
          final newClient = data['innertube_client_name'] as String? ?? 'ANDROID_MUSIC';
          final newUA = data['innertube_user_agent'] as String? ??
              'com.google.android.apps.youtube.music/$newVer (Linux; U; Android 14; en_US) gzip';

          final newProfile = InnerTubeClientProfile(
            clientName: newClient,
            clientVersion: newVer,
            userAgent: newUA,
          );

          _profiles.insert(0, newProfile);
          _currentIndex = 0;
          _deprecatedProfiles.remove(newProfile.key);
          _isOutdatedWarningActive = false;
          onOutdatedStatusChanged.value = false;
          debugPrint('InnerTubeVersionManager: Synced new client string $newClient $newVer');
          return true;
        }
      }
    } catch (_) {}
    return false;
  }
}
