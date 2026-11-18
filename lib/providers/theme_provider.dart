import 'package:material_ui/material_ui.dart';

import '../services/user_settings_service.dart';

class ThemeProvider extends ChangeNotifier {
  ThemeMode _themeMode = ThemeMode.system;
  ThemeMode get themeMode => _themeMode;

  void initialize() {
    _themeMode = ThemeMode.system;
    notifyListeners();
  }

  Future<void> loadTheme() async {
    final settings = await UserSettingsService.load();
    _applyTheme(settings.theme);
  }

  Future<void> restoreCachedTheme() async {
    final settings = await UserSettingsService.loadCached();
    _applyTheme(settings?.theme);
  }

  void _applyTheme(String? themeString) {
    _themeMode = ThemeMode.values.firstWhere(
      (mode) => mode.name == themeString,
      orElse: () => ThemeMode.system,
    );

    notifyListeners();
  }

  Future<void> setTheme(ThemeMode mode) async {
    _themeMode = mode;

    await UserSettingsService.updateSettings(theme: mode.name);

    notifyListeners();
  }
}
