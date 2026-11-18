import 'dart:async';

import 'package:material_ui/material_ui.dart';

final visiblePageRouteObserver = RouteObserver<PageRoute<dynamic>>();

mixin VisiblePageRefresh<T extends StatefulWidget> on State<T>
    implements RouteAware {
  late final AppLifecycleListener _lifecycleListener;
  PageRoute<dynamic>? _route;
  bool _routeIsVisible = false;
  bool? _isPageVisible;
  Timer? _refreshTimer;

  bool get isPageVisible => _isPageVisible == true;
  Duration? get visibleRefreshInterval => null;

  void refreshVisiblePage();

  void refreshVisiblePagePeriodically() {}

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(
      onStateChange: (_) => _updatePageVisibility(),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute<dynamic> && route != _route) {
      visiblePageRouteObserver.unsubscribe(this);
      _route = route;
      visiblePageRouteObserver.subscribe(this, route);
    }
  }

  @override
  void didPush() => _setRouteVisible(_route?.isCurrent == true);

  @override
  void didPopNext() => _setRouteVisible(true);

  @override
  void didPushNext() => _setRouteVisible(false);

  @override
  void didPop() => _setRouteVisible(false);

  void _setRouteVisible(bool isVisible) {
    _routeIsVisible = isVisible;
    _updatePageVisibility();
  }

  void _updatePageVisibility() {
    if (_route == null) return;
    final lifecycleState = WidgetsBinding.instance.lifecycleState;
    final isVisible =
        _routeIsVisible &&
        (lifecycleState == null || lifecycleState == AppLifecycleState.resumed);
    final wasVisible = _isPageVisible;
    if (wasVisible == isVisible) return;

    _isPageVisible = isVisible;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    if (!isVisible) return;

    if (wasVisible == false) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && isPageVisible) refreshVisiblePage();
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }

    final interval = visibleRefreshInterval;
    if (interval != null) {
      _refreshTimer = Timer.periodic(interval, (_) {
        if (isPageVisible) refreshVisiblePagePeriodically();
      });
    }
  }

  @override
  void dispose() {
    visiblePageRouteObserver.unsubscribe(this);
    _refreshTimer?.cancel();
    _lifecycleListener.dispose();
    super.dispose();
  }
}
