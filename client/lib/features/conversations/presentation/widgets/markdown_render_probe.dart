import 'package:sanad_client/features/conversations/domain/models/stream_text_accumulator.dart';

/// Symmetric work probe for assistant Markdown rendering.
///
/// Counts work at the parse and builder execution sites owned by the client
/// renderer so tests and the BEFORE/AFTER measurement arms can compare the
/// same events with identical overhead. Counts are attributed to assistant rows
/// only; static Markdown callers do not attach the probe. It stores only
/// counters and bounded reason keys, never message content or identifiers.
class MarkdownRenderProbe {
  int parseCalls = 0;
  int parsedSourceUnits = 0;
  int buildCalls = 0;
  int builtSourceUnits = 0;
  int materializationReads = 0;
  int materializedSourceUnits = 0;
  int prefixMaterializationReads = 0;
  int prefixMaterializedSourceUnits = 0;
  int directionScans = 0;
  int fallbackRevisions = 0;
  int cacheHits = 0;
  int cacheMisses = 0;
  int promotions = 0;
  int completedBlockBuilds = 0;
  int tailBuilds = 0;
  final Map<String, int> missReasons = <String, int>{};
  final Map<String, int> fallbackReasons = <String, int>{};

  void recordParse(int sourceUnits) {
    parseCalls += 1;
    parsedSourceUnits += sourceUnits;
  }

  void recordBuild(int sourceUnits, {required bool tail}) {
    buildCalls += 1;
    builtSourceUnits += sourceUnits;
    if (tail) {
      tailBuilds += 1;
    } else {
      completedBlockBuilds += 1;
    }
  }

  void recordMiss(String reason) {
    cacheMisses += 1;
    missReasons[reason] = (missReasons[reason] ?? 0) + 1;
  }

  void recordHit() {
    cacheHits += 1;
  }

  void recordDirectionScan() {
    directionScans += 1;
  }

  void recordMaterialization(int sourceUnits) {
    materializationReads += 1;
    materializedSourceUnits += sourceUnits;
  }

  /// Counts a reveal prefix materialization separately from the canonical
  /// event text read so both costs stay attributable.
  void recordPrefixMaterialization(int sourceUnits) {
    prefixMaterializationReads += 1;
    prefixMaterializedSourceUnits += sourceUnits;
  }

  void recordFallbackRevision({required String reason}) {
    fallbackRevisions += 1;
    fallbackReasons[reason] = (fallbackReasons[reason] ?? 0) + 1;
  }

  void recordPromotion() {
    promotions += 1;
  }

  void reset() {
    parseCalls = 0;
    parsedSourceUnits = 0;
    buildCalls = 0;
    builtSourceUnits = 0;
    materializationReads = 0;
    materializedSourceUnits = 0;
    prefixMaterializationReads = 0;
    prefixMaterializedSourceUnits = 0;
    directionScans = 0;
    fallbackRevisions = 0;
    cacheHits = 0;
    cacheMisses = 0;
    promotions = 0;
    completedBlockBuilds = 0;
    tailBuilds = 0;
    missReasons.clear();
    fallbackReasons.clear();
  }
}


/// Attributes canonical assistant-text materialization reads to the probe.
///
/// It keeps the last canonical view/text identity and records one
/// materialization read per changed canonical revision, never per rebuild.
class AssistantMarkdownMaterializationTracker {
  String? _text;
  StreamTextView? _view;
  bool _hasRead = false;

  void record({
    required String text,
    required StreamTextView? view,
    required MarkdownRenderProbe? probe,
  }) {
    if (probe == null) return;
    var revisionChanged = false;
    if (!_hasRead) {
      revisionChanged = true;
    } else if (view != null) {
      final previous = _view;
      if (previous != null &&
          view.isBuffered &&
          previous.isBuffered &&
          identical(view.buffer, previous.buffer)) {
        revisionChanged = view.end != previous.end;
      } else if (!identical(view, previous)) {
        revisionChanged = true;
      }
    } else {
      final previousText = _text;
      revisionChanged =
          _view != null || !(identical(text, previousText) || text == previousText);
    }
    if (!revisionChanged) return;
    probe.recordMaterialization(text.length);
    _hasRead = true;
    _view = view;
    _text = view == null ? text : null;
  }
}
