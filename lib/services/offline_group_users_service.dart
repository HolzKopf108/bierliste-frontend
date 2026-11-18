import 'dart:async';

import 'package:bierliste/models/confirmed_counter_increment.dart';
import 'package:bierliste/models/counter_increment_result.dart';
import 'package:bierliste/models/group_member.dart';
import 'package:bierliste/models/pending_sync_operation.dart';
import 'package:bierliste/services/connectivity_service.dart';
import 'package:bierliste/services/group_api_service.dart';
import 'package:bierliste/services/group_counter_api_service.dart';
import 'package:bierliste/services/group_role_cache_service.dart';
import 'package:bierliste/services/http_service.dart';
import 'package:bierliste/services/offline_strich_service.dart';
import 'package:bierliste/services/pending_sync_queue_service.dart';
import 'package:bierliste/services/sync_debug_service.dart';
import 'package:hive/hive.dart';

class OfflineGroupUsersActionResult {
  final List<GroupMember> members;
  final bool hasPendingSync;
  final bool shouldReloadUi;
  final String? errorMessage;
  final String? localOperationId;

  const OfflineGroupUsersActionResult({
    required this.members,
    required this.hasPendingSync,
    this.shouldReloadUi = false,
    this.errorMessage,
    this.localOperationId,
  });
}

class OfflineGroupUsersService {
  static const _boxName = 'group_member_cache';
  static const _requestTimeout = ConnectivityService.interactiveTimeout;
  static const _moneySettlementTolerance = 0.0001;

  static Future<Box> _openBox() async {
    if (Hive.isBoxOpen(_boxName)) {
      return Hive.box(_boxName);
    } else {
      return Hive.openBox(_boxName);
    }
  }

  static Future<void> saveGroupMembers(
    String userEmail,
    int groupId,
    List<GroupMember> members, {
    List<PendingSyncOperation>? operations,
  }) async {
    final ledger =
        operations ?? await PendingSyncQueueService.getOperations(userEmail);
    final baseline = _applyLedgerDeltas(
      members,
      ledger,
      groupId,
      direction: -1,
    );
    final box = await _openBox();
    await box.put(
      _groupMembersKey(userEmail, groupId),
      baseline.map((member) => member.toJson()).toList(),
    );
  }

  static Future<List<GroupMember>?> getGroupMembers(
    String userEmail,
    int groupId,
  ) async {
    final box = await _openBox();
    final rawList = box.get(_groupMembersKey(userEmail, groupId));
    if (rawList is! List) {
      return null;
    }

    try {
      final baseline = rawList.map<GroupMember>((entry) {
        if (entry is! Map) {
          throw const FormatException('Ungültiger Cache-Eintrag');
        }

        return GroupMember.fromJson(Map<String, dynamic>.from(entry));
      }).toList();
      final ledger = await PendingSyncQueueService.getOperations(userEmail);
      return _applyLedgerDeltas(baseline, ledger, groupId);
    } catch (_) {
      await box.delete(_groupMembersKey(userEmail, groupId));
      return null;
    }
  }

  static Future<void> clearGroupMembers(String userEmail, int groupId) async {
    final box = await _openBox();
    await box.delete(_groupMembersKey(userEmail, groupId));
  }

  static Future<List<GroupMember>> refreshGroupMembers(
    String userEmail,
    int groupId, {
    Duration timeout = _requestTimeout,
  }) async {
    final operations = await PendingSyncQueueService.getOperations(userEmail);
    final revision = PendingSyncQueueService.revision(userEmail);
    if (operations.any(
      (operation) =>
          operation.groupId == groupId &&
          operation.status != 'failed' &&
          (_changesMemberStrichCount(operation) ||
              operation.operationType ==
                  PendingSyncOperation.incrementOwnCounter) &&
          (operation.status == 'syncing' || operation.retryCount > 0),
    )) {
      final cached = await getGroupMembers(userEmail, groupId);
      if (cached != null) return cached;
    }
    final backendMembers = await GroupApiService()
        .fetchGroupMembers(groupId)
        .timeout(timeout);
    if (PendingSyncQueueService.revision(userEmail) != revision) {
      final cached = await getGroupMembers(userEmail, groupId);
      if (cached != null) return cached;
    }
    final currentOperations = await PendingSyncQueueService.getOperations(
      userEmail,
    );
    final effectiveMembers = _applyOperationsOverlay(
      currentOperations,
      groupId,
      backendMembers,
    );
    await saveGroupMembers(
      userEmail,
      groupId,
      effectiveMembers,
      operations: currentOperations,
    );
    return effectiveMembers;
  }

  static Future<bool> syncGroupMembersInBackground(
    String userEmail,
    Iterable<int> groupIds, {
    Duration timeout = _requestTimeout,
  }) async {
    if (!await ConnectivityService.isOnline()) {
      return false;
    }

    try {
      for (final groupId in groupIds) {
        try {
          await refreshGroupMembers(userEmail, groupId, timeout: timeout);
        } on UnauthorizedException {
          rethrow;
        } catch (_) {}
      }

      return true;
    } on UnauthorizedException {
      rethrow;
    } catch (_) {
      return false;
    }
  }

  static Future<OfflineGroupUsersActionResult> promoteMember(
    String userEmail,
    int groupId,
    GroupMember member,
  ) async {
    final operation = await _queueRoleChange(
      userEmail,
      groupId,
      member,
      targetRole: GroupMemberRole.wart,
      operationType: PendingSyncOperation.promoteGroupMember,
    );
    return _syncQueuedRoleChangeIfPossible(
      userEmail,
      groupId,
      operation,
      fallbackErrorMessage:
          'Mitglied konnte nicht zum Bierlistenwart gemacht werden',
    );
  }

  static Future<OfflineGroupUsersActionResult> demoteMember(
    String userEmail,
    int groupId,
    GroupMember member,
  ) async {
    final operation = await _queueRoleChange(
      userEmail,
      groupId,
      member,
      targetRole: GroupMemberRole.member,
      operationType: PendingSyncOperation.demoteGroupMember,
    );
    return _syncQueuedRoleChangeIfPossible(
      userEmail,
      groupId,
      operation,
      fallbackErrorMessage: 'Bierlistenwart konnte nicht herabgestuft werden',
    );
  }

  static Future<OfflineGroupUsersActionResult> removeMember(
    String userEmail,
    int groupId,
    GroupMember member,
  ) async {
    var members = await _currentMembers(userEmail, groupId);

    if (!await ConnectivityService.isOnline()) {
      return OfflineGroupUsersActionResult(
        members: members,
        hasPendingSync: false,
        errorMessage: 'Keine Verbindung',
      );
    }

    try {
      await GroupApiService().removeMember(groupId, member.userId);
      try {
        await GroupRoleCacheService.refreshGroupRole(userEmail, groupId);
      } catch (_) {}

      try {
        members = await refreshGroupMembers(userEmail, groupId);
      } catch (_) {
        members = _removeMemberFromList(members, member.userId);
        await saveGroupMembers(userEmail, groupId, members);
      }

      return OfflineGroupUsersActionResult(
        members: members,
        hasPendingSync: false,
      );
    } on UnauthorizedException {
      rethrow;
    } on GroupApiException catch (e) {
      if (_isPermanentFailure(e.statusCode)) {
        try {
          members = await refreshGroupMembers(userEmail, groupId);
        } catch (_) {
          members = (await getGroupMembers(userEmail, groupId)) ?? members;
        }
        try {
          await GroupRoleCacheService.refreshGroupRole(userEmail, groupId);
        } catch (_) {}
      }

      return OfflineGroupUsersActionResult(
        members: members,
        hasPendingSync: false,
        shouldReloadUi: _shouldReloadUi(e.statusCode),
        errorMessage: _friendlyRemoveMemberError(e),
      );
    } catch (_) {
      return OfflineGroupUsersActionResult(
        members: members,
        hasPendingSync: false,
        errorMessage: 'Mitglied konnte nicht entfernt werden',
      );
    }
  }

  static Future<OfflineGroupUsersActionResult> settleMemberMoney(
    String userEmail,
    int groupId,
    GroupMember member,
    double amount, {
    required double pricePerStrich,
    required bool allowArbitraryMoneySettlements,
    required bool affectsCurrentUser,
  }) async {
    if (amount <= 0) {
      final members = await _currentMembers(userEmail, groupId);
      return OfflineGroupUsersActionResult(
        members: members,
        hasPendingSync: false,
        errorMessage: 'Ungültiger Betrag',
      );
    }

    final settlementStriche = calculateMoneySettlementStriche(
      amount,
      pricePerStrich,
      allowArbitraryMoneySettlements: allowArbitraryMoneySettlements,
    );
    if (settlementStriche == null) {
      final members = await _currentMembers(userEmail, groupId);
      return OfflineGroupUsersActionResult(
        members: members,
        hasPendingSync: false,
        errorMessage:
            'Betrag muss ein Vielfaches von ${_formatMoney(pricePerStrich)} € sein',
      );
    }

    return _queueMemberLedgerAction(
      userEmail,
      groupId,
      member,
      operationType: PendingSyncOperation.settleGroupMemberMoney,
      amount: amount,
      localStrichDelta: -settlementStriche,
      affectsCurrentUser: affectsCurrentUser,
      expectedPricePerStrich: pricePerStrich,
    );
  }

  static Future<OfflineGroupUsersActionResult> settleMemberStriche(
    String userEmail,
    int groupId,
    GroupMember member,
    int amount, {
    required bool affectsCurrentUser,
  }) async {
    if (amount <= 0) {
      final members = await _currentMembers(userEmail, groupId);
      return OfflineGroupUsersActionResult(
        members: members,
        hasPendingSync: false,
        errorMessage: 'Ungültige Anzahl',
      );
    }

    return _queueMemberLedgerAction(
      userEmail,
      groupId,
      member,
      operationType: PendingSyncOperation.settleGroupMemberStriche,
      amount: amount,
      localStrichDelta: -amount,
      affectsCurrentUser: affectsCurrentUser,
    );
  }

  static Future<OfflineGroupUsersActionResult> incrementMemberCounter(
    String userEmail,
    int groupId,
    GroupMember member,
    int amount, {
    required bool affectsCurrentUser,
  }) async {
    if (amount <= 0) {
      final members = await _currentMembers(userEmail, groupId);
      return OfflineGroupUsersActionResult(
        members: members,
        hasPendingSync: false,
        errorMessage: 'Ungültige Anzahl',
      );
    }

    return _queueMemberLedgerAction(
      userEmail,
      groupId,
      member,
      operationType: PendingSyncOperation.incrementGroupMemberCounter,
      amount: amount,
      localStrichDelta: amount,
      affectsCurrentUser: affectsCurrentUser,
    );
  }

  static Future<OfflineGroupUsersActionResult> undoMemberCounterIncrement(
    String userEmail,
    int groupId,
    GroupMember member,
    String localOperationId,
    int amount, {
    required bool affectsCurrentUser,
    required bool isSyncing,
  }) async {
    final members = await _currentMembers(userEmail, groupId);
    final confirmed = await OfflineStrichService.getConfirmedIncrement(
      userEmail,
      localOperationId,
      groupId: groupId,
    );
    final operations = await PendingSyncQueueService.getOperations(userEmail);
    final existingUndoOperation = _findCounterUndoOperation(
      operations,
      localOperationId,
    );
    SyncDebugService.log(
      'OfflineGroupUsersService',
      'undo member counter requested',
      details: {
        'userEmail': userEmail,
        'groupId': groupId,
        'targetUserId': member.userId,
        'localOperationId': localOperationId,
        'amount': amount,
        'isSyncing': isSyncing,
        'hasConfirmed': confirmed != null,
        'hasExistingUndoOperation': existingUndoOperation != null,
        'operations': SyncDebugService.summarizeOperations(operations),
      },
    );

    if (existingUndoOperation != null) {
      return OfflineGroupUsersActionResult(
        members: members,
        hasPendingSync: true,
        localOperationId: localOperationId,
      );
    }

    if (confirmed != null) {
      if (_isUndoExpired(confirmed.undoExpiresAt)) {
        await OfflineStrichService.removeConfirmedIncrement(
          userEmail,
          groupId,
          localOperationId,
        );
        return OfflineGroupUsersActionResult(
          members: members,
          hasPendingSync: await PendingSyncQueueService.hasPendingOperations(
            userEmail,
          ),
          errorMessage: 'Undo-Zeitfenster abgelaufen',
          localOperationId: localOperationId,
        );
      }

      return _queueCounterUndo(
        userEmail,
        groupId,
        member,
        localOperationId,
        amount,
        affectsCurrentUser: affectsCurrentUser,
        confirmed: confirmed,
      );
    }

    final originalOperation = operations
        .cast<PendingSyncOperation?>()
        .firstWhere((operation) {
          return operation != null &&
              operation.id == localOperationId &&
              operation.domain == PendingSyncOperation.domainGroupUsers &&
              operation.operationType ==
                  PendingSyncOperation.incrementGroupMemberCounter &&
              operation.groupId == groupId;
        }, orElse: () => null);

    if (originalOperation != null &&
        await PendingSyncQueueService.removeUnsentCounterIncrement(
          userEmail,
          originalOperation.id,
        )) {
      return OfflineGroupUsersActionResult(
        members: await _currentMembers(userEmail, groupId),
        hasPendingSync: await PendingSyncQueueService.hasPendingOperations(
          userEmail,
        ),
        localOperationId: localOperationId,
      );
    }

    if (originalOperation != null && originalOperation.status != 'failed') {
      return _queueCounterUndo(
        userEmail,
        groupId,
        member,
        localOperationId,
        amount,
        affectsCurrentUser: affectsCurrentUser,
      );
    }

    return OfflineGroupUsersActionResult(
      members: members,
      hasPendingSync: await PendingSyncQueueService.hasPendingOperations(
        userEmail,
      ),
      errorMessage: 'Strich kann gerade nicht rückgängig gemacht werden',
      localOperationId: localOperationId,
    );
  }

  static int? calculateMoneySettlementStriche(
    double amount,
    double pricePerStrich, {
    required bool allowArbitraryMoneySettlements,
  }) {
    if (amount <= 0 || pricePerStrich <= 0) {
      return null;
    }

    final rawCount = amount / pricePerStrich;
    if (allowArbitraryMoneySettlements) {
      return rawCount.floor();
    }

    final roundedCount = rawCount.round();
    final diff = (rawCount - roundedCount).abs();
    if (diff > _moneySettlementTolerance) {
      return null;
    }

    return roundedCount;
  }

  static Future<bool> syncPendingOperations(
    String userEmail, {
    int? groupId,
  }) async {
    var operations = await PendingSyncQueueService.getOperations(userEmail);
    final syncableOperations = operations.where((operation) {
      if (operation.domain != PendingSyncOperation.domainGroupUsers) {
        return false;
      }
      if (!operation.isReadyForSync) {
        return false;
      }
      if (groupId != null && operation.groupId != groupId) {
        return false;
      }
      return true;
    }).toList();

    if (syncableOperations.isEmpty) {
      return true;
    }

    SyncDebugService.log(
      'OfflineGroupUsersService',
      'group user sync started',
      details: {
        'userEmail': userEmail,
        'groupId': groupId,
        'operations': SyncDebugService.summarizeOperations(syncableOperations),
      },
    );

    var allSuccessful = true;

    for (final operation in syncableOperations) {
      if (!operations.any((entry) => entry.id == operation.id)) {
        continue;
      }
      if (_changesMemberStrichCount(operation) &&
          operations
              .takeWhile((entry) => entry.id != operation.id)
              .any(
                (entry) =>
                    entry.status != 'failed' &&
                    entry.groupId == operation.groupId &&
                    _changesMemberStrichCount(entry) &&
                    _targetUserId(entry) == _targetUserId(operation),
              )) {
        continue;
      }

      try {
        if (operation.operationType ==
            PendingSyncOperation.promoteGroupMember) {
          final updatedMember = await GroupApiService().promoteGroupMember(
            operation.groupId,
            _targetUserId(operation),
          );
          await PendingSyncQueueService.removeOperations(userEmail, [
            operation.id,
          ]);
          operations = await PendingSyncQueueService.getOperations(userEmail);
          if (_hasPendingGroupUserOperationsInList(
            operations,
            operation.groupId,
          )) {
            await refreshGroupMembers(userEmail, operation.groupId);
          } else {
            await _mergeUpdatedMember(
              userEmail,
              operation.groupId,
              updatedMember,
            );
          }
          try {
            await GroupRoleCacheService.refreshGroupRole(
              userEmail,
              operation.groupId,
            );
          } catch (_) {}
        } else if (operation.operationType ==
            PendingSyncOperation.demoteGroupMember) {
          final updatedMember = await GroupApiService().demoteGroupMember(
            operation.groupId,
            _targetUserId(operation),
          );
          await PendingSyncQueueService.removeOperations(userEmail, [
            operation.id,
          ]);
          operations = await PendingSyncQueueService.getOperations(userEmail);
          if (_hasPendingGroupUserOperationsInList(
            operations,
            operation.groupId,
          )) {
            await refreshGroupMembers(userEmail, operation.groupId);
          } else {
            await _mergeUpdatedMember(
              userEmail,
              operation.groupId,
              updatedMember,
            );
          }
          try {
            await GroupRoleCacheService.refreshGroupRole(
              userEmail,
              operation.groupId,
            );
          } catch (_) {}
        } else if (_isMemberLedgerAction(operation)) {
          await _syncMemberLedgerAction(userEmail, operation);
          operations = await PendingSyncQueueService.getOperations(userEmail);
        } else if (_isCounterUndoOperation(operation)) {
          SyncDebugService.log(
            'OfflineGroupUsersService',
            'syncing member counter undo',
            details: {
              'operationId': operation.id,
              'groupId': operation.groupId,
              'targetUserId': _targetUserId(operation),
              'localOperationId': _localOperationId(operation),
            },
          );
          final syncResult = await _syncCounterUndoOperation(
            userEmail,
            operation,
            operations,
          );
          operations = syncResult.operations;
          if (!syncResult.successful) {
            allSuccessful = false;
          }
        } else {
          continue;
        }
      } on UnauthorizedException {
        rethrow;
      } on GroupApiException catch (e) {
        allSuccessful = false;
        if (_isPermanentFailure(e.statusCode)) {
          await PendingSyncQueueService.removeOperations(userEmail, [
            operation.id,
          ]);
          operations = await PendingSyncQueueService.getOperations(userEmail);
          try {
            await refreshGroupMembers(userEmail, operation.groupId);
          } catch (_) {}
          try {
            await GroupRoleCacheService.refreshGroupRole(
              userEmail,
              operation.groupId,
            );
          } catch (_) {}
        } else {
          await PendingSyncQueueService.replaceOperation(
            userEmail,
            PendingSyncQueueService.scheduleRetry(operation),
          );
          operations = await PendingSyncQueueService.getOperations(userEmail);
        }
      } on GroupCounterApiException catch (e) {
        allSuccessful = false;
        SyncDebugService.log(
          'OfflineGroupUsersService',
          'group user counter sync failed',
          details: {
            'operationId': operation.id,
            'operationType': operation.operationType,
            'groupId': operation.groupId,
            'statusCode': e.statusCode,
            'message': e.message,
          },
        );
        if (_isPermanentFailure(e.statusCode)) {
          if (_isMemberLedgerAction(operation)) {
            await PendingSyncQueueService.replaceOperation(
              userEmail,
              operation.copyWith(status: 'failed', error: e.message),
            );
          } else {
            await PendingSyncQueueService.removeOperations(userEmail, [
              operation.id,
            ]);
          }
          operations = await PendingSyncQueueService.getOperations(userEmail);
          try {
            await refreshGroupMembers(userEmail, operation.groupId);
          } catch (_) {}
        } else {
          await PendingSyncQueueService.replaceOperation(
            userEmail,
            PendingSyncQueueService.scheduleRetry(operation),
          );
          operations = await PendingSyncQueueService.getOperations(userEmail);
        }
      } on TimeoutException {
        allSuccessful = false;
        SyncDebugService.log(
          'OfflineGroupUsersService',
          'group user sync timed out',
          details: {
            'operationId': operation.id,
            'operationType': operation.operationType,
            'groupId': operation.groupId,
          },
        );
        await PendingSyncQueueService.replaceOperation(
          userEmail,
          PendingSyncQueueService.scheduleRetry(operation),
        );
        operations = await PendingSyncQueueService.getOperations(userEmail);
      } catch (_) {
        allSuccessful = false;
        SyncDebugService.log(
          'OfflineGroupUsersService',
          'group user sync failed with unexpected error',
          details: {
            'operationId': operation.id,
            'operationType': operation.operationType,
            'groupId': operation.groupId,
          },
        );
        await PendingSyncQueueService.replaceOperation(
          userEmail,
          PendingSyncQueueService.scheduleRetry(operation),
        );
        operations = await PendingSyncQueueService.getOperations(userEmail);
      }
    }

    SyncDebugService.log(
      'OfflineGroupUsersService',
      'group user sync finished',
      details: {
        'userEmail': userEmail,
        'groupId': groupId,
        'success': allSuccessful,
        'remainingOperations': SyncDebugService.summarizeOperations(operations),
      },
    );

    return allSuccessful;
  }

  static Future<PendingSyncOperation> _queueRoleChange(
    String userEmail,
    int groupId,
    GroupMember member, {
    required GroupMemberRole targetRole,
    required String operationType,
  }) async {
    await _replaceMemberRole(
      userEmail,
      groupId,
      member.copyWith(role: targetRole),
    );

    final operation = PendingSyncQueueService.createOperation(
      userEmail: userEmail,
      domain: PendingSyncOperation.domainGroupUsers,
      operationType: operationType,
      groupId: groupId,
      payload: {'targetUserId': member.userId},
    );
    await PendingSyncQueueService.addOperation(operation);
    return operation;
  }

  static Future<OfflineGroupUsersActionResult> _syncQueuedRoleChangeIfPossible(
    String userEmail,
    int groupId,
    PendingSyncOperation operation, {
    required String fallbackErrorMessage,
  }) async {
    var members = (await getGroupMembers(userEmail, groupId)) ?? [];

    if (!await ConnectivityService.isOnline()) {
      return OfflineGroupUsersActionResult(
        members: members,
        hasPendingSync: true,
      );
    }

    try {
      final updatedMember =
          operation.operationType == PendingSyncOperation.promoteGroupMember
          ? await GroupApiService().promoteGroupMember(
              groupId,
              _targetUserId(operation),
            )
          : await GroupApiService().demoteGroupMember(
              groupId,
              _targetUserId(operation),
            );

      await PendingSyncQueueService.removeOperations(userEmail, [operation.id]);
      if (await _hasPendingGroupUserOperations(userEmail, groupId)) {
        await refreshGroupMembers(userEmail, groupId);
      } else {
        await _mergeUpdatedMember(userEmail, groupId, updatedMember);
      }
      try {
        await GroupRoleCacheService.refreshGroupRole(userEmail, groupId);
      } catch (_) {}

      members = (await getGroupMembers(userEmail, groupId)) ?? members;
      return OfflineGroupUsersActionResult(
        members: members,
        hasPendingSync: false,
      );
    } on UnauthorizedException {
      rethrow;
    } on GroupApiException catch (e) {
      if (_isPermanentFailure(e.statusCode)) {
        await PendingSyncQueueService.removeOperations(userEmail, [
          operation.id,
        ]);
        try {
          members = await refreshGroupMembers(userEmail, groupId);
        } catch (_) {
          members = (await getGroupMembers(userEmail, groupId)) ?? members;
        }
        try {
          await GroupRoleCacheService.refreshGroupRole(userEmail, groupId);
        } catch (_) {}

        return OfflineGroupUsersActionResult(
          members: members,
          hasPendingSync: false,
          shouldReloadUi: _shouldReloadUi(e.statusCode),
          errorMessage: _friendlyRoleActionError(
            e,
            operation,
            fallbackErrorMessage,
          ),
        );
      }

      return OfflineGroupUsersActionResult(
        members: members,
        hasPendingSync: true,
      );
    } catch (_) {
      return OfflineGroupUsersActionResult(
        members: members,
        hasPendingSync: true,
      );
    }
  }

  static Future<OfflineGroupUsersActionResult> _queueCounterUndo(
    String userEmail,
    int groupId,
    GroupMember member,
    String localOperationId,
    int amount, {
    required bool affectsCurrentUser,
    ConfirmedCounterIncrement? confirmed,
  }) => _queueMemberLedgerAction(
    userEmail,
    groupId,
    member,
    operationType: PendingSyncOperation.undoGroupMemberCounterIncrement,
    amount: amount,
    localStrichDelta: -amount,
    affectsCurrentUser: affectsCurrentUser,
    extraPayload: {
      'localOperationId': localOperationId,
      'undoExpiresAt': ?confirmed?.undoExpiresAt.toUtc().toIso8601String(),
    },
  );

  static Future<OfflineGroupUsersActionResult> _queueMemberLedgerAction(
    String userEmail,
    int groupId,
    GroupMember member, {
    required String operationType,
    required num amount,
    required int localStrichDelta,
    required bool affectsCurrentUser,
    double? expectedPricePerStrich,
    Map<String, dynamic> extraPayload = const {},
  }) async {
    final members = await _currentMembers(userEmail, groupId);
    if (!members.any((entry) => entry.userId == member.userId)) {
      await saveGroupMembers(userEmail, groupId, [...members, member]);
    }

    final operation = PendingSyncQueueService.createOperation(
      userEmail: userEmail,
      domain: PendingSyncOperation.domainGroupUsers,
      operationType: operationType,
      groupId: groupId,
      payload: {
        'targetUserId': member.userId,
        'targetUsername': member.username,
        'amount': amount,
        'localStrichDelta': localStrichDelta,
        'affectsCurrentUser': affectsCurrentUser,
        'ledgerProtocol': 1,
        'expectedPricePerStrich': ?expectedPricePerStrich,
        ...extraPayload,
      },
    );
    await PendingSyncQueueService.addOperation(operation);

    return OfflineGroupUsersActionResult(
      members: await _currentMembers(userEmail, groupId),
      hasPendingSync: true,
      localOperationId: operation.id,
    );
  }

  static Future<List<GroupMember>> _applyResolvedStrichCount(
    String userEmail,
    int groupId,
    int targetUserId,
    int count,
  ) async {
    final members = await _currentMembers(userEmail, groupId);
    final updatedMembers = _setMemberStrichCount(
      members,
      targetUserId,
      count,
      addIfMissing: false,
    );
    await saveGroupMembers(userEmail, groupId, updatedMembers);
    return updatedMembers;
  }

  static Future<List<GroupMember>> _membersAfterSuccessfulCounterIncrement(
    String userEmail,
    int groupId,
    int targetUserId,
    int count,
  ) async {
    final pending = await OfflineStrichService.getPendingSum(
      userEmail,
      groupId,
      targetUserId: targetUserId,
    );
    return _applyResolvedStrichCount(
      userEmail,
      groupId,
      targetUserId,
      count + pending,
    );
  }

  static Future<void> _syncMemberLedgerAction(
    String userEmail,
    PendingSyncOperation operation,
  ) async {
    if (operation.payload['ledgerProtocol'] != 1) {
      throw GroupCounterApiException(
        'Buchung vor dem Update: Bitte den Saldo pruefen und bei Bedarf erneut buchen.',
        statusCode: 409,
      );
    }
    final claimed = await PendingSyncQueueService.claimReadyOperations(
      userEmail,
      [operation.id],
    );
    if (claimed.isEmpty) return;
    final response = (await GroupCounterApiService().syncEvents([operation]))
        .single;
    if (response['status'] == 'failed') {
      throw GroupCounterApiException(
        response['error']?.toString() ??
            'Buchung konnte nicht synchronisiert werden',
        statusCode: response['statusCode'] as int?,
      );
    }

    final groupId = operation.groupId;
    final targetUserId = _targetUserId(operation);
    final delta = Map<String, dynamic>.from(
      response['serverStateDelta'] as Map,
    );
    var count = delta['count'] as int;
    if (response['status'] == 'duplicate') {
      final members = await GroupApiService()
          .fetchGroupMembers(groupId)
          .timeout(_requestTimeout);
      final target = members.where((member) => member.userId == targetUserId);
      if (target.isNotEmpty) count = target.first.strichCount;
    }
    if (_isCounterIncrementOperation(operation)) {
      final increment = CounterIncrementResult.fromJson(delta);
      await OfflineStrichService.saveConfirmedIncrement(
        userEmail,
        ConfirmedCounterIncrement(
          localOperationId: operation.id,
          groupId: groupId,
          amount: _intAmount(operation),
          incrementRequestId: increment.incrementRequestId,
          undoExpiresAt: increment.undoExpiresAt,
          targetUserId: targetUserId,
          targetUsername: _targetUsername(operation),
          affectsCurrentUser: _affectsCurrentUser(operation),
        ),
      );
    }

    await _ackMemberLedgerCount(userEmail, operation, count);
  }

  static Future<void> _ackMemberLedgerCount(
    String userEmail,
    PendingSyncOperation operation,
    int count,
  ) async {
    final groupId = operation.groupId;
    final targetUserId = _targetUserId(operation);
    if (_affectsCurrentUser(operation)) {
      await PendingSyncQueueService.recordCounter(
        userEmail,
        groupId,
        count,
        acknowledgedIds: [operation.id],
      );
    } else {
      await PendingSyncQueueService.removeOperations(userEmail, [operation.id]);
    }
    await _membersAfterSuccessfulCounterIncrement(
      userEmail,
      groupId,
      targetUserId,
      count,
    );
  }

  static Future<_GroupUsersUndoSyncResult> _syncCounterUndoOperation(
    String userEmail,
    PendingSyncOperation operation,
    List<PendingSyncOperation> operations,
  ) async {
    final localOperationId = _localOperationId(operation);
    if (localOperationId == null || localOperationId.isEmpty) {
      await PendingSyncQueueService.removeOperations(userEmail, [operation.id]);
      return _GroupUsersUndoSyncResult(
        await PendingSyncQueueService.getOperations(userEmail),
        true,
      );
    }

    final confirmed = await OfflineStrichService.getConfirmedIncrement(
      userEmail,
      localOperationId,
      groupId: operation.groupId,
    );
    if (confirmed == null) {
      SyncDebugService.log(
        'OfflineGroupUsersService',
        'member counter undo skipped because confirmed increment is missing',
        details: {
          'userEmail': userEmail,
          'groupId': operation.groupId,
          'operationId': operation.id,
          'localOperationId': localOperationId,
          'operations': SyncDebugService.summarizeOperations(operations),
        },
      );
      await PendingSyncQueueService.replaceOperation(
        userEmail,
        operation.copyWith(
          status: 'failed',
          error: 'Die ursprüngliche Buchung wurde nicht bestätigt',
        ),
      );
      return _GroupUsersUndoSyncResult(
        await PendingSyncQueueService.getOperations(userEmail),
        false,
      );
    }

    final undoExpiresAt = _undoExpiresAt(operation, confirmed);
    if (_isUndoExpired(undoExpiresAt)) {
      SyncDebugService.log(
        'OfflineGroupUsersService',
        'member counter undo expired before sync',
        details: {
          'userEmail': userEmail,
          'groupId': operation.groupId,
          'operationId': operation.id,
          'localOperationId': localOperationId,
          'undoExpiresAt': undoExpiresAt.toIso8601String(),
        },
      );
      await OfflineStrichService.removeConfirmedIncrement(
        userEmail,
        operation.groupId,
        localOperationId,
      );
      await PendingSyncQueueService.replaceOperation(
        userEmail,
        operation.copyWith(
          status: 'failed',
          error: 'Undo-Zeitfenster abgelaufen',
        ),
      );
      try {
        await refreshGroupMembers(userEmail, operation.groupId);
      } catch (_) {}
      return _GroupUsersUndoSyncResult(
        await PendingSyncQueueService.getOperations(userEmail),
        false,
      );
    }

    try {
      final claimed = await PendingSyncQueueService.claimReadyOperations(
        userEmail,
        [operation.id],
      );
      if (claimed.isEmpty) return _GroupUsersUndoSyncResult(operations, true);
      final undo = await GroupCounterApiService()
          .undoCounterIncrement(operation.groupId, confirmed.incrementRequestId)
          .timeout(_requestTimeout);
      await _ackMemberLedgerCount(userEmail, operation, undo.count);
      await OfflineStrichService.removeConfirmedIncrement(
        userEmail,
        operation.groupId,
        localOperationId,
      );
      SyncDebugService.log(
        'OfflineGroupUsersService',
        'member counter undo synced',
        details: {
          'userEmail': userEmail,
          'groupId': operation.groupId,
          'operationId': operation.id,
          'localOperationId': localOperationId,
          'incrementRequestId': confirmed.incrementRequestId,
          'count': undo.count,
        },
      );
      return _GroupUsersUndoSyncResult(
        await PendingSyncQueueService.getOperations(userEmail),
        true,
      );
    } on UnauthorizedException {
      rethrow;
    } on GroupCounterApiException catch (e) {
      SyncDebugService.log(
        'OfflineGroupUsersService',
        'member counter undo sync failed',
        details: {
          'userEmail': userEmail,
          'groupId': operation.groupId,
          'operationId': operation.id,
          'localOperationId': localOperationId,
          'statusCode': e.statusCode,
          'message': e.message,
        },
      );
      if (_isPermanentFailure(e.statusCode)) {
        await OfflineStrichService.removeConfirmedIncrement(
          userEmail,
          operation.groupId,
          localOperationId,
        );
        await PendingSyncQueueService.replaceOperation(
          userEmail,
          operation.copyWith(
            status: 'failed',
            error: _friendlyCounterUndoError(e),
          ),
        );
        try {
          await refreshGroupMembers(userEmail, operation.groupId);
        } catch (_) {}
        return _GroupUsersUndoSyncResult(
          await PendingSyncQueueService.getOperations(userEmail),
          false,
        );
      }

      await PendingSyncQueueService.replaceOperation(
        userEmail,
        PendingSyncQueueService.scheduleUndoRetry(operation, undoExpiresAt),
      );
      return _GroupUsersUndoSyncResult(
        await PendingSyncQueueService.getOperations(userEmail),
        false,
      );
    } catch (_) {
      await PendingSyncQueueService.replaceOperation(
        userEmail,
        PendingSyncQueueService.scheduleUndoRetry(operation, undoExpiresAt),
      );
      return _GroupUsersUndoSyncResult(
        await PendingSyncQueueService.getOperations(userEmail),
        false,
      );
    }
  }

  static List<GroupMember> _applyLedgerDeltas(
    List<GroupMember> members,
    List<PendingSyncOperation> operations,
    int groupId, {
    int direction = 1,
  }) {
    for (final operation in operations) {
      if (operation.groupId == groupId &&
          operation.status != 'failed' &&
          operation.payload['ledgerProtocol'] == 1 &&
          _changesMemberStrichCount(operation)) {
        members = _applySettlementDeltaToMembers(
          members,
          _targetUserId(operation),
          direction * _localStrichDelta(operation),
        );
      }
    }
    return members;
  }

  static List<GroupMember> _applyOperationsOverlay(
    List<PendingSyncOperation> operations,
    int groupId,
    List<GroupMember> backendMembers,
  ) {
    var effectiveMembers = List<GroupMember>.from(backendMembers);

    for (final operation in operations) {
      if (operation.domain != PendingSyncOperation.domainGroupUsers ||
          operation.status == 'failed' ||
          operation.groupId != groupId) {
        continue;
      }

      if (operation.operationType == PendingSyncOperation.promoteGroupMember) {
        effectiveMembers = _replaceMemberRoleInList(
          effectiveMembers,
          _targetUserId(operation),
          GroupMemberRole.wart,
        );
        continue;
      }

      if (operation.operationType == PendingSyncOperation.demoteGroupMember) {
        effectiveMembers = _replaceMemberRoleInList(
          effectiveMembers,
          _targetUserId(operation),
          GroupMemberRole.member,
        );
        continue;
      }

      if (_changesMemberStrichCount(operation)) {
        effectiveMembers = _applySettlementDeltaToMembers(
          effectiveMembers,
          _targetUserId(operation),
          _localStrichDelta(operation),
        );
      }
    }

    return effectiveMembers;
  }

  static Future<List<GroupMember>> _currentMembers(
    String userEmail,
    int groupId,
  ) async {
    return (await getGroupMembers(userEmail, groupId)) ?? [];
  }

  static Future<bool> _hasPendingGroupUserOperations(
    String userEmail,
    int groupId,
  ) async {
    final operations = await PendingSyncQueueService.getOperations(userEmail);
    return _hasPendingGroupUserOperationsInList(operations, groupId);
  }

  static bool _hasPendingGroupUserOperationsInList(
    List<PendingSyncOperation> operations,
    int groupId,
  ) {
    return operations.any((operation) {
      return operation.domain == PendingSyncOperation.domainGroupUsers &&
          operation.groupId == groupId;
    });
  }

  static Future<void> _replaceMemberRole(
    String userEmail,
    int groupId,
    GroupMember updatedMember,
  ) async {
    final members = await _currentMembers(userEmail, groupId);
    final updatedMembers = _replaceMemberInList(
      members,
      updatedMember,
      addIfMissing: true,
    );
    await saveGroupMembers(userEmail, groupId, updatedMembers);
  }

  static Future<void> _mergeUpdatedMember(
    String userEmail,
    int groupId,
    GroupMember updatedMember,
  ) async {
    final members = await _currentMembers(userEmail, groupId);
    final updatedMembers = _replaceMemberInList(
      members,
      updatedMember,
      addIfMissing: true,
    );
    await saveGroupMembers(userEmail, groupId, updatedMembers);
  }

  static List<GroupMember> _replaceMemberInList(
    List<GroupMember> members,
    GroupMember updatedMember, {
    required bool addIfMissing,
  }) {
    var memberFound = false;
    final updatedMembers = members.map((member) {
      if (member.userId != updatedMember.userId) {
        return member;
      }

      memberFound = true;
      return updatedMember;
    }).toList();

    if (!memberFound && addIfMissing) {
      updatedMembers.add(updatedMember);
    }

    return updatedMembers;
  }

  static List<GroupMember> _replaceMemberRoleInList(
    List<GroupMember> members,
    int targetUserId,
    GroupMemberRole role,
  ) {
    return members.map((member) {
      if (member.userId != targetUserId) {
        return member;
      }

      return member.copyWith(role: role);
    }).toList();
  }

  static List<GroupMember> _removeMemberFromList(
    List<GroupMember> members,
    int targetUserId,
  ) {
    return members.where((member) => member.userId != targetUserId).toList();
  }

  static List<GroupMember> _applySettlementDeltaToMembers(
    List<GroupMember> members,
    int targetUserId,
    int localStrichDelta, {
    GroupMember? fallbackMember,
    bool addIfMissing = false,
  }) {
    var memberFound = false;
    final updatedMembers = members.map((member) {
      if (member.userId != targetUserId) {
        return member;
      }

      memberFound = true;
      return member.copyWith(
        strichCount: member.strichCount + localStrichDelta,
      );
    }).toList();

    if (!memberFound && addIfMissing && fallbackMember != null) {
      updatedMembers.add(
        fallbackMember.copyWith(
          strichCount: fallbackMember.strichCount + localStrichDelta,
        ),
      );
    }

    return updatedMembers;
  }

  static List<GroupMember> _setMemberStrichCount(
    List<GroupMember> members,
    int targetUserId,
    int strichCount, {
    required bool addIfMissing,
  }) {
    var memberFound = false;
    final updatedMembers = members.map((member) {
      if (member.userId != targetUserId) {
        return member;
      }

      memberFound = true;
      return member.copyWith(strichCount: strichCount);
    }).toList();

    if (!memberFound && addIfMissing) {
      return updatedMembers;
    }

    return updatedMembers;
  }

  static int _targetUserId(PendingSyncOperation operation) {
    final rawValue = operation.payload['targetUserId'];
    if (rawValue is int) {
      return rawValue;
    }

    if (rawValue is num) {
      return rawValue.toInt();
    }

    return int.parse(rawValue.toString());
  }

  static int _localStrichDelta(PendingSyncOperation operation) {
    final rawValue = operation.payload['localStrichDelta'];
    if (rawValue is int) {
      return rawValue;
    }

    if (rawValue is num) {
      return rawValue.toInt();
    }

    return int.tryParse(rawValue.toString()) ?? 0;
  }

  static int _intAmount(PendingSyncOperation operation) {
    final rawValue = operation.payload['amount'];
    if (rawValue is int) {
      return rawValue;
    }

    if (rawValue is num) {
      return rawValue.toInt();
    }

    return int.parse(rawValue.toString());
  }

  static String? _targetUsername(PendingSyncOperation operation) {
    final rawValue = operation.payload['targetUsername'];
    if (rawValue is! String) {
      return null;
    }

    final normalizedValue = rawValue.trim();
    if (normalizedValue.isEmpty) {
      return null;
    }

    return normalizedValue;
  }

  static String? _localOperationId(PendingSyncOperation operation) {
    final rawValue = operation.payload['localOperationId'];
    if (rawValue == null) {
      return null;
    }

    final normalizedValue = rawValue.toString().trim();
    if (normalizedValue.isEmpty) {
      return null;
    }

    return normalizedValue;
  }

  static PendingSyncOperation? _findCounterUndoOperation(
    List<PendingSyncOperation> operations,
    String localOperationId,
  ) {
    for (final operation in operations) {
      if (operation.domain != PendingSyncOperation.domainGroupUsers ||
          operation.operationType !=
              PendingSyncOperation.undoGroupMemberCounterIncrement) {
        continue;
      }

      if (_localOperationId(operation) == localOperationId) {
        return operation;
      }
    }

    return null;
  }

  static bool _affectsCurrentUser(PendingSyncOperation operation) {
    return operation.payload['affectsCurrentUser'] == true;
  }

  static bool _isCounterIncrementOperation(PendingSyncOperation operation) {
    return operation.operationType ==
        PendingSyncOperation.incrementGroupMemberCounter;
  }

  static bool _isCounterUndoOperation(PendingSyncOperation operation) {
    return operation.operationType ==
        PendingSyncOperation.undoGroupMemberCounterIncrement;
  }

  static bool _changesMemberStrichCount(PendingSyncOperation operation) {
    return _isMemberLedgerAction(operation) ||
        _isCounterUndoOperation(operation);
  }

  static bool _isMemberLedgerAction(PendingSyncOperation operation) =>
      _isCounterIncrementOperation(operation) ||
      _isSettlementOperation(operation);

  static bool _isSettlementOperation(PendingSyncOperation operation) {
    return operation.operationType ==
            PendingSyncOperation.settleGroupMemberMoney ||
        operation.operationType ==
            PendingSyncOperation.settleGroupMemberStriche;
  }

  static bool _isPermanentFailure(int? statusCode) {
    return const [400, 403, 404, 409, 410, 422].contains(statusCode);
  }

  static DateTime _undoExpiresAt(
    PendingSyncOperation operation,
    ConfirmedCounterIncrement confirmed,
  ) {
    final rawValue = operation.payload['undoExpiresAt'];
    if (rawValue is String && rawValue.trim().isNotEmpty) {
      return DateTime.parse(rawValue).toUtc();
    }

    return confirmed.undoExpiresAt.toUtc();
  }

  static bool _isUndoExpired(DateTime undoExpiresAt) {
    return !DateTime.now().toUtc().isBefore(undoExpiresAt);
  }

  static String _friendlyRoleActionError(
    GroupApiException exception,
    PendingSyncOperation operation,
    String fallbackMessage,
  ) {
    final message = exception.message.trim();

    if (operation.operationType == PendingSyncOperation.demoteGroupMember &&
        _isLastWartDemotionBlocked(exception.statusCode, message)) {
      return 'Der letzte Bierlistenwart kann nicht herabgestuft werden';
    }

    if (_isGroupUnavailableActionError(exception.statusCode, message)) {
      return 'Gruppe nicht verfügbar oder kein Zugriff';
    }

    switch (exception.statusCode) {
      case 403:
        return 'Keine Berechtigung';
      case 404:
        if (_isMemberUnavailableError(message)) {
          return 'Mitglied wurde nicht gefunden';
        }
        return 'Gruppe nicht verfügbar oder kein Zugriff';
      default:
        if (message.isNotEmpty) {
          return message;
        }
        return fallbackMessage;
    }
  }

  static String _friendlyRemoveMemberError(GroupApiException exception) {
    final message = exception.message.trim();
    if (_isNetworkError(exception)) {
      return 'Keine Verbindung';
    }

    if (_isLastWartRemovalBlocked(exception.statusCode, message)) {
      return 'Der letzte Bierlistenwart kann nicht entfernt werden';
    }

    if (_isGroupUnavailableActionError(exception.statusCode, message)) {
      return 'Gruppe nicht verfügbar oder kein Zugriff';
    }

    switch (exception.statusCode) {
      case 403:
        return 'Keine Berechtigung';
      case 404:
        if (_isMemberUnavailableError(message)) {
          return 'Mitglied wurde nicht gefunden';
        }
        return 'Gruppe nicht verfügbar oder kein Zugriff';
      case 409:
        return message.isNotEmpty
            ? message
            : 'Mitglied kann gerade nicht entfernt werden';
      default:
        return message.isNotEmpty
            ? message
            : 'Mitglied konnte nicht entfernt werden';
    }
  }

  static String _friendlyCounterUndoError(GroupCounterApiException exception) {
    final normalizedMessage = exception.message.trim().toLowerCase();
    switch (exception.statusCode) {
      case 403:
        return 'Keine Berechtigung';
      case 404:
        return 'Strich-Request nicht gefunden';
      case 409:
        if (normalizedMessage.contains('zeitfenster') ||
            normalizedMessage.contains('abgelaufen')) {
          return 'Undo-Zeitfenster abgelaufen';
        }
        if (normalizedMessage.contains('rückgängig') ||
            normalizedMessage.contains('rueckgaengig')) {
          return 'Strich-Request kann nicht mehr rückgängig gemacht werden';
        }
        return exception.message.trim().isNotEmpty
            ? exception.message.trim()
            : 'Strich konnte nicht rückgängig gemacht werden';
      default:
        return exception.message.trim().isNotEmpty
            ? exception.message.trim()
            : 'Strich konnte nicht rückgängig gemacht werden';
    }
  }

  static bool _isLastWartDemotionBlocked(int? statusCode, String message) {
    final normalizedMessage = message.toLowerCase();

    if (statusCode == 409) {
      return true;
    }

    return normalizedMessage.contains('letzte') ||
        normalizedMessage.contains('last admin') ||
        normalizedMessage.contains('last wart') ||
        normalizedMessage.contains('only admin') ||
        normalizedMessage.contains('mindestens ein');
  }

  static bool _isLastWartRemovalBlocked(int? statusCode, String message) {
    final normalizedMessage = message.toLowerCase();
    return _isLastWartDemotionBlocked(statusCode, message) ||
        normalizedMessage.contains('entfernt') ||
        normalizedMessage.contains('removed');
  }

  static bool _isGroupUnavailableActionError(int? statusCode, String message) {
    if (statusCode != 403 && statusCode != 404) {
      return false;
    }

    final normalizedMessage = message.toLowerCase();
    return normalizedMessage.contains('gruppe') ||
        normalizedMessage.contains('group') ||
        normalizedMessage.contains('zugriff') ||
        normalizedMessage.contains('access') ||
        normalizedMessage.contains('forbidden');
  }

  static bool _isMemberUnavailableError(String message) {
    final normalizedMessage = message.toLowerCase();
    return normalizedMessage.contains('mitglied') ||
        normalizedMessage.contains('member') ||
        normalizedMessage.contains('user');
  }

  static bool _shouldReloadUi(int? statusCode) {
    return statusCode == 403 || statusCode == 404;
  }

  static bool _isNetworkError(GroupApiException exception) {
    final message = exception.message.trim().toLowerCase();
    return exception.statusCode == null &&
        (message == 'netzwerkfehler' || message.contains('timeout'));
  }

  static String _formatMoney(double value) {
    return value.toStringAsFixed(2).replaceAll('.', ',');
  }

  static String _groupMembersKey(String userEmail, int groupId) {
    return 'group_members_cache_${userEmail}_$groupId';
  }
}

class _GroupUsersUndoSyncResult {
  final List<PendingSyncOperation> operations;
  final bool successful;

  const _GroupUsersUndoSyncResult(this.operations, this.successful);
}
