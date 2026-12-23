/// Presentation-only naming for connector tools.
///
/// A connector reports tool names in its own vocabulary (`read_wiki_structure`,
/// `create_issue`, `search_nodes`). The directory shows a plain-language label
/// beside the real name so a non-technical user can decide about a switch
/// without reading a protocol identifier.
///
/// The read/write classification here is a **hint**, not authority. The daemon
/// owns execution policy and the catalog carries no per-tool classification,
/// so this file never decides whether a tool may run; it only tells the user
/// what a switch would let the connector do. An unrecognized verb is classified
/// as a write, matching the product rule that an unclassified tool behaves as a
/// write instead of silently gaining read-only trust.
library;

/// What a connector tool can do to the user's data.
enum ConnectorToolAccess {
  /// Reads, lists, searches, or explains something.
  read,

  /// Creates, changes, or removes something, or runs an action.
  write,
}

/// Leading name tokens that describe a read.
const Set<String> _readVerbs = <String>{
  'ask',
  'browse',
  'check',
  'compare',
  'count',
  'describe',
  'diff',
  'download',
  'explain',
  'fetch',
  'find',
  'get',
  'inspect',
  'list',
  'lookup',
  'preview',
  'query',
  'read',
  'resolve',
  'retrieve',
  'search',
  'show',
  'status',
  'summarize',
  'summary',
  'view',
};

/// Leading name tokens that describe a write.
const Set<String> _writeVerbs = <String>{
  'add',
  'approve',
  'archive',
  'assign',
  'call',
  'cancel',
  'close',
  'comment',
  'commit',
  'create',
  'delete',
  'edit',
  'execute',
  'import',
  'install',
  'invoke',
  'label',
  'merge',
  'move',
  'open',
  'patch',
  'post',
  'publish',
  'push',
  'put',
  'reject',
  'remove',
  'rename',
  'reply',
  'replace',
  'restart',
  'run',
  'schedule',
  'send',
  'set',
  'share',
  'start',
  'stop',
  'tag',
  'transition',
  'trigger',
  'update',
  'upload',
  'upsert',
  'write',
};

/// Word spellings kept uppercase in a plain-language label.
const Map<String, String> _acronyms = <String, String>{
  'api': 'API',
  'ci': 'CI',
  'csv': 'CSV',
  'html': 'HTML',
  'http': 'HTTP',
  'id': 'ID',
  'json': 'JSON',
  'mcp': 'MCP',
  'oauth': 'OAuth',
  'pr': 'PR',
  'sql': 'SQL',
  'sso': 'SSO',
  'url': 'URL',
};

/// The access hint for [toolName], conservative by default.
///
/// Only a leading verb this file knows decides; anything else is a write, so a
/// name such as `frobnicate_widgets` never earns read-only trust by accident and
/// a description can never talk the hint out of that default.
ConnectorToolAccess connectorToolAccess(String toolName) {
  final verb = _words(toolName).firstOrNull;
  if (verb == null) return ConnectorToolAccess.write;
  if (_readVerbs.contains(verb)) return ConnectorToolAccess.read;
  if (_writeVerbs.contains(verb)) return ConnectorToolAccess.write;
  return ConnectorToolAccess.write;
}

/// A plain-language label for [toolName].
///
/// `read_wiki_structure` becomes `Read wiki structure`, `getPRDiff` becomes
/// `Get PR diff`, and a name with no separators is capitalized as one word.
String connectorToolLabel(String toolName) {
  final words = _words(toolName);
  if (words.isEmpty) return toolName.trim();
  final labeled = <String>[];
  for (var index = 0; index < words.length; index++) {
    final word = words[index];
    final acronym = _acronyms[word];
    if (acronym != null) {
      labeled.add(acronym);
    } else if (index == 0) {
      labeled.add('${word.substring(0, 1).toUpperCase()}${word.substring(1)}');
    } else {
      labeled.add(word);
    }
  }
  return labeled.join(' ');
}

/// Splits a tool name into lowercase words.
///
/// Separators are `_`, `-`, `.`, `:`, and spaces; a camel-case hump also splits
/// (`getPRDiff` becomes `get`, `PR`, `diff`).
List<String> _words(String value) {
  final normalized = value
      .replaceAll(RegExp(r'[_.:\-\s]+'), ' ')
      .replaceAllMapped(
        RegExp('([a-z0-9])([A-Z])'),
        (match) => '${match.group(1)} ${match.group(2)}',
      )
      .replaceAllMapped(
        RegExp('([A-Z]+)([A-Z][a-z])'),
        (match) => '${match.group(1)} ${match.group(2)}',
      )
      .trim();
  if (normalized.isEmpty) return const <String>[];
  return normalized
      .split(' ')
      .where((word) => word.isNotEmpty)
      .map((word) => word.toLowerCase())
      .toList(growable: false);
}
