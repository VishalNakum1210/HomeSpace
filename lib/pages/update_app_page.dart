import 'package:flutter/material.dart';

import '../services/app_update_service.dart';

class UpdateAppPage extends StatefulWidget {
  final AppUpdateInfo info;

  const UpdateAppPage({super.key, required this.info});

  @override
  State<UpdateAppPage> createState() => _UpdateAppPageState();
}

class _UpdateAppPageState extends State<UpdateAppPage> {
  bool _downloading = false;
  double? _progress;
  String? _statusMessage;

  Future<void> _startUpdate() async {
    if (_downloading) return;
    setState(() {
      _downloading = true;
      _progress = null;
      _statusMessage = 'Downloading update…';
    });

    final result = await AppUpdateService.downloadAndInstall(
      widget.info.downloadUri,
      onProgress: (value) {
        if (mounted) {
          setState(() => _progress = value);
        }
      },
    );

    if (!mounted) return;
    setState(() {
      _downloading = false;
      switch (result.status) {
        case ApkInstallStatus.started:
          _statusMessage = 'Installer opened. Tap Install to finish updating.';
        case ApkInstallStatus.needsPermission:
          _statusMessage = result.message ??
              'Enable "Install unknown apps" for HomeSpace, then tap Update Now again.';
        case ApkInstallStatus.failed:
          _statusMessage = result.message ?? 'Update failed. Please try again.';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final info = widget.info;

    return PopScope(
      canPop: !info.isForced && !_downloading,
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 76,
                      height: 76,
                      decoration: BoxDecoration(
                        color: colors.primaryContainer,
                        borderRadius: BorderRadius.circular(24),
                      ),
                      child: Icon(
                        Icons.system_update_rounded,
                        size: 40,
                        color: colors.onPrimaryContainer,
                      ),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      info.isForced ? 'Update Required' : 'Update Available',
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'v${info.currentVersionName}  →  v${info.latestVersionName}',
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: colors.primary,
                        fontWeight: FontWeight.w700,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      info.releaseNotes.isNotEmpty
                          ? info.releaseNotes
                          : 'A newer version of HomeSpace is ready with bug fixes and performance improvements.',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                        height: 1.45,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    if (_downloading) ...[
                      const SizedBox(height: 24),
                      LinearProgressIndicator(value: _progress),
                      const SizedBox(height: 8),
                      Text(
                        _progress != null
                            ? '${(_progress! * 100).round()}% downloaded'
                            : 'Downloading…',
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                    if (_statusMessage != null) ...[
                      const SizedBox(height: 16),
                      Text(
                        _statusMessage!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                    const SizedBox(height: 28),
                    SizedBox(
                      width: double.infinity,
                      height: 50,
                      child: FilledButton.icon(
                        onPressed: _downloading ? null : _startUpdate,
                        icon: const Icon(Icons.download_rounded),
                        label: Text(
                          _downloading ? 'Downloading…' : 'Update Now',
                        ),
                      ),
                    ),
                    if (!info.isForced) ...[
                      const SizedBox(height: 10),
                      TextButton(
                        onPressed: _downloading
                            ? null
                            : () => Navigator.of(context).maybePop(),
                        child: const Text('Not now'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
