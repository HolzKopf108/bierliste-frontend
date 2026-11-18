import 'dart:typed_data';

import 'package:bierliste/models/group_activity.dart';
import 'package:bierliste/services/offline_group_activity_service.dart';
import 'package:bierliste/utils/group_activity_formatter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';

void main() {
  test('activity cache discards older entries and obsolete cursors', () async {
    final box = await Hive.openBox('group_activity_cache', bytes: Uint8List(0));
    addTearDown(Hive.close);
    const email = 'offline@example.com';
    const groupId = 5;
    final response = GroupActivitiesResponse(
      items: List.generate(
        30,
        (index) => GroupActivity(
          id: 30 - index,
          timestamp: DateTime.utc(2026),
          type: ActivityType.strichIncremented,
          actorName: 'Max',
        ),
      ),
      nextCursor: 'page-after-30',
      limit: 30,
    );
    const key = 'group_activity_cache_${email}_$groupId';
    await box.put(key, response.toJson());

    final cached = await OfflineGroupActivityService.getGroupActivities(
      email,
      groupId,
    );
    expect(
      cached!.items.map((entry) => entry.id),
      List.generate(20, (index) => 30 - index),
    );
    expect(cached.nextCursor, isNull);
    expect(box.get(key)['items'], hasLength(20));

    await OfflineGroupActivityService.saveGroupActivities(
      email,
      groupId,
      GroupActivitiesResponse(
        items: response.items.take(20).toList(),
        nextCursor: 'page-after-20',
        limit: 20,
      ),
    );
    expect(
      (await OfflineGroupActivityService.getGroupActivities(
        email,
        groupId,
      ))!.nextCursor,
      'page-after-20',
    );
  });

  test('unknown activity types fall back to unknown', () {
    final activity = GroupActivity.fromJson({
      'id': 42,
      'timestamp': '2026-03-21T12:34:56Z',
      'type': 'SOMETHING_NEW',
      'actor': {'userId': 7, 'usernameSnapshot': 'Alex'},
    });

    expect(activity.type, ActivityType.unknown);
    expect(activity.actorName, 'Alex');
    expect(activity.meta['rawType'], 'SOMETHING_NEW');
  });

  test('group activities response parses items and cursor', () {
    final response = GroupActivitiesResponse.fromJson({
      'items': [
        {
          'id': 1,
          'timestamp': '2026-03-21T12:34:56Z',
          'type': 'USER_JOINED_GROUP',
          'actor': {'userId': 8, 'usernameSnapshot': 'Mia'},
        },
      ],
      'nextCursor': 'cursor-123',
    }, requestedLimit: 50);

    expect(response.items, hasLength(1));
    expect(response.nextCursor, 'cursor-123');
    expect(response.limit, 50);
  });

  test('formatter handles pluralization and self actions', () {
    final single = GroupActivity(
      id: 1,
      timestamp: DateTime(2026, 3, 21, 9, 5),
      type: ActivityType.strichIncremented,
      actorUserId: 5,
      actorName: 'Max',
      targetUserId: 5,
      targetName: 'Max',
      meta: const {'amount': 1},
    );
    final multiple = GroupActivity(
      id: 2,
      timestamp: DateTime(2026, 3, 21, 9, 10),
      type: ActivityType.strichIncremented,
      actorUserId: 5,
      actorName: 'Max',
      targetUserId: 8,
      targetName: 'Mia',
      meta: const {'amount': 2},
    );

    expect(
      GroupActivityFormatter.formatDescription(single),
      'Max hat sich 1 Strich gemacht.',
    );
    expect(
      GroupActivityFormatter.formatDescription(multiple),
      'Max hat Mia 2 Striche gemacht.',
    );
    expect(
      GroupActivityFormatter.formatTimestamp(single.timestamp),
      '21.03.2026 09:05',
    );
  });

  test('formatter handles undo activities', () {
    final activity = GroupActivity(
      id: 4,
      timestamp: DateTime(2026, 3, 21, 9, 20),
      type: ActivityType.strichIncrementUndone,
      actorUserId: 5,
      actorName: 'Max',
      targetUserId: 8,
      targetName: 'Mia',
      meta: const {
        'amount': 2,
        'mode': 'OTHER',
        'incrementRequestId': 123,
        'originalActivityId': 77,
      },
    );

    expect(
      GroupActivityFormatter.formatDescription(activity),
      'Max hat bei Mia 2 Striche rückgängig gemacht.',
    );
    expect(activity.meta['incrementRequestId'], 123);
    expect(activity.meta['originalActivityId'], 77);
  });

  test('formatter uses saldo wording for settlements', () {
    final moneyActivity = GroupActivity(
      id: 5,
      timestamp: DateTime(2026, 3, 21, 9, 25),
      type: ActivityType.moneyDeducted,
      actorUserId: 5,
      actorName: 'Max',
      targetUserId: 8,
      targetName: 'Mia',
      meta: const {'amountMoney': 2.5},
    );
    final stricheActivity = GroupActivity(
      id: 6,
      timestamp: DateTime(2026, 3, 21, 9, 30),
      type: ActivityType.stricheDeducted,
      actorUserId: 5,
      actorName: 'Max',
      targetUserId: 5,
      targetName: 'Max',
      meta: const {'amountStriche': 3},
    );

    expect(
      GroupActivityFormatter.formatDescription(moneyActivity),
      'Max hat bei Mia 2,50 € eingezahlt.',
    );
    expect(
      GroupActivityFormatter.formatDescription(stricheActivity),
      'Max hat 3 Striche verrechnet.',
    );
  });

  test('formatter renders settings changes with meta values', () {
    final activity = GroupActivity(
      id: 3,
      timestamp: DateTime(2026, 3, 21, 9, 15),
      type: ActivityType.groupSettingsChanged,
      actorName: 'Lena',
      meta: const {
        'changedFields': ['NAME', 'PRICE_PER_STRICH'],
        'oldSettings': {'name': 'Alt', 'pricePerStrich': 1.5},
        'newSettings': {'name': 'Neu', 'pricePerStrich': 2.0},
      },
    );

    expect(
      GroupActivityFormatter.formatDescription(activity),
      'Lena hat Einstellungen geändert: Name: Alt -> Neu, Preis pro Strich: 1,50 € -> 2,00 €.',
    );
  });

  test('formatter uses updated label for money settlement setting', () {
    final activity = GroupActivity(
      id: 7,
      timestamp: DateTime(2026, 3, 21, 9, 35),
      type: ActivityType.groupSettingsChanged,
      actorName: 'Lena',
      meta: const {
        'changedFields': ['ALLOW_ARBITRARY_MONEY_SETTLEMENTS'],
        'oldSettings': {'allowArbitraryMoneySettlements': false},
        'newSettings': {'allowArbitraryMoneySettlements': true},
      },
    );

    expect(
      GroupActivityFormatter.formatDescription(activity),
      'Lena hat Einstellungen geändert: Beliebige Einzahlungsbeträge erlaubt: Nein -> Ja.',
    );
  });

  test(
    'activity parsing prefers display name snapshots and handles null ids',
    () {
      final activity = GroupActivity.fromJson({
        'id': 8,
        'timestamp': '2026-03-21T12:40:56Z',
        'type': 'ROLE_GRANTED_WART',
        'actor': {'userId': 5, 'displayNameSnapshot': 'Max'},
        'target': {'userId': null},
        'targetDisplayNameSnapshot': 'Ehemaliges Mitglied',
      });

      expect(activity.actorUserId, 5);
      expect(activity.actorName, 'Max');
      expect(activity.targetUserId, isNull);
      expect(activity.targetName, 'Ehemaliges Mitglied');
      expect(
        GroupActivityFormatter.formatDescription(activity),
        'Max hat Ehemaliges Mitglied zum Bierlistenwart gemacht.',
      );
    },
  );

  test('activity parsing keeps former member actor snapshots readable', () {
    final activity = GroupActivity.fromJson({
      'id': 9,
      'timestamp': '2026-03-21T12:45:56Z',
      'type': 'USER_LEFT_GROUP',
      'actor': {'userId': null},
      'actorDisplayNameSnapshot': 'Ehemaliges Mitglied',
    });

    expect(activity.actorUserId, isNull);
    expect(activity.actorName, 'Ehemaliges Mitglied');
    expect(
      GroupActivityFormatter.formatDescription(activity),
      'Ehemaliges Mitglied hat die Gruppe verlassen.',
    );
  });
}
