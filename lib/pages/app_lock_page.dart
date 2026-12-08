import 'package:flutter/material.dart';

import '../design/space_theme.dart';
import '../design/space_widgets.dart';
import '../domain/repositories.dart';
import '../services/app_lock_service.dart';

class AppLockPage extends StatefulWidget {
  final HomeRepository repository;
  const AppLockPage({super.key, required this.repository});

  @override
  State<AppLockPage> createState() => _AppLockPageState();
}

class _AppLockPageState extends State<AppLockPage> with WidgetsBindingObserver {
  late bool _enabled;
  bool _loadingCapabilities = true;
  bool _busy = false;
  DeviceLockCapabilities _capabilities = const DeviceLockCapabilities(
    isDeviceSupported: false,
    hasBiometrics: false,
    hasFingerprint: false,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _enabled = widget.repository.profile.appLockEnabled;
    _refreshCapabilities();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshCapabilities();
    }
  }

  Future<void> _refreshCapabilities() async {
    final caps = await AppLockService.getCapabilities();
    if (!mounted) return;
    setState(() {
      _capabilities = caps;
      _loadingCapabilities = false;
    });
  }

  Future<void> _handleToggle(bool val) async {
    if (_busy) return;
    if (val && !_capabilities.canAuthenticate) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text(
            'Set a screen lock (PIN, pattern, password, or fingerprint) in your phone settings first.',
          ),
        ),
      );
      return;
    }

    setState(() => _busy = true);
    final authResult = await AppLockService.authenticate(
      reason: val
          ? 'Verify your fingerprint or screen lock to turn on App Lock'
          : 'Verify your fingerprint or screen lock to turn off App Lock',
    );
    if (!mounted) return;
    setState(() => _busy = false);

    if (!authResult.success) {
      if (!authResult.canceled && authResult.errorMessage != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            content: Text(authResult.errorMessage!),
          ),
        );
      }
      return;
    }

    await widget.repository.setAppLock(enabled: val, pin: null);
    if (!mounted) return;
    setState(() => _enabled = val);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(
          val
              ? 'App Lock enabled with device security.'
              : 'App Lock turned off.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final style = SpaceStyle.of(context);
    final hasBio = _capabilities.hasBiometrics;
    final canAuth = _capabilities.canAuthenticate;

    final String securityTitle;
    final String securitySubtitle;
    final IconData securityIcon;
    final Color securityTone;

    if (_loadingCapabilities) {
      securityTitle = 'Checking device security…';
      securitySubtitle = 'Checking fingerprint and screen lock support';
      securityIcon = Icons.security_rounded;
      securityTone = const Color(0xFF1A73E8);
    } else if (_capabilities.hasFingerprint) {
      securityTitle = 'Fingerprint & Screen Lock';
      securitySubtitle =
          'Supports your fingerprint sensor with phone screen lock fallback';
      securityIcon = Icons.fingerprint_rounded;
      securityTone = const Color(0xFF1A73E8);
    } else if (hasBio) {
      securityTitle = 'Biometric & Screen Lock';
      securitySubtitle =
          'Supports device biometrics with phone screen lock fallback';
      securityIcon = Icons.verified_user_outlined;
      securityTone = const Color(0xFF1A73E8);
    } else if (canAuth) {
      securityTitle = 'Device Screen Lock';
      securitySubtitle =
          'Uses your phone PIN, pattern, or password to unlock HomeSpace';
      securityIcon = Icons.screen_lock_portrait_rounded;
      securityTone = const Color(0xFF1A73E8);
    } else {
      securityTitle = 'No Device Screen Lock Set';
      securitySubtitle =
          'Add a PIN, pattern, password, or fingerprint in your phone Settings to enable App Lock';
      securityIcon = Icons.warning_amber_rounded;
      securityTone = const Color(0xFFE65100);
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('App Lock & Privacy'),
        centerTitle: true,
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          SpaceCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: securityTone.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(securityIcon, color: securityTone),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            securityTitle,
                            style: text.titleMedium
                                ?.copyWith(fontWeight: FontWeight.bold),
                          ),
                          Text(
                            securitySubtitle,
                            style: text.bodySmall?.copyWith(color: style.muted),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const Divider(height: 24),
                SwitchListTile(
                  key: const ValueKey('app-lock-switch'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Lock app on open',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  subtitle: Text(
                    _enabled
                        ? (hasBio
                            ? 'Protected with fingerprint & device lock'
                            : 'Protected with device screen lock')
                        : 'App opens immediately',
                  ),
                  value: _enabled,
                  onChanged:
                      (_loadingCapabilities || _busy) ? null : _handleToggle,
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              'When App Lock is turned on, HomeSpace asks for your fingerprint or phone screen lock whenever the app is opened or returned from the background.',
              style: text.bodySmall?.copyWith(color: style.muted),
            ),
          ),
        ],
      ),
    );
  }
}
