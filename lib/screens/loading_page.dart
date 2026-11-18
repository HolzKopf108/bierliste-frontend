import 'dart:async';

import 'package:bierliste/utils/navigation_helper.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../providers/auth_provider.dart';
import '../routes/app_routes.dart';
import '../services/android_notification_service.dart';
import '../services/group_api_service.dart';
import '../services/invite_link_service.dart';
import '../services/http_service.dart';
import '../services/offline_group_activity_service.dart';
import '../services/offline_group_users_service.dart';

class LoadingPage extends StatefulWidget {
  final GroupApiService? groupApiService;

  const LoadingPage({super.key, this.groupApiService});

  @override
  State<LoadingPage> createState() => _LoadingPageState();
}

class _LoadingPageState extends State<LoadingPage> {
  late final AuthProvider _authProvider;
  late final _groupApiService = widget.groupApiService ?? GroupApiService();
  bool _isHandlingNavigation = false;

  @override
  void initState() {
    super.initState();
    _authProvider = Provider.of<AuthProvider>(context, listen: false);
    _authProvider.addListener(_authStateChanged);
    _initializeAuth();
  }

  Future<void> _initializeAuth() async {
    await _authProvider.initialize();

    if (!mounted) {
      return;
    }

    if (_authProvider.isInitialized) {
      await _handleNavigation(_authProvider);
    }
  }

  void _authStateChanged() {
    if (_authProvider.isInitialized) {
      _handleNavigation(_authProvider);
    }
  }

  Future<void> _handleNavigation(AuthProvider authProvider) async {
    if (!mounted || _isHandlingNavigation) return;
    _isHandlingNavigation = true;

    _authProvider.removeListener(_authStateChanged);

    if (!authProvider.isAuthenticated) {
      await authProvider.logout(reason: authProvider.authErrorMessage);
      return;
    }

    Map<String, dynamic>? targetGroupArgs;
    if (authProvider.isAuthenticated) {
      final inviteLinkService = context.read<InviteLinkService>();
      final inviteHandled = await inviteLinkService
          .handlePendingInviteIfPossible(context: context);
      if (!mounted) return;
      if (inviteHandled) {
        return;
      }

      targetGroupArgs =
          await AndroidNotificationService.instance
              .consumePendingNavigationArgs() ??
          await _resolveInitialGroup();
      if (!mounted) return;
    }

    if (!mounted) return;

    if (authProvider.isAuthenticated) {
      if (targetGroupArgs != null) {
        await safePushReplacementNamed(
          context,
          '/groupDetail',
          arguments: targetGroupArgs,
        );
      } else {
        await safePushReplacementNamed(context, '/groups');
      }
    } else {
      await safePushReplacementNamed(context, '/login');
    }
  }

  Future<Map<String, dynamic>?> _resolveInitialGroup() async {
    try {
      final userEmail = _authProvider.userEmail;
      final cachedGroups = await _groupApiService.cachedGroups(userEmail);
      final groups =
          cachedGroups ?? await _groupApiService.refreshGroupList(userEmail);

      if (groups.isEmpty) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove('favoriteGroupId');
        return null;
      }

      final prefs = await SharedPreferences.getInstance();
      final favoriteGroupId = prefs.getInt('favoriteGroupId');

      final favoriteGroup = groups.where(
        (group) => group.id == favoriteGroupId,
      );
      final initialGroup = favoriteGroup.isNotEmpty
          ? favoriteGroup.first
          : groups.first;

      if (favoriteGroupId != initialGroup.id) {
        await prefs.setInt('favoriteGroupId', initialGroup.id);
      }
      if (cachedGroups == null && userEmail != null) {
        unawaited(_warmInitialGroup(userEmail, initialGroup.id));
      }

      return AppRoutes.groupArgs(initialGroup.id, groupName: initialGroup.name);
    } on UnauthorizedException {
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _warmInitialGroup(String userEmail, int groupId) async {
    await Future.wait([
      OfflineGroupUsersService.syncGroupMembersInBackground(userEmail, [
        groupId,
      ]),
      OfflineGroupActivityService.syncGroupActivitiesInBackground(userEmail, [
        groupId,
      ]),
    ]);
  }

  @override
  void dispose() {
    _authProvider.removeListener(_authStateChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return const Scaffold(body: Center(child: CircularProgressIndicator()));
  }
}
