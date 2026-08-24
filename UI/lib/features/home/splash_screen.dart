import 'dart:developer' as developer;

import 'package:flutter/material.dart';
import '../../core/daemon/bootstrap_service.dart';
import '../../core/usb/application/usb_orchestrator.dart';
import '../../l10n/app_localizations.dart';
import '../../main.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key, this.bootstrapService, this.usb});

  final BootstrapService? bootstrapService;
  final UsbOrchestrator? usb;

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late final BootstrapService _bootstrap;
  late final AnimationController _animController;
  late final Animation<double> _scaleAnimation;
  late final Animation<double> _fadeAnimation;

  String _currentStepKey = 'checkingRoot';
  bool _hasError = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _bootstrap = widget.bootstrapService ?? BootstrapService();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    _scaleAnimation = CurvedAnimation(
      parent: _animController,
      curve: Curves.easeOutBack,
    );
    _fadeAnimation = CurvedAnimation(
      parent: _animController,
      curve: Curves.easeIn,
    );
    _animController.forward();
    _startBootstrap();
  }

  @override
  void dispose() {
    _animController.dispose();
    super.dispose();
  }

  Future<void> _startBootstrap() async {
    if (!mounted) return;
    setState(() {
      _hasError = false;
      _errorMessage = null;
      _currentStepKey = 'checkingRoot';
    });

    final startedAt = DateTime.now();
    developer.log('bootstrap start', name: 'HyperUSB.Bootstrap');
    final result = await _bootstrap.bootstrap(
      onProgress: (step) {
        developer.log(
          'bootstrap step=$step elapsedMs=${DateTime.now().difference(startedAt).inMilliseconds}',
          name: 'HyperUSB.Bootstrap',
        );
        if (mounted) {
          setState(() => _currentStepKey = step);
        }
      },
    );
    developer.log(
      'bootstrap complete root=${result.rootGranted} core=${result.coreReady} '
      'elapsedMs=${DateTime.now().difference(startedAt).inMilliseconds} '
      'error=${result.errorMessage ?? '-'}',
      name: 'HyperUSB.Bootstrap',
    );

    if (!mounted) return;

    if (result.rootGranted && result.coreReady) {
      _navigateToApp(result);
    } else {
      setState(() {
        _hasError = true;
        _errorMessage = result.errorMessage;
      });
    }
  }

  void _navigateToApp(BootstrapResult? result) {
    Navigator.of(context).pushReplacement(
      PageRouteBuilder<void>(
        pageBuilder: (context, animation, secondaryAnimation) =>
            AppShell(bootstrapResult: result, usb: widget.usb),
        transitionsBuilder: (context, animation, secondaryAnimation, child) =>
            FadeTransition(opacity: animation, child: child),
        transitionDuration: const Duration(milliseconds: 180),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final l10n = context.l10n;

    return Scaffold(
      backgroundColor: colorScheme.surface,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 36),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Spacer(flex: 2),

                // Logo & Icon
                ScaleTransition(
                  scale: _scaleAnimation,
                  child: Container(
                    width: 96,
                    height: 96,
                    decoration: BoxDecoration(
                      color: colorScheme.primaryContainer.withValues(
                        alpha: 0.7,
                      ),
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: colorScheme.primary.withValues(alpha: 0.2),
                          blurRadius: 24,
                          spreadRadius: 4,
                        ),
                      ],
                    ),
                    child: Icon(
                      Icons.usb_rounded,
                      size: 52,
                      color: colorScheme.primary,
                    ),
                  ),
                ),

                const SizedBox(height: 28),

                // Brand Title
                FadeTransition(
                  opacity: _fadeAnimation,
                  child: Column(
                    children: [
                      Text(
                        'HyperUSB',
                        style: theme.textTheme.headlineMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1.2,
                          color: colorScheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'USB Device Emulation Suite',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ],
                  ),
                ),

                const Spacer(flex: 2),

                // Progress Indicator or Error State
                if (!_hasError) ...[
                  SizedBox(
                    width: 32,
                    height: 32,
                    child: CircularProgressIndicator(
                      strokeWidth: 3,
                      valueColor: AlwaysStoppedAnimation<Color>(
                        colorScheme.primary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    child: Text(
                      l10n.text(_currentStepKey),
                      key: ValueKey<String>(_currentStepKey),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ] else ...[
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: colorScheme.errorContainer.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(
                      children: [
                        Icon(
                          Icons.warning_amber_rounded,
                          color: colorScheme.error,
                          size: 36,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          l10n.text('bootstrapFailed'),
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: colorScheme.error,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (_errorMessage != null) ...[
                          const SizedBox(height: 6),
                          Text(
                            _errorMessage == 'root_permission_required'
                                ? l10n.text('rootPermissionRequired')
                                : _errorMessage!,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onErrorContainer,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      OutlinedButton(
                        onPressed: () => _navigateToApp(null),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 12,
                          ),
                        ),
                        child: Text(l10n.text('enterDirectly')),
                      ),
                      const SizedBox(width: 14),
                      FilledButton.icon(
                        onPressed: _startBootstrap,
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: Text(l10n.text('retryBootstrap')),
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],

                const Spacer(flex: 1),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
