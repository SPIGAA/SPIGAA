import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:webview_all/webview_all.dart';

import '../../app/l10n.dart';
import '../../data/logging.dart';
import '../../state/app_state.dart';
import 'classic_data_controller.dart';
import 'classic_link_screen.dart';

/// Keeps the off-screen SIGAA session WebView alive while the site is
/// linked. It feeds grades, Courses/news, and the Home news card.
///
/// The platform view must stay in the widget tree (attached and laid out)
/// for its JS to run, so it sits far off-canvas and ignores pointer input —
/// it never appears on screen. Hosted by the home shell: logging out
/// unmounts it, dropping the session view (cookies persist app-wide, but
/// no fetches happen while unlinked).
class ClassicDataHost extends StatefulWidget {
  const ClassicDataHost({super.key, required this.state});

  final AppState state;

  @override
  State<ClassicDataHost> createState() => _ClassicDataHostState();
}

class _ClassicDataHostState extends State<ClassicDataHost> {
  bool _relinkRouteOpen = false;
  bool _relinkAttempted = false;

  @override
  void initState() {
    super.initState();
    widget.state.classicData.addListener(_onClassicDataChanged);
    _maybeAttach();
    _maybeAutoRelink();
  }

  @override
  void didUpdateWidget(ClassicDataHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state) {
      oldWidget.state.classicData.removeListener(_onClassicDataChanged);
      widget.state.classicData.addListener(_onClassicDataChanged);
    }
    _maybeAttach();
    _maybeAutoRelink();
  }

  void _onClassicDataChanged() {
    if (widget.state.classicData.status == ClassicDataStatus.needsRelink) {
      appLog(
        'classicDataHost: relink signal received; '
        'linked=${widget.state.classicLinked}, '
        'attempted=$_relinkAttempted, inProgress=$_relinkRouteOpen',
      );
    }
    if (widget.state.classicData.status == ClassicDataStatus.ready) {
      _relinkAttempted = false;
    }
    _maybeAutoRelink();
  }

  /// A session-death signal from the hidden portal WebView or one of its
  /// same-origin fetches starts the saved-credential flow once per expiry.
  void _maybeAutoRelink() {
    // Fixture-backed tests never have a real WebView session to restore.
    if (widget.state.classicSourceOverride != null) return;
    final classicData = widget.state.classicData;
    if (!widget.state.classicLinked ||
        classicData.status != ClassicDataStatus.needsRelink ||
        _relinkRouteOpen ||
        _relinkAttempted) {
      return;
    }

    _relinkAttempted = true;
    _relinkRouteOpen = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        _relinkRouteOpen = false;
        return;
      }
      unawaited(_relinkInBackground());
    });
  }

  Future<void> _relinkInBackground() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final l10n = context.l10n;
    appLog('classicDataHost: starting background SIGAA re-authentication');
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 55),
          behavior: SnackBarBehavior.floating,
          content: Row(
            children: [
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 12),
              Expanded(child: Text(l10n.classicRelinkProgress)),
            ],
          ),
        ),
      );

    try {
      final credentials = await widget.state.classicCredentials();
      if (credentials == null) {
        appLog('classicDataHost: no saved SIGAA credentials');
        throw StateError('SIGAA credentials missing');
      }
      final controller = widget.state.classicData;
      final relinked = await controller.relinkWithCredentials(
        username: credentials.username,
        password: credentials.password,
      );
      if (!relinked) {
        appLog('classicDataHost: background SIGAA re-authentication failed');
        throw StateError('Automatic SIGAA relink failed');
      }
      if (!mounted) return;

      await widget.state.markClassicLinked(
        photoUrl: await controller.readClassicPhotoUrl(),
        rewarm: false,
      );
      appLog('classicDataHost: background SIGAA re-authentication succeeded');
      messenger?.hideCurrentSnackBar();
    } catch (error) {
      appLog(
        'classicDataHost: background SIGAA re-authentication error '
        '(${error.runtimeType})',
      );
      if (mounted) {
        messenger
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(l10n.classicRelinkFailed),
              action: SnackBarAction(
                label: l10n.classicLinkButton,
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => ClassicLinkScreen(state: widget.state),
                  ),
                ),
              ),
            ),
          );
      }
    } finally {
      _relinkRouteOpen = false;
      if (mounted &&
          widget.state.classicData.status == ClassicDataStatus.ready) {
        _relinkAttempted = false;
      }
    }
  }

  void _maybeAttach() {
    if (!widget.state.classicLinked) return;
    // Tests inject a fixture-backed source instead of the live WebView; there
    // is nothing to attach in that case (and platforms without the WebView
    // plugin must not be asked to create one).
    if (widget.state.classicSourceOverride != null) return;
    final controller = widget.state.classicData;
    if (!controller.attached) {
      // Fire and forget: screens awaiting date block inside ClassicApi until
      // the warm-up finishes (or surface a re-link prompt).
      unawaited(controller.ensureAttached());
    }
  }

  @override
  void dispose() {
    widget.state.classicData.removeListener(_onClassicDataChanged);
    widget.state.classicData.detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.state.classicData.webViewController;
    if (!widget.state.classicLinked || controller == null) {
      return const SizedBox.shrink();
    }
    return Stack(
      children: [
        Positioned(
          left: -10000,
          top: -10000,
          width: 480,
          height: 800,
          child: IgnorePointer(child: WebViewWidget(controller: controller)),
        ),
      ],
    );
  }
}
