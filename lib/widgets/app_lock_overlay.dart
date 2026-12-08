import 'dart:async';
import 'package:flutter/material.dart';

import '../design/space_widgets.dart';
import '../domain/repositories.dart';
import '../services/app_lock_service.dart';

class AppLockOverlay extends StatefulWidget {
  final HomeRepository repository;
  final Widget child;

  static int _suppressLifecycleDepth = 0;

  /// Temporarily suppresses auto-locking across system pickers, share sheets,
  /// biometric prompts, and OS permission dialogs so transient lifecycle transitions
  /// don't lock the user out.
  static Future<T> runWithoutLock<T>(Future<T> Function() action) async {
    _suppressLifecycleDepth++;
    try {
      return await action();
    } finally {
      _suppressLifecycleDepth =
          _suppressLifecycleDepth > 0 ? _suppressLifecycleDepth - 1 : 0;
    }
  }

  const AppLockOverlay({
    super.key,
    required this.repository,
    required this.child,
  });

  @override
  State<AppLockOverlay> createState() => _AppLockOverlayState();
}

class _AppLockOverlayState extends State<AppLockOverlay>
    with WidgetsBindingObserver {
  bool _locked = false;
  bool _isAuthenticating = false;
  bool _hasAutoPromptedForCurrentLock = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.repository.profile.appLockEnabled) {
      _locked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _locked && !_hasAutoPromptedForCurrentLock) {
          unawaited(_triggerUnlockPrompt());
        }
      });
    }
  }

  @override
  void didUpdateWidget(AppLockOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repository != widget.repository) {
      if (!widget.repository.profile.appLockEnabled && _locked) {
        setState(() {
          _locked = false;
          _error = null;
          _hasAutoPromptedForCurrentLock = false;
        });
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (AppLockOverlay._suppressLifecycleDepth > 0 || _isAuthenticating) return;
    if (!widget.repository.profile.appLockEnabled) return;

    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      setState(() {
        _locked = true;
        _error = null;
        _hasAutoPromptedForCurrentLock = false;
      });
    } else if (state == AppLifecycleState.resumed &&
        _locked &&
        !_hasAutoPromptedForCurrentLock) {
      unawaited(_triggerUnlockPrompt());
    }
  }

  Future<void> _triggerUnlockPrompt() async {
    if (_isAuthenticating || !mounted) return;
    _hasAutoPromptedForCurrentLock = true;
    setState(() {
      _isAuthenticating = true;
      _error = null;
    });

    final result = await AppLockService.authenticate(
      reason: 'Unlock HomeSpace using your fingerprint or device screen lock',
    );
    if (!mounted) return;

    setState(() {
      _isAuthenticating = false;
      if (result.success) {
        _locked = false;
        _error = null;
        _hasAutoPromptedForCurrentLock = false;
      } else if (!result.canceled && result.errorMessage != null) {
        _error = result.errorMessage;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.repository.profile;
    final isLockActive = _locked && p.appLockEnabled;
    final scheme = Theme.of(context).colorScheme;

    return Stack(
      children: [
        ExcludeSemantics(
          excluding: isLockActive,
          child: AbsorbPointer(
            absorbing: isLockActive,
            child: FocusTraversalGroup(
              descendantsAreFocusable: !isLockActive,
              child: widget.child,
            ),
          ),
        ),
        if (isLockActive)
          Positioned.fill(
            child: PopScope(
              canPop: false,
              child: FocusScope(
                autofocus: true,
                child: Material(
                  key: const ValueKey('app-lock-screen'),
                  color: Theme.of(context).scaffoldBackgroundColor,
                  child: SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 28),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Spacer(),
                          Container(
                            width: 84,
                            height: 84,
                            decoration: BoxDecoration(
                              color: const Color(0xFF1A73E8)
                                  .withValues(alpha: 0.12),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.fingerprint_rounded,
                              size: 44,
                              color: Color(0xFF1A73E8),
                            ),
                          ),
                          const SizedBox(height: 22),
                          Text(
                            'HomeSpace is Locked',
                            textAlign: TextAlign.center,
                            style: Theme.of(context)
                                .textTheme
                                .headlineSmall
                                ?.copyWith(fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'Use your fingerprint or device screen lock to continue',
                            textAlign: TextAlign.center,
                            style: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                          const SizedBox(height: 20),
                          ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 24),
                            child: Semantics(
                              liveRegion: true,
                              child: _error != null
                                  ? Text(
                                      _error!,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: scheme.error,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    )
                                  : const SizedBox.shrink(),
                            ),
                          ),
                          const Spacer(),
                          SpaceButton(
                            key: const ValueKey('unlock-app-btn'),
                            icon: Icons.lock_open_rounded,
                            label: _isAuthenticating
                                ? 'Checking device lock…'
                                : 'Unlock HomeSpace',
                            onPressed:
                                _isAuthenticating ? null : _triggerUnlockPrompt,
                          ),
                          const SizedBox(height: 32),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
