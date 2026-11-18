import 'dart:async';

import 'package:bierliste/models/group.dart';
import 'package:bierliste/screens/group_overview_page.dart';
import 'package:bierliste/services/group_api_service.dart';
import 'package:bierliste/utils/visible_page_refresh.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:provider/provider.dart';
import 'package:bierliste/providers/sync_provider.dart';

class OverviewSyncProvider extends SyncProvider {
  @override
  void initialize() {}
}

Widget withSync(Widget child) => ChangeNotifierProvider<SyncProvider>(
  create: (_) => OverviewSyncProvider(),
  child: child,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('old join per groupId ui is removed from group overview', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(
      withSync(
        MaterialApp(
          home: GroupOverviewPage(groupApiService: EmptyGroupApiService()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.group_add), findsNothing);
    expect(find.text('Gruppe beitreten'), findsNothing);
    expect(
      find.text('Erstelle eine neue Gruppe oder öffne einen Einladungslink.'),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.settings), findsOneWidget);
  });

  testWidgets('group overview opens personal settings from app bar', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(
      withSync(
        MaterialApp(
          routes: {
            '/settings': (_) =>
                const Scaffold(body: Text('Persönliche Einstellungen')),
          },
          home: GroupOverviewPage(groupApiService: EmptyGroupApiService()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.settings));
    await tester.pumpAndSettle();

    expect(find.text('Persönliche Einstellungen'), findsOneWidget);
  });

  testWidgets('group overview keeps its list while refreshing on return', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final navigatorKey = GlobalKey<NavigatorState>();
    final groups = RefreshableGroupApiService();

    await tester.pumpWidget(
      withSync(
        MaterialApp(
          navigatorKey: navigatorKey,
          navigatorObservers: [visiblePageRouteObserver],
          routes: {'/settings': (_) => const Scaffold()},
          home: GroupOverviewPage(groupApiService: groups),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Bierfreunde'), findsOneWidget);

    final reload = Completer<List<Group>>();
    groups.response = reload.future;
    await tester.tap(find.byIcon(Icons.settings));
    await tester.pumpAndSettle();
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();

    expect(groups.requests, 2);
    expect(find.text('Bierfreunde'), findsOneWidget);
    reload.completeError(GroupApiException('Keine Verbindung'));
    await tester.pumpAndSettle();
    expect(find.text('Bierfreunde'), findsOneWidget);

    groups.response = Future.value(const [Group(id: 2, name: 'Neue Runde')]);
    await tester.tap(find.byIcon(Icons.settings));
    await tester.pumpAndSettle();
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();

    expect(groups.requests, 3);
    expect(find.text('Neue Runde'), findsOneWidget);
    expect(find.text('Bierfreunde'), findsNothing);
  });
}

class EmptyGroupApiService extends GroupApiService {
  @override
  Future<List<Group>> listGroups() async => const [];
}

class RefreshableGroupApiService extends GroupApiService {
  Future<List<Group>> response = Future.value(const [
    Group(id: 1, name: 'Bierfreunde'),
  ]);
  int requests = 0;

  @override
  Future<List<Group>> listGroups() {
    requests++;
    return response;
  }
}
