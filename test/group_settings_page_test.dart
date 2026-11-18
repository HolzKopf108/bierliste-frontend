import 'dart:io';

import 'package:bierliste/models/group_member.dart';
import 'package:bierliste/models/group_settings.dart';
import 'package:bierliste/providers/auth_provider.dart';
import 'package:bierliste/providers/group_role_provider.dart';
import 'package:bierliste/providers/sync_provider.dart';
import 'package:bierliste/screens/group_settings_page.dart';
import 'package:bierliste/services/connectivity_service.dart';
import 'package:bierliste/services/group_settings_api_service.dart';
import 'package:bierliste/services/offline_group_settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'group_users_notifications_test.dart'
    show TestAuthProvider, TestGroupRoleProvider, TestSyncProvider;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'group_settings_material_',
    );
    Hive.init(directory.path);
    ConnectivityService.testIsOnline = () async => false;
    await OfflineGroupSettingsService.saveGroupSettings(
      'settings@example.com',
      5,
      const GroupSettings(
        name: 'Bierfreunde',
        pricePerStrich: 1.5,
        onlyWartsCanBookForOthers: true,
        allowArbitraryMoneySettlements: false,
        invitePermission: GroupInvitePermission.onlyWarts,
      ),
    );
    GroupSettingsApiService.testFetchGroupSettings = (_) async =>
        const GroupSettings(
          name: 'Bierfreunde',
          pricePerStrich: 1.5,
          onlyWartsCanBookForOthers: true,
          allowArbitraryMoneySettlements: false,
          invitePermission: GroupInvitePermission.onlyWarts,
        );
  });

  tearDown(() async {
    ConnectivityService.testIsOnline = null;
    GroupSettingsApiService.testFetchGroupSettings = null;
    await Hive.close();
    await directory.delete(recursive: true);
  });

  for (final role in [GroupMemberRole.wart, GroupMemberRole.member]) {
    for (final dark in [false, true]) {
      testWidgets(
        'settings have visible Material ink for $role in dark=$dark',
        (tester) async {
          final sync = TestSyncProvider();
          addTearDown(sync.dispose);
          await tester.runAsync(() async {
            await tester.pumpWidget(
              MultiProvider(
                providers: [
                  ChangeNotifierProvider<AuthProvider>.value(
                    value: TestAuthProvider(userEmail: 'settings@example.com'),
                  ),
                  ChangeNotifierProvider<GroupRoleProvider>.value(
                    value: TestGroupRoleProvider(role: role),
                  ),
                  ChangeNotifierProvider<SyncProvider>.value(value: sync),
                ],
                child: MaterialApp(
                  theme: dark ? ThemeData.dark() : ThemeData.light(),
                  home: const GroupSettingsPage(groupId: 5),
                ),
              ),
            );
            await Future<void>.delayed(const Duration(milliseconds: 100));
          });
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final tileFinder = find.widgetWithText(
            ListTile,
            'Nur Bierlistenwarte dürfen für andere buchen',
          );
          expect(tileFinder, findsOneWidget);
          final context = tester.element(tileFinder);
          final material = context.findAncestorWidgetOfExactType<Material>()!;
          expect(
            material.color,
            Theme.of(context).colorScheme.surfaceContainerLowest,
          );
          final before = tester
              .widget<Switch>(
                find.descendant(of: tileFinder, matching: find.byType(Switch)),
              )
              .value;
          await tester.ensureVisible(tileFinder);
          await tester.tap(
            find.descendant(
              of: tileFinder,
              matching: find.text(
                'Nur Bierlistenwarte dürfen für andere buchen',
              ),
            ),
          );
          await tester.pumpAndSettle();
          final after = tester
              .widget<Switch>(
                find.descendant(of: tileFinder, matching: find.byType(Switch)),
              )
              .value;
          expect(after, role == GroupMemberRole.wart ? !before : before);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  }
}
