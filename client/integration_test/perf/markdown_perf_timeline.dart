import 'package:flutter/material.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Fixed logical timeline width used for both measurement arms.
const double markdownBenchContentWidth = 900;

/// Fixed logical timeline viewport height used for both measurement arms.
const double markdownBenchContentHeight = 700;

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
