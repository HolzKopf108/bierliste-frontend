import 'dart:async';
import 'dart:typed_data';

import 'package:bierliste/main.dart';
import 'package:bierliste/models/group.dart';
import 'package:bierliste/models/user.dart';
import 'package:bierliste/models/user_settings.dart';
import 'package:bierliste/providers/auth_provider.dart';
import 'package:bierliste/providers/sync_provider.dart';
import 'package:bierliste/providers/theme_provider.dart';
import 'package:bierliste/providers/user_provider.dart';
import 'package:bierliste/screens/loading_page.dart';
import 'package:bierliste/services/group_api_service.dart';
import 'package:bierliste/services/invite_link_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('restores a cached group without waiting for network or sync', (
    tester,
  ) async {
    const email = 'offline@example.com';
    SharedPreferences.setMockInitialValues({'favoriteGroupId': 5});
    FlutterSecureStorage.setMockInitialValues({
      'accessToken': 'saved-access',
      'refreshToken': 'saved-refresh',
      'userEmail': email,
    });
    Hive.registerAdapter(UserAdapter());
    Hive.registerAdapter(UserSettingsAdapter());
    await Hive.openBox<UserSettings>('user_settings_box', bytes: Uint8List(0));
    final users = await Hive.openBox<User>('user_box', bytes: Uint8List(0));
    await users.put(
      'current_user',
      User(
        email: email,
        username: 'Max',
        lastUpdated: DateTime.utc(2026),
        googleUser: false,
        userId: 17,
      ),
    );
    addTearDown(Hive.close);
    final api = StartupGroupApi();
    await api.refreshGroupList(email);
    expect(await api.cachedGroups('another@example.com'), isNull);
    api.offline = true;
    final sync = StartupSync();
    addTearDown(sync.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AuthProvider()),
          ChangeNotifierProvider(create: (_) => ThemeProvider()),
          ChangeNotifierProvider(create: (_) => UserProvider()),
          ChangeNotifierProvider<SyncProvider>.value(value: sync),
          Provider(create: (_) => InviteLinkService()),
        ],
        child: MaterialApp(
          navigatorKey: navigatorKey,
          home: LoadingPage(groupApiService: api),
          onGenerateRoute: (settings) => MaterialPageRoute<void>(
            settings: settings,
            builder: (_) => Text(
              '${settings.name}: ${(settings.arguments as Map)['groupId']}',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('/groupDetail: 5'), findsOneWidget);
    expect(api.requests, 1);
    expect(sync.started, isTrue);
    expect(sync.result.isCompleted, isFalse);
    sync.result.complete(false);
  });
}

class StartupGroupApi extends GroupApiService {
  int requests = 0;
  bool offline = false;

  @override
  Future<List<Group>> listGroups() async {
    requests++;
    if (offline) throw GroupApiException('offline');
    return const [Group(id: 5, name: 'Bierfreunde')];
  }
}

class StartupSync extends SyncProvider {
  final result = Completer<bool>();
  bool started = false;

  @override
  void initialize() {}

  @override
  Future<bool> requestSync({bool refreshPendingStatus = true}) {
    started = true;
    return result.future;
  }
}
