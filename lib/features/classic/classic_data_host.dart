import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:webview_all/webview_all.dart';

import '../../data/logging.dart';
import '../../state/app_state.dart';
import 'classic_data_controller.dart';

/// Keeps the off-screen SIGAA session WebView alive while the site is
/// linked. It feeds grades, Courses/news, and the Home news card.
///
/// The platform view must stay in the widget tree (attached and laid out)
/// for its JS to run, so it sits far off-canvas and ignores pointer input —
/// it never appears on screen. Hosted by the home shell: logging out
/// unmounts it, dropping the session view (cookies persist app-wide, but
/// no fetches happen while unlinked).
///
/// Recovery is now owned by [AppState]; this widget only attaches the WebView
/// and forwards status changes.
class ClassicDataHost extends StatefulWidget {
  const ClassicDataHost({super.key, required this.state});

  final AppState state;

  @override
  State<ClassicDataHost> createState() => _ClassicDataHostState();
}

class _ClassicDataHostState extends State<ClassicDataHost> {
  @override
  void initState() {
    super.initState();
    widget.state.classicData.addListener(_onClassicDataChanged);
    _maybeAttach();
  }

  @override
  void didUpdateWidget(ClassicDataHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state) {
      oldWidget.state.classicData.removeListener(_onClassicDataChanged);
      widget.state.classicData.addListener(_onClassicDataChanged);
    }
    _maybeAttach();
  }

  void _onClassicDataChanged() {
    // AppState.classicDataStateChanged() handles recovery triggering.
    // This widget only keeps the WebView attached.
    // Log status changes for debugging.
    if (widget.state.classicData.status == ClassicDataStatus.needsRelink) {
      appLog(
        'classicDataHost: relink signal received; '
        'linked=${widget.state.classicLinked}',
      );
    }
  }

  /// Attaches the WebView if linked and not using a fixture source.
  void _maybeAttach() {
    // Offline fallback is deliberately cache-only. Do not warm the WebView or
    // launch automatic session recovery until the primary API has reconnected.
    if (!widget.state.classicLinked || widget.state.offlineCacheMode) return;
    // Tests inject a fixture-backed source instead of the live WebView; there
    // is nothing to attach in that case (and platforms without the WebView
    // plugin must not be asked to create one).
    if (widget.state.classicSourceOverride != null) return;
    final controller = widget.state.classicData;
    if (!controller.attached) {
      // Fire and forget: screens awaiting data block inside ClassicApi until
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
