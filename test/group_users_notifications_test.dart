import 'dart:io';

import 'package:flutter/rendering.dart';

import 'package:bierliste/models/counter_increment_result.dart';
import 'package:bierliste/models/group_member.dart';
import 'package:bierliste/models/user.dart';
import 'package:bierliste/models/group_settings.dart';
import 'package:bierliste/services/offline_group_settings_service.dart';
import 'package:bierliste/providers/auth_provider.dart';
import 'package:bierliste/providers/group_role_provider.dart';
import 'package:bierliste/providers/sync_provider.dart';
import 'package:bierliste/providers/user_provider.dart';
import 'package:bierliste/screens/group_users_page.dart';
import 'package:bierliste/services/connectivity_service.dart';
import 'package:bierliste/services/group_api_service.dart';
import 'package:bierliste/services/group_counter_api_service.dart';
import 'package:bierliste/services/offline_group_users_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:provider/provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Directory? tempDir;

  Future<void> resetTestState() async {
    ConnectivityService.testIsOnline = null;
    ConnectivityService.testIsDeviceOnline = null;
    ConnectivityService.testIsServerOnline = null;
    GroupApiService.testFetchGroupMembers = null;
    GroupCounterApiService.testSyncEvents = null;
    await Hive.close();
  }

  setUp(() async {
    await resetTestState();
    tempDir = await Directory.systemTemp.createTemp(
      'bierliste_group_users_notifications_',
    );
    Hive.init(tempDir!.path);
    await OfflineGroupSettingsService.saveGroupSettings(
      'max@example.com',
      5,
      const GroupSettings(
        name: 'Bierfreunde',
        pricePerStrich: 1.5,
        onlyWartsCanBookForOthers: true,
        allowArbitraryMoneySettlements: false,
        invitePermission: GroupInvitePermission.onlyWarts,
      ),
    );
  });

  Future<void> pumpUntilFound(
    WidgetTester tester,
    Finder finder, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final endTime = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(endTime)) {
      await tester.pump(const Duration(milliseconds: 100));
      if (finder.evaluate().isNotEmpty) {
        return;
      }
    }

    fail('Widget not found within timeout: $finder');
  }

  Future<void> pumpPage(WidgetTester tester, Widget widget) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(widget);
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
  }

  Future<void> saveMembers(WidgetTester tester, List<GroupMember> members) {
    return tester.runAsync(() async {
      await OfflineGroupUsersService.saveGroupMembers(
        'max@example.com',
        5,
        members,
      );
    });
  }

  tearDown(() async {
    await resetTestState();
    final directory = tempDir;
    if (directory != null && directory.existsSync()) {
      await directory.delete(recursive: true);
    }
    tempDir = null;
  });

  for (final width in [320.0, 360.0, 768.0]) {
    for (final scale in [1.0, 1.5]) {
      testWidgets(
        'full member names fit at width $width and text scale $scale',
        (tester) async {
          tester.view.physicalSize = Size(width, 1400);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          ConnectivityService.testIsOnline = () async => false;
          final names = ['Moritz Johannemann', 'W' * User.maxUsernameLength];
          await saveMembers(tester, [
            for (var i = 0; i < names.length; i++)
              GroupMember(
                userId: i + 1,
                username: names[i],
                strichCount: 123,
                role: GroupMemberRole.wart,
                outstandingAmount: 1234.56,
              ),
          ]);
          await pumpPage(
            tester,
            MultiProvider(
              providers: [
                ChangeNotifierProvider<AuthProvider>.value(
                  value: TestAuthProvider(userEmail: 'max@example.com'),
                ),
                ChangeNotifierProvider<UserProvider>.value(
                  value: TestUserProvider(
                    User(
                      email: 'max@example.com',
                      username: names.first,
                      lastUpdated: DateTime.utc(2026),
                      googleUser: false,
                      userId: 1,
                    ),
                  ),
                ),
                ChangeNotifierProvider<GroupRoleProvider>.value(
                  value: TestGroupRoleProvider(role: GroupMemberRole.wart),
                ),
                ChangeNotifierProvider<SyncProvider>.value(
                  value: TestSyncProvider(),
                ),
              ],
              child: MaterialApp(
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(scale)),
                  child: child!,
                ),
                home: const GroupUsersPage(
                  groupId: 5,
                  groupName: 'Bierfreunde',
                ),
              ),
            ),
          );
          expect(tester.takeException(), isNull);
          for (var i = 0; i < names.length; i++) {
            final finder = find.byKey(Key('memberUsername_${i + 1}'));
            final text = tester.widget<Text>(finder);
            expect(text.data, names[i]);
            expect(text.maxLines, isNull);
            expect(text.overflow, isNot(TextOverflow.ellipsis));
            final richText = find.descendant(
              of: finder,
              matching: find.byType(RichText),
            );
            final paragraph = tester.renderObject<RenderParagraph>(richText);
            expect(paragraph.didExceedMaxLines, isFalse);
            final card = tester.getRect(find.byKey(Key('memberCard_${i + 1}')));
            final rect = tester.getRect(finder);
            expect(rect.left, greaterThanOrEqualTo(card.left));
            expect(rect.right, lessThanOrEqualTo(card.right));
            expect(rect.bottom, lessThanOrEqualTo(card.bottom));
            final balance = tester.getRect(
              find.byKey(Key('memberBalance_${i + 1}')),
            );
            final amount = tester.getRect(
              find.byKey(Key('memberBalanceAmount_${i + 1}')),
            );
            final count = tester.getRect(
              find.byKey(Key('memberBalanceCount_${i + 1}')),
            );
            final menu = tester.getRect(
              find.byKey(Key('memberActionsMenu_${i + 1}')),
            );
            expect(rect.right, lessThanOrEqualTo(balance.left));
            expect(amount.bottom, lessThanOrEqualTo(count.top));
            expect(balance.right, lessThanOrEqualTo(menu.left));
            expect(
              tester.getSize(find.byKey(Key('memberSummary_${i + 1}'))).height,
              greaterThanOrEqualTo(48),
            );
            expect(find.byKey(Key('memberRoleBadge_${i + 1}')), findsOneWidget);
          }
        },
      );
    }
  }

  for (final hasPrice in [true, false]) {
    testWidgets(
      'balances use user-facing signs and honest credit values with price=$hasPrice',
      (tester) async {
        ConnectivityService.testIsOnline = () async => false;
        if (!hasPrice) {
          await tester.runAsync(
            () => OfflineGroupSettingsService.clearGroupSettings(
              'max@example.com',
              5,
            ),
          );
        }
        await saveMembers(tester, const [
          GroupMember(
            userId: 1,
            username: 'Guthaben',
            strichCount: -7,
            role: GroupMemberRole.wart,
            outstandingAmount: 0,
          ),
          GroupMember(
            userId: 2,
            username: 'Offene Striche',
            strichCount: 5,
            role: GroupMemberRole.member,
            outstandingAmount: 7.5,
          ),
          GroupMember(
            userId: 3,
            username: 'Neutral',
            strichCount: 0,
            role: GroupMemberRole.member,
            outstandingAmount: 0,
          ),
        ]);
        await pumpPage(
          tester,
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthProvider>.value(
                value: TestAuthProvider(userEmail: 'max@example.com'),
              ),
              ChangeNotifierProvider<UserProvider>.value(
                value: TestUserProvider(
                  User(
                    email: 'max@example.com',
                    username: 'Guthaben',
                    lastUpdated: DateTime.utc(2026),
                    googleUser: false,
                    userId: 1,
                  ),
                ),
              ),
              ChangeNotifierProvider<GroupRoleProvider>.value(
                value: TestGroupRoleProvider(role: GroupMemberRole.wart),
              ),
              ChangeNotifierProvider<SyncProvider>.value(
                value: TestSyncProvider(),
              ),
            ],
            child: const MaterialApp(
              home: GroupUsersPage(groupId: 5, groupName: 'Bierfreunde'),
            ),
          ),
        );
        expect(
          tester
              .widget<Text>(find.byKey(const Key('memberBalanceAmount_1')))
              .data,
          hasPrice ? '+10,50 €' : '+7 Striche',
        );
        expect(
          tester
              .widget<Text>(find.byKey(const Key('memberBalanceAmount_2')))
              .data,
          '-7,50 €',
        );
        expect(
          tester
              .widget<Text>(find.byKey(const Key('memberBalanceAmount_3')))
              .data,
          '0,00 €',
        );
        expect(find.text('+7 Striche'), findsOneWidget);
        expect(find.text('-5 Striche'), findsOneWidget);
        expect(find.text('Du'), findsOneWidget);
        expect(find.byKey(const Key('memberOwnLabel_1')), findsOneWidget);
        expect(find.byTooltip('Bierlistenwart'), findsOneWidget);
        expect(find.byKey(const Key('memberRoleBadge_1')), findsOneWidget);
        expect(find.byKey(const Key('memberRoleBadge_2')), findsNothing);
        expect(find.text('Schulden'), findsNothing);
        expect(find.text('Ausgeglichen'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final (online, hasPrice) in [
    (true, true),
    (false, true),
    (false, false),
  ]) {
    testWidgets(
      'booking 100 striche refreshes the balance (online=$online, price=$hasPrice)',
      (tester) async {
        ConnectivityService.testIsOnline = () async => online;
        if (!hasPrice) {
          await tester.runAsync(
            () => OfflineGroupSettingsService.clearGroupSettings(
              'max@example.com',
              5,
            ),
          );
        }
        const member = GroupMember(
          userId: 2,
          username: 'Mia',
          strichCount: 5,
          outstandingAmount: 7.5,
          role: GroupMemberRole.member,
        );
        await saveMembers(tester, [member]);
        final calls = <(int, int, int)>[];
        GroupCounterApiService.testSyncEvents = (operations) async {
          final operation = operations.single;
          calls.add((
            operation.groupId,
            operation.payload['targetUserId'] as int,
            operation.payload['amount'] as int,
          ));
          final counter = CounterIncrementResult(
            count: 105,
            incrementRequestId: 42,
            undoExpiresAt: DateTime.now().add(const Duration(seconds: 30)),
          );
          return [
            {
              'clientEventId': operation.clientEventId,
              'status': 'applied',
              'serverStateDelta': counter.toJson(),
            },
          ];
        };
        final result = await tester.runAsync(
          () => OfflineGroupUsersService.incrementMemberCounter(
            'max@example.com',
            5,
            member,
            100,
            affectsCurrentUser: false,
          ),
        );
        expect(result!.errorMessage, isNull);
        expect(result.hasPendingSync, isTrue);
        expect(calls, isEmpty);
        if (online) {
          expect(
            await tester.runAsync(
              () => OfflineGroupUsersService.syncPendingOperations(
                'max@example.com',
              ),
            ),
            isTrue,
          );
        }
        expect(calls, online ? [(5, 2, 100)] : isEmpty);
        expect(result.members.single.strichCount, 105);
        expect(result.members.single.outstandingAmount, isNull);
        await tester.runAsync(Hive.close);
        ConnectivityService.testIsOnline = () async => false;
        await pumpPage(
          tester,
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthProvider>.value(
                value: TestAuthProvider(userEmail: 'max@example.com'),
              ),
              ChangeNotifierProvider<UserProvider>.value(
                value: TestUserProvider(null),
              ),
              ChangeNotifierProvider<GroupRoleProvider>.value(
                value: TestGroupRoleProvider(role: GroupMemberRole.wart),
              ),
              ChangeNotifierProvider<SyncProvider>.value(
                value: TestSyncProvider(),
              ),
            ],
            child: const MaterialApp(home: GroupUsersPage(groupId: 5)),
          ),
        );
        expect(find.text('-105 Striche'), findsOneWidget);
        expect(find.text('-7,50 €'), findsNothing);
        expect(
          find.text('-157,50 €'),
          hasPrice ? findsOneWidget : findsNothing,
        );
      },
    );
  }

  testWidgets('wart sees reminder status and can open send dialog from menu', (
    tester,
  ) async {
    ConnectivityService.testIsOnline = () async => false;
    final members = [
      GroupMember(
        userId: 1,
        username: 'Max',
        strichCount: 0,
        role: GroupMemberRole.wart,
        outstandingAmount: 0,
        canReceiveNotification: true,
        hasPendingNotification: false,
        lastNotificationSentAt: DateTime.parse('2026-03-25T08:00:00Z'),
        lastNotificationConfirmedAt: DateTime.parse('2026-03-25T08:30:00Z'),
      ),
      GroupMember(
        userId: 2,
        username: 'Mia',
        strichCount: 4,
        role: GroupMemberRole.member,
        outstandingAmount: 3.5,
        canReceiveNotification: true,
        hasPendingNotification: true,
        lastNotificationSentAt: DateTime.parse('2026-03-27T11:45:00Z'),
      ),
      GroupMember(
        userId: 3,
        username: 'Ben',
        strichCount: 1,
        role: GroupMemberRole.member,
        outstandingAmount: 1.2,
        canReceiveNotification: false,
        hasPendingNotification: false,
        lastNotificationSentAt: DateTime.parse('2026-03-26T09:15:00Z'),
        lastNotificationConfirmedAt: DateTime.parse('2026-03-26T10:05:00Z'),
      ),
    ];

    await saveMembers(tester, members);

    await pumpPage(
      tester,
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>.value(
            value: TestAuthProvider(userEmail: 'max@example.com'),
          ),
          ChangeNotifierProvider<UserProvider>.value(
            value: TestUserProvider(
              User(
                email: 'max@example.com',
                username: 'Max',
                lastUpdated: DateTime.utc(2026, 3, 27),
                googleUser: false,
                userId: 1,
              ),
            ),
          ),
          ChangeNotifierProvider<GroupRoleProvider>.value(
            value: TestGroupRoleProvider(role: GroupMemberRole.wart),
          ),
          ChangeNotifierProvider<SyncProvider>.value(value: TestSyncProvider()),
        ],
        child: const MaterialApp(
          home: GroupUsersPage(groupId: 5, groupName: 'Bierfreunde'),
        ),
      ),
    );

    expect(find.text('-6,00 €'), findsOneWidget);
    expect(find.byKey(const Key('memberNotificationStatus_1')), findsOneWidget);
    expect(find.byKey(const Key('memberNotificationStatus_2')), findsOneWidget);
    expect(find.textContaining('offen'), findsOneWidget);
    expect(find.byKey(const Key('memberNotificationStatus_3')), findsOneWidget);
    expect(find.textContaining('bestätigt'), findsNWidgets(2));

    expect(find.byKey(const Key('memberOwnLabel_1')), findsOneWidget);
    expect(find.byKey(const Key('memberOwnLabel_2')), findsNothing);
    expect(find.byKey(const Key('memberOwnUsernameHighlight_1')), findsNothing);
    expect(find.byKey(const Key('memberOwnUsernameHighlight_2')), findsNothing);

    await tester.tap(find.byKey(const Key('memberActionsMenu_3')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('memberNotificationMenuAction_3')),
      findsNothing,
    );
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('memberActionsMenu_2')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('memberNotificationMenuAction_2')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('memberNotificationMenuAction_2')));
    await tester.pump();
    await pumpUntilFound(
      tester,
      find.byKey(const Key('sendGroupNotificationMessageField')),
    );

    expect(
      find.byKey(const Key('sendGroupNotificationMessageField')),
      findsOneWidget,
    );
    expect(find.text('Bring heute 6,00€ mit'), findsOneWidget);
  });

  testWidgets(
    'normal member does not see notification details in member overview',
    (tester) async {
      ConnectivityService.testIsOnline = () async => false;
      final members = [
        GroupMember(
          userId: 2,
          username: 'Mia',
          strichCount: 4,
          role: GroupMemberRole.member,
          outstandingAmount: 3.5,
          canReceiveNotification: true,
          hasPendingNotification: true,
          lastNotificationSentAt: DateTime.parse('2026-03-27T11:45:00Z'),
        ),
      ];

      await saveMembers(tester, members);

      await pumpPage(
        tester,
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(
              value: TestAuthProvider(userEmail: 'max@example.com'),
            ),
            ChangeNotifierProvider<UserProvider>.value(
              value: TestUserProvider(
                User(
                  email: 'max@example.com',
                  username: 'Max',
                  lastUpdated: DateTime.utc(2026, 3, 27),
                  googleUser: false,
                  userId: 99,
                ),
              ),
            ),
            ChangeNotifierProvider<GroupRoleProvider>.value(
              value: TestGroupRoleProvider(role: GroupMemberRole.member),
            ),
            ChangeNotifierProvider<SyncProvider>.value(
              value: TestSyncProvider(),
            ),
          ],
          child: const MaterialApp(
            home: GroupUsersPage(groupId: 5, groupName: 'Bierfreunde'),
          ),
        ),
      );

      expect(find.byKey(const Key('memberNotificationStatus_2')), findsNothing);
      expect(find.textContaining('offen'), findsNothing);
      expect(find.textContaining('bestätigt'), findsNothing);
      expect(find.byKey(const Key('memberOwnLabel_2')), findsNothing);
      expect(
        find.byKey(const Key('memberOwnUsernameHighlight_2')),
        findsNothing,
      );
    },
  );

  testWidgets('own label depends on userId and not on matching username', (
    tester,
  ) async {
    ConnectivityService.testIsOnline = () async => false;
    final members = [
      GroupMember(
        userId: 2,
        username: 'Max',
        strichCount: 1,
        role: GroupMemberRole.member,
      ),
    ];

    await saveMembers(tester, members);

    await pumpPage(
      tester,
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>.value(
            value: TestAuthProvider(userEmail: 'max@example.com'),
          ),
          ChangeNotifierProvider<UserProvider>.value(
            value: TestUserProvider(
              User(
                email: 'max@example.com',
                username: 'Max',
                lastUpdated: DateTime.utc(2026, 3, 27),
                googleUser: false,
                userId: 99,
              ),
            ),
          ),
          ChangeNotifierProvider<GroupRoleProvider>.value(
            value: TestGroupRoleProvider(role: GroupMemberRole.wart),
          ),
          ChangeNotifierProvider<SyncProvider>.value(value: TestSyncProvider()),
        ],
        child: const MaterialApp(
          home: GroupUsersPage(groupId: 5, groupName: 'Bierfreunde'),
        ),
      ),
    );

    expect(find.byKey(const Key('memberOwnLabel_2')), findsNothing);
    expect(find.byKey(const Key('memberOwnUsernameHighlight_2')), findsNothing);
  });
}

class TestAuthProvider extends AuthProvider {
  TestAuthProvider({required String? userEmail}) : _testUserEmail = userEmail;

  final String? _testUserEmail;

  @override
  bool get isAuthenticated => true;

  @override
  String? get userEmail => _testUserEmail;
}

class TestUserProvider extends UserProvider {
  TestUserProvider(this.testUser);

  final User? testUser;

  @override
  User? get user => testUser;
}

class TestGroupRoleProvider extends GroupRoleProvider {
  TestGroupRoleProvider({required this.role});

  final GroupMemberRole role;

  @override
  GroupMemberRole? roleForGroup(int groupId) => role;

  @override
  Future<void> loadRole(
    String userEmail,
    int groupId, {
    bool forceRefresh = false,
  }) async {}
}

class TestSyncProvider extends SyncProvider {
  @override
  void initialize() {}

  @override
  bool get isAppOnline => false;

  @override
  bool get isSyncing => false;

  @override
  bool get hasPendingSync => false;
}
