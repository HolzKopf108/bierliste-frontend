import 'package:bierliste/models/user.dart';
import 'package:bierliste/services/user_api_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:hive/hive.dart';

import 'connectivity_service.dart';
import 'token_service.dart';

class UserService {
  static const _boxName = 'user_box';
  static const _key = 'current_user';

  static Future<Box<User>> _openBox() async {
    if (Hive.isBoxOpen(_boxName)) {
      return Hive.box<User>(_boxName);
    } else {
      return await Hive.openBox<User>(_boxName);
    }
  }

  static Future<User?> load() async {
    final box = await _openBox();
    final user = box.get(_key);

    if (user != null) {
      try {
        final data = user.userId == null
            ? await UserApiService().getUser()
            : await UserApiService().updateUsername(
                username: user.username,
                lastUpdated: user.lastUpdated,
                googleUser: user.googleUser,
              );
        if (data == null) {
          return user;
        }
        user.userId = _readOptionalUserId(data) ?? user.userId;
        user.username = data['username'];
        user.lastUpdated = DateTime.parse(data['lastUpdated']);
        await user.save();

        return user;
      } catch (_) {
        return user;
      }
    } else {
      try {
        final data = await UserApiService().getUser();

        if (data == null) {
          return null;
        }

        final newUser = User(
          email: data['email'],
          username: data['username'],
          lastUpdated: DateTime.parse(data['lastUpdated']),
          googleUser: data['googleUser'],
          userId: _readOptionalUserId(data),
        );
        await box.put(_key, newUser);
        return newUser;
      } catch (e) {
        debugPrint(e.toString());
        return null;
      }
    }
  }

  static Future<User?> loadCached(String email) async {
    final user = (await _openBox()).get(_key);
    return user?.email.toLowerCase() == email.toLowerCase() ? user : null;
  }

  static Future<User?> fetchCurrent() async {
    final email = await TokenService.getUserEmail();
    if (email == null) return null;
    final data = await UserApiService().getUser().timeout(
      ConnectivityService.interactiveTimeout,
    );
    if (data == null ||
        await TokenService.getUserEmail() != email ||
        data['email']?.toString().toLowerCase() != email.toLowerCase()) {
      return null;
    }
    final user = User(
      email: data['email'],
      username: data['username'],
      lastUpdated: DateTime.parse(data['lastUpdated']),
      googleUser: data['googleUser'],
      userId: _readOptionalUserId(data),
    );
    await (await _openBox()).put(_key, user);
    return user;
  }

  static Future<void> updateUsername(String newUsername) async {
    final box = await _openBox();
    final user = box.get(_key);
    if (user == null) throw StateError('Profil nicht geladen');
    final data = await UserApiService()
        .updateUsername(
          username: newUsername,
          lastUpdated: DateTime.now(),
          googleUser: user.googleUser,
        )
        .timeout(ConnectivityService.interactiveTimeout);
    if (data == null) {
      throw StateError('Benutzername konnte nicht bestätigt werden');
    }
    user.userId = _readOptionalUserId(data) ?? user.userId;
    user.username = data['username'];
    user.lastUpdated = DateTime.parse(data['lastUpdated']);
    await user.save();
  }

  static Future<String?> updatePassword(String newPassword) async {
    return await UserApiService().updatePassword(
      newPassword: newPassword,
      lastUpdated: DateTime.now(),
    );
  }

  static Future<void> clear() async {
    final box = await _openBox();
    await box.delete(_key);
  }

  static Future<DeleteAccountResult> deleteAccount() async {
    return UserApiService().deleteAccount();
  }

  static int? _readOptionalUserId(Map<String, dynamic> data) {
    final value = data['userId'] ?? data['id'];
    if (value == null) {
      return null;
    }

    if (value is int) {
      return value;
    }

    if (value is num) {
      return value.toInt();
    }

    if (value is String) {
      return int.tryParse(value.trim());
    }

    return null;
  }
}
