import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/stream_text_accumulator.dart';
import 'package:sanad_client/features/conversations/presentation/utils/stream_reveal_buffer.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/app_markdown_renderer.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';

/// Assistant Markdown body boundary: keeps the existing selection, direction,
/// and stable key wrapper while choosing between the direct renderer and the
/// paced reveal widget for a running buffered row.
class AssistantMarkdownBody extends StatelessWidget {
  const AssistantMarkdownBody({
    super.key,
    required this.eventId,
    required this.eventStatus,
    required this.data,
    required this.textView,
    required this.direction,
    required this.containsRtl,
    required this.streamRevealBypassed,
    required this.blockMode,
    required this.assistantProbe,
    this.onTapLink,
    this.onLayoutChanged,
  });

  final String eventId;
  final EventStatus eventStatus;
  final String data;
  final StreamTextView? textView;
  final TextDirection direction;
  final bool containsRtl;
  final bool streamRevealBypassed;
  final bool blockMode;
  final bool assistantProbe;
  final void Function(String text, String? href, String title)? onTapLink;
  final VoidCallback? onLayoutChanged;

  bool get _pacedReveal =>
      !streamRevealBypassed &&
      eventStatus == EventStatus.running &&
      textView != null &&
      textView!.isBuffered;

  @override
  Widget build(BuildContext context) {
    return SelectionArea(
      child: Directionality(
        textDirection: direction,
        child: KeyedSubtree(
          key: Key('assistant_message_body:$eventId'),
          child: SizedBox(
            width: double.infinity,
            child: _pacedReveal
                ? StreamedMarkdownReveal(
                    data: data,
                    textView: textView,
                    containsRtl: containsRtl,
                    bypassed: streamRevealBypassed,
                    isFinal: true,
                    blockMode: blockMode,
                    assistantProbe: assistantProbe,
                    onTapLink: onTapLink,
                    onLayoutChanged: onLayoutChanged,
                  )
                : AppMarkdownRenderer(
                    data: data,
                    isFinal: true,
                    onTapLink: onTapLink,
                    blockMode: blockMode,
                    textView: textView,
                    containsRtl: containsRtl,
                    assistantProbe: assistantProbe,
                  ),
          ),
        ),
      ),
    );
  }
}

/// Paced reveal boundary for one running assistant Markdown row.
///
/// The latest canonical text is only a target. A single lazy vsync ticker
/// advances a [StreamRevealBuffer] in whole graphemes and publishes at most one
/// committed prefix per frame. Chunk arrivals, terminal/bypass states, and
/// reduced-motion changes resolve in build with terminal/reduced-motion/reset
/// taking precedence over a staged tick. The committed tuple (prefix length,
/// prefix view, prefix data, canonical direction/RTL supplied by the row) is
/// retained identically while the cursor has not advanced.
class StreamedMarkdownReveal extends StatefulWidget {
  const StreamedMarkdownReveal({
    super.key,
    required this.data,
    required this.textView,
    required this.containsRtl,
    required this.bypassed,
    required this.isFinal,
    required this.blockMode,
    required this.assistantProbe,
    this.onTapLink,
    this.onLayoutChanged,
  });

  /// Full canonical text for the current revision.
  final String data;

  /// Buffered view backing [data]; pacing only applies to a buffered view.
  final StreamTextView? textView;

  /// Whole-message RTL predicate computed by the row from canonical text.
  final bool? containsRtl;

  /// True when this row must render full canonical text directly (terminal,
  /// Stop-bypass, idle, error, pending navigation, non-streaming, reduced
  /// motion).
  final bool bypassed;

  /// Renderer styling mode only; it never decides terminal bypass.
  final bool isFinal;
  final bool blockMode;
  final bool assistantProbe;
  final void Function(String text, String? href, String title)? onTapLink;

  /// Invoked in a post-frame callback after a committed reveal growth so the
  /// outer timeline owner can advance its follow target.
  final VoidCallback? onLayoutChanged;

  @override
  State<StreamedMarkdownReveal> createState() => _StreamedMarkdownRevealState();
}

class _StreamedMarkdownRevealState extends State<StreamedMarkdownReveal>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final StreamRevealBuffer _buffer = StreamRevealBuffer();
  Ticker? _ticker;
  Duration? _lastTickElapsed;
  bool _tickerRunning = false;
  bool _tickerModeEnabled = true;
  StreamTextView? _lastView;
  bool _mediaDisableAnimations = false;
  int _committedLength = -1;
  StreamTextView? _committedView;
  String? _committedData;
  Object? _committedBuffer;

  bool get _isBuffered => widget.textView != null && widget.textView!.isBuffered;

  bool get _platformReduceMotion =>
      WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.reduceMotion;

  bool get _reducedMotion => _mediaDisableAnimations || _platformReduceMotion;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncTarget(append: false);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _mediaDisableAnimations = MediaQuery.disableAnimationsOf(context);
    final enabled = TickerMode.valuesOf(context).enabled;
    if (enabled != _tickerModeEnabled) {
      _tickerModeEnabled = enabled;
      // Never spend a muted interval: stop and reset the ticker origin.
      _stopTicker();
      if (enabled) _syncRunningState();
    }
    _syncRunningState();
  }

  @override
  void didUpdateWidget(covariant StreamedMarkdownReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    final view = widget.textView;
    final previous = _lastView;
    final sameBuffer = view != null &&
        previous != null &&
        view.isBuffered &&
        previous.isBuffered &&
        identical(view.buffer, previous.buffer) &&
        view.end >= previous.end;
    _syncTarget(append: sameBuffer);
    if (oldWidget.bypassed != widget.bypassed) {
      _resolveBypass();
    }
    _syncRunningState();
  }

  @override
  void didChangeAccessibilityFeatures() {
    super.didChangeAccessibilityFeatures();
    if (!mounted) return;
    setState(() {});
    _resolveBypass();
    _syncRunningState();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopTicker();
    _ticker?.dispose();
    _ticker = null;
    super.dispose();
  }

  void _syncTarget({required bool append}) {
    final view = widget.textView;
    if (view == null || !view.isBuffered) {
      // Plain/snapshot revisions have no #530 append proof: use the safe
      // direct path and never create a false lineage.
      _lastView = view;
      _buffer.reset();
      _committedLength = -1;
      _committedView = null;
      _committedData = null;
      return;
    }
    final previous = _lastView;
    final replacement = previous != null &&
        previous.isBuffered &&
        !identical(previous.buffer, view.buffer);
    if (replacement || (previous != null && view.end < previous.end)) {
      _buffer.reset();
      _committedLength = -1;
      _committedView = null;
      _committedData = null;
    }
    _lastView = view;
    _buffer.updateTarget(widget.data, append: append && previous != null);
  }

  void _resolveBypass() {
    if (_reducedMotion || widget.bypassed) {
      if (_buffer.hasBacklog) {
        _buffer.flush();
        _stopTicker();
      } else {
        _stopTicker();
      }
    }
  }

  void _syncRunningState() {
    final paced = !_reducedMotion && !widget.bypassed && _isBuffered;
    if (!paced) {
      _stopTicker();
      return;
    }
    if (_buffer.hasBacklog && !_buffer.isWaitingOnSyntax) {
      _startTicker();
    } else {
      _stopTicker();
    }
  }

  void _startTicker() {
    if (!mounted || _tickerRunning || !_tickerModeEnabled) return;
    final ticker = _ticker ??= createTicker(_handleTick);
    _lastTickElapsed = null;
    ticker.start();
    _tickerRunning = true;
  }

  void _stopTicker() {
    if (_tickerRunning) {
      _ticker?.stop();
      _tickerRunning = false;
    }
    _lastTickElapsed = null;
  }

  void _handleTick(Duration elapsed) {
    if (!mounted) return;
    final last = _lastTickElapsed;
    _lastTickElapsed = elapsed;
    final dt = last == null ? Duration.zero : elapsed - last;
    final advanced = _buffer.advance(dt);
    if (!advanced) {
      if (!_buffer.hasBacklog || _buffer.isWaitingOnSyntax) {
        _stopTicker();
      }
      return;
    }
    setState(() {});
    final callback = widget.onLayoutChanged;
    if (callback != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        callback();
      });
    }
    if (!_buffer.hasBacklog || _buffer.isWaitingOnSyntax) {
      _stopTicker();
    }
  }

  ({StreamTextView? view, String data}) _resolveCommitted(int length) {
    final targetView = widget.textView;
    final targetData = widget.data;
    final buffer = targetView?.buffer;
    final sameBuffer = identical(buffer, _committedBuffer);
    if (length >= targetData.length) {
      _committedLength = length;
      _committedBuffer = buffer;
      _committedView = targetView;
      _committedData = targetData;
      return (view: targetView, data: targetData);
    }
    if (sameBuffer && length == _committedLength && _committedData != null && _committedView != null) {
      // Cursor did not advance: retain the identical committed tuple.
      return (view: _committedView, data: _committedData!);
    }
    final prefixView = targetView?.prefix(length);
    final String prefixData;
    if (prefixView != null && prefixView.isBuffered && widget.blockMode) {
      // The #625 block renderer consumes the buffered view range directly
      // without flattening the already completed prefix on every frame.
      prefixData = targetData;
    } else if (prefixView != null) {
      prefixData = prefixView.materialize();
      MarkdownRenderScope.maybeOf(context)?.probe?.recordPrefixMaterialization(length);
    } else {
      prefixData = targetData.substring(0, length);
    }
    _committedLength = length;
    _committedBuffer = buffer;
    _committedView = prefixView;
    _committedData = prefixData;
    return (view: prefixView, data: prefixData);
  }

  @override
  Widget build(BuildContext context) {
    // Re-read platform and inherited accessibility state in build so terminal,
    // reduced-motion, and reset precedence always resolve over a staged tick.
    final reducedMotion = _reducedMotion;
    final bypass = widget.bypassed || reducedMotion || !_isBuffered;
    final int committed;
    if (bypass) {
      if (_buffer.hasBacklog) {
        _buffer.flush();
      }
      _stopTicker();
      committed = widget.data.length;
    } else if (_buffer.hasBacklog) {
      committed = _buffer.revealedUtf16;
    } else {
      _stopTicker();
      committed = widget.data.length;
    }
    final resolved = _resolveCommitted(committed);
    return AppMarkdownRenderer(
      data: resolved.data,
      isFinal: widget.isFinal,
      onTapLink: widget.onTapLink,
      blockMode: widget.blockMode,
      textView: resolved.view,
      containsRtl: widget.containsRtl,
      assistantProbe: widget.assistantProbe,
    );
  }
}
