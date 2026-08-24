import 'dart:async';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'core/daemon/bootstrap_service.dart';
import 'core/app/app_dependencies.dart';
import 'core/app/app_services_scope.dart';
import 'core/usb/domain/usb_intent.dart';
import 'core/usb/application/usb_orchestrator.dart';
import 'features/home/main_screen.dart';
import 'features/home/splash_screen.dart';
import 'features/settings/settings_screen.dart';
import 'l10n/app_localizations.dart';
import 'theme/app_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.dark,
      systemNavigationBarContrastEnforced: false,
    ),
  );

  // 从 config.toml 初始化加载持久化主题与系统设置
  await appThemeManager.loadFromConfig();

  final dependencies = await AppDependencies.create();
  await dependencies.usb.initialize();
  runApp(HyperUsbApp(dependencies: dependencies));
}

class HyperUsbApp extends StatelessWidget {
  const HyperUsbApp({
    super.key,
    this.home,
    this.showSplash = true,
    this.dependencies,
  });

  final Widget? home;
  final bool showSplash;
  final AppDependencies? dependencies;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: appThemeManager,
    builder: (context, _) => DynamicColorBuilder(
      builder: (lightDynamic, darkDynamic) {
        final app = MaterialApp(
          title: 'HyperUSB',
          debugShowCheckedModeBanner: false,
          locale: const Locale('zh'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          themeMode: appThemeManager.themeMode,
          theme: appThemeManager.getLightTheme(lightDynamic),
          darkTheme: appThemeManager.getDarkTheme(darkDynamic),
          home:
              home ??
              (showSplash
                  ? SplashScreen(usb: this.dependencies?.usb)
                  : AppShell(usb: this.dependencies?.usb)),
        );
        final dependencies = this.dependencies;
        return dependencies == null
            ? app
            : AppServicesScope(dependencies: dependencies, child: app);
      },
    ),
  );
}

/// 根导航壳组件，支持底部导航切换动画以及左右滑动手势拖动切换页面
class AppShell extends StatefulWidget {
  const AppShell({super.key, this.bootstrapResult, this.usb});

  final BootstrapResult? bootstrapResult;
  final UsbOrchestrator? usb;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  int _currentIndex = 0;
  late final PageController _pageController;

  late final List<Widget> _pages;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pageController = PageController(initialPage: _currentIndex);
    _pages = [
      MainScreen(initialBootstrap: widget.bootstrapResult, usb: widget.usb),
      const SettingsScreen(),
    ];
    final usb = widget.usb;
    if (usb != null) {
      unawaited(usb.dispatch(const ReconcileUsb()));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pageController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final usb = widget.usb;
      if (usb != null) {
        unawaited(usb.dispatch(const ReconcileUsb()));
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {}
  }

  void _onDestinationSelected(int index) {
    if (_currentIndex != index) {
      setState(() {
        _currentIndex = index;
      });
      if (appThemeManager.disableAnimations) {
        _pageController.jumpToPage(index);
      } else {
        _pageController.animateToPage(
          index,
          duration: const Duration(milliseconds: 320),
          curve: Curves.easeInOutCubic,
        );
      }
      _reconcileUsb();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;

    return Scaffold(
      body: PageView(
        controller: _pageController,
        onPageChanged: (index) {
          setState(() {
            _currentIndex = index;
          });
          _reconcileUsb();
        },
        children: _pages,
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentIndex,
        onDestinationSelected: _onDestinationSelected,
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.phone_android_outlined),
            selectedIcon: const Icon(Icons.phone_android),
            label: l10n.text('subDevice'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.settings_outlined),
            selectedIcon: const Icon(Icons.settings),
            label: l10n.text('settings'),
          ),
        ],
      ),
    );
  }

  void _reconcileUsb() {
    final usb = widget.usb;
    if (usb != null) {
      unawaited(usb.dispatch(const ReconcileUsb()));
    }
  }
}
