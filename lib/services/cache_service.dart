import 'dart:async';
import 'dart:io';
import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';

class _CacheEntry {
  final File file;
  final int size;
  final DateTime modified;
  final int priority; // Lower value is evicted first.

  const _CacheEntry({
    required this.file,
    required this.size,
    required this.modified,
    required this.priority,
  });
}

class CacheService {
  /// Test hook to isolate cache operations during unit tests.
  static Directory? customCacheDir;

  static const String cacheSubdirName = 'homespace_cache';
  static const String shareTempSubdirName = 'share_tmp';

  /// Hard disk cache limit (400 MB) and target size after LRU eviction (320 MB).
  static const int maxCacheBytes = 400 * 1024 * 1024;
  static const int targetCacheBytes = 320 * 1024 * 1024;

  static Future<int>? _inFlightTrim;
  static DateTime? _lastTrimAt;

  static bool _isKnownTempArtifactName(String name) {
    final lower = name.toLowerCase();
    return lower.startsWith('vid_thumb_') ||
        lower.startsWith('thumb_') ||
        lower.startsWith('preview_') ||
        lower.startsWith('video_') ||
        lower.startsWith('dl_') ||
        lower.startsWith('share_') ||
        lower.startsWith('image_picker') ||
        lower.startsWith('scaled_') ||
        lower.endsWith('.part');
  }

  static bool _isTransientName(String name) {
    final lower = name.toLowerCase();
    return lower.startsWith('dl_') ||
        lower.startsWith('share_') ||
        lower.startsWith('image_picker') ||
        lower.startsWith('scaled_') ||
        lower.endsWith('.part');
  }

  static int _evictionPriority(String path, String name) {
    final lower = name.toLowerCase();
    final lowerPath = path.toLowerCase();
    if (lowerPath.contains('${Platform.pathSeparator}$shareTempSubdirName${Platform.pathSeparator}') ||
        lowerPath.contains('/$shareTempSubdirName/') ||
        lowerPath.contains('${Platform.pathSeparator}file_picker${Platform.pathSeparator}') ||
        lowerPath.contains('/file_picker/') ||
        lowerPath.contains('${Platform.pathSeparator}image_picker${Platform.pathSeparator}') ||
        lowerPath.contains('/image_picker/') ||
        lowerPath.contains('${Platform.pathSeparator}exo${Platform.pathSeparator}') ||
        lowerPath.contains('/exo/') ||
        lowerPath.contains('${Platform.pathSeparator}video_thumbnail${Platform.pathSeparator}') ||
        lowerPath.contains('/video_thumbnail/') ||
        lower.startsWith('share_') ||
        lower.startsWith('dl_') ||
        lower.startsWith('image_picker') ||
        lower.startsWith('scaled_') ||
        lower.endsWith('.part')) {
      return 0;
    }
    if (lower.startsWith('video_') || lower.startsWith('preview_')) {
      return 1;
    }
    return 2;
  }

  static Future<List<Directory>> _baseTempDirectories() async {
    if (customCacheDir != null) return const [];
    final dirs = <Directory>[];
    final seenPaths = <String>{};

    Future<void> addDir(Directory d) async {
      var key = d.path;
      try {
        if (await d.exists()) {
          key = await d.resolveSymbolicLinks();
        }
      } catch (_) {}
      if (seenPaths.add(key)) {
        dirs.add(d);
      }
    }

    try {
      await addDir(await getTemporaryDirectory());
    } catch (_) {}
    try {
      await addDir(await getApplicationCacheDirectory());
    } catch (_) {}
    return dirs;
  }

  static Future<List<Directory>> _cacheDirectories() async {
    if (customCacheDir != null) {
      return [customCacheDir!];
    }
    final bases = await _baseTempDirectories();
    return [for (final d in bases) Directory('${d.path}/$cacheSubdirName')];
  }

  /// Returns and creates the isolated HomeSpace disk cache directory.
  static Future<Directory> getManagedCacheDirectory() async {
    if (customCacheDir != null) {
      if (!await customCacheDir!.exists()) {
        await customCacheDir!.create(recursive: true);
      }
      return customCacheDir!;
    }
    final base = await getTemporaryDirectory();
    final dir = Directory('${base.path}/$cacheSubdirName');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Returns and creates a dedicated temp folder for share-sheet downloads.
  static Future<Directory> getShareTempDirectory() async {
    final managed = await getManagedCacheDirectory();
    final dir = Directory('${managed.path}/$shareTempSubdirName');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Removes old share-sheet temporary files so large shared videos do not accumulate.
  static Future<int> cleanupShareTemp({Duration? olderThan}) async {
    var reclaimed = 0;
    try {
      final managed = await getManagedCacheDirectory();
      final shareDir = Directory('${managed.path}/$shareTempSubdirName');
      if (!await shareDir.exists()) return 0;
      final now = DateTime.now();
      await for (final entity in shareDir.list(recursive: true, followLinks: false)) {
        if (entity is File) {
          try {
            final stat = await entity.stat();
            if (olderThan == null || now.difference(stat.modified) >= olderThan) {
              reclaimed += stat.size;
              await entity.delete();
            }
          } catch (_) {}
        }
      }
    } catch (_) {}
    return reclaimed;
  }

  static Future<List<_CacheEntry>> _collectEntries() async {
    final entries = <_CacheEntry>[];
    final seenPaths = <String>{};

    Future<void> addFile(File file) async {
      var key = file.path;
      try {
        key = await file.resolveSymbolicLinks();
      } catch (_) {}
      if (!seenPaths.add(key)) return;
      try {
        final stat = await file.stat();
        final name = file.uri.pathSegments.isNotEmpty
            ? file.uri.pathSegments.last
            : '';
        entries.add(
          _CacheEntry(
            file: file,
            size: stat.size,
            modified: stat.modified,
            priority: _evictionPriority(file.path, name),
          ),
        );
      } catch (_) {}
    }

    final managedDirs = await _cacheDirectories();
    for (final dir in managedDirs) {
      try {
        if (!await dir.exists()) continue;
        await for (final entity in dir.list(recursive: true, followLinks: false)) {
          if (entity is File) {
            await addFile(entity);
          }
        }
      } catch (_) {}
    }

    final baseDirs = await _baseTempDirectories();
    const transientSubdirs = {
      'file_picker',
      'image_picker',
      'exo',
      'video_thumbnail',
    };
    for (final dir in baseDirs) {
      try {
        if (!await dir.exists()) continue;
        await for (final entity in dir.list(recursive: false, followLinks: false)) {
          if (entity is File) {
            final name = entity.uri.pathSegments.isNotEmpty
                ? entity.uri.pathSegments.last
                : '';
            if (_isKnownTempArtifactName(name)) {
              await addFile(entity);
            }
          } else if (entity is Directory) {
            final dirName = entity.uri.pathSegments
                .where((s) => s.isNotEmpty)
                .lastOrNull
                ?.toLowerCase();
            if (dirName != null && transientSubdirs.contains(dirName)) {
              await for (final sub in entity.list(recursive: true, followLinks: false)) {
                if (sub is File) {
                  await addFile(sub);
                }
              }
            }
          }
        }
      } catch (_) {}
    }

    return entries;
  }

  /// Calculate total size in bytes of HomeSpace disk cache without blocking UI isolate.
  static Future<int> getCacheSizeBytes() async {
    final entries = await _collectEntries();
    var totalBytes = 0;
    for (final entry in entries) {
      totalBytes += entry.size;
    }
    return totalBytes;
  }

  /// Evicts oldest cached items using LRU priority so disk cache never exceeds [maxBytes] (400 MB).
  static Future<int> enforceCacheLimit({
    int maxBytes = maxCacheBytes,
    int? targetBytes,
    Duration transientMaxAge = const Duration(hours: 1),
  }) {
    if (_inFlightTrim != null) return _inFlightTrim!;
    final future = _performEnforceCacheLimit(
      maxBytes: maxBytes,
      targetBytes: targetBytes,
      transientMaxAge: transientMaxAge,
    ).whenComplete(() {
      _inFlightTrim = null;
      _lastTrimAt = DateTime.now();
    });
    _inFlightTrim = future;
    return future;
  }

  static Future<int> enforceCacheLimitThrottled({
    Duration minInterval = const Duration(seconds: 20),
    int maxBytes = maxCacheBytes,
  }) async {
    final last = _lastTrimAt;
    if (last != null && DateTime.now().difference(last) < minInterval) {
      return 0;
    }
    return enforceCacheLimit(maxBytes: maxBytes);
  }

  static Future<int> _performEnforceCacheLimit({
    required int maxBytes,
    int? targetBytes,
    required Duration transientMaxAge,
  }) async {
    var reclaimed = 0;
    final now = DateTime.now();
    final entries = await _collectEntries();
    final remaining = <_CacheEntry>[];

    // 1. Reclaim expired transient files first (share temp, incomplete .part, old picker copies).
    for (final entry in entries) {
      final name = entry.file.uri.pathSegments.isNotEmpty
          ? entry.file.uri.pathSegments.last
          : '';
      final lowerPath = entry.file.path.toLowerCase();
      final isShareDir = lowerPath.contains('/$shareTempSubdirName/') ||
          lowerPath.contains('${Platform.pathSeparator}$shareTempSubdirName${Platform.pathSeparator}') ||
          lowerPath.contains('/file_picker/') ||
          lowerPath.contains('${Platform.pathSeparator}file_picker${Platform.pathSeparator}') ||
          lowerPath.contains('/image_picker/') ||
          lowerPath.contains('${Platform.pathSeparator}image_picker${Platform.pathSeparator}') ||
          lowerPath.contains('/exo/') ||
          lowerPath.contains('${Platform.pathSeparator}exo${Platform.pathSeparator}') ||
          lowerPath.contains('/video_thumbnail/') ||
          lowerPath.contains('${Platform.pathSeparator}video_thumbnail${Platform.pathSeparator}');
      final isExpiredTransient = (isShareDir || _isTransientName(name)) &&
          now.difference(entry.modified) >= transientMaxAge;
      if (isExpiredTransient) {
        try {
          await entry.file.delete();
          reclaimed += entry.size;
          continue;
        } catch (_) {}
      }
      remaining.add(entry);
    }

    var totalBytes = 0;
    for (final entry in remaining) {
      totalBytes += entry.size;
    }

    if (totalBytes <= maxBytes) {
      return reclaimed;
    }

    final effectiveTarget = (targetBytes ??
            (maxBytes == maxCacheBytes
                ? targetCacheBytes
                : (maxBytes * 0.8).round()))
        .clamp(0, maxBytes);

    remaining.sort((a, b) {
      final prio = a.priority.compareTo(b.priority);
      if (prio != 0) return prio;
      return a.modified.compareTo(b.modified);
    });

    for (final entry in remaining) {
      if (totalBytes <= effectiveTarget) break;
      try {
        await entry.file.delete();
        totalBytes -= entry.size;
        reclaimed += entry.size;
      } catch (_) {}
    }

    return reclaimed;
  }

  /// Purges in-memory image caches and HomeSpace managed disk cache.
  static Future<int> clearCache() async {
    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {}

    var reclaimed = 0;
    final entries = await _collectEntries();
    for (final entry in entries) {
      try {
        await entry.file.delete();
        reclaimed += entry.size;
      } catch (_) {}
    }

    final dirs = await _cacheDirectories();
    for (final dir in dirs) {
      try {
        if (await dir.exists()) {
          await for (final entity in dir.list(followLinks: false)) {
            try {
              await entity.delete(recursive: true);
            } catch (_) {}
          }
        }
      } catch (_) {}
    }

    _lastTrimAt = DateTime.now();
    return reclaimed;
  }

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}
