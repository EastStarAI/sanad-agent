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
