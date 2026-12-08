import 'package:flutter/material.dart';

import '../data/local_home_repository.dart';
import '../domain/models.dart';
import '../domain/repositories.dart';
import 'frontend_session.dart';

enum AccountMode {
  connected,
  connecting,
  offlineCached,
  localAccount,
  localPreview,
}

AccountMode resolveAccountMode({
  required FrontendSession? session,
  required ConnectionStatus connectionStatus,
}) {
  if (session == null || !session.isAuthenticated) {
    return AccountMode.localPreview;
  }
  final token = session.authToken ?? '';
  if (token.startsWith('local_')) {
    return AccountMode.localAccount;
  }
  return switch (connectionStatus.phase) {
    ConnectionPhase.connected => AccountMode.connected,
    ConnectionPhase.connecting => AccountMode.connecting,
    ConnectionPhase.disconnected ||
    ConnectionPhase.offline ||
    ConnectionPhase.failed => AccountMode.offlineCached,
  };
}

Future<void> retryServerConnection({
  required FrontendSession session,
  required HomeRepository repository,
}) async {
  final uri = session.serverUri ?? repository.connection.status.address;
  final token = session.authToken;
  if (uri == null) return;
  final status = await repository.connection.connect(uri);
  if (status.phase == ConnectionPhase.connected &&
      token != null &&
      !token.startsWith('local_') &&
      repository is LocalHomeRepository) {
    await repository.syncWithServer(serverUri: uri, token: token);
  }
}

class AccountModeVisual {
  final String label;
  final String shortBanner;
  final IconData icon;
  final Color color;

  const AccountModeVisual({
    required this.label,
    required this.shortBanner,
    required this.icon,
    required this.color,
  });
}

AccountModeVisual accountModeVisual(
  AccountMode mode, {
  Uri? serverUri,
}) {
  final host = serverUri?.host;
  return switch (mode) {
    AccountMode.connected => AccountModeVisual(
      label: host != null && host.isNotEmpty
          ? 'Connected · $host'
          : 'Connected to home server',
      shortBanner: 'Connected to home server',
      icon: Icons.cloud_done_rounded,
      color: const Color(0xFF287000),
    ),
    AccountMode.connecting => const AccountModeVisual(
      label: 'Connecting to server…',
      shortBanner: 'Connecting to home server…',
      icon: Icons.cloud_sync_rounded,
      color: Color(0xFF1A73E8),
    ),
    AccountMode.offlineCached => const AccountModeVisual(
      label: 'Offline · Cached account',
      shortBanner: 'Offline · Viewing cached account',
      icon: Icons.cloud_off_rounded,
      color: Color(0xFFB45309),
    ),
    AccountMode.localAccount => const AccountModeVisual(
      label: 'Local account · Device only',
      shortBanner: 'Local account · Saved on this device',
      icon: Icons.smartphone_rounded,
      color: Color(0xFF1A73E8),
    ),
    AccountMode.localPreview => const AccountModeVisual(
      label: 'Local preview',
      shortBanner: 'Local preview',
      icon: Icons.explore_outlined,
      color: Color(0xFF5A5D72),
    ),
  };
}
