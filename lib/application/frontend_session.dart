import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../data/homespace_api_client.dart';
import '../domain/models.dart';
import '../services/secure_storage_service.dart';
import 'auto_backup_service.dart';

abstract interface class SessionStore {
  Future<Map<String, dynamic>?> loadSession();
  Future<void> saveSession(Map<String, dynamic> data);
  Future<void> clearSession();
}

class MemorySessionStore implements SessionStore {
  Map<String, dynamic>? data;
  MemorySessionStore([this.data]);

  @override
  Future<Map<String, dynamic>?> loadSession() async => data;

  @override
  Future<void> saveSession(Map<String, dynamic> data) async {
    this.data = Map<String, dynamic>.from(data);
  }

  @override
  Future<void> clearSession() async {
    data = null;
  }
}

class FileSessionStore implements SessionStore {
  static const String _secureKey = 'session_v1';
  final Future<Directory> Function() directoryProvider;
  final bool useSecureStorage;
  Future<Directory>? _directory;

  FileSessionStore(this.directoryProvider, {this.useSecureStorage = false});

  factory FileSessionStore.android() => FileSessionStore(
    () async {
      final documents = await getApplicationDocumentsDirectory();
      return Directory('${documents.path}/homespace');
    },
    useSecureStorage: true,
  );

  Future<File> _file() async {
    final dir = await (_directory ??= directoryProvider());
    await dir.create(recursive: true);
    return File('${dir.path}/session.json');
  }

  Map<String, dynamic>? _decodeJson(String raw) {
    if (raw.trim().isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
    return null;
  }

  @override
  Future<Map<String, dynamic>?> loadSession() async {
    try {
      if (useSecureStorage && SecureStorageService.isSupported) {
        final encrypted = await SecureStorageService.read(_secureKey);
        if (encrypted != null) {
          return _decodeJson(encrypted);
        }
        // Migrate legacy plaintext session.json into Keystore storage and delete plaintext.
        final file = await _file();
        if (await file.exists()) {
          final raw = await file.readAsString();
          final decoded = _decodeJson(raw);
          if (decoded != null) {
            await SecureStorageService.write(_secureKey, jsonEncode(decoded));
            try {
              await file.delete();
            } catch (_) {}
            return decoded;
          }
        }
        return null;
      }

      final file = await _file();
      if (!await file.exists()) return null;
      return _decodeJson(await file.readAsString());
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> saveSession(Map<String, dynamic> data) async {
    try {
      final encoded = jsonEncode(data);
      if (useSecureStorage && SecureStorageService.isSupported) {
        final ok = await SecureStorageService.write(_secureKey, encoded);
        if (ok) {
          try {
            final file = await _file();
            if (await file.exists()) await file.delete();
          } catch (_) {}
          return;
        }
      }
      final file = await _file();
      await file.writeAsString(encoded, flush: true);
    } catch (_) {}
  }

  @override
  Future<void> clearSession() async {
    try {
      if (useSecureStorage && SecureStorageService.isSupported) {
        await SecureStorageService.delete(_secureKey);
      }
      final file = await _file();
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }
}

class FrontendSession extends ChangeNotifier {
  final SessionStore? _store;
  Future<void> Function()? onRemoteLogout;
  Future<void> Function()? onLogout;
  bool _open = false;
  Uri? _serverUri;
  String? _authToken;
  String? _userId;
  String? _userEmail;
  String? _userName;
  AvatarTone? _avatarTone;
  bool _isAdmin = false;
  bool _initialized = false;

  FrontendSession({
    Uri? serverUri,
    SessionStore? store,
    this.onRemoteLogout,
    this.onLogout,
    // ignore: prefer_initializing_formals
  })  : _serverUri = serverUri,
        // ignore: prefer_initializing_formals
        _store = store;

  bool get isOpen => _open;
  bool get isAuthenticated => _authToken != null && _authToken!.isNotEmpty;
  bool get isInitialized => _initialized;
  Uri? get serverUri => _serverUri;
  String? get authToken => _authToken;
  String? get userId => _userId;
  String? get userEmail => _userEmail;
  String? get userName => _userName;
  AvatarTone? get avatarTone => _avatarTone;
  bool get isAdmin => _isAdmin;

  Future<bool> restoreSession() async {
    if (_store == null) {
      _initialized = true;
      return false;
    }
    final data = await _store.loadSession();
    final uriStr = data?['serverUri'] as String?;
    if (uriStr != null && uriStr.isNotEmpty) {
      _serverUri = Uri.tryParse(uriStr) ?? _serverUri;
    }
    if (data != null &&
        data['token'] is String &&
        (data['token'] as String).isNotEmpty) {
      final token = data['token'] as String;
      final userId = data['userId'] as String?;
      final email = data['email'] as String?;
      final name = data['name'] as String?;
      final toneStr = data['avatarTone'] as String?;

      _authToken = token;
      _userId = userId;
      _userEmail = email;
      _userName = name;
      _isAdmin = data['isAdmin'] == true;
      if (toneStr != null) {
        _avatarTone = AvatarTone.values.asNameMap()[toneStr];
      }
      _open = true;
      _initialized = true;
      notifyListeners();
      return true;
    }
    _initialized = true;
    return false;
  }

  void enterPreview() {
    _open = true;
    notifyListeners();
  }

  Future<void> setAuthenticated({
    required Uri serverUri,
    required String token,
    required String userId,
    required String email,
    String? name,
    AvatarTone? avatarTone,
    bool isAdmin = false,
  }) async {
    _serverUri = serverUri;
    _authToken = token;
    _userId = userId;
    _userEmail = email;
    _userName = name;
    _avatarTone = avatarTone;
    _isAdmin = isAdmin;
    _open = true;
    notifyListeners();

    if (_store != null) {
      await _store.saveSession({
        'serverUri': serverUri.toString(),
        'token': token,
        'userId': userId,
        'email': email,
        'isAdmin': isAdmin,
        // ignore: use_null_aware_elements
        if (name != null) 'name': name,
        // ignore: use_null_aware_elements
        if (avatarTone != null) 'avatarTone': avatarTone.name,
        'updatedAt': DateTime.now().toIso8601String(),
      });
    }

    unawaited(
      AutoBackupService.syncConfigToNative(
        serverUri: serverUri.toString(),
        token: token,
        userId: userId,
      ).catchError((_) {}),
    );
  }

  Future<void> syncVerifiedUser({
    required String userId,
    required String email,
    required String name,
    required AvatarTone avatarTone,
    required bool isAdmin,
  }) async {
    if (_userId != userId) return;
    final changed = _userEmail != email ||
        _userName != name ||
        _avatarTone != avatarTone ||
        _isAdmin != isAdmin;
    if (!changed) return;
    _userEmail = email;
    _userName = name;
    _avatarTone = avatarTone;
    _isAdmin = isAdmin;
    notifyListeners();
    if (_store != null && _serverUri != null && _authToken != null) {
      await _store.saveSession({
        'serverUri': _serverUri.toString(),
        'token': _authToken,
        'userId': _userId,
        'email': _userEmail,
        'isAdmin': _isAdmin,
        // ignore: use_null_aware_elements
        if (_userName != null) 'name': _userName,
        // ignore: use_null_aware_elements
        if (_avatarTone != null) 'avatarTone': _avatarTone!.name,
        'updatedAt': DateTime.now().toIso8601String(),
      });
    }
  }

  Future<void> updateServerUri(Uri? uri) async {
    _serverUri = uri;
    notifyListeners();
    if (_store != null) {
      await _store.saveSession({
        if (uri != null) 'serverUri': uri.toString(),
        if (_authToken != null) 'token': _authToken,
        if (_userId != null) 'userId': _userId,
        if (_userEmail != null) 'email': _userEmail,
        if (_authToken != null) 'isAdmin': _isAdmin,
        // ignore: use_null_aware_elements
        if (_userName != null) 'name': _userName,
        // ignore: use_null_aware_elements
        if (_avatarTone != null) 'avatarTone': _avatarTone?.name,
        'updatedAt': DateTime.now().toIso8601String(),
      });
    }

    unawaited(
      AutoBackupService.syncConfigToNative(
        serverUri: uri?.toString(),
        token: _authToken,
      ).catchError((_) {}),
    );
  }

  Future<void> logout() async {
    final oldToken = _authToken;
    final oldUri = _serverUri;
    final wasRemote = oldToken != null &&
        oldToken.isNotEmpty &&
        !oldToken.startsWith('local_') &&
        oldUri != null &&
        oldUri.hasAuthority;

    if (onLogout != null) {
      try {
        await onLogout!();
      } catch (_) {}
    } else if (wasRemote && onRemoteLogout != null) {
      try {
        await onRemoteLogout!();
      } catch (_) {}
    }

    _open = false;
    _authToken = null;
    _userId = null;
    _userEmail = null;
    _userName = null;
    _avatarTone = null;
    _isAdmin = false;
    notifyListeners();

    if (wasRemote) {
      unawaited(() async {
        final client = HomeSpaceApiClient();
        try {
          await client.logout(baseUri: oldUri, token: oldToken);
        } catch (_) {
        } finally {
          client.close();
        }
      }());
    }

    if (_store != null) {
      await _store.clearSession();
    }

    unawaited(
      AutoBackupService.syncConfigToNative(
        serverUri: '',
        token: '',
        userId: '',
      ).catchError((_) {}),
    );
  }
}

class FrontendSessionScope extends InheritedNotifier<FrontendSession> {
  const FrontendSessionScope({
    super.key,
    required FrontendSession? session,
    required super.child,
  }) : super(notifier: session);

  static FrontendSession? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<FrontendSessionScope>()
      ?.notifier;
}
