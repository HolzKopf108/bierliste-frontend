import 'package:bierliste/main.dart';
import 'package:bierliste/providers/auth_provider.dart';
import 'package:material_ui/material_ui.dart';
import 'package:bierliste/models/user.dart';
import 'package:bierliste/services/user_service.dart';
import 'package:provider/provider.dart';

class UserProvider with ChangeNotifier {
  User? _user;
  bool _loaded = false;

  User? get user => _user;
  bool get isLoaded => _loaded;

  Future<void> restoreCachedUser(String email) async {
    _user = await UserService.loadCached(email);
    _loaded = _user != null;
    notifyListeners();
  }

  Future<bool> refreshProfile() async {
    try {
      final profile = await UserService.fetchCurrent();
      if (profile == null) return false;
      _user = profile;
      _loaded = true;
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> loadUser() async {
    _user = await UserService.load();

    if (_user == null) {
      final authProvider = Provider.of<AuthProvider>(
        navigatorKey.currentContext!,
        listen: false,
      );
      await authProvider.logout();
      return;
    }

    _loaded = true;
    notifyListeners();
  }

  void clearUser() {
    _user = null;
    _loaded = false;
    notifyListeners();
  }

  Future<void> updateUsername(String username) async {
    await UserService.updateUsername(username);
    await loadUser();
  }
}
