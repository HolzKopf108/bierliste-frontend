import 'dart:convert';

import 'package:bierliste/config/app_config.dart';
import 'package:bierliste/models/group.dart';
import 'package:bierliste/models/group_invite.dart';
import 'package:bierliste/models/group_member.dart';
import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'connectivity_service.dart';
import 'http_service.dart';

class GroupApiException implements Exception {
  final String message;
  final int? statusCode;

  GroupApiException(this.message, {this.statusCode});
}

class GroupApiService {
  static Future<List<GroupMember>> Function(int groupId)? testFetchGroupMembers;

  String get _groupsBase =>
      '${AppConfig.apiBaseUrl}${AppConfig.apiVersion}/groups';
  String get _invitesBase =>
      '${AppConfig.apiBaseUrl}${AppConfig.apiVersion}/invites';

  Future<List<Group>?> cachedGroups(String? userEmail) async {
    if (userEmail == null) return null;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('groupCatalog_$userEmail');
    if (raw == null) return null;
    try {
      return (jsonDecode(raw) as List)
          .map((entry) => Group.fromJson(entry as Map<String, dynamic>))
          .toList();
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<List<Group>> refreshGroupList(String? userEmail) async {
    final groups = await listGroups().timeout(
      ConnectivityService.interactiveTimeout,
    );
    if (userEmail != null) {
      await _storeGroupList(userEmail, groups);
    }
    return groups;
  }

  Future<List<Group>?> forgetCachedGroup(String? userEmail, int groupId) async {
    if (userEmail == null) return null;
    final groups = await cachedGroups(userEmail);
    if (groups == null) return null;
    groups.removeWhere((group) => group.id == groupId);
    await _storeGroupList(userEmail, groups);
    return groups;
  }

  Future<void> _storeGroupList(String userEmail, List<Group> groups) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'groupCatalog_$userEmail',
      jsonEncode(groups.map((group) => group.toJson()).toList()),
    );
  }

  Future<List<Group>> listGroups() async {
    try {
      final response = await HttpService.authorizedRequest(_groupsBase, 'GET');
      _ensureSuccess(response, 'Gruppen konnten nicht geladen werden');

      final data = _decode(response.body);
      if (data == null) {
        return [];
      }

      if (data is! List) {
        throw GroupApiException('Ungültige Serverantwort');
      }

      return data
          .whereType<Map<String, dynamic>>()
          .map(Group.fromJson)
          .toList();
    } on UnauthorizedException {
      rethrow;
    } on TokenRefreshException catch (e) {
      debugPrint('listGroups Token-Refresh-Fehler: ${e.message}');
      throw GroupApiException(e.message);
    } on GroupApiException {
      rethrow;
    } catch (e) {
      debugPrint('listGroups Fehler: $e');
      throw GroupApiException('Netzwerkfehler');
    }
  }

  Future<Group> createGroup(String name) async {
    try {
      final response = await HttpService.authorizedRequest(
        _groupsBase,
        'POST',
        body: {'name': name},
      );
      _ensureSuccess(response, 'Gruppe konnte nicht erstellt werden');

      final data = _decode(response.body);
      if (data is! Map<String, dynamic>) {
        throw GroupApiException('Ungültige Serverantwort');
      }

      return Group.fromJson(data);
    } on UnauthorizedException {
      rethrow;
    } on TokenRefreshException catch (e) {
      debugPrint('createGroup Token-Refresh-Fehler: ${e.message}');
      throw GroupApiException(e.message);
    } on GroupApiException {
      rethrow;
    } catch (e) {
      debugPrint('createGroup Fehler: $e');
      throw GroupApiException('Netzwerkfehler');
    }
  }

  Future<Group> getGroup(int groupId) async {
    try {
      final response = await HttpService.authorizedRequest(
        '$_groupsBase/$groupId',
        'GET',
      );
      _ensureSuccess(response, 'Gruppe konnte nicht geladen werden');

      final data = _decode(response.body);
      if (data is! Map<String, dynamic>) {
        throw GroupApiException('Ungültige Serverantwort');
      }

      return Group.fromJson(data);
    } on UnauthorizedException {
      rethrow;
    } on TokenRefreshException catch (e) {
      debugPrint('getGroup Token-Refresh-Fehler: ${e.message}');
      throw GroupApiException(e.message);
    } on GroupApiException {
      rethrow;
    } catch (e) {
      debugPrint('getGroup Fehler: $e');
      throw GroupApiException('Netzwerkfehler');
    }
  }

  Future<List<GroupMember>> fetchGroupMembers(int groupId) async {
    final fetchOverride = testFetchGroupMembers;
    if (fetchOverride != null) {
      return fetchOverride(groupId);
    }

    try {
      final response = await HttpService.authorizedRequest(
        '$_groupsBase/$groupId/members',
        'GET',
      );
      _ensureSuccess(response, 'Mitglieder konnten nicht geladen werden');

      final data = _decode(response.body);
      if (data == null) {
        return [];
      }

      if (data is! List) {
        throw GroupApiException('Ungültige Serverantwort');
      }

      return data.map<GroupMember>((member) {
        if (member is! Map<String, dynamic>) {
          throw const FormatException('Ungültiger Gruppenmitglied-Eintrag');
        }

        return GroupMember.fromJson(member);
      }).toList();
    } on UnauthorizedException {
      rethrow;
    } on TokenRefreshException catch (e) {
      debugPrint('fetchGroupMembers Token-Refresh-Fehler: ${e.message}');
      throw GroupApiException(e.message);
    } on FormatException catch (e) {
      debugPrint('fetchGroupMembers Parse-Fehler: $e');
      throw GroupApiException('Ungültige Serverantwort');
    } on GroupApiException {
      rethrow;
    } catch (e) {
      debugPrint('fetchGroupMembers Fehler: $e');
      throw GroupApiException('Netzwerkfehler');
    }
  }

  Future<List<GroupMember>> listMembers(int groupId) {
    return fetchGroupMembers(groupId);
  }

  Future<GroupMemberRole> fetchOwnGroupRole(int groupId) async {
    try {
      final response = await HttpService.authorizedRequest(
        '$_groupsBase/$groupId/me/role',
        'GET',
      );
      _ensureSuccess(response, 'Rolle konnte nicht geladen werden');

      final data = _decode(response.body);
      if (data is! Map<String, dynamic>) {
        throw GroupApiException('Ungültige Serverantwort');
      }

      return GroupMemberRole.fromJsonValue(data['role']);
    } on UnauthorizedException {
      rethrow;
    } on TokenRefreshException catch (e) {
      debugPrint('fetchOwnGroupRole Token-Refresh-Fehler: ${e.message}');
      throw GroupApiException(e.message);
    } on GroupApiException {
      rethrow;
    } catch (e) {
      debugPrint('fetchOwnGroupRole Fehler: $e');
      throw GroupApiException('Netzwerkfehler');
    }
  }

  Future<GroupMember> promoteGroupMember(int groupId, int targetUserId) {
    return _updateGroupMemberRole(
      groupId,
      targetUserId,
      endpoint: 'roles/promote',
      fallbackMessage: 'Rolle konnte nicht aktualisiert werden',
    );
  }

  Future<GroupMember> demoteGroupMember(int groupId, int targetUserId) {
    return _updateGroupMemberRole(
      groupId,
      targetUserId,
      endpoint: 'roles/demote',
      fallbackMessage: 'Rolle konnte nicht aktualisiert werden',
    );
  }

  Future<GroupInvite> createInvite(int groupId) async {
    try {
      final response = await HttpService.authorizedRequest(
        '$_groupsBase/$groupId/invites',
        'POST',
      );
      _ensureSuccess(response, 'Einladungslink konnte nicht erstellt werden');

      final data = _decode(response.body);
      if (data is! Map<String, dynamic>) {
        throw GroupApiException('Ungültige Serverantwort');
      }

      return GroupInvite.fromJson(data);
    } on UnauthorizedException {
      rethrow;
    } on TokenRefreshException catch (e) {
      debugPrint('createInvite Token-Refresh-Fehler: ${e.message}');
      throw GroupApiException(e.message);
    } on FormatException catch (e) {
      debugPrint('createInvite Parse-Fehler: $e');
      throw GroupApiException('Ungültige Serverantwort');
    } on GroupApiException {
      rethrow;
    } catch (e) {
      debugPrint('createInvite Fehler: $e');
      throw GroupApiException('Netzwerkfehler');
    }
  }

  Future<void> leaveGroup(int groupId) async {
    try {
      final response = await HttpService.authorizedRequest(
        '$_groupsBase/$groupId/leave',
        'POST',
      );
      _ensureSuccess(response, 'Gruppe konnte nicht verlassen werden');
    } on UnauthorizedException {
      rethrow;
    } on TokenRefreshException catch (e) {
      debugPrint('leaveGroup Token-Refresh-Fehler: ${e.message}');
      throw GroupApiException(e.message);
    } on GroupApiException {
      rethrow;
    } catch (e) {
      debugPrint('leaveGroup Fehler: $e');
      throw GroupApiException('Netzwerkfehler');
    }
  }

  Future<void> removeMember(int groupId, int targetUserId) async {
    try {
      final response = await HttpService.authorizedRequest(
        '$_groupsBase/$groupId/members/$targetUserId',
        'DELETE',
      );
      _ensureSuccess(response, 'Mitglied konnte nicht entfernt werden');
    } on UnauthorizedException {
      rethrow;
    } on TokenRefreshException catch (e) {
      debugPrint('removeMember Token-Refresh-Fehler: ${e.message}');
      throw GroupApiException(e.message);
    } on GroupApiException {
      rethrow;
    } catch (e) {
      debugPrint('removeMember Fehler: $e');
      throw GroupApiException('Netzwerkfehler');
    }
  }

  Future<Group> joinGroupByInviteToken(String token) async {
    try {
      final response = await HttpService.authorizedRequest(
        '$_invitesBase/${Uri.encodeComponent(token)}/join',
        'POST',
      );
      _ensureSuccess(response, 'Beitritt zur Gruppe fehlgeschlagen');

      final data = _decode(response.body);
      if (data is! Map<String, dynamic>) {
        throw GroupApiException('Ungültige Serverantwort');
      }

      return Group.fromJson(data);
    } on UnauthorizedException {
      rethrow;
    } on TokenRefreshException catch (e) {
      debugPrint('joinGroupByInviteToken Token-Refresh-Fehler: ${e.message}');
      throw GroupApiException(e.message);
    } on FormatException catch (e) {
      debugPrint('joinGroupByInviteToken Parse-Fehler: $e');
      throw GroupApiException('Ungültige Serverantwort');
    } on GroupApiException {
      rethrow;
    } catch (e) {
      debugPrint('joinGroupByInviteToken Fehler: $e');
      throw GroupApiException('Netzwerkfehler');
    }
  }

  dynamic _decode(String body) {
    if (body.isEmpty) {
      return null;
    }
    return jsonDecode(body);
  }

  void _ensureSuccess(http.Response response, String fallbackMessage) {
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return;
    }
    throw GroupApiException(
      _extractErrorMessage(response.body, fallbackMessage),
      statusCode: response.statusCode,
    );
  }

  String _extractErrorMessage(String body, String fallback) {
    if (body.isEmpty) {
      return fallback;
    }

    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        final error = decoded['error'] ?? decoded['message'];
        if (error != null && error.toString().trim().isNotEmpty) {
          return error.toString();
        }

        final validationMessages = decoded.values
            .where(
              (value) => value != null && value.toString().trim().isNotEmpty,
            )
            .map((value) => value.toString())
            .toList();
        if (validationMessages.isNotEmpty) {
          return validationMessages.join('\n');
        }
      }
    } catch (_) {}

    return fallback;
  }

  Future<GroupMember> _updateGroupMemberRole(
    int groupId,
    int targetUserId, {
    required String endpoint,
    required String fallbackMessage,
  }) async {
    try {
      final response = await HttpService.authorizedRequest(
        '$_groupsBase/$groupId/$endpoint',
        'POST',
        body: {'targetUserId': targetUserId},
      );
      _ensureSuccess(response, fallbackMessage);

      final data = _decode(response.body);
      if (data is! Map<String, dynamic>) {
        throw GroupApiException('Ungültige Serverantwort');
      }

      return GroupMember.fromJson(data);
    } on UnauthorizedException {
      rethrow;
    } on TokenRefreshException catch (e) {
      debugPrint('_updateGroupMemberRole Token-Refresh-Fehler: ${e.message}');
      throw GroupApiException(e.message);
    } on FormatException catch (e) {
      debugPrint('_updateGroupMemberRole Parse-Fehler: $e');
      throw GroupApiException('Ungültige Serverantwort');
    } on GroupApiException {
      rethrow;
    } catch (e) {
      debugPrint('_updateGroupMemberRole Fehler: $e');
      throw GroupApiException('Netzwerkfehler');
    }
  }
}
