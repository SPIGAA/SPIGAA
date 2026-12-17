import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:spigaa/app/failure_message.dart';
import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/widgets/status_banner.dart';

/// Reproduces the traced /login form and reports the outcome: a success
/// SnackBar, or an inline banner stating exactly why the login failed (with an
/// expandable technical detail).
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, required this.state});

  final AppState state;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _user = TextEditingController();
  final _pass = TextEditingController();

  bool _obscurePass = true;
  bool _showDetail = false;
  bool _wasLoading = false;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onStateChanged);
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  void _onStateChanged() {
    if (!mounted) return;
    final st = widget.state.status;
    if (_wasLoading && st == AppStatus.ready) {
      // The shell replaces this screen on `ready`, but the root
      // ScaffoldMessenger keeps the message alive across that swap.
      _announce(
        context.l10n.loginSuccess(widget.state.userProfile?.fullName ?? ''),
        success: true,
      );
    }
    _wasLoading = st == AppStatus.loading;
    setState(() {});
  }

  void _announce(String text, {required bool success}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            text,
            // The snackBarTheme sets onInverseSurface text, which is dark in
            // dark mode — unreadable on the fixed green. Force white there.
            style: success ? const TextStyle(color: Colors.white) : null,
          ),
          backgroundColor: success
              ? const Color(0xFF2E7D32)
              : Theme.of(context).colorScheme.error,
          duration: const Duration(seconds: 6),
        ),
      );
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    if (!(_formKey.currentState?.validate() ?? false)) return;
    _wasLoading = true;
    await widget.state.login(_user.text.trim(), _pass.text);
    if (widget.state.status == AppStatus.ready) {
      // Signals the OS that the username+password pair is complete, so the
      // password manager offers to save it. Called only on success, a
      // failed attempt must not offer to store wrong credentials.
      TextInput.finishAutofillContext();
    }
    if (!mounted) return;
    // Success is announced in _onStateChanged (fires before we get here);
    // failure is rendered inline below, so add a snackbar for visibility too.
    if (widget.state.status == AppStatus.error) {
      _announce(_errorMessage(context.l10n), success: false);
    }
  }

  /// Localized body text for the current failure, if any.
  String _errorMessage(AppLocalizations l10n) {
    final failure = widget.state.failure;
    return failure == null ? '' : l10n.messageFor(failure);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final status = widget.state.status;
    final busy = status == AppStatus.loading;
    final failure = status == AppStatus.error ? widget.state.failure : null;
    final error = failure == null ? null : l10n.messageFor(failure);

    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400, minWidth: 280),
            child: AutofillGroup(
              child: Form(
                key: _formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 88,
                        height: 88,
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primaryContainer,
                          borderRadius: BorderRadius.circular(24),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.school_rounded,
                          size: 52,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),
                    Text(
                      l10n.loginTagline,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      l10n.loginSubtitle,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 32),
                    TextFormField(
                      controller: _user,
                      enabled: !busy,
                      autocorrect: false,
                      enableSuggestions: false,
                      autofillHints: const [AutofillHints.username],
                      textInputAction: TextInputAction.next,
                      decoration: InputDecoration(
                        labelText: l10n.loginUsernameLabel,
                        prefixIcon: const Icon(Icons.person_outline),
                        border: const OutlineInputBorder(),
                      ),
                      validator: (v) => (v == null || v.trim().isEmpty)
                          ? l10n.loginUsernameRequired
                          : null,
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: _pass,
                      enabled: !busy,
                      obscureText: _obscurePass,
                      autofillHints: const [AutofillHints.password],
                      onFieldSubmitted: (_) => _submit(),
                      decoration: InputDecoration(
                        labelText: l10n.loginPasswordLabel,
                        prefixIcon: const Icon(Icons.lock_outline),
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscurePass
                                ? Icons.visibility_off
                                : Icons.visibility,
                          ),
                          tooltip: _obscurePass
                              ? l10n.loginShowPassword
                              : l10n.loginHidePassword,
                          onPressed: busy
                              ? null
                              : () => setState(
                                  () => _obscurePass = !_obscurePass,
                                ),
                        ),
                      ),
                      validator: (v) => (v == null || v.isEmpty)
                          ? l10n.loginPasswordRequired
                          : null,
                    ),
                    if (error != null) ...[
                      const SizedBox(height: 16),
                      StatusBanner(
                        icon: Icons.error_outline,
                        color: theme.colorScheme.error,
                        title: l10n.loginFailedTitle,
                        body: error,
                        detail: widget.state.detail,
                        showDetail: _showDetail,
                        onToggleDetail: () =>
                            setState(() => _showDetail = !_showDetail),
                      ),
                    ],
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: busy ? null : _submit,
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                      ),
                      child: busy
                          ? const SizedBox(
                              height: 20,
                              width: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(l10n.loginButton),
                    ),
                    if (busy) ...[
                      const SizedBox(height: 12),
                      Text(
                        l10n.loginConnecting,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (widget.state.credentialCleanupStatus == CredentialCleanupStatus.failed) ...[
                      const SizedBox(height: 20),
                      StatusBanner(
                        icon: Icons.lock_outline,
                        color: theme.colorScheme.error,
                        title: l10n.credentialCleanupFailedTitle,
                        body: l10n.credentialCleanupFailedMessage,
                      ),
                      TextButton.icon(
                        key: const Key('retryCredentialCleanup'),
                        onPressed: () => widget.state.retryCredentialCleanup(),
                        icon: const Icon(Icons.refresh),
                        label: Text(l10n.retryButton),
                      ),
                    ],
                    if (widget.state.widgetCleanupStatus == WidgetCleanupStatus.failed) ...[
                      const SizedBox(height: 20),
                      StatusBanner(
                        icon: Icons.widgets_outlined,
                        color: theme.colorScheme.error,
                        title: l10n.widgetCleanupFailedTitle,
                        body: l10n.widgetCleanupFailedMessage,
                      ),
                      TextButton.icon(
                        key: const Key('retryWidgetCleanup'),
                        onPressed: () => widget.state.retryWidgetCleanup(),
                        icon: const Icon(Icons.refresh),
                        label: Text(l10n.retryButton),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
