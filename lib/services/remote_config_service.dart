import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:flutter/foundation.dart';

import '../application/auto_backup_service.dart';
import '../application/frontend_session.dart';
import '../data/homespace_api_client.dart';
import '../data/local_home_repository.dart';
import '../data/tls_trust.dart';
import '../domain/repositories.dart';
import '../domain/server_address.dart';

enum RemoteUrlSource {
  remoteConfigVerified,
  remoteConfigUnverifiedFallback,
  savedFallback,
  none,
}

class RemoteConfigResolution {
  final Uri? uri;
  final RemoteUrlSource source;
  final bool updated;

  const RemoteConfigResolution({
    required this.uri,
    required this.source,
    required this.updated,
  });
}

class RemoteConfigService {
  static const String serverUrlParamKey = 'homespace_server_url';

  @visibleForTesting
  static Future<String?> Function({required bool forceRefresh})?
  debugMockFetcher;

  @visibleForTesting
  static Future<bool> Function(Uri uri)? debugMockHealthChecker;

  static bool get hasTestOverride => debugMockFetcher != null;

  static Future<String?> _fetchRawServerUrl({
    required String defaultUrl,
    required bool forceRefresh,
  }) async {
    if (debugMockFetcher != null) {
      return await debugMockFetcher!(forceRefresh: forceRefresh);
    }

    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp();
      }
      final remoteConfig = FirebaseRemoteConfig.instance;
      await remoteConfig.setDefaults({
        serverUrlParamKey: defaultUrl,
      });
      await remoteConfig.setConfigSettings(
        RemoteConfigSettings(
          fetchTimeout: const Duration(seconds: 5),
          minimumFetchInterval:
              forceRefresh ? Duration.zero : const Duration(seconds: 30),
        ),
      );
      await remoteConfig.fetchAndActivate();
      final value = remoteConfig.getString(serverUrlParamKey).trim();
      debugPrint('RemoteConfigService fetched "$serverUrlParamKey"="$value"');
      return value.isEmpty ? null : value;
    } catch (e) {
      debugPrint('RemoteConfigService fetch skipped/failed: $e');
      return null;
    }
  }

  static Future<bool> _defaultCheckHealth(Uri uri) async {
    final client = HomeSpaceApiClient();
    try {
      final ok = await client.checkHealth(uri).timeout(
        const Duration(seconds: 3),
        onTimeout: () => false,
      );
      debugPrint('RemoteConfigService healthCheck($uri) -> $ok');
      return ok;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  static Uri? _parseValidatedCandidate(String? rawUrl) {
    if (rawUrl == null || rawUrl.trim().isEmpty) return null;
    try {
      final uri = parseServerAddress(rawUrl.trim());
      if (uri.scheme == 'https' ||
          HomeSpaceTlsTrust.isPrivateOrLocalHost(uri.host)) {
        return uri;
      }
      debugPrint(
        'RemoteConfigService rejected non-HTTPS public URL: ${uri.host}',
      );
      return null;
    } catch (e) {
      debugPrint('RemoteConfigService invalid URL "$rawUrl": $e');
      return null;
    }
  }

  /// Fetches `homespace_server_url` from Firebase Remote Config, validates it via
  /// `/api/health`, updates [session] & native backup config if healthy, and falls
  /// back cleanly to any previously saved/default URL when offline or unreachable.
  static Future<RemoteConfigResolution> resolveAndApplyServerUrl({
    FrontendSession? session,
    ConnectionRepository? connection,
    HomeRepository? repository,
    String defaultFallbackUrl = '',
    bool forceRefresh = false,
  }) async {
    final existingFallback =
        session?.serverUri ?? _parseValidatedCandidate(defaultFallbackUrl);

    final rawRemoteUrl = await _fetchRawServerUrl(
      defaultUrl: existingFallback?.toString() ?? '',
      forceRefresh: forceRefresh,
    );
    final candidate = _parseValidatedCandidate(rawRemoteUrl);

    if (candidate != null) {
      final checker = debugMockHealthChecker ?? _defaultCheckHealth;
      final healthy = await checker(candidate);
      if (healthy) {
        final previous = session?.serverUri;
        final changed = previous?.toString() != candidate.toString();
        if (session != null && changed) {
          await session.updateServerUri(candidate);
        }
        if (connection != null) {
          unawaited(connection.connect(candidate).catchError((_) => connection.status));
        }
        unawaited(
          AutoBackupService.syncConfigToNative(
            serverUri: candidate.toString(),
            token: session?.authToken,
            trustedCertPins: HomeSpaceTlsTrust.allPins(),
          ).catchError((_) {}),
        );
        if (changed &&
            session != null &&
            session.isAuthenticated &&
            session.authToken != null &&
            repository is LocalHomeRepository) {
          unawaited(
            repository
                .syncWithServer(
                  serverUri: candidate,
                  token: session.authToken!,
                  clearLocalFirst: false,
                )
                .catchError((_) {}),
          );
        }
        return RemoteConfigResolution(
          uri: candidate,
          source: RemoteUrlSource.remoteConfigVerified,
          updated: changed,
        );
      }

      // Remote Config candidate didn't pass health check.
      // Only stick with existingFallback if existingFallback is actually healthy;
      // otherwise replace dead saved URLs with the newer Firebase HTTPS URL.
      final existingHealthy =
          existingFallback != null ? await checker(existingFallback) : false;
      if (!existingHealthy && candidate.scheme == 'https') {
        final previous = session?.serverUri;
        final changed = previous?.toString() != candidate.toString();
        if (session != null && changed) {
          await session.updateServerUri(candidate);
        }
        if (connection != null) {
          unawaited(connection.connect(candidate).catchError((_) => connection.status));
        }
        unawaited(
          AutoBackupService.syncConfigToNative(
            serverUri: candidate.toString(),
            token: session?.authToken,
            trustedCertPins: HomeSpaceTlsTrust.allPins(),
          ).catchError((_) {}),
        );
        return RemoteConfigResolution(
          uri: candidate,
          source: RemoteUrlSource.remoteConfigUnverifiedFallback,
          updated: changed,
        );
      }
    }

    if (existingFallback != null) {
      return RemoteConfigResolution(
        uri: existingFallback,
        source: RemoteUrlSource.savedFallback,
        updated: false,
      );
    }

    return const RemoteConfigResolution(
      uri: null,
      source: RemoteUrlSource.none,
      updated: false,
    );
  }
}
