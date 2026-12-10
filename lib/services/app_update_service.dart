import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../data/homespace_api_client.dart';
import '../data/tls_trust.dart';
import '../domain/server_address.dart';
import 'cache_service.dart';

class AppVersionInfo {
  final String versionName;
  final int versionCode;

  const AppVersionInfo({
    required this.versionName,
    required this.versionCode,
  });
}

class AppUpdateInfo {
  final int currentVersionCode;
  final String currentVersionName;
  final int latestVersionCode;
  final String latestVersionName;
  final int minSupportedVersionCode;
  final Uri downloadUri;
  final String releaseNotes;

  const AppUpdateInfo({
    required this.currentVersionCode,
    required this.currentVersionName,
    required this.latestVersionCode,
    required this.latestVersionName,
    required this.minSupportedVersionCode,
    required this.downloadUri,
    required this.releaseNotes,
  });

  bool get isUpdateAvailable => latestVersionCode > currentVersionCode;
  bool get isForced => currentVersionCode < minSupportedVersionCode;
}

enum ApkInstallStatus { started, needsPermission, failed }

class ApkInstallResult {
  final ApkInstallStatus status;
  final String? message;

  const ApkInstallResult(this.status, [this.message]);
}

class AppUpdateService {
  static const _channel = MethodChannel('com.homespace.homespace/app_update');

  static const String latestVersionCodeKey = 'latest_app_version_code';
  static const String latestVersionNameKey = 'latest_app_version_name';
  static const String minVersionCodeKey = 'min_app_version_code';
  static const String apkDownloadUrlKey = 'apk_download_url';
  static const String releaseNotesKey = 'update_release_notes';

  static const String _updateApkFilename = 'homespace_update.apk';

  @visibleForTesting
  static Future<AppUpdateInfo?> Function()? debugMockChecker;

  static Future<AppVersionInfo?> getCurrentVersion() async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('getAppVersion');
      if (raw == null) return null;
      final name = (raw['versionName'] as String?)?.trim() ?? '0.0.0';
      final code = (raw['versionCode'] as num?)?.toInt() ?? 0;
      if (code <= 0) return null;
      return AppVersionInfo(versionName: name, versionCode: code);
    } catch (_) {
      return null;
    }
  }

  static Future<void> cleanupStaleApk() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      final cacheDir = await CacheService.getManagedCacheDirectory();
      for (final name in [_updateApkFilename, '$_updateApkFilename.part']) {
        final file = File('${cacheDir.path}/$name');
        if (await file.exists()) {
          await file.delete();
        }
      }
    } catch (_) {}
  }

  static Uri? _parseUpdateUri(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return null;
    try {
      final uri = parseServerAddress(trimmed);
      if (uri.scheme == 'https' ||
          HomeSpaceTlsTrust.isPrivateOrLocalHost(uri.host)) {
        return uri;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static Future<AppUpdateInfo?> _checkServerVersion(
    Uri serverUri,
    AppVersionInfo current,
  ) async {
    final client = createHomeSpaceHttpClient();
    try {
      final uri = serverUri.resolve('/api/app/version');
      final res = await client
          .get(uri)
          .timeout(const Duration(seconds: 5));
      if (res.statusCode != 200) return null;
      final data = jsonDecode(res.body);
      if (data is! Map<String, dynamic>) return null;
      final hasApk = data['hasApk'] == true;
      final latestCode = (data['versionCode'] as num?)?.toInt() ?? 0;
      if (!hasApk || latestCode <= current.versionCode) return null;

      final latestName = (data['versionName'] as String?)?.trim() ?? '';
      final minCode = (data['minVersionCode'] as num?)?.toInt() ?? 0;
      final notes = (data['releaseNotes'] as String?)?.trim() ?? '';
      final downloadPath =
          (data['downloadPath'] as String?)?.trim() ?? '/api/app/latest.apk';

      return AppUpdateInfo(
        currentVersionCode: current.versionCode,
        currentVersionName: current.versionName,
        latestVersionCode: latestCode,
        latestVersionName:
            latestName.isNotEmpty ? latestName : 'v$latestCode',
        minSupportedVersionCode: minCode,
        downloadUri: serverUri.resolve(
          downloadPath.isNotEmpty ? downloadPath : '/api/app/latest.apk',
        ),
        releaseNotes: notes,
      );
    } catch (e) {
      debugPrint('AppUpdateService server check skipped/failed: $e');
      return null;
    } finally {
      client.close();
    }
  }

  static Future<AppUpdateInfo?> checkForUpdate({
    Uri? fallbackServerUri,
  }) async {
    if (debugMockChecker != null) {
      return debugMockChecker!();
    }
    if (kIsWeb || !Platform.isAndroid) return null;

    final current = await getCurrentVersion();
    if (current == null) return null;

    if (fallbackServerUri != null) {
      final serverUpdate = await _checkServerVersion(fallbackServerUri, current);
      if (serverUpdate != null) {
        return serverUpdate;
      }
    }

    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp();
      }
      final rc = FirebaseRemoteConfig.instance;
      await rc.setDefaults({
        latestVersionCodeKey: 0,
        latestVersionNameKey: '',
        minVersionCodeKey: 0,
        apkDownloadUrlKey: '',
        releaseNotesKey: '',
      });
      await rc.setConfigSettings(
        RemoteConfigSettings(
          fetchTimeout: const Duration(seconds: 5),
          minimumFetchInterval: const Duration(seconds: 15),
        ),
      );
      await rc.fetchAndActivate();

      final latestCode = rc.getInt(latestVersionCodeKey);
      final rawUrl = rc.getString(apkDownloadUrlKey).trim();
      Uri? downloadUri;
      if (rawUrl.isEmpty && fallbackServerUri != null) {
        downloadUri = fallbackServerUri.resolve('/api/app/latest.apk');
      } else if (rawUrl.startsWith('/') && fallbackServerUri != null) {
        downloadUri = fallbackServerUri.resolve(rawUrl);
      } else {
        downloadUri = _parseUpdateUri(rawUrl);
      }
      debugPrint(
        'AppUpdateService: current=${current.versionCode}, latest=$latestCode, url=$downloadUri',
      );
      if (latestCode <= current.versionCode || downloadUri == null) {
        return null;
      }

      final latestName = rc.getString(latestVersionNameKey).trim();
      final minCode = rc.getInt(minVersionCodeKey);
      final notes = rc.getString(releaseNotesKey).trim();

      return AppUpdateInfo(
        currentVersionCode: current.versionCode,
        currentVersionName: current.versionName,
        latestVersionCode: latestCode,
        latestVersionName:
            latestName.isNotEmpty ? latestName : 'v$latestCode',
        minSupportedVersionCode: minCode,
        downloadUri: downloadUri,
        releaseNotes: notes,
      );
    } catch (e) {
      debugPrint('AppUpdateService check skipped/failed: $e');
      return null;
    }
  }

  static Future<ApkInstallResult> downloadAndInstall(
    Uri downloadUri, {
    void Function(double? progress)? onProgress,
  }) async {
    if (kIsWeb || !Platform.isAndroid) {
      return const ApkInstallResult(
        ApkInstallStatus.failed,
        'In-app APK updates are only supported on Android.',
      );
    }

    final client = createHomeSpaceHttpClient();
    File? partFile;
    try {
      final cacheDir = await CacheService.getManagedCacheDirectory();
      final apkFile = File('${cacheDir.path}/$_updateApkFilename');
      partFile = File('${apkFile.path}.part');
      if (await partFile.exists()) await partFile.delete();

      final req = http.Request('GET', downloadUri);
      final response = await client.send(req).timeout(const Duration(seconds: 30));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return ApkInstallResult(
          ApkInstallStatus.failed,
          'Download failed (HTTP ${response.statusCode}).',
        );
      }

      final totalBytes = response.contentLength ?? 0;
      var received = 0;
      final sink = partFile.openWrite();
      try {
        await for (final chunk in response.stream) {
          sink.add(chunk);
          received += chunk.length;
          if (totalBytes > 0) {
            onProgress?.call((received / totalBytes).clamp(0.0, 1.0));
          } else {
            onProgress?.call(null);
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      if (!await partFile.exists() || await partFile.length() == 0) {
        return const ApkInstallResult(
          ApkInstallStatus.failed,
          'Downloaded APK file was empty.',
        );
      }

      if (await apkFile.exists()) await apkFile.delete();
      await partFile.rename(apkFile.path);

      final status = await _channel.invokeMethod<String>('installApk', {
        'filePath': apkFile.path,
      });
      if (status == 'needs_permission') {
        return const ApkInstallResult(
          ApkInstallStatus.needsPermission,
          'Allow "Install unknown apps" for HomeSpace, then tap Update Now again.',
        );
      }
      return const ApkInstallResult(ApkInstallStatus.started);
    } catch (e) {
      try {
        if (partFile != null && await partFile.exists()) {
          await partFile.delete();
        }
      } catch (_) {}
      return ApkInstallResult(
        ApkInstallStatus.failed,
        'Could not download update: $e',
      );
    } finally {
      client.close();
    }
  }
}
