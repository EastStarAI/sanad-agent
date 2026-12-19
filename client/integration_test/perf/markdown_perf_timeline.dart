import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_tail_follow.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_geometry.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/sidebar/sidebar_composition.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'markdown_perf_metrics.dart';

/// Default macOS window geometry and the real conversation pane it produces:
/// 1400×900 window minus the pinned 300 px desktop sidebar and 10 px resize
/// handle.
const double markdownBenchWindowWidth = 1400;
const double markdownBenchWindowHeight = 900;
const double markdownBenchSidebarWidth = SidebarBreakpoints.desktopWidth;
const double markdownBenchResizeHandleWidth = 10;
const double markdownBenchViewportWidth =
    markdownBenchWindowWidth - markdownBenchSidebarWidth - markdownBenchResizeHandleWidth;
const double markdownBenchViewportHeight = markdownBenchWindowHeight;

/// Default appearance used by the client when no saved choice overrides it.
const AppearanceState markdownBenchAppearance = AppearanceState();

/// Measured mounted and visible assistant row counts.
class MarkdownPerfRowCounts {
  const MarkdownPerfRowCounts({required this.mounted, required this.visible});

  final int mounted;
  final int visible;
}

/// Minimal real conversation timeline host: the actual [EventTile] assistant
/// row path inside the real [MarkdownRenderScope] and block cache, rendered
/// with the conversation column geometry, theme, and default text scale.
class MarkdownPerfTimelineHost extends StatefulWidget {
  const MarkdownPerfTimelineHost({
    super.key,
    required this.scrollMode,
    this.streamReveal = false,
  });

  final MarkdownPerfScrollMode scrollMode;

  /// When true the host drives the real paced [EventTile] reveal path.
  final bool streamReveal;

  @override
  State<MarkdownPerfTimelineHost> createState() => MarkdownPerfTimelineHostState();
}

class MarkdownPerfTimelineHostState extends State<MarkdownPerfTimelineHost> {
  String _scopeKey = 'bench|bootstrap|0|user';
  MarkdownRenderProbe? _probe;
  CanonicalEvent? _event;
  String _eventId = 'bootstrap';
  final GlobalKey _viewportKey = GlobalKey();
  final GlobalKey _eventViewportKey = GlobalKey();
  final ScrollController _scrollController = ScrollController(
    keepScrollOffset: false,
  );
  late final ConversationTailFollow _tailFollow = ConversationTailFollow(
    _scrollController,
  );
  MarkdownSmoothnessSampler? _smoothnessSampler;
  final Stopwatch _smoothnessClock = Stopwatch();
  int _lastCapturedVisibleUnits = 0;
  bool _hasCapturedVisible = false;
  int _lastArrivalCanonicalUnits = 0;
  int? _pendingArrivalUs;
  double _visibleContentTopInset = 0;
  double _visibleContentBottomInset = 0;
  bool _followFrameScheduled = false;
  int _followPassGeneration = 0;
  Duration? _lastFollowFrameStamp;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  /// Direct scroll jumps performed by the shared follow helper in this pass.
  int get scrollJumps => _tailFollow.jumpCount;

  /// Bounded per-frame continuous follow corrections in this pass.
  int get followFrameCount => _tailFollow.followFrameCount;

  /// Current distance to the tail in logical pixels.
  double get tailResidualPx => _tailFollow.tailDistance();

  /// Whether the pass currently has eligible follow-tail motion.
  bool get followEnabled =>
      widget.scrollMode == MarkdownPerfScrollMode.followTail &&
      _tailFollow.autoFollowEligible;

  int _currentCanonicalUnits() {
    final event = _event;
    if (event == null) return 0;
    final view = event.textView;
    if (view != null) return view.end;
    return event.text.length;
  }

  int _measureRenderedTextUnits() {
    final root = _eventViewportKey.currentContext;
    if (root is! Element) return 0;
    var units = 0;
    void visit(Element element) {
      final renderObject = element.renderObject;
      if (renderObject is RenderParagraph) {
        units += renderObject.text.toPlainText().length;
      }
      element.visitChildElements(visit);
    }
    visit(root);
    return units;
  }

  void startSmoothnessCapture(MarkdownSmoothnessSampler sampler) {
    _smoothnessSampler = sampler..clear();
    _smoothnessClock
      ..reset()
      ..start();
    _lastCapturedVisibleUnits = 0;
    _hasCapturedVisible = false;
    _lastArrivalCanonicalUnits = 0;
    _pendingArrivalUs = null;
  }

  /// Captures the actual rendered frame after paint into the active smoothness
  /// sampler. The documented profile entry point calls this after every frame
  /// pump; the same sampler works for the incremental and locked arms.
  void captureSmoothnessFrame({required bool terminal}) {
    final sampler = _smoothnessSampler;
    if (sampler == null) return;
    final visibleUnits = _measureRenderedTextUnits();
    final canonicalUnits = _currentCanonicalUnits();
    final changed = _hasCapturedVisible
        ? visibleUnits != _lastCapturedVisibleUnits
        : visibleUnits > 0;
    final nowUs = _smoothnessClock.elapsedMicroseconds;
    int? arrivalLagUs;
    if (_pendingArrivalUs != null && (changed || terminal)) {
      arrivalLagUs = nowUs - _pendingArrivalUs!;
      if (arrivalLagUs < 0) arrivalLagUs = 0;
      _pendingArrivalUs = null;
    }
    final terminalFrame =
        terminal || (_event != null && _event!.status != EventStatus.running);
    final parity = terminalFrame && canonicalUnits > 0 && visibleUnits > 0;
    sampler.recordFrame(
      elapsed: Duration(microseconds: nowUs),
      offsetPx: _scrollController.hasClients ? _scrollController.offset : 0,
      tailResidualPx: tailResidualPx,
      renderedPrefixCommits: changed ? 1 : 0,
      backlogUnits: canonicalUnits > visibleUnits
          ? canonicalUnits - visibleUnits
          : 0,
      structuralReleases: 0,
      terminal: terminalFrame,
      visibleTextUnits: visibleUnits,
      canonicalTextUnits: canonicalUnits,
      firstTerminalParity: parity,
      arrivalToVisibleUs: arrivalLagUs,
    );
    _lastCapturedVisibleUnits = visibleUnits;
    _hasCapturedVisible = true;
  }

  /// Samples the rendered frame after paint so post-frame jumps are attributed
  /// to the displaying frame.
  void recordSmoothnessFrame({
    required Duration elapsed,
    required int renderedPrefixCommits,
    required int backlogUnits,
    required int structuralReleases,
    required bool terminal,
    required int visibleTextUnits,
    required int canonicalTextUnits,
    required bool firstTerminalParity,
    int? arrivalToVisibleUs,
  }) {
    _smoothnessSampler?.recordFrame(
      elapsed: elapsed,
      offsetPx: _scrollController.hasClients ? _scrollController.offset : 0,
      tailResidualPx: tailResidualPx,
      renderedPrefixCommits: renderedPrefixCommits,
      backlogUnits: backlogUnits,
      structuralReleases: structuralReleases,
      terminal: terminal,
      visibleTextUnits: visibleTextUnits,
      canonicalTextUnits: canonicalTextUnits,
      firstTerminalParity: firstTerminalParity,
      arrivalToVisibleUs: arrivalToVisibleUs,
    );
  }

  /// Whether the host drives the real paced reveal path.
  bool get streamRevealEnabled => widget.streamReveal;

  /// Requests one scheduler-stamped post-frame paced-follow assessment.
  void scheduleFollowFrame() => _requestPacedFollowFrame();

  void _requestPacedFollowFrame() {
    if (!widget.streamReveal ||
        widget.scrollMode != MarkdownPerfScrollMode.followTail ||
        _event == null ||
        _followFrameScheduled) {
      return;
    }
    _followFrameScheduled = true;
    final generation = _followPassGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _followFrameScheduled = false;
      if (!mounted ||
          generation != _followPassGeneration ||
          widget.scrollMode != MarkdownPerfScrollMode.followTail ||
          _event == null) {
        return;
      }
      _drivePacedFollowOnPostFrame();
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  void _drivePacedFollowOnPostFrame() {
    if (widget.scrollMode != MarkdownPerfScrollMode.followTail || _event == null) {
      return;
    }
    final stamp = SchedulerBinding.instance.currentFrameTimeStamp;
    if (_lastFollowFrameStamp == stamp) {
      _scheduleResidualFollowIfNeeded();
      return;
    }
    final viewport = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    final eventBox = _eventViewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewport == null ||
        !viewport.attached ||
        !viewport.hasSize ||
        eventBox == null ||
        !eventBox.attached ||
        !eventBox.hasSize) {
      _scheduleResidualFollowIfNeeded();
      return;
    }
    final viewportOrigin = viewport.localToGlobal(Offset.zero);
    final visibleTop = viewportOrigin.dy + _visibleContentTopInset;
    final visibleBottom = viewportOrigin.dy + viewport.size.height - _visibleContentBottomInset;
    final eventOrigin = eventBox.localToGlobal(Offset.zero);
    final eventTop = eventOrigin.dy;
    final eventBottom = eventTop + eventBox.size.height;
    _lastFollowFrameStamp = stamp;
    _tailFollow.followLayoutGrowth(
      eventTop: eventTop,
      eventBottom: eventBottom,
      visibleTop: visibleTop,
      visibleBottom: visibleBottom,
      timestamp: stamp,
    );
    _scheduleResidualFollowIfNeeded();
  }

  void _scheduleResidualFollowIfNeeded() {
    if (!widget.streamReveal ||
        widget.scrollMode != MarkdownPerfScrollMode.followTail ||
        _event == null ||
        !_tailFollow.isFollowingTail ||
        _followFrameScheduled ||
        _tailFollow.tailDistance() <= ConversationTailFollow.revealTolerance) {
      return;
    }
    _followFrameScheduled = true;
    final generation = _followPassGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _followFrameScheduled = false;
      if (!mounted ||
          generation != _followPassGeneration ||
          widget.scrollMode != MarkdownPerfScrollMode.followTail ||
          _event == null ||
          !_tailFollow.isFollowingTail) {
        return;
      }
      _drivePacedFollowOnPostFrame();
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  void _handleStreamedRevealLayout() {
    if (widget.scrollMode != MarkdownPerfScrollMode.followTail || _event == null) {
      return;
    }
    _drivePacedFollowOnPostFrame();
  }

  /// Resets scroll offset and follow state between cold/warm passes.
  void preparePass() {
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    _followPassGeneration += 1;
    _followFrameScheduled = false;
    _lastFollowFrameStamp = null;
    _tailFollow.resetForPass();
  }

  /// Applies the app's streamed-growth follow rule after a laid-out update for
  /// the locked/direct arm. Reveal mode drives the paced follower only through
  /// the scheduler-stamped post-frame path and never accepts a synthetic stamp.
  bool followTailAfterFrame() {
    if (widget.streamReveal) return false;
    if (widget.scrollMode != MarkdownPerfScrollMode.followTail || _event == null) {
      return false;
    }
    final viewport = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    final eventBox = _eventViewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewport == null ||
        !viewport.attached ||
        !viewport.hasSize ||
        eventBox == null ||
        !eventBox.attached ||
        !eventBox.hasSize) {
      return false;
    }
    final viewportOrigin = viewport.localToGlobal(Offset.zero);
    final visibleTop = viewportOrigin.dy + _visibleContentTopInset;
    final visibleBottom = viewportOrigin.dy + viewport.size.height - _visibleContentBottomInset;
    final eventOrigin = eventBox.localToGlobal(Offset.zero);
    final eventTop = eventOrigin.dy;
    final eventBottom = eventTop + eventBox.size.height;
    return _tailFollow.followStreamedUpdate(
      eventTop: eventTop,
      eventBottom: eventBottom,
      visibleTop: visibleTop,
      visibleBottom: visibleBottom,
    );
  }

  /// Measures actual mounted [EventTile] row elements and how many intersect
  /// the visible conversation content area (viewport minus top/bottom insets).
  MarkdownPerfRowCounts measureRowCounts() {
    final rows = <Element>[];
    void collect(Element element) {
      if (element.widget is EventTile) rows.add(element);
      element.visitChildElements(collect);
    }

    context.visitChildElements(collect);
    final viewportRenderObject = _viewportKey.currentContext?.findRenderObject();
    var visible = 0;
    if (viewportRenderObject is RenderBox &&
        viewportRenderObject.attached &&
        viewportRenderObject.hasSize) {
      final viewportRect =
          viewportRenderObject.localToGlobal(Offset.zero) & viewportRenderObject.size;
      final visibleRect = Rect.fromLTRB(
        viewportRect.left,
        viewportRect.top + _visibleContentTopInset,
        viewportRect.right,
        viewportRect.bottom - _visibleContentBottomInset,
      );
      final rowRects = <Rect>[];
      for (final row in rows) {
        final renderObject = row.renderObject;
        if (renderObject is RenderBox &&
            renderObject.attached &&
            renderObject.hasSize) {
          rowRects.add(
            renderObject.localToGlobal(Offset.zero) & renderObject.size,
          );
        }
      }
      visible = countVisibleRowRects(rowRects, visibleRect);
    }
    return MarkdownPerfRowCounts(mounted: rows.length, visible: visible);
  }

  /// Replaces the scope and probe, dropping retained cache entries.
  void configure({required String scopeKey, required MarkdownRenderProbe probe}) {
    setState(() {
      _scopeKey = scopeKey;
      _probe = probe;
      _event = null;
      _eventId = 'bootstrap';
    });
  }

  /// Shows or unmounts the current timeline assistant row.
  void showEvent(CanonicalEvent? event) {
    if (_smoothnessSampler != null && event != null) {
      final canonicalUnits = event.textView?.end ?? event.text.length;
      if (canonicalUnits > _lastArrivalCanonicalUnits) {
        _pendingArrivalUs ??= _smoothnessClock.elapsedMicroseconds;
      }
      _lastArrivalCanonicalUnits = canonicalUnits;
    }
    setState(() {
      _event = event;
      _eventId = event?.id ?? 'none';
    });
    _requestPacedFollowFrame();
  }

  @override
  Widget build(BuildContext context) {
    final appearance = markdownBenchAppearance;
    final activeTheme = AppThemes.themeForStyle(
      appearance.themeStyle,
      fontFamily: appearance.fontFamily,
      primaryColor: appearance.primaryColor,
    );
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: activeTheme,
      darkTheme: activeTheme,
      themeMode: appearance.themeStyle.themeMode,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(appearance.fontSizeScale.factor),
        ),
        child: child ?? const SizedBox.shrink(),
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) {
            final topPadding = ConversationTimelineGeometry.topContentInset(
              MediaQuery.paddingOf(context).top,
            );
            final bottomPadding = ConversationTimelineGeometry.bottomContentInset(
              ConversationTimelineGeometry.defaultComposerHeight,
            );
            _visibleContentTopInset = topPadding;
            _visibleContentBottomInset = bottomPadding;
            return Center(
              child: SizedBox(
                key: _viewportKey,
                width: markdownBenchViewportWidth,
                height: markdownBenchViewportHeight,
                child: MarkdownRenderScope(
                  key: ValueKey<String>(_scopeKey),
                  scopeKey: _scopeKey,
                  probe: _probe,
                  child: Container(
                    color: Colors.transparent,
                    padding: ConversationTimelineGeometry.outerPadding,
                    child: CustomScrollView(
                      key: const Key('markdown_benchmark_timeline_scroll'),
                      controller: _scrollController,
                      slivers: <Widget>[
                        SliverPadding(
                          padding: ConversationTimelineGeometry.sliverPadding(
                            top: topPadding,
                            bottom: bottomPadding,
                          ),
                          sliver: SliverList.builder(
                            itemCount: _event == null ? 0 : 1,
                            itemBuilder: (context, index) => Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: ConversationTimelineGeometry.maxContentWidth,
                                ),
                                child: SizedBox(
                                  key: _eventViewportKey,
                                  width: double.infinity,
                                  child: EventTile(
                                    key: ValueKey<String>(_eventId),
                                    event: _event!,
                                    streamRevealBypassed: !widget.streamReveal,
                                    onStreamedRevealLayout: widget.streamReveal
                                        ? _handleStreamedRevealLayout
                                        : null,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
