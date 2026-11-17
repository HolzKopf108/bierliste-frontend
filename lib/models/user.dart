import 'package:hive/hive.dart';

part 'user.g.dart';

@HiveType(typeId: 2)
class User extends HiveObject {
  static const maxUsernameLength = 25;

  static String? validateUsername(String? value) {
    final name = value?.trim() ?? '';
    if (name.length < 3) return 'Benutzername zu kurz';
    if (name.length > maxUsernameLength) {
      return 'Benutzername darf maximal 25 Zeichen lang sein';
    }
    return null;
  }

  @HiveField(0)
  String email;

  @HiveField(1)
  String username;

  @HiveField(2)
  DateTime lastUpdated;

  @HiveField(3)
  bool googleUser;

  @HiveField(4)
  int? userId;

  User({
    required this.email,
    required this.username,
    required this.lastUpdated,
    required this.googleUser,
    this.userId,
  });
}
