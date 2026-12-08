import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../widgets/app_lock_overlay.dart';

class DeviceMediaService {
  static const _mediaChannel = MethodChannel('com.homespace.homespace/media_saver');
  static const _permissionChannel = MethodChannel('com.homespace.homespace/permissions');
  static const _observerChannel = EventChannel('com.homespace.homespace/media_observer');
  static const _backupChannel = MethodChannel('com.homespace.homespace/backup');

  @visibleForTesting
  static bool debugOverrideIsAndroid = false;

  @visibleForTesting
  static Stream<void>? mockMediaChangedStream;

  @visibleForTesting
  static bool? mockIsWifiConnected;

  @visibleForTesting
  static bool? mockIsDeviceCharging;

  @visibleForTesting
  static bool? mockDeleteDeviceFileResult;

  /// Stream of real-time notifications when a new photo or video is created on the device.
  static Stream<void> get onMediaChanged {
    if (mockMediaChangedStream != null) return mockMediaChangedStream!;
    if (kIsWeb || !Platform.isAndroid) {
      return const Stream.empty();
    }
    try {
      return _observerChannel
          .receiveBroadcastStream()
          .handleError((_) {})
          .map((_) {});
    } catch (_) {
      return const Stream.empty();
    }
  }

  /// Saves photo or video file or bytes directly into the public Android MediaStore (Pictures/HomeSpace or Movies/HomeSpace),
  /// or Downloads folder on Desktop.
  static Future<String?> saveMediaToDevice({
    List<int>? bytes,
    String? filePath,
    required String fileName,
    required String mimeType,
  }) async {
    if (kIsWeb) return null;

    if (Platform.isAndroid || debugOverrideIsAndroid) {
      try {
        final args = <String, dynamic>{
          'fileName': fileName,
          'mimeType': mimeType,
        };
        if (filePath != null && filePath.isNotEmpty) {
          args['filePath'] = filePath;
        } else if (bytes != null) {
          args['bytes'] = Uint8List.fromList(bytes);
        } else {
          return null;
        }
        final result = await _mediaChannel.invokeMethod<String>('saveMedia', args);
        return result;
      } catch (e) {
        debugPrint('DeviceMediaService: saveMedia error $e');
      }
    }

    // Fallback for desktop / other platforms
    try {
      final dir = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/$fileName');
      if (filePath != null && File(filePath).existsSync()) {
        await File(filePath).copy(file.path);
      } else if (bytes != null) {
        await file.writeAsBytes(bytes);
      }
      return file.path;
    } catch (_) {
      return null;
    }
  }

  /// Shares a local photo or video via the Android system Share sheet.
  static Future<bool> shareMedia({
    required String filePath,
    String? mimeType,
  }) async {
    if (kIsWeb) return false;
    if (Platform.isAndroid || debugOverrideIsAndroid) {
      try {
        return await AppLockOverlay.runWithoutLock(() async {
          final result = await _mediaChannel.invokeMethod<bool>('shareMedia', {
            'filePath': filePath,
            'mimeType': mimeType ?? 'image/*',
          });
          return result == true;
        });
      } catch (e) {
        debugPrint('DeviceMediaService: shareMedia error $e');
      }
    }
    return false;
  }

  /// Shares multiple local photos or videos via the Android system Share sheet.
  static Future<bool> shareMultipleMedia({
    required List<String> filePaths,
    String mimeType = '*/*',
  }) async {
    if (kIsWeb || filePaths.isEmpty) return false;
    if (filePaths.length == 1) {
      return shareMedia(filePath: filePaths.first, mimeType: mimeType);
    }
    if (Platform.isAndroid || debugOverrideIsAndroid) {
      try {
        return await AppLockOverlay.runWithoutLock(() async {
          final result = await _mediaChannel.invokeMethod<bool>('shareMultipleMedia', {
            'filePaths': filePaths,
            'mimeType': mimeType,
          });
          return result == true;
        });
      } catch (e) {
        debugPrint('DeviceMediaService: shareMultipleMedia error $e');
      }
    }
    return false;
  }

  static final Map<String, String> _thumbnailMemoryCache = {};
  static const int _maxThumbCacheEntries = 300;

  /// Clears in-memory thumbnail cache (e.g. when media is deleted from device).
  static void clearLocalMediaCache() {
    _thumbnailMemoryCache.clear();
  }

  /// Generates or fetches a cached JPEG thumbnail for a local video file using native Android hardware extraction.
  static Future<String?> getVideoThumbnail(String videoPath, {String? fileName}) async {
    if (kIsWeb) return null;
    final cacheKey = '$videoPath|$fileName';
    if (_thumbnailMemoryCache.containsKey(cacheKey)) {
      final cachedPath = _thumbnailMemoryCache[cacheKey]!;
      if (File(cachedPath).existsSync()) return cachedPath;
      _thumbnailMemoryCache.remove(cacheKey);
    }

    if (Platform.isAndroid || debugOverrideIsAndroid) {
      try {
        final result = await _mediaChannel.invokeMethod<String>('getVideoThumbnail', {
          'filePath': videoPath,
          'fileName': fileName,
        });
        if (result != null && result.isNotEmpty) {
          if (_thumbnailMemoryCache.length >= _maxThumbCacheEntries) {
            _thumbnailMemoryCache.remove(_thumbnailMemoryCache.keys.first);
          }
          _thumbnailMemoryCache[cacheKey] = result;
          return result;
        }
      } catch (e) {
        debugPrint('DeviceMediaService: getVideoThumbnail error $e');
      }
    }
    return null;
  }

  /// Finds the local absolute file path for a media item on device storage using native MediaStore.
  static Future<String?> findLocalMedia(String fileName, {bool isVideo = false}) async {
    if (kIsWeb) return null;
    if (Platform.isAndroid || debugOverrideIsAndroid) {
      try {
        return await _mediaChannel.invokeMethod<String>('findLocalMedia', {
          'fileName': fileName,
          'isVideo': isVideo,
        });
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  /// Acquires a partial CPU/network wake lock to ensure long background uploads survive screen-off.
  static Future<void> acquireWakeLock() async {
    if (kIsWeb) return;
    if (Platform.isAndroid || debugOverrideIsAndroid) {
      try {
        await _mediaChannel.invokeMethod('acquireWakeLock');
      } catch (_) {}
    }
  }

  /// Releases the partial wake lock once all uploads complete or pause.
  static Future<void> releaseWakeLock() async {
    if (kIsWeb) return;
    if (Platform.isAndroid || debugOverrideIsAndroid) {
      try {
        await _mediaChannel.invokeMethod('releaseWakeLock');
      } catch (_) {}
    }
  }

  /// Checks if photo/video reading permission is granted.
  static Future<bool> checkStoragePermission() async {
    if (kIsWeb || (!Platform.isAndroid && !debugOverrideIsAndroid)) return true;
    try {
      final granted = await _permissionChannel.invokeMethod<bool>('checkStoragePermission');
      return granted ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Requests photo/video reading permission from the user via Android system prompt.
  static Future<bool> requestStoragePermission() async {
    if (kIsWeb || (!Platform.isAndroid && !debugOverrideIsAndroid)) return true;
    try {
      return await AppLockOverlay.runWithoutLock(() async {
        final granted = await _permissionChannel.invokeMethod<bool>('requestStoragePermission');
        return granted ?? false;
      });
    } catch (_) {
      return false;
    }
  }

  /// Queries all camera photos and videos directly from the native Android MediaStore.
  static Future<List<Map<String, dynamic>>> queryCameraMedia() async {
    if (kIsWeb || (!Platform.isAndroid && !debugOverrideIsAndroid)) return const [];
    try {
      final list = await _permissionChannel.invokeListMethod<Map>('queryCameraMedia');
      if (list == null) return const [];
      return list.map((item) => Map<String, dynamic>.from(item)).toList();
    } catch (_) {
      return const [];
    }
  }

  /// Synchronizes backup configuration (serverUri, token, enabled folders, backupStartTime, folderStartTimes, constraints)
  /// to Native Android so that background jobs can auto-upload photos even when HomeSpace is completely terminated.
  static Future<bool> syncBackupConfig({
    String? serverUri,
    String? token,
    String? userId,
    List<String>? enabledFolders,
    int? backupStartTime,
    Map<String, int>? folderStartTimes,
    bool? wifiOnly,
    bool? requireCharging,
    Map<String, String>? trustedCertPins,
  }) async {
    if (kIsWeb || (!Platform.isAndroid && !debugOverrideIsAndroid)) return false;
    try {
      final result = await _backupChannel.invokeMethod<bool>('syncBackupConfig', {
        // ignore: use_null_aware_elements
        if (serverUri != null) 'serverUri': serverUri,
        // ignore: use_null_aware_elements
        if (token != null) 'token': token,
        // ignore: use_null_aware_elements
        if (userId != null) 'userId': userId,
        // ignore: use_null_aware_elements
        if (enabledFolders != null) 'enabledFolders': enabledFolders,
        // ignore: use_null_aware_elements
        if (backupStartTime != null) 'backupStartTime': backupStartTime,
        // ignore: use_null_aware_elements
        if (folderStartTimes != null) 'folderStartTimes': folderStartTimes,
        // ignore: use_null_aware_elements
        if (wifiOnly != null) 'wifiOnly': wifiOnly,
        // ignore: use_null_aware_elements
        if (requireCharging != null) 'requireCharging': requireCharging,
        // ignore: use_null_aware_elements
        if (trustedCertPins != null) 'trustedCertPins': trustedCertPins,
      });
      return result ?? false;
    } catch (e) {
      debugPrint('DeviceMediaService: syncBackupConfig error $e');
      return false;
    }
  }

  /// Checks if the device is currently connected to an unmetered Wi-Fi connection.
  static Future<bool> isWifiConnected() async {
    if (mockIsWifiConnected != null) return mockIsWifiConnected!;
    if (kIsWeb || (!Platform.isAndroid && !debugOverrideIsAndroid)) return true;
    try {
      final res = await _backupChannel.invokeMethod<bool>('isWifiConnected');
      return res ?? true;
    } catch (_) {
      return true;
    }
  }

  /// Checks if the device is currently connected to power/charging.
  static Future<bool> isDeviceCharging() async {
    if (mockIsDeviceCharging != null) return mockIsDeviceCharging!;
    if (kIsWeb || (!Platform.isAndroid && !debugOverrideIsAndroid)) return true;
    try {
      final res = await _backupChannel.invokeMethod<bool>('isDeviceCharging');
      return res ?? true;
    } catch (_) {
      return true;
    }
  }

  /// Safely deletes a local file from the device storage (e.g. for Free Up Space).
  static Future<bool> deleteDeviceFile(String filePath) async {
    if (mockDeleteDeviceFileResult != null) return mockDeleteDeviceFileResult!;
    if (kIsWeb) return false;
    if (Platform.isAndroid || debugOverrideIsAndroid) {
      try {
        final res = await _mediaChannel.invokeMethod<bool>('deleteDeviceFile', {
          'filePath': filePath,
        });
        if (res == true) return true;
      } catch (_) {}
    }
    try {
      final file = File(filePath);
      if (file.existsSync()) {
        file.deleteSync();
        return true;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Schedules or ensures the background AutoBackupJobService is active.
  static Future<bool> scheduleBackgroundBackup() async {
    if (kIsWeb || (!Platform.isAndroid && !debugOverrideIsAndroid)) return false;
    try {
      final result = await _backupChannel.invokeMethod<bool>('scheduleBackgroundBackup');
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Checks if background auto-backup job is scheduled in Android JobScheduler.
  static Future<bool> isBackgroundBackupScheduled() async {
    if (kIsWeb || (!Platform.isAndroid && !debugOverrideIsAndroid)) return false;
    try {
      final result = await _backupChannel.invokeMethod<bool>('isBackgroundBackupScheduled');
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Records filenames in native Android SharedPreferences so background AutoBackupJobService
  /// skips them and never re-uploads them.
  static Future<void> markMediaDeleted(List<String> filenames) async {
    if (kIsWeb || (!Platform.isAndroid && !debugOverrideIsAndroid)) return;
    if (filenames.isEmpty) return;
    try {
      await _backupChannel.invokeMethod<bool>('markMediaDeleted', {
        'filenames': filenames,
      });
    } catch (_) {}
  }

  /// Removes filenames from native Android SharedPreferences (e.g. if restored from Trash).
  static Future<void> unmarkMediaDeleted(List<String> filenames) async {
    if (kIsWeb || (!Platform.isAndroid && !debugOverrideIsAndroid)) return;
    if (filenames.isEmpty) return;
    try {
      await _backupChannel.invokeMethod<bool>('unmarkMediaDeleted', {
        'filenames': filenames,
      });
    } catch (_) {}
  }

  /// Marks an item as uploaded in native Android SharedPreferences so background backup knows it's already synced.
  static Future<void> markItemUploaded(String filename, [int? size]) async {
    if (kIsWeb || (!Platform.isAndroid && !debugOverrideIsAndroid)) return;
    if (filename.isEmpty) return;
    try {
      await _backupChannel.invokeMethod<bool>('markItemUploaded', {
        'filename': filename,
        // ignore: use_null_aware_elements
        if (size != null) 'size': size,
      });
    } catch (_) {}
  }

  /// Retrieves list of ignored or deleted items from native Android SharedPreferences.
  static Future<Set<String>> getIgnoredOrDeletedItems() async {
    if (kIsWeb || (!Platform.isAndroid && !debugOverrideIsAndroid)) return const {};
    try {
      final list = await _backupChannel.invokeListMethod<String>('getIgnoredOrDeletedItems');
      return list?.map((s) => s.toLowerCase()).toSet() ?? const {};
    } catch (_) {
      return const {};
    }
  }

  /// Extracts original capture timestamp (EXIF / Video metadata / MediaStore DATE_TAKEN) on Android.
  static Future<DateTime?> getMediaTakenAt({
    required String filePath,
    required String fileName,
    required bool isVideo,
  }) async {
    if (kIsWeb || (!Platform.isAndroid && !debugOverrideIsAndroid)) return null;
    try {
      final ms = await _mediaChannel.invokeMethod<int>('getMediaTakenAt', {
        'filePath': filePath,
        'fileName': fileName,
        'isVideo': isVideo,
      });
      if (ms != null && ms > 0) {
        return DateTime.fromMillisecondsSinceEpoch(ms);
      }
    } catch (_) {}
    return null;
  }
}
