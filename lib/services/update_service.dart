import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'database_service.dart';

class UpdateInfo {
  final String currentVersion;
  final String latestVersion;
  final String changelog;
  final String downloadUrl;
  final int? apkSize;
  final bool hasUpdate;
  final String releaseName;
  final bool isPrerelease;

  const UpdateInfo({
    required this.currentVersion,
    required this.latestVersion,
    required this.changelog,
    required this.downloadUrl,
    this.apkSize,
    required this.hasUpdate,
    required this.releaseName,
    this.isPrerelease = false,
  });
}

class UpdateService {
  static const MethodChannel _channel = MethodChannel('com.melody.music/updater');
  static final http.Client _httpClient = http.Client();

  @visibleForTesting
  static http.Client? clientOverride;
  static http.Client get _client => clientOverride ?? _httpClient;

  /// Default application version matching pubspec.yaml
  static const String appVersion = '1.2.5';
  static const int appBuildNumber = 21;

  /// Whether the user has opted into beta (pre-release) updates.
  static bool getBetaUpdatesEnabled() => DatabaseService.getBetaUpdatesEnabled();

  /// Persists the user's beta update channel preference.
  static Future<void> setBetaUpdatesEnabled(bool enabled) =>
      DatabaseService.setBetaUpdatesEnabled(enabled);

  /// Returns true when [version] carries a semver pre-release suffix (e.g. `-beta.1`).
  static bool hasPrereleaseTag(String version) {
    final withoutBuild = version.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first;
    final dashIdx = withoutBuild.indexOf('-');
    return dashIdx >= 0 && dashIdx < withoutBuild.length - 1;
  }

  /// Retrieves the running app version from the native platform (or fallback)
  static Future<String> getCurrentVersion() async {
    if (Platform.isAndroid) {
      try {
        final res = await _channel.invokeMethod<Map<dynamic, dynamic>>('getAppVersion');
        if (res != null) {
          final vName = res['versionName'] as String?;
          if (vName != null && vName.isNotEmpty) {
            return vName;
          }
        }
      } catch (e) {
        debugPrint('Error getting native version: $e');
      }
    }
    return appVersion;
  }

  /// Checks whether the running app build is a Debug variant
  static Future<bool> isDebugBuild() async {
    if (kDebugMode) return true;
    if (Platform.isAndroid) {
      try {
        final res = await _channel.invokeMethod<Map<dynamic, dynamic>>('getAppVersion');
        if (res != null) {
          final isDebug = res['isDebug'] as bool? ?? false;
          final pkg = res['packageName'] as String? ?? '';
          final vName = res['versionName'] as String? ?? '';
          return isDebug || pkg.endsWith('.debug') || vName.contains('debug');
        }
      } catch (_) {}
    }
    return false;
  }

  /// Compares semantic versions according to SemVer 2.0.0 pre-release rules.
  /// Returns `< 0` if `a < b`, `0` if equal, `> 0` if `a > b`.
  static int compareVersions(String a, String b) {
    final verA = _SemVer.tryParse(a);
    final verB = _SemVer.tryParse(b);
    if (verA == null || verB == null) return 0;
    return verA.compareTo(verB);
  }

  /// Compares semantic versions (e.g., '1.2.6' > '1.2.6-beta.2' > '1.2.6-beta.1' > '1.2.5').
  static bool isNewerVersion(String current, String remote) {
    try {
      final cmp = compareVersions(remote, current);
      if (cmp > 0) return true;
      if (cmp < 0) return false;

      // If core + pre-release are identical, compare build number if available
      final currentBuild = _extractBuildNumber(current);
      final remoteBuild = _extractBuildNumber(remote);
      if (remoteBuild != null && currentBuild != null) {
        return remoteBuild > currentBuild;
      }

      return false;
    } catch (_) {
      return false;
    }
  }

  static int? _extractBuildNumber(String ver) {
    final plusIdx = ver.indexOf('+');
    if (plusIdx >= 0) {
      final part = ver.substring(plusIdx + 1).trim();
      return int.tryParse(part);
    }
    return null;
  }

  /// Filters release assets strictly separating release vs debug APKs
  @visibleForTesting
  static String? selectTargetApkAsset(List<dynamic> assets, {required bool isDebug}) {
    String? releaseApkUrl;
    String? exactReleaseApkUrl;
    String? debugApkUrl;

    for (final asset in assets) {
      if (asset is! Map<String, dynamic>) continue;
      final name = (asset['name'] as String? ?? '').toLowerCase();
      final url = asset['browser_download_url'] as String? ?? '';
      if (!name.endsWith('.apk') || url.isEmpty) continue;

      if (name.contains('debug') || name.contains('diag')) {
        debugApkUrl ??= url;
      } else {
        if (name == 'app-release.apk') {
          exactReleaseApkUrl ??= url;
        }
        releaseApkUrl ??= url;
      }
    }

    return isDebug ? debugApkUrl : (exactReleaseApkUrl ?? releaseApkUrl);
  }

  static String _resolveChannelUrl(String sourceUrl, {required bool betaEnabled}) {
    if (!betaEnabled) return sourceUrl;
    final uri = Uri.tryParse(sourceUrl);
    if (uri != null &&
        uri.host == 'api.github.com' &&
        uri.path.endsWith('/releases/latest')) {
      final basePath = uri.path.substring(0, uri.path.length - '/latest'.length);
      return uri.replace(path: basePath, queryParameters: {'per_page': '10'}).toString();
    }
    return sourceUrl;
  }

  static UpdateInfo? _parseGitHubRelease(
    Map<String, dynamic> release,
    String currentVer,
  ) {
    if (release['draft'] == true) return null;

    final rawTag = release['tag_name'] as String? ?? '';
    final remoteVer = rawTag.replaceFirst(RegExp(r'^[vV]'), '').trim();
    if (remoteVer.isEmpty) return null;

    final releaseName = release['name'] as String? ?? 'v$remoteVer';
    final changelog = release['body'] as String? ?? 'Bug fixes and performance improvements.';
    final assets = release['assets'] as List<dynamic>? ?? [];
    final targetUrl = selectTargetApkAsset(assets, isDebug: false);
    final htmlUrl = release['html_url'] as String? ?? '';

    String downloadUrl = '';
    int? apkSize;
    if (targetUrl != null && targetUrl.isNotEmpty) {
      downloadUrl = targetUrl;
      final matchedAsset = assets.cast<Map<String, dynamic>?>().firstWhere(
            (a) => a?['browser_download_url'] == targetUrl,
            orElse: () => null,
          );
      apkSize = matchedAsset?['size'] as int?;
    } else if (htmlUrl.isNotEmpty) {
      downloadUrl = htmlUrl;
    }

    if (downloadUrl.isEmpty) return null;

    final isPrerelease =
        (release['prerelease'] as bool? ?? false) || hasPrereleaseTag(remoteVer);

    return UpdateInfo(
      currentVersion: currentVer,
      latestVersion: remoteVer,
      changelog: changelog,
      downloadUrl: downloadUrl,
      apkSize: apkSize,
      hasUpdate: isNewerVersion(currentVer, remoteVer),
      releaseName: releaseName,
      isPrerelease: isPrerelease,
    );
  }

  /// Checks for an available update from the configured source URL
  static Future<UpdateInfo?> checkForUpdate({
    String? customSourceUrl,
    bool? includeBeta,
  }) async {
    final rawSource = customSourceUrl ?? DatabaseService.getUpdateSource();
    var sourceUrl = rawSource.trim();
    if (sourceUrl.contains('Srijan/melody') || sourceUrl.contains('YOUR_USERNAME')) {
      sourceUrl = 'https://api.github.com/repos/justabean0/melody/releases/latest';
    }
    if (sourceUrl.isEmpty) return null;

    final betaEnabled = includeBeta ?? getBetaUpdatesEnabled();
    sourceUrl = _resolveChannelUrl(sourceUrl, betaEnabled: betaEnabled);

    final currentVer = await getCurrentVersion();

    try {
      final uri = Uri.parse(sourceUrl.trim());
      final res = await _client.get(uri, headers: {
        'Accept': 'application/vnd.github.v3+json, application/json',
        'User-Agent': 'Melody-Music-App/1.0',
      }).timeout(const Duration(seconds: 8));

      if (res.statusCode != 200) {
        debugPrint('Update check failed with status: ${res.statusCode}');
        return null;
      }

      final data = jsonDecode(res.body);

      // 1. GitHub Releases list format (/releases?per_page=10)
      if (data is List<dynamic>) {
        UpdateInfo? bestCandidate;
        for (final item in data) {
          if (item is! Map<String, dynamic>) continue;
          if (!betaEnabled && item['prerelease'] == true) continue;
          final candidate = _parseGitHubRelease(item, currentVer);
          if (candidate == null) continue;
          if (bestCandidate == null ||
              compareVersions(candidate.latestVersion, bestCandidate.latestVersion) > 0) {
            bestCandidate = candidate;
          }
        }
        return bestCandidate;
      }

      // 2. GitHub Releases single-object format (/releases/latest)
      if (data is Map<String, dynamic> && data.containsKey('tag_name')) {
        final info = _parseGitHubRelease(data, currentVer);
        if (info == null) {
          debugPrint('Update check: no matching APK or release page found in release assets.');
        }
        return info;
      }

      // 3. Custom JSON Manifest format
      if (data is Map<String, dynamic>) {
        final remoteVer =
            (data['version'] as String? ?? '').replaceFirst(RegExp(r'^[vV]'), '').trim();
        final releaseName = data['releaseName'] as String? ?? 'v$remoteVer';
        final changelog = data['changelog'] as String? ?? 'New version available.';

        var downloadUrl = (data['releaseDownloadUrl'] as String? ?? '').isNotEmpty
            ? (data['releaseDownloadUrl'] as String)
            : (data['downloadUrl'] as String? ?? '');
        var apkSize = data['releaseApkSize'] as int? ?? data['apkSize'] as int?;

        if (downloadUrl.isEmpty) {
          downloadUrl =
              data['htmlUrl'] as String? ?? (data['releasePageUrl'] as String? ?? '');
        }

        if (remoteVer.isEmpty || downloadUrl.isEmpty) {
          debugPrint('Update check: valid version or APK download URL not found in payload.');
          return null;
        }

        final isPrerelease =
            (data['prerelease'] as bool? ?? false) || hasPrereleaseTag(remoteVer);

        return UpdateInfo(
          currentVersion: currentVer,
          latestVersion: remoteVer,
          changelog: changelog,
          downloadUrl: downloadUrl,
          apkSize: apkSize,
          hasUpdate: isNewerVersion(currentVer, remoteVer),
          releaseName: releaseName,
          isPrerelease: isPrerelease,
        );
      }

      return null;
    } catch (e) {
      debugPrint('Update check exception: $e');
      return null;
    }
  }

  /// Opens the update URL (direct APK download or release page) in an external browser
  static Future<bool> launchUpdateUrl(String url) async {
    try {
      final uri = Uri.parse(url);
      return await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
    } catch (e) {
      debugPrint('Failed to launch update URL: $e');
      return false;
    }
  }
}

class _SemVer implements Comparable<_SemVer> {
  final int major;
  final int minor;
  final int patch;
  final List<String> prerelease;

  const _SemVer({
    required this.major,
    required this.minor,
    required this.patch,
    required this.prerelease,
  });

  static final RegExp _digitsOnly = RegExp(r'^\d+$');

  static _SemVer? tryParse(String raw) {
    var cleaned = raw.trim().replaceFirst(RegExp(r'^[vV]'), '');
    if (cleaned.isEmpty) return null;

    final plusIdx = cleaned.indexOf('+');
    if (plusIdx >= 0) {
      cleaned = cleaned.substring(0, plusIdx);
    }

    final dashIdx = cleaned.indexOf('-');
    final coreStr = dashIdx >= 0 ? cleaned.substring(0, dashIdx) : cleaned;
    final preStr = dashIdx >= 0 ? cleaned.substring(dashIdx + 1) : '';

    final parts = coreStr.split('.');
    if (parts.isEmpty) return null;
    final major = int.tryParse(parts[0]);
    final minor = parts.length > 1 ? int.tryParse(parts[1]) : 0;
    final patch = parts.length > 2 ? int.tryParse(parts[2]) : 0;
    if (major == null || minor == null || patch == null) return null;

    final prerelease = preStr.isEmpty
        ? const <String>[]
        : preStr.split('.').where((e) => e.isNotEmpty).toList(growable: false);

    return _SemVer(
      major: major,
      minor: minor,
      patch: patch,
      prerelease: prerelease,
    );
  }

  @override
  int compareTo(_SemVer other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    if (patch != other.patch) return patch.compareTo(other.patch);

    if (prerelease.isEmpty && other.prerelease.isEmpty) return 0;
    if (prerelease.isEmpty) return 1; // Stable beats pre-release
    if (other.prerelease.isEmpty) return -1;

    final minLen = prerelease.length < other.prerelease.length
        ? prerelease.length
        : other.prerelease.length;
    for (int i = 0; i < minLen; i++) {
      final a = prerelease[i];
      final b = other.prerelease[i];
      final numA = _digitsOnly.hasMatch(a) ? int.tryParse(a) : null;
      final numB = _digitsOnly.hasMatch(b) ? int.tryParse(b) : null;

      if (numA != null && numB != null) {
        if (numA != numB) return numA.compareTo(numB);
      } else if (numA != null) {
        return -1; // Numeric identifiers have lower precedence than non-numeric
      } else if (numB != null) {
        return 1;
      } else {
        final cmp = a.compareTo(b);
        if (cmp != 0) return cmp;
      }
    }

    return prerelease.length.compareTo(other.prerelease.length);
  }
}



