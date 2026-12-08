import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Encrypted, tamper-evident storage backed by Android Keystore (AES-256-GCM).
class SecureStorageService {
  static const _channel = MethodChannel('com.homespace.homespace/secure_storage');

  /// Test hook: when non-null, bypasses the platform channel in unit/widget tests.
  @visibleForTesting
  static Map<String, String>? debugMemoryStore;

  static bool get isSupported =>
      debugMemoryStore != null || (!kIsWeb && Platform.isAndroid);

  static String _sanitizeKey(String key) =>
      key.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');

  static Future<String?> read(String key) async {
    final safeKey = _sanitizeKey(key);
    if (debugMemoryStore != null) {
      return debugMemoryStore![safeKey];
    }
    if (!isSupported) return null;
    try {
      return await _channel.invokeMethod<String>('readSecure', {'key': safeKey});
    } catch (_) {
      return null;
    }
  }

  static Future<bool> write(String key, String value) async {
    final safeKey = _sanitizeKey(key);
    if (debugMemoryStore != null) {
      debugMemoryStore![safeKey] = value;
      return true;
    }
    if (!isSupported) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('writeSecure', {
        'key': safeKey,
        'value': value,
      });
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> delete(String key) async {
    final safeKey = _sanitizeKey(key);
    if (debugMemoryStore != null) {
      debugMemoryStore!.remove(safeKey);
      return;
    }
    if (!isSupported) return;
    try {
      await _channel.invokeMethod<bool>('deleteSecure', {'key': safeKey});
    } catch (_) {}
  }
}
