import 'dart:async';

import 'package:bierliste/main.dart';
import 'package:bierliste/providers/sync_provider.dart';
import 'package:bierliste/providers/theme_provider.dart';
import 'package:bierliste/providers/user_provider.dart';
import 'package:bierliste/services/android_notification_service.dart';
import 'package:bierliste/services/user_service.dart';
import 'package:bierliste/services/user_settings_service.dart';
import 'package:bierliste/utils/navigation_helper.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/token_service.dart';

class AuthProvider with ChangeNotifier {
  bool _authenticated = false;
  String? _userEmail;
  bool _initialized = false;
  String? _authErrorMessage;

  bool get isAuthenticated => _authenticated;
  String? get userEmail => _userEmail;
  bool get isInitialized => _initialized;
  String? get authErrorMessage => _authErrorMessage;

  Future<void> initialize() async {
    final token = await TokenService.getAccessToken();
    final refresh = await TokenService.getRefreshToken();
    _userEmail = await TokenService.getUserEmail();
    _authErrorMessage = null;

    final email = _userEmail;
    _authenticated =
        email != null && token != null && token.isNotEmpty && refresh != null;

    SyncProvider? syncProvider;
    if (_authenticated && email != null) {
      final userProvider = Provider.of<UserProvider>(
        navigatorKey.currentContext!,
        listen: false,
      );
      final themeProvider = Provider.of<ThemeProvider>(
        navigatorKey.currentContext!,
        listen: false,
      );
      syncProvider = Provider.of<SyncProvider>(
        navigatorKey.currentContext!,
        listen: false,
      );
      await Future.wait([
        userProvider.restoreCachedUser(email),
        themeProvider.restoreCachedTheme(),
      ]);
      if (userProvider.user?.userId == null) {
        unawaited(userProvider.refreshProfile());
      }
    }

    _initialized = true;
    notifyListeners();
    if (syncProvider != null) unawaited(syncProvider.requestSync());
  }

  Future<void> login(
    String accessToken,
    String refreshToken,
    String userEmail,
  ) async {
    await TokenService.saveTokens(accessToken, refreshToken, userEmail);
    _authenticated = true;
    _userEmail = userEmail;
    _authErrorMessage = null;

    final userProvider = Provider.of<UserProvider>(
      navigatorKey.currentContext!,
      listen: false,
    );
    await userProvider.loadUser();

    final themeProvider = Provider.of<ThemeProvider>(
      navigatorKey.currentContext!,
      listen: false,
    );
    await themeProvider.loadTheme();

    final syncProvider = Provider.of<SyncProvider>(
      navigatorKey.currentContext!,
      listen: false,
    );
    unawaited(syncProvider.requestSync());

    notifyListeners();
  }

  Future<void> logout({String? reason}) async {
    final logoutReason = reason ?? _authErrorMessage;

    await AndroidNotificationService.instance.clearAuthenticatedSession();
    await TokenService.clearTokens();
    _authenticated = false;
    _userEmail = null;
    _authErrorMessage = null;

    await UserService.clear();
    await UserSettingsService.clearLocalSettings();

    if (onLogoutCallback != null) {
      onLogoutCallback!();
    }

    safeGlobalPushNamedAndRemoveUntil('/login', arguments: logoutReason);

    final themeProvider = Provider.of<ThemeProvider>(
      navigatorKey.currentContext!,
      listen: false,
    );
    themeProvider.initialize();

    final syncProvider = Provider.of<SyncProvider>(
      navigatorKey.currentContext!,
      listen: false,
    );
    syncProvider.initialize();

    notifyListeners();
  }

  void Function()? onLogoutCallback;
}
