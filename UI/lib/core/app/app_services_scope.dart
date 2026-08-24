import 'package:flutter/widgets.dart';

import 'app_dependencies.dart';

class AppServicesScope extends InheritedWidget {
  const AppServicesScope({
    super.key,
    required this.dependencies,
    required super.child,
  });

  final AppDependencies dependencies;

  static AppDependencies? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<AppServicesScope>()
      ?.dependencies;

  @override
  bool updateShouldNotify(AppServicesScope oldWidget) =>
      oldWidget.dependencies != dependencies;
}
