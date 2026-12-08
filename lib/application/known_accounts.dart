import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import '../domain/models.dart';
import '../services/secure_storage_service.dart';

class KnownAccount {
  final String userId;
  final String email;
  final String name;
  final AvatarTone avatarTone;
  final bool isAdmin;
  final bool isLocalOnly;

  const KnownAccount({
    required this.userId,
    required this.email,
    required this.name,
    required this.avatarTone,
    this.isAdmin = false,
    this.isLocalOnly = false,
  });

  Map<String, dynamic> toJson() => {
    'userId': userId,
    'email': email,
    'name': name,
    'avatarTone': avatarTone.name,
    'isAdmin': isAdmin,
    'isLocalOnly': isLocalOnly,
  };

  factory KnownAccount.fromJson(Map<String, dynamic> json) {
    final toneName = json['avatarTone'] as String? ?? 'orange';
    return KnownAccount(
      userId: json['userId'] as String? ?? '',
      email: json['email'] as String? ?? '',
      name: json['name'] as String? ?? '',
      avatarTone: AvatarTone.values.asNameMap()[toneName] ?? AvatarTone.orange,
      isAdmin: json['isAdmin'] == true,
      isLocalOnly: json['isLocalOnly'] == true,
    );
  }
}

/// Tracks accounts that have signed in on this device so switching emails
/// keeps each account's local identity isolated.
class KnownAccountsStore {
  static const String _secureKey = 'known_accounts_v1';

  @visibleForTesting
  static Directory? customDirectory;

  static final Map<String, KnownAccount> _memoryFallback = {};

  static bool get _useSecureStorage =>
      customDirectory == null &&
      !_skipDiskInWidgetTest &&
      SecureStorageService.isSupported;

  static String normalizeEmail(String email) => email.trim().toLowerCase();

  /// Deterministic, filesystem-safe local ID for an email address.
  static String localUserIdForEmail(String email) {
    final normalized = normalizeEmail(email);
    var hash = 0xcbf29ce484222325;
    for (final unit in normalized.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x100000001b3) & 0x7fffffffffffffff;
    }
    return 'local_${hash.toRadixString(16)}';
  }

  static bool get _skipDiskInWidgetTest =>
      customDirectory == null &&
      (const bool.fromEnvironment('FLUTTER_TEST') ||
          WidgetsBinding.instance.runtimeType.toString().contains('Test'));

  static Future<File?> _file() async {
    if (_skipDiskInWidgetTest) return null;
    try {
      final dir = customDirectory ??
          Directory('${(await getApplicationDocumentsDirectory()).path}/homespace');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return File('${dir.path}/known_accounts.json');
    } catch (_) {
      return null;
    }
  }

  static void _mergeDecodedAccounts(
    String raw,
    Map<String, KnownAccount> target,
  ) {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) {
      decoded.forEach((key, value) {
        if (value is Map<String, dynamic>) {
          final acc = KnownAccount.fromJson(value);
          // Reject tampered records claiming local-only ownership for a server userId.
          if (acc.userId.isEmpty) return;
          if (acc.isLocalOnly && !acc.userId.startsWith('local_')) return;
          target[normalizeEmail(key)] = acc;
        }
      });
    }
  }

  static Future<Map<String, KnownAccount>> _loadAll() async {
    final result = <String, KnownAccount>{..._memoryFallback};
    if (_useSecureStorage) {
      try {
        final secureRaw = await SecureStorageService.read(_secureKey);
        if (secureRaw != null) {
          _mergeDecodedAccounts(secureRaw, result);
          return result;
        }
        // Migrate legacy plaintext known_accounts.json and remove it.
        final legacyFile = await _file();
        if (legacyFile != null && await legacyFile.exists()) {
          _mergeDecodedAccounts(await legacyFile.readAsString(), result);
          final encoded = <String, dynamic>{
            for (final entry in result.entries) entry.key: entry.value.toJson(),
          };
          await SecureStorageService.write(_secureKey, jsonEncode(encoded));
          try {
            await legacyFile.delete();
          } catch (_) {}
          return result;
        }
      } catch (_) {}
      return result;
    }

    final file = await _file();
    if (file == null || !await file.exists()) return result;
    try {
      _mergeDecodedAccounts(await file.readAsString(), result);
    } catch (_) {}
    return result;
  }

  static Future<KnownAccount?> findByEmail(String email) async {
    final key = normalizeEmail(email);
    if (key.isEmpty) return null;
    final all = await _loadAll();
    return all[key];
  }

  static Future<void> recordAccount(KnownAccount account) async {
    final key = normalizeEmail(account.email);
    if (key.isEmpty || account.userId.isEmpty) return;
    if (account.isLocalOnly && !account.userId.startsWith('local_')) return;
    _memoryFallback[key] = account;
    final all = await _loadAll();
    all[key] = account;
    final encoded = jsonEncode(<String, dynamic>{
      for (final entry in all.entries) entry.key: entry.value.toJson(),
    });
    if (_useSecureStorage) {
      await SecureStorageService.write(_secureKey, encoded);
      return;
    }
    final file = await _file();
    if (file == null) return;
    try {
      await file.writeAsString(encoded, flush: true);
    } catch (_) {}
  }

  @visibleForTesting
  static void clearMemoryForTest() {
    _memoryFallback.clear();
  }
}
