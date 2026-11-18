import 'package:bierliste/models/user.dart';
import 'package:bierliste/providers/auth_provider.dart';
import 'package:bierliste/providers/user_provider.dart';
import 'package:bierliste/services/user_service.dart';
import 'package:bierliste/utils/navigation_helper.dart';
import 'package:bierliste/widgets/toast.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

class SettingsProfilPage extends StatefulWidget {
  const SettingsProfilPage({super.key});

  @override
  State<SettingsProfilPage> createState() => _SettingsProfilPageState();
}

class _SettingsProfilPageState extends State<SettingsProfilPage> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _usernameController = TextEditingController();
  final _password1Controller = TextEditingController();
  final _password2Controller = TextEditingController();

  bool get _isGoogleUser =>
      context.read<UserProvider>().user?.googleUser ?? false;

  bool _obscurePw1 = true;
  bool _obscurePw2 = true;

  String _originalUsername = '';
  bool _isLoading = false;
  bool _isLoadingProfile = true;
  bool _profileAvailable = false;

  @override
  void initState() {
    super.initState();
    _initializeUser();
  }

  Future<void> _initializeUser() async {
    setState(() => _isLoadingProfile = true);
    final userProvider = context.read<UserProvider>();
    final available = await userProvider.refreshProfile();
    final user = userProvider.user;
    if (!mounted) return;
    setState(() {
      _isLoadingProfile = false;
      _profileAvailable = available && user != null;
      if (available && user != null) {
        _originalUsername = user.username;
        _emailController.text = user.email;
        _usernameController.text = user.username;
      }
    });
  }

  @override
  void dispose() {
    _emailController.dispose();
    _usernameController.dispose();
    _password1Controller.dispose();
    _password2Controller.dispose();
    super.dispose();
  }

  Future<void> _saveProfile() async {
    if (!_formKey.currentState!.validate()) return;

    final newUsername = _usernameController.text.trim();
    final newPassword = _password1Controller.text.trim();

    setState(() => _isLoading = true);

    final userProvider = context.read<UserProvider>();
    bool updated = false;

    if (newUsername != _originalUsername) {
      try {
        await userProvider.updateUsername(newUsername);
      } catch (_) {
        if (!mounted) return;
        setState(() => _isLoading = false);
        Toast.show(context, 'Änderung konnte nicht bestätigt werden.');
        return;
      }
      if (!mounted) return;
      updated = true;
    }

    if (!_isGoogleUser && newPassword.isNotEmpty) {
      final error = await UserService.updatePassword(newPassword);
      if (error != null) {
        if (!mounted) return;
        setState(() => _isLoading = false);
        Toast.show(context, error);
        return;
      }
      updated = true;
    }

    if (!mounted) return;
    setState(() => _isLoading = false);

    if (updated) {
      _originalUsername = newUsername;
      _password1Controller.clear();
      _password2Controller.clear();
      Toast.show(context, 'Profil aktualisiert', type: ToastType.success);
      safePop(context);
    } else {
      Toast.show(context, 'Keine Änderungen vorgenommen', type: ToastType.info);
    }
  }

  Future<void> _startDeleteAccountFlow() async {
    final shouldContinue = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Konto löschen'),
          content: const SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Dein Konto wird endgültig gelöscht. Dieser Vorgang kann nicht rückgängig gemacht werden.',
                ),
                SizedBox(height: 12),
                Text(
                  'Du wirst aus allen Gruppen entfernt und in den Gruppenverläufen anonymisiert.',
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Abbrechen'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Weiter'),
            ),
          ],
        );
      },
    );

    if (!mounted || shouldContinue != true) {
      return;
    }

    await _showDeleteAccountConfirmationDialog();
  }

  Future<void> _showDeleteAccountConfirmationDialog() async {
    final authProvider = context.read<AuthProvider>();
    final confirmController = TextEditingController();

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        var isDeleting = false;
        String? errorMessage;

        return StatefulBuilder(
          builder: (context, setDialogState) {
            Future<void> submitDelete() async {
              if (isDeleting) {
                return;
              }

              if (confirmController.text.trim() != 'LÖSCHEN') {
                setDialogState(() {
                  errorMessage = 'Bitte gib „LÖSCHEN“ ein, um fortzufahren.';
                });
                return;
              }

              setDialogState(() {
                isDeleting = true;
                errorMessage = null;
              });

              final result = await UserService.deleteAccount();
              if (!mounted || !dialogContext.mounted) {
                return;
              }

              if (result.isSuccess) {
                Navigator.of(dialogContext).pop();
                await authProvider.logout();
                return;
              }

              if (result.shouldLogout) {
                Navigator.of(dialogContext).pop();
                await authProvider.logout(reason: result.message);
                return;
              }

              setDialogState(() {
                isDeleting = false;
                errorMessage = result.message;
              });
            }

            return AlertDialog(
              title: const Text('Konto endgültig löschen'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Gib „LÖSCHEN“ ein, um dein Konto jetzt zu löschen.',
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: confirmController,
                      enabled: !isDeleting,
                      autofocus: true,
                      decoration: const InputDecoration(
                        labelText: 'Bestätigung',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    if (errorMessage != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        errorMessage!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: isDeleting
                      ? null
                      : () => Navigator.of(dialogContext).pop(),
                  child: const Text('Zurück'),
                ),
                ElevatedButton.icon(
                  icon: isDeleting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.delete_forever),
                  label: Text(
                    errorMessage == null ? 'Konto löschen' : 'Erneut versuchen',
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.red,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: isDeleting ? null : submitDelete,
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    final appBar = AppBar(title: const Text('Profil bearbeiten'));
    if (_isLoadingProfile || !_profileAvailable) {
      return Scaffold(
        appBar: appBar,
        body: _isLoadingProfile
            ? const Center(child: CircularProgressIndicator())
            : Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Kontoeinstellungen benötigen eine Verbindung.'),
                    TextButton(
                      onPressed: _initializeUser,
                      child: const Text('Erneut laden'),
                    ),
                  ],
                ),
              ),
      );
    }

    return Scaffold(
      appBar: appBar,
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const SizedBox(height: 40),

            TextFormField(
              controller: _emailController,
              enabled: false,
              decoration: const InputDecoration(
                labelText: 'E-Mail',
                border: OutlineInputBorder(),
              ),
            ),

            const SizedBox(height: 20),

            TextFormField(
              controller: _usernameController,
              maxLength: User.maxUsernameLength,
              decoration: const InputDecoration(
                labelText: 'Benutzername',
                border: OutlineInputBorder(),
              ),
              validator: User.validateUsername,
            ),

            const SizedBox(height: 40),

            TextFormField(
              controller: _password1Controller,
              obscureText: _obscurePw1,
              enabled: !_isGoogleUser,
              decoration: InputDecoration(
                labelText: 'Neues Passwort',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscurePw1 ? Icons.visibility : Icons.visibility_off,
                  ),
                  onPressed: () => setState(() => _obscurePw1 = !_obscurePw1),
                ),
              ),
              validator: (value) {
                if (value != null && value.isNotEmpty && value.length < 8) {
                  return 'Passwort muss mindestens 8 Zeichen lang sein';
                }
                return null;
              },
            ),

            const SizedBox(height: 20),

            TextFormField(
              controller: _password2Controller,
              obscureText: _obscurePw2,
              enabled: !_isGoogleUser,
              decoration: InputDecoration(
                labelText: 'Passwort bestätigen',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscurePw2 ? Icons.visibility : Icons.visibility_off,
                  ),
                  onPressed: () => setState(() => _obscurePw2 = !_obscurePw2),
                ),
              ),
              validator: (value) {
                if (_password1Controller.text.isNotEmpty &&
                    value != _password1Controller.text) {
                  return 'Passwörter stimmen nicht überein';
                }
                return null;
              },
            ),

            const SizedBox(height: 50),
            const Divider(indent: 16, endIndent: 16),
            const SizedBox(height: 50),

            ElevatedButton.icon(
              icon: const Icon(Icons.save),
              label: _isLoading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Text('Speichern'),
              style: ElevatedButton.styleFrom(
                backgroundColor: theme.colorScheme.primary,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
                textStyle: const TextStyle(fontWeight: FontWeight.bold),
              ),
              onPressed: _isLoading ? null : _saveProfile,
            ),

            const SizedBox(height: 50),
            Row(
              children: const [
                Expanded(child: Divider()),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    'Gefahrenbereich',
                    style: TextStyle(
                      color: Colors.red,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                Expanded(child: Divider()),
              ],
            ),
            const SizedBox(height: 35),

            Container(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.error
                    .withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.red),
              ),
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: const [
                      Icon(Icons.warning_amber_rounded, color: Colors.red),
                      SizedBox(width: 8),
                      Text(
                        'Konto unwiderruflich löschen',
                        style: TextStyle(
                          color: Colors.red,
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Du wirst aus allen Gruppen entfernt, in den Gruppenverläufen anonymisiert und dein Konto wird danach gelöscht.',
                    style: TextStyle(color: Colors.red),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      icon: const Icon(Icons.delete_forever),
                      label: const Text('KONTO LÖSCHEN'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.red,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        textStyle: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      onPressed: _startDeleteAccountFlow,
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 75),
          ],
        ),
      ),
    );
  }
}
