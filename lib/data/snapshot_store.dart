import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../domain/models.dart';
import '../services/secure_storage_service.dart';
import 'snapshot_codec.dart';

class StoredLibrary {
  final LibrarySnapshot snapshot;
  final String? recoveryNotice;
  const StoredLibrary(this.snapshot, {this.recoveryNotice});
}

abstract interface class SnapshotStore {
  Future<StoredLibrary?> load();
  Future<void> save(LibrarySnapshot snapshot);
}

class MemorySnapshotStore implements SnapshotStore {
  String? contents;
  MemorySnapshotStore({this.contents});
  @override
  Future<StoredLibrary?> load() async =>
      contents == null ? null : StoredLibrary(SnapshotCodec.decode(contents!));
  @override
  Future<void> save(LibrarySnapshot snapshot) async {
    contents = SnapshotCodec.encode(snapshot);
  }
}

class SnapshotReadException implements Exception {
  const SnapshotReadException();
}

class FileSnapshotStore implements SnapshotStore {
  final Future<Directory> Function() directoryProvider;
  final bool useSecureStorage;
  Future<Directory>? _directory;
  String? _scope;
  FileSnapshotStore(
    this.directoryProvider, {
    String? initialScope,
    this.useSecureStorage = false,
  }) : _scope = _sanitizeScope(initialScope);

  factory FileSnapshotStore.android({String? initialScope}) => FileSnapshotStore(
    () async {
      final documents = await getApplicationDocumentsDirectory();
      return Directory('${documents.path}/homespace');
    },
    initialScope: initialScope,
    useSecureStorage: true,
  );

  static String? _sanitizeScope(String? scope) {
    if (scope == null) return null;
    final trimmed = scope.trim();
    if (trimmed.isEmpty || trimmed == 'local_user' || trimmed == 'member-maya') {
      return null;
    }
    return trimmed.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
  }

  static String _secureKeyForScope(String? safeScope) =>
      safeScope == null ? 'snapshot_default' : 'snapshot_user_$safeScope';

  String? get scope => _scope;

  void setScope(String? scope) {
    _scope = _sanitizeScope(scope);
  }

  Future<Directory> get directory => _directory ??= directoryProvider();

  Future<Directory> _folderForScope(String? safeScope) async {
    final base = await directory;
    if (safeScope == null) return base;
    return Directory('${base.path}/users/$safeScope');
  }

  Future<Directory> _activeFolder() => _folderForScope(_scope);

  Future<void> _deletePlaintextSnapshots(Directory folder) async {
    for (final name in [
      'library.json',
      'library.pending.json',
      'library.backup.json',
      'library.backup.pending.json',
    ]) {
      try {
        final file = File('${folder.path}/$name');
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }

  Future<void> deleteScope(String? scope) async {
    final safeScope = _sanitizeScope(scope);
    if (safeScope == null) return;
    if (useSecureStorage && SecureStorageService.isSupported) {
      await SecureStorageService.delete(_secureKeyForScope(safeScope));
    }
    try {
      final folder = await _folderForScope(safeScope);
      if (await folder.exists()) {
        await folder.delete(recursive: true);
      }
      // Also clean up any legacy root snapshot if it belonged to this userId.
      final rootFolder = await directory;
      final legacy = await _loadFromFolder(rootFolder);
      if (legacy != null &&
          _sanitizeScope(legacy.snapshot.profile.userId) == safeScope) {
        await _deletePlaintextSnapshots(rootFolder);
      }
    } catch (_) {}
  }

  Future<StoredLibrary?> _loadFromFolder(Directory folder) async {
    var invalidFileFound = false;
    for (final name in [
      'library.json',
      'library.pending.json',
      'library.backup.json',
    ]) {
      final candidate = File('${folder.path}/$name');
      if (!await candidate.exists()) continue;
      try {
        final snapshot = SnapshotCodec.decode(await candidate.readAsString());
        return StoredLibrary(
          snapshot,
          recoveryNotice: name == 'library.json'
              ? null
              : 'Recovered your saved library from a local backup.',
        );
      } on UnsupportedSnapshotVersion {
        rethrow;
      } on FormatException {
        invalidFileFound = true;
      }
    }
    if (invalidFileFound) throw const SnapshotReadException();
    return null;
  }

  @override
  Future<StoredLibrary?> load() async {
    if (useSecureStorage && SecureStorageService.isSupported) {
      final encrypted = await SecureStorageService.read(_secureKeyForScope(_scope));
      if (encrypted != null) {
        return StoredLibrary(SnapshotCodec.decode(encrypted));
      }
    }

    final folder = await _activeFolder();
    final scoped = await _loadFromFolder(folder);
    if (scoped != null) {
      if (useSecureStorage && SecureStorageService.isSupported) {
        await save(scoped.snapshot);
        await _deletePlaintextSnapshots(folder);
      }
      return scoped;
    }

    // Seamless upgrade: if a scoped user store does not exist yet, migrate the
    // legacy root snapshot only when it belongs to the exact same userId.
    if (_scope != null) {
      final rootFolder = await directory;
      final legacy = await _loadFromFolder(rootFolder);
      if (legacy != null &&
          _sanitizeScope(legacy.snapshot.profile.userId) == _scope) {
        await save(legacy.snapshot);
        if (useSecureStorage && SecureStorageService.isSupported) {
          await _deletePlaintextSnapshots(rootFolder);
        }
        return legacy;
      }
    }
    return null;
  }

  @override
  Future<void> save(LibrarySnapshot snapshot) async {
    SnapshotCodec.validate(snapshot);
    final encoded = SnapshotCodec.encode(snapshot);
    if (useSecureStorage && SecureStorageService.isSupported) {
      final ok = await SecureStorageService.write(
        _secureKeyForScope(_scope),
        encoded,
      );
      if (ok) {
        await _deletePlaintextSnapshots(await _activeFolder());
        return;
      }
    }

    final folder = await _activeFolder();
    await folder.create(recursive: true);
    final primary = File('${folder.path}/library.json');
    final pending = File('${folder.path}/library.pending.json');
    if (await primary.exists()) {
      try {
        SnapshotCodec.decode(await primary.readAsString());
      } on UnsupportedSnapshotVersion {
        rethrow;
      } on FormatException {
        // Preserve damaged bytes; do not replace the known-good backup with them.
        await primary.copy(
          '${folder.path}/library.corrupt-${DateTime.now().microsecondsSinceEpoch}.json',
        );
      }
    }
    await pending.writeAsString(encoded, flush: true);
    if (await primary.exists()) {
      var validPrimary = true;
      try {
        SnapshotCodec.decode(await primary.readAsString());
      } on FormatException {
        validPrimary = false;
      }
      if (validPrimary) {
        final backupPending = await primary.copy(
          '${folder.path}/library.backup.pending.json',
        );
        await backupPending.rename('${folder.path}/library.backup.json');
      }
    }
    // Android rename replaces the primary atomically. A valid pending/backup
    // also permits recovery if the process stops between filesystem steps.
    await pending.rename(primary.path);
  }
}
