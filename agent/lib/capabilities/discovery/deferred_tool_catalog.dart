import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';

/// The describe projection of one registered tool.
///
/// It carries exactly what the model needs to build a valid call — name, owner,
/// purpose, and JSON schema — and none of the runtime approval, execution, or
/// availability metadata that belongs to the daemon.
Map<String, dynamic> describeToolSpec(
  LocalToolSpec spec, {
  required bool deferred,
}) => {
  'name': spec.name,
  'title': spec.displayName,
  'description': spec.description,
  'category': spec.category,
  'owner': toolSpecOwner(spec),
  if (spec.serverName != null) 'server_name': spec.serverName,
  'workspace_required': spec.workspaceRequired,
  'deferred': deferred,
  'call_with': deferred ? 'tool_call' : 'direct',
  'input_schema': spec.inputSchema,
};

/// The connector, plugin, or built-in surface that contributes [spec].
String toolSpecOwner(LocalToolSpec spec) {
  final serverName = spec.serverName?.trim();
  if (serverName != null && serverName.isNotEmpty) return serverName;
  for (final key in const ['owner', 'id', 'type']) {
    final value = spec.source[key]?.toString().trim();
    if (value != null && value.isNotEmpty) return value;
  }
  return 'unknown';
}
/// One deferrable tool as the discovery bridges present it.
///
/// The entry keeps the registered [LocalToolSpec] and exposes only the
/// projections the model may see, so bridge results never leak runtime
/// approval or execution metadata.
final class DeferredToolEntry {
  DeferredToolEntry(this.spec) {
    owner = toolSpecOwner(spec);
    _name = spec.name.toLowerCase();
    _title = spec.displayName.toLowerCase();
    _category = spec.category.toLowerCase();
    _owner = owner.toLowerCase();
    _description = spec.description.toLowerCase();
  }

  /// The registered specification this entry projects.
  final LocalToolSpec spec;

  /// The connector, plugin, or skill that contributes the tool.
  late final String owner;

  late final String _name;
  late final String _title;
  late final String _category;
  late final String _owner;
  late final String _description;

  /// The registered tool name.
  String get name => spec.name;

  /// The contributor's own name for the tool.
  String get title => spec.displayName;

  /// The tool category.
  String get category => spec.category;

  /// One-line purpose of the tool.
  String get summary {
    final text = spec.description.trim().replaceAll(RegExp(r'\s+'), ' ');
    const max = DeferredToolCatalog.maxSummaryCharacters;
    return text.length <= max ? text : '${text.substring(0, max - 3)}...';
  }

  /// Whether [token] appears in any field the model can search.
  bool matchesToken(String token) =>
      _name.contains(token) ||
      _title.contains(token) ||
      _owner.contains(token) ||
      _category.contains(token) ||
      _description.contains(token);

  /// Ranks this entry for one query token; only positive scores are meaningful.
  int scoreToken(String token) {
    var score = 0;
    if (_name == token) {
      score += 120;
    } else if (_name.contains(token)) {
      score += 60;
    }
    if (_title == token) {
      score += 40;
    } else if (_title.contains(token)) {
      score += 25;
    }
    if (_owner.contains(token)) score += 20;
    if (_category.contains(token)) score += 10;
    if (_description.contains(token)) score += 5;
    return score;
  }

  /// The compact search-result projection: names, purpose, and owner only.
  Map<String, dynamic> toIndexJson() => {
    'name': name,
    'title': title,
    'category': category,
    'owner': owner,
    'summary': summary,
  };

  /// The full describe projection, including the JSON schema the model needs
  /// before it can build a valid call.
  Map<String, dynamic> toDescribeJson() =>
      describeToolSpec(spec, deferred: true);
}

/// The bounded outcome of one deferred-tool search.
final class DeferredToolSearch {
  const DeferredToolSearch({
    required this.query,
    required this.tokens,
    required this.mostSelectiveToken,
    required this.totalDeferred,
    required this.matched,
    required this.results,
  });

  /// The trimmed query the caller asked for.
  final String query;

  /// The tokens the query produced.
  final List<String> tokens;

  /// The rarest query token, which every admitted result had to match.
  final String? mostSelectiveToken;

  /// How many tools are deferred in this turn.
  final int totalDeferred;

  /// How many tools passed the admission gate, before the result cap.
  final int matched;

  /// The admitted tools, highest rank first.
  final List<DeferredToolEntry> results;

  /// Whether the cap hid admitted results.
  bool get truncated => matched > results.length;

  /// The model-facing search payload.
  Map<String, dynamic> toJson() => {
    'query': query,
    'tokens': tokens,
    if (mostSelectiveToken != null) 'most_selective_token': mostSelectiveToken,
    'total_deferred': totalDeferred,
    'matched': matched,
    'truncated': truncated,
    'results': results.map((entry) => entry.toIndexJson()).toList(),
    if (results.isEmpty)
      'hint': 'No deferred tool matches. Resend a shorter or broader query.',
    if (results.isNotEmpty)
      'next':
          'Call tool_describe for a schema, then tool_call with {name, arguments}.',
  };
}

/// The ranked, bounded catalog of tools that are absent from the model-facing
/// payload and reachable only through the discovery bridges.
///
/// The catalog is a projection over already-registered specifications; it never
/// caches a turn, never registers tools, and never becomes a second registry.
final class DeferredToolCatalog {
  DeferredToolCatalog(Iterable<LocalToolSpec> specs)
    : entries = (specs.toList()..sort((left, right) => left.name.compareTo(right.name)))
          .map(DeferredToolEntry.new)
          .toList(growable: false);

  /// The most results one search returns unless the caller asks for less.
  static const int defaultResultCap = 8;

  /// The largest result count one search may return.
  static const int maxResultCap = 25;

  /// The most entry names the model-facing listing names.
  static const int maxListingEntries = 40;

  /// The most characters the model-facing listing may occupy.
  static const int maxListingCharacters = 1200;

  /// The most characters one search summary may occupy.
  static const int maxSummaryCharacters = 200;

  /// The deferrable tools, ordered by name so every projection is stable.
  final List<DeferredToolEntry> entries;

  /// How many tools are deferred in this turn.
  int get length => entries.length;

  /// Whether nothing is deferred.
  bool get isEmpty => entries.isEmpty;

  /// The bounded, deterministic listing the model receives before it searches.
  ///
  /// Identical inputs always produce byte-identical output: entries are name
  /// sorted, the entry and character budgets are fixed, and omitted names are
  /// reported once at the end. The truncation marker is reserved out of the
  /// character budget, so the whole listing stays inside it.
  String get listing {
    if (entries.isEmpty) return '';
    final reserve = ', +${entries.length} more'.length;
    final buffer = StringBuffer();
    var listed = 0;
    for (final entry in entries) {
      if (listed >= maxListingEntries) break;
      final addition = listed == 0 ? entry.name : ', ${entry.name}';
      if (buffer.length + addition.length + reserve > maxListingCharacters) {
        break;
      }
      buffer.write(addition);
      listed++;
    }
    final omitted = entries.length - listed;
    if (omitted > 0) buffer.write(', +$omitted more');
    return buffer.toString();
  }

  /// Ranks [query] against the catalog and admits only results that match its
  /// most selective token.
  ///
  /// The gate is what bounds false positives on a large catalog: a query about
  /// something no connector provides has no matching token, so nothing is
  /// admitted, and a query with one rare token plus several common ones returns
  /// the rare token's tools instead of every tool the common words touch.
  DeferredToolSearch search(
    String query, {
    int limit = defaultResultCap,
  }) {
    final cleaned = query.trim();
    final cap = limit.clamp(1, maxResultCap);
    final tokens = _tokenize(cleaned);
    if (tokens.isEmpty || entries.isEmpty) {
      return DeferredToolSearch(
        query: cleaned,
        tokens: tokens,
        mostSelectiveToken: null,
        totalDeferred: entries.length,
        matched: 0,
        results: const [],
      );
    }

    final counts = {
      for (final token in tokens)
        token: entries.where((entry) => entry.matchesToken(token)).length,
    };
    final gate = _mostSelectiveToken(tokens, counts);
    if (counts[gate] == 0) {
      return DeferredToolSearch(
        query: cleaned,
        tokens: tokens,
        mostSelectiveToken: gate,
        totalDeferred: entries.length,
        matched: 0,
        results: const [],
      );
    }

    final admitted = <({DeferredToolEntry entry, int score})>[
      for (final entry in entries)
        if (entry.matchesToken(gate))
          (
            entry: entry,
            score: tokens.fold<int>(
              0,
              (sum, token) => sum + entry.scoreToken(token),
            ),
          ),
    ]..sort((left, right) {
      final byScore = right.score.compareTo(left.score);
      return byScore != 0 ? byScore : left.entry.name.compareTo(right.entry.name);
    });

    return DeferredToolSearch(
      query: cleaned,
      tokens: tokens,
      mostSelectiveToken: gate,
      totalDeferred: entries.length,
      matched: admitted.length,
      results: admitted
          .take(cap)
          .map((candidate) => candidate.entry)
          .toList(growable: false),
    );
  }

  /// The rarest token, broken deterministically toward the longer then earlier
  /// token so the same query always gates on the same word.
  static String _mostSelectiveToken(
    List<String> tokens,
    Map<String, int> counts,
  ) {
    final ordered = tokens.toList()
      ..sort((left, right) {
        final byCount = counts[left]!.compareTo(counts[right]!);
        if (byCount != 0) return byCount;
        final byLength = right.length.compareTo(left.length);
        return byLength != 0 ? byLength : left.compareTo(right);
      });
    return ordered.first;
  }

  /// Splits a query into lowercase word tokens.
  ///
  /// Underscores stay inside a token so a namespaced tool name such as
  /// `mcp__github__create_issue` is matched whole instead of dissolving into
  /// the common words inside it.
  static List<String> _tokenize(String query) {
    final tokens = <String>{};
    for (final raw in query.toLowerCase().split(RegExp(r'[^a-z0-9_]+'))) {
      if (raw.length >= 2) tokens.add(raw);
    }
    return tokens.toList(growable: false);
  }
}
