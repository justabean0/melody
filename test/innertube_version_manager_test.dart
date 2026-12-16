import 'package:flutter_test/flutter_test.dart';
import 'package:melody/services/innertube_version_manager.dart';

void main() {
  setUp(() {
    InnerTubeVersionManager.reset();
  });

  group('InnerTubeVersionManager Tests', () {
    test('Initial state provides ANDROID_VR primary profile without outdated warnings', () {
      expect(InnerTubeVersionManager.isOutdatedWarningActive, isFalse);
      expect(InnerTubeVersionManager.hasOutdatedWarning, isFalse);
      expect(InnerTubeVersionManager.hasAvailableProfile, isTrue);
      expect(InnerTubeVersionManager.outdatedReason, isNull);
      expect(InnerTubeVersionManager.currentProfile.clientName, equals('ANDROID_VR'));
      expect(InnerTubeVersionManager.currentProfile.clientVersion, equals('1.56.21'));
      expect(
        InnerTubeVersionManager.allProfiles.any((p) => p.clientName == 'VISIONOS'),
        isFalse,
      );
    });

    test('HTTP 400 on single profile rotates to healthy fallback without triggering warning', () {
      final initial = InnerTubeVersionManager.currentProfile;
      final isOutdated = InnerTubeVersionManager.inspectResponseForOutdatedClient(
        statusCode: 400,
        rawBody: 'Bad Request: INVALID_CLIENT_VERSION',
        profile: initial,
      );

      expect(isOutdated, isTrue);
      expect(InnerTubeVersionManager.isProfileDeprecated(initial), isTrue);
      expect(InnerTubeVersionManager.hasAvailableProfile, isTrue);
      expect(InnerTubeVersionManager.isOutdatedWarningActive, isFalse);
      expect(InnerTubeVersionManager.hasOutdatedWarning, isFalse);
      expect(InnerTubeVersionManager.onOutdatedStatusChanged.value, isFalse);
      expect(InnerTubeVersionManager.currentProfile.clientName, equals('ANDROID_MUSIC'));
    });

    test('PlayabilityStatus deprecation rotates profile and triggers warning only when all profiles exhausted', () {
      final profiles = InnerTubeVersionManager.allProfiles;
      for (int i = 0; i < profiles.length - 1; i++) {
        final active = InnerTubeVersionManager.currentProfile;
        final isOutdated = InnerTubeVersionManager.inspectResponseForOutdatedClient(
          statusCode: 200,
          responseBody: {
            'playabilityStatus': {
              'status': 'ERROR',
              'reason': 'This client version is no longer supported. Please update your app.',
            }
          },
          profile: active,
        );
        expect(isOutdated, isTrue);
        expect(InnerTubeVersionManager.isProfileDeprecated(active), isTrue);
        expect(InnerTubeVersionManager.isOutdatedWarningActive, isFalse);
      }

      // Final remaining profile fails -> all profiles exhausted -> warning activates
      final last = InnerTubeVersionManager.currentProfile;
      final isOutdated = InnerTubeVersionManager.inspectResponseForOutdatedClient(
        statusCode: 200,
        responseBody: {
          'playabilityStatus': {
            'status': 'ERROR',
            'reason': 'This client version is no longer supported. Please update your app.',
          }
        },
        profile: last,
      );

      expect(isOutdated, isTrue);
      expect(InnerTubeVersionManager.hasAvailableProfile, isFalse);
      expect(InnerTubeVersionManager.isOutdatedWarningActive, isTrue);
      expect(InnerTubeVersionManager.hasOutdatedWarning, isTrue);
      expect(InnerTubeVersionManager.onOutdatedStatusChanged.value, isTrue);
      expect(InnerTubeVersionManager.outdatedReason, contains('no longer supported'));
    });

    test('LOGIN_REQUIRED response does NOT trigger client version outdated alert', () {
      final isOutdated = InnerTubeVersionManager.inspectResponseForOutdatedClient(
        statusCode: 200,
        responseBody: {
          'playabilityStatus': {
            'status': 'LOGIN_REQUIRED',
          }
        },
      );

      expect(isOutdated, isFalse);
      expect(InnerTubeVersionManager.isOutdatedWarningActive, isFalse);
    });

    test('Dismiss warning clears warning flag while preserving deprecation state', () {
      for (final p in InnerTubeVersionManager.allProfiles) {
        InnerTubeVersionManager.inspectResponseForOutdatedClient(
          statusCode: 400,
          profile: p,
        );
      }
      expect(InnerTubeVersionManager.isOutdatedWarningActive, isTrue);

      InnerTubeVersionManager.dismissWarning();
      expect(InnerTubeVersionManager.isOutdatedWarningActive, isFalse);
      expect(InnerTubeVersionManager.hasAvailableProfile, isFalse);
    });

    test('Reset clears all deprecations and re-activates ANDROID_VR primary profile', () {
      for (final p in InnerTubeVersionManager.allProfiles) {
        InnerTubeVersionManager.inspectResponseForOutdatedClient(
          statusCode: 400,
          profile: p,
        );
      }
      expect(InnerTubeVersionManager.isOutdatedWarningActive, isTrue);

      InnerTubeVersionManager.reset();
      expect(InnerTubeVersionManager.isOutdatedWarningActive, isFalse);
      expect(InnerTubeVersionManager.outdatedReason, isNull);
      expect(InnerTubeVersionManager.hasAvailableProfile, isTrue);
      expect(InnerTubeVersionManager.currentProfile.clientName, equals('ANDROID_VR'));
      expect(InnerTubeVersionManager.currentProfile.clientVersion, equals('1.56.21'));
    });
  });
}
