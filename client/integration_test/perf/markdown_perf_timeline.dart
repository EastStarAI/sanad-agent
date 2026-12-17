import 'package:flutter/material.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'markdown_perf_metrics.dart';

/// Fixed logical timeline width used for both measurement arms.
const double markdownBenchContentWidth = 900;

/// Fixed logical timeline viewport height used for both measurement arms.
const double markdownBenchContentHeight = 700;

/// Measured mounted and viewport-visible assistant row counts.
class MarkdownPerfRowCounts {
  const MarkdownPerfRowCounts({required this.mounted, required this.visible});

  final int mounted;
  final int visible;
}

/// Minimal real conversation timeline host: the actual [EventTile] assistant
/// row path inside the real [MarkdownRenderScope] and block cache.
class MarkdownPerfTimelineHost extends StatefulWidget {
  const MarkdownPerfTimelineHost({super.key});

  @override
  State<MarkdownPerfTimelineHost> createState() => MarkdownPerfTimelineHostState();
}

class MarkdownPerfTimelineHostState extends State<MarkdownPerfTimelineHost> {
  String _scopeKey = 'bench|bootstrap|0|user';
  MarkdownRenderProbe? _probe;
  CanonicalEvent? _event;
  String _eventId = 'bootstrap';
  final GlobalKey _viewportKey = GlobalKey();

  /// Measures actual mounted [EventTile] row elements and how many have layout
  /// rectangles intersecting the fixed benchmark viewport.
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
      visible = countVisibleRowRects(rowRects, viewportRect);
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
    setState(() {
      _event = event;
      _eventId = event?.id ?? 'none';
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData.dark(),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            key: _viewportKey,
            width: markdownBenchContentWidth,
            height: markdownBenchContentHeight,
            child: MarkdownRenderScope(
              key: ValueKey<String>(_scopeKey),
              scopeKey: _scopeKey,
              probe: _probe,
              child: ListView(
                primary: false,
                padding: const EdgeInsets.all(16),
                children: <Widget>[
                  if (_event != null) EventTile(key: ValueKey<String>(_eventId), event: _event!),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
