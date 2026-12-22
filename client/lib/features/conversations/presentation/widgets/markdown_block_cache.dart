import 'dart:collection';

// ignore: depend_on_referenced_packages
import 'package:markdown/markdown.dart' as md;
import 'package:sanad_client/features/conversations/presentation/utils/markdown_block_splitter.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';

/// Protected parse result stored in [MarkdownBlockCache].
///
/// The AST must never be handed to `MarkdownBuilder.build` directly because
/// the builder mutates node children; callers obtain a defensive clone from
/// [MarkdownBlockCache.cloneNodes] for every build.
class MarkdownParseEntry {
  MarkdownParseEntry({
    required this.id,
    required this.source,
    required this.config,
    required this.ast,
    required this.nodeCount,
  });

  final int id;
  final String source;
  final MarkdownParserConfig config;
  final List<md.Node> ast;
  final int nodeCount;
  final Set<String> pinOwners = <String>{};
  int cloneCount = 0;
  bool inSettleGrace = false;
  int settleGraceExpiresAtAdmission = 0;
  int lastUsed = 0;

  int get sourceUnits => source.length;

  bool get isPinned => pinOwners.isNotEmpty;
}

/// Result of a cache lookup or parse acquisition.
class MarkdownParseAcquisition {
  const MarkdownParseAcquisition({
    required this.entry,
    required this.hit,
    this.missReason,
  });

  final MarkdownParseEntry entry;
  final bool hit;
  final String? missReason;
}

/// Bounded, context-neutral parse handoff scoped to a conversation.
///
/// Stores only protected parse data and accounting, never widgets,
/// recognizers, or `BuildContext`. Entries are weighted by source characters
/// and retained AST node count.
class MarkdownBlockCache {
  MarkdownBlockCache({
    this.maxSourceChars = defaultMaxSourceChars,
    this.maxNodes = defaultMaxNodes,
    this.maxEntries = defaultMaxEntries,
    this.settleGraceAdmissions = defaultSettleGraceAdmissions,
    int Function(String source, String configFingerprint)? hasher,
    MarkdownRenderProbe? probe,
  }) : _hasher = hasher ?? _defaultHasher,
       _probe = probe;

  static const int defaultMaxSourceChars = 256 * 1024;
  static const int defaultMaxNodes = 4096;
  static const int defaultMaxEntries = 512;
  static const int defaultSettleGraceAdmissions = 16;

  static const String missNew = 'new';
  static const String missEvicted = 'evicted';
  static const String missConfigMismatch = 'config_mismatch';
  static const String missOversize = 'oversize';
  static const String missBudget = 'budget';
  static const String missOutOfScope = 'out_of_scope';
  static const String missIsolated = 'isolated';

  final int maxSourceChars;
  final int maxNodes;
  final int maxEntries;
  final int settleGraceAdmissions;
  final int Function(String source, String configFingerprint) _hasher;
  final MarkdownRenderProbe? _probe;

  final LinkedHashMap<int, MarkdownParseEntry> _lru = LinkedHashMap<int, MarkdownParseEntry>();
  final Map<int, List<MarkdownParseEntry>> _buckets = <int, List<MarkdownParseEntry>>{};
  final Map<String, MarkdownParseEntry> _tailSlots = <String, MarkdownParseEntry>{};
  final Map<int, int> _evictedSignatures = <int, int>{};
  final Queue<int> _evictedOrder = Queue<int>();
  int _nextId = 1;
  int _useClock = 0;
  int _admissionCounter = 0;
  int _totalSourceChars = 0;
  int _totalNodes = 0;

  int get entryCount => _lru.length;
  int get totalSourceChars => _totalSourceChars;
  int get totalNodes => _totalNodes;
  int get tailSlotCount => _tailSlots.length;
  List<MarkdownParseEntry> get entries => List<MarkdownParseEntry>.unmodifiable(_lru.values);

  static int _defaultHasher(String source, String configFingerprint) =>
      Object.hash(source, configFingerprint);

  static int _evictionSignature(
    int hash,
    String configFingerprint,
    String source,
  ) => Object.hash(hash, configFingerprint, source);

  int _hash(String source, MarkdownParserConfig config) => _hasher(source, config.fingerprint);

  /// Looks up or parses [source] with [config], pinned by [owner].
  MarkdownParseAcquisition acquire({
    required String source,
    required MarkdownParserConfig config,
    required String owner,
    MarkdownRenderProbe? probe,
    bool forceParse = false,
  }) {
    final activeProbe = probe ?? _probe;
    final hash = _hash(source, config);
    if (forceParse) {
      final bucket = _buckets[hash];
      if (bucket != null) {
        final matches = bucket
            .where(
              (entry) => entry.source == source && entry.config == config,
            )
            .toList(growable: false);
        final shared = matches.any(
          (entry) =>
              entry.inSettleGrace ||
              entry.pinOwners.any((pinOwner) => pinOwner != owner),
        );
        if (shared) {
          return _parseIsolated(
            source: source,
            config: config,
            owner: owner,
            probe: activeProbe,
          );
        }
        for (final entry in matches) {
          _evictEntry(entry, rememberSignature: false);
        }
      }
      return _parseAndAdmit(
        source: source,
        config: config,
        owner: owner,
        probe: activeProbe,
        missReason: missNew,
      );
    }
    final bucket = _buckets[hash];
    if (bucket != null) {
      for (final entry in bucket) {
        if (entry.source == source && entry.config == config) {
          _touch(entry);
          _pin(entry, owner);
          entry.inSettleGrace = false;
          activeProbe?.recordHit();
          return MarkdownParseAcquisition(entry: entry, hit: true);
        }
      }
      // No exact match. Distinguish a configuration change from new content.
      for (final entry in bucket) {
        if (entry.source == source) {
          return _parseAndAdmit(
            source: source,
            config: config,
            owner: owner,
            probe: activeProbe,
            missReason: missConfigMismatch,
          );
        }
      }
    }

    String reason = missNew;
    final signature = _evictionSignature(hash, config.fingerprint, source);
    if (_evictedSignatures.containsKey(signature)) {
      reason = missEvicted;
    }
    return _parseAndAdmit(
      source: source,
      config: config,
      owner: owner,
      probe: activeProbe,
      missReason: reason,
    );
  }

  /// Acquires the single current tail revision for [slot].
  ///
  /// Growing a tail replaces the previous tail entry instead of retaining a
  /// history of growing source revisions.
  MarkdownParseAcquisition acquireTail({
    required String slot,
    required String source,
    required MarkdownParserConfig config,
    required String owner,
    MarkdownRenderProbe? probe,
    bool forceParse = false,
  }) {
    final activeProbe = probe ?? _probe;
    final existingSlot = _tailSlots[slot];
    if (existingSlot != null) {
      if (!forceParse && existingSlot.source == source && existingSlot.config == config) {
        _touch(existingSlot);
        _pin(existingSlot, owner);
        existingSlot.inSettleGrace = false;
        activeProbe?.recordHit();
        return MarkdownParseAcquisition(entry: existingSlot, hit: true);
      }
      _removeTailEntry(slot, existingSlot, owner);
    }
    final result = acquire(
      source: source,
      config: config,
      owner: owner,
      probe: activeProbe,
      forceParse: forceParse,
    );
    // Bypassed (oversize/budget) parses are never admitted to the cache and
    // must not be indexed as a retained tail slot.
    if (_lru.containsKey(result.entry.id)) {
      _tailSlots[slot] = result.entry;
    }
    return result;
  }

  /// Releases a tail slot without unpinning its entry (used on promotion or
  /// when a row unmounts into settle grace).
  void releaseTailSlot(String slot) {
    _tailSlots.remove(slot);
  }

  void _removeTailEntry(
    String slot,
    MarkdownParseEntry entry,
    String owner,
  ) {
    _tailSlots.remove(slot);
    entry.pinOwners.remove(owner);
    if (entry.pinOwners.isEmpty) {
      entry.inSettleGrace = false;
      _evictEntry(entry, rememberSignature: false);
    }
  }

  void _pin(MarkdownParseEntry entry, String owner) {
    entry.pinOwners.add(owner);
  }

  void _touch(MarkdownParseEntry entry) {
    _useClock += 1;
    entry.lastUsed = _useClock;
    _lru.remove(entry.id);
    _lru[entry.id] = entry;
  }

  MarkdownParseAcquisition _parseIsolated({
    required String source,
    required MarkdownParserConfig config,
    required String owner,
    required MarkdownRenderProbe? probe,
  }) {
    probe?.recordParse(source.length);
    final ast = parseMarkdownSource(source, config: config);
    final nodeCount = countMarkdownNodes(ast);
    final entry = MarkdownParseEntry(
      id: _nextId,
      source: source,
      config: config,
      ast: ast,
      nodeCount: nodeCount,
    );
    _nextId += 1;
    _pin(entry, owner);
    probe?.recordMiss(missIsolated);
    return MarkdownParseAcquisition(
      entry: entry,
      hit: false,
      missReason: missIsolated,
    );
  }

  MarkdownParseAcquisition _parseAndAdmit({
    required String source,
    required MarkdownParserConfig config,
    required String owner,
    required MarkdownRenderProbe? probe,
    required String missReason,
  }) {
    probe?.recordParse(source.length);
    final ast = parseMarkdownSource(source, config: config);
    final nodeCount = countMarkdownNodes(ast);
    final entry = MarkdownParseEntry(
      id: _nextId,
      source: source,
      config: config,
      ast: ast,
      nodeCount: nodeCount,
    );
    _nextId += 1;
    _pin(entry, owner);

    if (source.length > maxSourceChars || nodeCount > maxNodes) {
      // Oversize blocks bypass the cache but still render from this parse.
      probe?.recordMiss(missOversize);
      return MarkdownParseAcquisition(
        entry: entry,
        hit: false,
        missReason: missOversize,
      );
    }

    _admissionCounter += 1;
    _expireSettleGrace();
    if (!_hasCapacityFor(entry)) {
      _evictFor(entry);
    }
    if (!_hasCapacityFor(entry)) {
      // Pinned/grace entries fill the budget: bypass without storing.
      probe?.recordMiss(missBudget);
      return MarkdownParseAcquisition(
        entry: entry,
        hit: false,
        missReason: missBudget,
      );
    }
    _store(entry);
    probe?.recordMiss(missReason);
    return MarkdownParseAcquisition(
      entry: entry,
      hit: false,
      missReason: missReason,
    );
  }

  bool _hasCapacityFor(MarkdownParseEntry entry) {
    if (_lru.length + 1 > maxEntries) return false;
    if (_totalSourceChars + entry.source.length > maxSourceChars) return false;
    if (_totalNodes + entry.nodeCount > maxNodes) return false;
    return true;
  }

  void _store(MarkdownParseEntry entry) {
    _touch(entry);
    _lru[entry.id] = entry;
    _totalSourceChars += entry.source.length;
    _totalNodes += entry.nodeCount;
    final hash = _hash(entry.source, entry.config);
    _buckets.putIfAbsent(hash, () => <MarkdownParseEntry>[]).add(entry);
  }

  void _evictFor(MarkdownParseEntry incoming) {
    // First drop entries whose settle grace expired.
    final candidates = _lru.values.toList(growable: false);
    for (final entry in candidates) {
      if (_hasCapacityFor(incoming)) break;
      if (entry.isPinned || entry.inSettleGrace) continue;
      _evictEntry(entry, rememberSignature: true);
    }
    // Under pressure, release unconsumed settle grace before giving up.
    for (final entry in _lru.values.toList(growable: false)) {
      if (_hasCapacityFor(incoming)) break;
      if (entry.isPinned || !entry.inSettleGrace) continue;
      entry.inSettleGrace = false;
      _evictEntry(entry, rememberSignature: true);
    }
  }

  void _evictEntry(
    MarkdownParseEntry entry, {
    required bool rememberSignature,
  }) {
    if (!_lru.containsKey(entry.id)) return;
    _lru.remove(entry.id);
    _totalSourceChars -= entry.source.length;
    _totalNodes -= entry.nodeCount;
    final hash = _hash(entry.source, entry.config);
    final bucket = _buckets[hash];
    if (bucket != null) {
      bucket.remove(entry);
      if (bucket.isEmpty) _buckets.remove(hash);
    }
    for (final slot
        in _tailSlots.entries
            .where((candidate) => identical(candidate.value, entry))
            .map((candidate) => candidate.key)
            .toList(growable: false)) {
      _tailSlots.remove(slot);
    }
    if (rememberSignature) {
      final signature = _evictionSignature(
        hash,
        entry.config.fingerprint,
        entry.source,
      );
      if (!_evictedSignatures.containsKey(signature)) {
        _evictedSignatures[signature] = _useClock;
        _evictedOrder.addLast(signature);
        const maxRemembered = 64;
        while (_evictedOrder.length > maxRemembered) {
          final removed = _evictedOrder.removeFirst();
          _evictedSignatures.remove(removed);
        }
      }
    }
  }

  void _expireSettleGrace() {
    for (final entry in _lru.values) {
      if (entry.inSettleGrace && _admissionCounter >= entry.settleGraceExpiresAtAdmission) {
        entry.inSettleGrace = false;
      }
    }
  }

  /// Pins [entry] for [owner].
  void pin({required MarkdownParseEntry entry, required String owner}) {
    _pin(entry, owner);
  }

  /// Unpins [entry] for [owner].
  void unpin({required MarkdownParseEntry entry, required String owner}) {
    entry.pinOwners.remove(owner);
  }

  /// Releases every pin owned by [owner] (row torn down without settle).
  void releaseOwner(String owner) {
    for (final entry in _lru.values) {
      entry.pinOwners.remove(owner);
    }
  }

  /// Retains [owner]'s pins through the distinct-ID settle interval.
  void retainForSettle(String owner) {
    for (final entry in _lru.values) {
      if (entry.pinOwners.remove(owner)) {
        entry.inSettleGrace = true;
        entry.settleGraceExpiresAtAdmission = _admissionCounter + settleGraceAdmissions;
      }
    }
  }

  /// Returns a defensive deep clone of [entry]'s protected AST.
  List<md.Node> cloneNodes(MarkdownParseEntry entry) {
    entry.cloneCount += 1;
    return cloneMarkdownNodes(entry.ast);
  }

  void clear() {
    _lru.clear();
    _buckets.clear();
    _tailSlots.clear();
    _evictedSignatures.clear();
    _evictedOrder.clear();
    _totalSourceChars = 0;
    _totalNodes = 0;
    _useClock = 0;
    _admissionCounter = 0;
  }

  void dispose() {
    clear();
  }
}

int countMarkdownNodes(List<md.Node> nodes) {
  var count = 0;
  void walk(md.Node node) {
    count += 1;
    if (node is md.Element) {
      for (final child in node.children ?? const <md.Node>[]) {
        walk(child);
      }
    }
  }

  for (final node in nodes) {
    walk(node);
  }
  return count;
}

/// Deep-clones parsed Markdown nodes so builders can mutate safely.
List<md.Node> cloneMarkdownNodes(List<md.Node> nodes) {
  md.Node cloneNode(md.Node node) {
    if (node is md.Text) {
      return md.Text(node.text);
    }
    if (node is md.Element) {
      final children = node.children;
      final clone = children == null
          ? md.Element.empty(node.tag)
          : md.Element(node.tag, <md.Node>[
              for (final child in children) cloneNode(child),
            ]);
      clone.attributes.addAll(node.attributes);
      clone.generatedId = node.generatedId;
      clone.footnoteLabel = node.footnoteLabel;
      return clone;
    }
    return md.Text(node.textContent);
  }

  return <md.Node>[for (final node in nodes) cloneNode(node)];
}
