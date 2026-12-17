import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/integration/classic/classic_login_js.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/state/classic_credentials.dart';
import 'package:webview_all/webview_all.dart';

/// Where the automatic SIGAA login flow currently stands.
enum ClassicPhase {
  /// Credentials read, page request sent.
  opening,

  /// Nothing stored — show instructions instead of the WebView.
  missingCredentials,

  /// Form filled; polling for the Turnstile token (button enable).
  waiting,

  /// The security check demands an action; the user must tap "Entrar".
  manual,

  /// The page failed to load.
  error,
}

/// Logs into the SIGAA website with the stored credentials:
/// fills the form, waits for the Turnstile token (the page enables its own
/// submit button only when a token is attached), clicks it, and returns to the
/// previous screen automatically when the authenticated portal is reached.
///
/// The WebView stays visible during login, so if Cloudflare asks for an
/// interaction the user can simply tap; success detection then closes it.
class ClassicLinkScreen extends StatefulWidget {
  const ClassicLinkScreen({super.key, required this.state});

  final AppState state;

  @override
  State<ClassicLinkScreen> createState() => _ClassicLinkScreenState();
}

class _ClassicLinkScreenState extends State<ClassicLinkScreen> {
  static const _loginUrl = 'https://sigaa.ifsc.edu.br/sigaa/verTelaLogin.do';
  static const _pollInterval = Duration(milliseconds: 400);
  static const _manualAfter = Duration(seconds: 25);
  static const _maxAutoClicks = 3;

  late final WebViewController _controller;
  ClassicCredentials? _creds;
  ClassicPhase _phase = ClassicPhase.opening;

  Timer? _poll;
  DateTime? _waitingSince;
  bool _pollStarted = false;
  bool _postClick = false;
  int _autoClicks = 0;

  @override
  void initState() {
    super.initState();
    // Create and configure the controller synchronously so it is ready before
    // the first frame; the setters' futures are intentionally not awaited.
    _controller = WebViewController();
    unawaited(_controller.setJavaScriptMode(JavaScriptMode.unrestricted));
    unawaited(
      _controller.setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: _onPageFinished,
          onWebResourceError: (e) {
            // Only main-frame failures matter; subresources fail all the time.
            if (e.isForMainFrame ?? true) {
              _poll?.cancel();
              if (mounted) setState(() => _phase = ClassicPhase.error);
            }
          },
        ),
      ),
    );
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    final creds = await widget.state.classicCredentials();
    if (!mounted) return;
    if (creds == null) {
      setState(() => _phase = ClassicPhase.missingCredentials);
      return;
    }
    _creds = creds;
    await _controller.loadRequest(Uri.parse(_loginUrl));
  }

  Future<void> _onPageFinished(String url) async {
    if (!mounted) return;
    if (isClassicPortalUrl(url)) {
      await _succeed();
      return;
    }
    if (!isClassicLoginUrl(url) || _creds == null) return;

    // (Re)fill on every login-page load: reloads clear the fields, and a
    // rejected submit lands back here too.
    _postClick = false;
    try {
      await _controller.runJavaScript(
        fillCredentialsJs(_creds!.username, _creds!.password),
      );
    } catch (e) {
      // Mid-navigation race — the next page finish tries again.
      return;
    }
    if (_phase == ClassicPhase.opening) {
      _phase = ClassicPhase.waiting;
      _waitingSince = DateTime.now();
      if (mounted) setState(() {});
    }
    if (!_pollStarted) {
      _pollStarted = true;
      _poll = Timer.periodic(_pollInterval, (_) => unawaited(_tick()));
    }
  }

  Future<void> _tick() async {
    if (!mounted) return;
    if (_phase != ClassicPhase.waiting && _phase != ClassicPhase.manual) {
      return;
    }
    try {
      final ready = decodeJsBool(
        await _controller.runJavaScriptReturningResult(submitReadyJs),
      );
      if (ready && !_postClick && _autoClicks < _maxAutoClicks) {
        _postClick = true;
        _autoClicks++;
        await _controller.runJavaScript(clickSubmitJs);
      }
    } catch (_) {
      // Navigating — try again on the next tick.
    }
    if (_phase == ClassicPhase.waiting &&
        _waitingSince != null &&
        DateTime.now().difference(_waitingSince!) > _manualAfter) {
      if (mounted) setState(() => _phase = ClassicPhase.manual);
    }
  }

  Future<void> _succeed() async {
    _poll?.cancel();
    var photo = '';
    try {
      photo = decodeJsString(
        await _controller.runJavaScriptReturningResult(photoUrlJs),
      );
    } catch (_) {
      // Photo extraction is best-effort; linking still counts.
    }
    if (!mounted) return;
    final marking = widget.state.markClassicLinked(
      photoUrl: photo.isEmpty ? null : photo,
    );
    // Linking is automatic: persist/notify the app state and return to the
    // previous screen instead of asking the user to confirm success.
    Navigator.of(context).pop();
    await marking;
  }

  IconData get _statusIcon => switch (_phase) {
    ClassicPhase.waiting => Icons.hourglass_top,
    ClassicPhase.manual => Icons.touch_app,
    _ => Icons.language,
  };

  bool get _spinning =>
      _phase == ClassicPhase.opening || _phase == ClassicPhase.waiting;

  String _statusText(AppLocalizations l10n) => switch (_phase) {
    ClassicPhase.opening => l10n.classicStatusOpening,
    ClassicPhase.waiting => l10n.classicStatusWaiting,
    ClassicPhase.manual => l10n.classicManualHint,
    ClassicPhase.missingCredentials => l10n.classicMissingCredentials,
    ClassicPhase.error => l10n.classicError,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final showWebView =
        _phase != ClassicPhase.missingCredentials &&
        _phase != ClassicPhase.error;
    final showLoginProgress = _spinning;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.classicScreenTitle)),
      body: Column(
        children: [
          if (showWebView && _phase == ClassicPhase.manual)
            _statusBanner(theme, l10n),
          if (showWebView)
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  WebViewWidget(controller: _controller),
                  if (showLoginProgress) _loginProgressOverlay(theme, l10n),
                ],
              ),
            )
          else
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _statusIcon,
                        size: 48,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(height: 16),
                      Text(_statusText(l10n), textAlign: TextAlign.center),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _loginProgressOverlay(ThemeData theme, AppLocalizations l10n) {
    final colorScheme = theme.colorScheme;
    return Material(
      color: theme.scaffoldBackgroundColor,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: SafeArea(
          minimum: const EdgeInsets.all(16),
          child: Container(
            decoration: ShapeDecoration(
              color:
                  theme.snackBarTheme.backgroundColor ??
                  colorScheme.inverseSurface,
              shadows: const [
                BoxShadow(
                  color: Color(0x33000000),
                  blurRadius: 12,
                  offset: Offset(0, 4),
                ),
              ],
              shape:
                  theme.snackBarTheme.shape ??
                  RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: colorScheme.onInverseSurface,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    _statusText(l10n),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onInverseSurface,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _statusBanner(ThemeData theme, AppLocalizations l10n) {
    final colorScheme = theme.colorScheme;
    return Material(
      color: colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            if (_spinning)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              Icon(_statusIcon, size: 18, color: colorScheme.onSurfaceVariant),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                _statusText(l10n),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
