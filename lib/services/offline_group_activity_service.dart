import 'dart:async';

import 'package:bierliste/models/group_activity.dart';
import 'package:bierliste/services/connectivity_service.dart';
import 'package:bierliste/services/http_service.dart';
import 'package:hive/hive.dart';

import 'group_activity_api_service.dart';

class OfflineGroupActivityService {
  static const _boxName = 'group_activity_cache';
  static const _requestTimeout = ConnectivityService.interactiveTimeout;
  static const maxCachedEntries = 20;

  static Future<Box> _openBox() async {
    if (Hive.isBoxOpen(_boxName)) {
      return Hive.box(_boxName);
    }

    return Hive.openBox(_boxName);
  }

  static Future<void> saveGroupActivities(
    String userEmail,
    int groupId,
    GroupActivitiesResponse response,
  ) async {
    final box = await _openBox();
    await box.put(
      _groupActivitiesKey(userEmail, groupId),
      _boundedCache(response).toJson(),
    );
  }

  static Future<GroupActivitiesResponse?> getGroupActivities(
    String userEmail,
    int groupId,
  ) async {
    final box = await _openBox();
    final rawValue = box.get(_groupActivitiesKey(userEmail, groupId));
    if (rawValue is! Map) {
      return null;
    }

    try {
      final response = GroupActivitiesResponse.fromCacheJson(
        Map<String, dynamic>.from(rawValue),
      );
      final bounded = _boundedCache(response);
      if (response.items.length > maxCachedEntries ||
          response.limit > maxCachedEntries) {
        await box.put(
          _groupActivitiesKey(userEmail, groupId),
          bounded.toJson(),
        );
        if (box.path != null) await box.compact();
      }
      return bounded;
    } catch (_) {
      await box.delete(_groupActivitiesKey(userEmail, groupId));
      return null;
    }
  }

  static Future<void> clearGroupActivities(
    String userEmail,
    int groupId,
  ) async {
    final box = await _openBox();
    await box.delete(_groupActivitiesKey(userEmail, groupId));
  }

  static Future<GroupActivitiesResponse> refreshGroupActivities(
    String userEmail,
    int groupId, {
    Duration timeout = _requestTimeout,
  }) async {
    final response = await GroupActivityApiService()
        .fetchGroupActivities(groupId, limit: maxCachedEntries)
        .timeout(timeout);
    await saveGroupActivities(userEmail, groupId, response);
    return response;
  }

  static Future<bool> syncGroupActivitiesInBackground(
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
          await refreshGroupActivities(userEmail, groupId, timeout: timeout);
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

  static GroupActivitiesResponse _boundedCache(
    GroupActivitiesResponse response,
  ) {
    return GroupActivitiesResponse(
      items: response.items.take(maxCachedEntries).toList(),
      nextCursor: response.items.length > maxCachedEntries
          ? null
          : response.nextCursor,
      limit: response.limit.clamp(1, maxCachedEntries),
    );
  }

  static String _groupActivitiesKey(String userEmail, int groupId) {
    return 'group_activity_cache_${userEmail}_$groupId';
  }
}
