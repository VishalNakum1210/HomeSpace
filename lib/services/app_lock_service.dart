import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';

import '../widgets/app_lock_overlay.dart';

class DeviceLockCapabilities {
  final bool isDeviceSupported;
  final bool hasBiometrics;
  final bool hasFingerprint;

  const DeviceLockCapabilities({
    required this.isDeviceSupported,
    required this.hasBiometrics,
    required this.hasFingerprint,
  });

  bool get canAuthenticate => isDeviceSupported || hasBiometrics;
}

class DeviceLockAuthResult {
  final bool success;
  final bool canceled;
  final String? errorMessage;

  const DeviceLockAuthResult({
    required this.success,
    this.canceled = false,
    this.errorMessage,
  });
}

class AppLockService {
  static final LocalAuthentication _auth = LocalAuthentication();

  @visibleForTesting
  static Future<DeviceLockCapabilities> Function()? debugMockCapabilities;

  @visibleForTesting
  static Future<DeviceLockAuthResult> Function(String reason)? debugMockAuthenticate;

  static Future<DeviceLockCapabilities> getCapabilities() async {
    if (debugMockCapabilities != null) {
      return await debugMockCapabilities!();
    }
    try {
      final supported = await _auth.isDeviceSupported();
      final canCheckBiometrics = await _auth.canCheckBiometrics;
      final enrolled = canCheckBiometrics
          ? await _auth.getAvailableBiometrics()
          : const <BiometricType>[];
      final hasBio = canCheckBiometrics && enrolled.isNotEmpty;
      final hasFingerprint = enrolled.contains(BiometricType.fingerprint) ||
          enrolled.contains(BiometricType.strong);
      return DeviceLockCapabilities(
        isDeviceSupported: supported,
        hasBiometrics: hasBio,
        hasFingerprint: hasFingerprint,
      );
    } catch (_) {
      return const DeviceLockCapabilities(
        isDeviceSupported: false,
        hasBiometrics: false,
        hasFingerprint: false,
      );
    }
  }

  /// Authenticates using device biometrics (fingerprint/face) or device screen lock
  /// (PIN, pattern, or password) when biometrics are unavailable or chosen as fallback.
  static Future<DeviceLockAuthResult> authenticate({
    required String reason,
  }) async {
    if (debugMockAuthenticate != null) {
      return await debugMockAuthenticate!(reason);
    }
    return AppLockOverlay.runWithoutLock(() async {
      try {
        final ok = await _auth.authenticate(
          localizedReason: reason,
          biometricOnly: false,
          persistAcrossBackgrounding: true,
        );
        return DeviceLockAuthResult(
          success: ok,
          canceled: !ok,
          errorMessage: ok ? null : 'Authentication was not completed.',
        );
      } on LocalAuthException catch (e) {
        switch (e.code) {
          case LocalAuthExceptionCode.userCanceled:
          case LocalAuthExceptionCode.systemCanceled:
          case LocalAuthExceptionCode.timeout:
            return const DeviceLockAuthResult(
              success: false,
              canceled: true,
            );
          case LocalAuthExceptionCode.noCredentialsSet:
            return const DeviceLockAuthResult(
              success: false,
              errorMessage:
                  'Set a screen lock (PIN, pattern, password, or fingerprint) in your device settings first.',
            );
          case LocalAuthExceptionCode.temporaryLockout:
          case LocalAuthExceptionCode.biometricLockout:
            return const DeviceLockAuthResult(
              success: false,
              errorMessage: 'Too many attempts. Unlock with your device screen lock or wait a moment.',
            );
          case LocalAuthExceptionCode.authInProgress:
            return const DeviceLockAuthResult(success: false, canceled: true);
          default:
            return DeviceLockAuthResult(
              success: false,
              errorMessage: e.description ?? 'Could not verify your identity.',
            );
        }
      } on PlatformException catch (e) {
        return DeviceLockAuthResult(
          success: false,
          errorMessage: e.message ?? 'Device authentication unavailable.',
        );
      } catch (_) {
        return const DeviceLockAuthResult(
          success: false,
          errorMessage: 'Device authentication unavailable.',
        );
      }
    });
  }
}
