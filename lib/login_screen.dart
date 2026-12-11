// ─────────────────────────────────────────────────────────────────────────────
// FILE: lib/login_screen.dart
//
// PURPOSE:
//   Material 3 local-only offline demo login screen (SQLite-backed).
//   Supports creating a local account, signing in, or continuing as Guest.
// ─────────────────────────────────────────────────────────────────────────────

import 'package:flutter/material.dart';

import 'history_db.dart';
import 'theme.dart';

class LoginScreen extends StatefulWidget {
  final ValueChanged<String> onAuthenticated;

  const LoginScreen({super.key, required this.onAuthenticated});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _userController = TextEditingController();
  final _passController = TextEditingController();

  bool _isRegisterMode = false;
  bool _obscurePassword = true;
  bool _isSubmitting = false;
  String? _errorMessage;

  @override
  void dispose() {
    _userController.dispose();
    _passController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });

    try {
      final username = _userController.text.trim();
      final password = _passController.text;

      final String? err = _isRegisterMode
          ? await HistoryDb.instance.registerDemoUser(username, password)
          : await HistoryDb.instance.loginDemoUser(username, password);

      if (!mounted) return;
      if (err != null) {
        setState(() => _errorMessage = err);
        return;
      }

      final active = await HistoryDb.instance.getActiveDemoUser();
      if (!mounted) return;
      widget.onAuthenticated(active ?? username);
    } catch (e) {
      if (mounted) setState(() => _errorMessage = 'Could not sign in: $e');
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Future<void> _continueAsGuest() async {
    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });
    try {
      await HistoryDb.instance.setActiveDemoUser('Guest');
      if (mounted) widget.onAuthenticated('Guest');
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Card(
                elevation: 2,
                color: scheme.surfaceContainerLow,
                shape: AppTheme.outlinedCardShape(scheme, radius: AppRadii.hero),
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.xl),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: Container(
                          padding: const EdgeInsets.all(AppSpacing.lg),
                          decoration: BoxDecoration(
                            color: scheme.primaryContainer,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.document_scanner_outlined,
                            size: 40,
                            color: scheme.onPrimaryContainer,
                          ),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.md),
                      Text(
                        'Food Label Analyzer',
                        textAlign: TextAlign.center,
                        style: text.headlineSmall?.copyWith(color: scheme.onSurface),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        'Local Demo Login (Offline)',
                        textAlign: TextAlign.center,
                        style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                      const SizedBox(height: AppSpacing.xl),

                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment<bool>(
                            value: false,
                            label: Text('Sign In'),
                            icon: Icon(Icons.login),
                          ),
                          ButtonSegment<bool>(
                            value: true,
                            label: Text('Create Account'),
                            icon: Icon(Icons.person_add_outlined),
                          ),
                        ],
                        selected: {_isRegisterMode},
                        onSelectionChanged: (set) {
                          setState(() {
                            _isRegisterMode = set.first;
                            _errorMessage = null;
                          });
                        },
                      ),
                      const SizedBox(height: AppSpacing.lg),

                      TextField(
                        controller: _userController,
                        textInputAction: TextInputAction.next,
                        decoration: const InputDecoration(
                          labelText: 'Username',
                          prefixIcon: Icon(Icons.person_outline),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.md),

                      TextField(
                        controller: _passController,
                        obscureText: _obscurePassword,
                        onSubmitted: (_) => _isSubmitting ? null : _submit(),
                        decoration: InputDecoration(
                          labelText: 'Password',
                          prefixIcon: const Icon(Icons.lock_outline),
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscurePassword
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                            ),
                            onPressed: () =>
                                setState(() => _obscurePassword = !_obscurePassword),
                          ),
                        ),
                      ),

                      if (_errorMessage != null) ...[
                        const SizedBox(height: AppSpacing.md),
                        Container(
                          padding: const EdgeInsets.all(AppSpacing.md),
                          decoration: BoxDecoration(
                            color: scheme.errorContainer,
                            borderRadius: BorderRadius.circular(AppRadii.md),
                            border: Border.all(color: scheme.error),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.error_outline,
                                size: 18,
                                color: scheme.onErrorContainer,
                              ),
                              const SizedBox(width: AppSpacing.sm),
                              Expanded(
                                child: Text(
                                  _errorMessage!,
                                  style: text.bodySmall?.copyWith(
                                    color: scheme.onErrorContainer,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],

                      const SizedBox(height: AppSpacing.lg),
                      FilledButton(
                        onPressed: _isSubmitting ? null : _submit,
                        child: _isSubmitting
                            ? SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: scheme.onPrimary,
                                ),
                              )
                            : Text(
                                _isRegisterMode ? 'Create Local Account' : 'Sign In',
                              ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      OutlinedButton.icon(
                        onPressed: _isSubmitting ? null : _continueAsGuest,
                        icon: const Icon(Icons.person_outline),
                        label: const Text('Continue as Guest (Demo)'),
                      ),
                      const SizedBox(height: AppSpacing.lg),
                      Container(
                        padding: const EdgeInsets.all(AppSpacing.md),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(AppRadii.md),
                          border: Border.all(color: scheme.outlineVariant),
                        ),
                        child: Text(
                          'Offline demo login stored locally in SQLite on this device (no backend or cloud auth).',
                          textAlign: TextAlign.center,
                          style: text.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
