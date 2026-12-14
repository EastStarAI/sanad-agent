/// Typed projection of the daemon-owned connector catalog.
///
/// A catalog row is metadata plus this Agent's connection state. It never
/// carries a configuration, a token, or a secret reference, so the directory
/// can render it without a second read and without any redaction step.
library;

/// The user outcome a catalog category belongs to.
///
/// The directory is grouped by outcome, not by transport or vendor size, so
/// this is the one place that turns the daemon's category vocabulary into the
/// order a non-technical user browses.
enum ConnectorOutcomeGroup {
  mailCalendar('mail_calendar'),
  filesAndDocs('files_and_docs'),
  chat('chat'),
  workTracking('work_tracking'),
  code('code'),
  data('data');

  const ConnectorOutcomeGroup(this.id);

  /// Stable, locale-independent identity used by keys and automation.
  final String id;

  /// The outcome group a catalog category contributes to.
  ///
  /// Observability belongs to `code` because it answers questions about a
  /// running system, and a category this build does not know is filed under
  /// `data` instead of disappearing: a newer catalog entry must stay reachable
  /// in an older Client.
  static ConnectorOutcomeGroup fromCategory(String? category) =>
      switch (category?.trim().toLowerCase()) {
        'mail_calendar' => ConnectorOutcomeGroup.mailCalendar,
        'documentation' => ConnectorOutcomeGroup.filesAndDocs,
        'chat' => ConnectorOutcomeGroup.chat,
        'project_management' => ConnectorOutcomeGroup.workTracking,
        'developer_tools' || 'observability' => ConnectorOutcomeGroup.code,
        _ => ConnectorOutcomeGroup.data,
      };
}

/// The connection state of one catalog entry on this Agent.
enum ConnectorConnectionState {
  /// No connector configuration uses this entry's name.
  notConnected('not_connected'),

  /// A configuration exists, is enabled, and holds an authorized session when
  /// the entry needs one.
  connected('connected'),

  /// A configuration exists and is disabled.
  disabled('disabled'),

  /// A configuration exists but its authorization was never completed.
  authorizationRequired('authorization_required');

  const ConnectorConnectionState(this.wireName);

  final String wireName;

  bool get isInstalled => this != ConnectorConnectionState.notConnected;

  /// Whether the entry has a live configuration whose tools can be inspected.
  bool get isUsable =>
      this == ConnectorConnectionState.connected ||
      this == ConnectorConnectionState.disabled;

  static ConnectorConnectionState fromWire(Object? value) {
    final wire = value?.toString();
    for (final state in values) {
      if (state.wireName == wire) return state;
    }
    return ConnectorConnectionState.notConnected;
  }
}

/// How a catalog connector obtains an authorized session.
enum ConnectorAuthorizationKind {
  none('none'),
  dynamicRegistration('oauth_dynamic_registration'),
  userSuppliedClient('oauth_user_client');

  const ConnectorAuthorizationKind(this.wireName);

  final String wireName;

  bool get needsBrowserConsent => this != ConnectorAuthorizationKind.none;

  bool get needsUserSuppliedClient =>
      this == ConnectorAuthorizationKind.userSuppliedClient;

  static ConnectorAuthorizationKind fromWire(Object? value) {
    final wire = value?.toString();
    for (final kind in values) {
      if (kind.wireName == wire) return kind;
    }
    return ConnectorAuthorizationKind.none;
  }
}

/// The exact loopback redirect a provider with an exact-match requirement
/// accepts.
///
/// The daemon declares it, so the surface shows the value a user must register
/// with the provider instead of a value guessed from a local port.
class ConnectorRedirect {
  const ConnectorRedirect({
    required this.host,
    required this.port,
    required this.uri,
  });

  final String host;
  final int port;

  /// The exact address to register, already composed by the daemon.
  final String uri;

  static ConnectorRedirect? fromJson(Object? json) {
    if (json is! Map) return null;
    final host = json['host']?.toString() ?? '';
    final port = json['port'];
    final uri = json['uri']?.toString() ?? '';
    if (host.isEmpty || port is! int || uri.isEmpty) return null;
    return ConnectorRedirect(host: host, port: port, uri: uri);
  }
}

/// A connector's glob-aware tool selection as the daemon reports it.
///
/// Precedence is daemon-owned: a user selection wins over the catalog default,
/// and an exclude pattern always wins over an include pattern. The Client only
/// projects the result so the directory can show the effective enable state.
class ConnectorToolSelection {
  const ConnectorToolSelection({
    this.include = const <String>[],
    this.exclude = const <String>[],
  });

  static const ConnectorToolSelection all = ConnectorToolSelection();

  final List<String> include;
  final List<String> exclude;

  bool get isAll => include.isEmpty && exclude.isEmpty;

  bool get isNone => include.isEmpty && exclude.contains('*');

  /// Whether this selection enables [toolName].
  bool includes(String toolName) {
    final name = toolName.trim();
    if (name.isEmpty) return false;
    if (include.isNotEmpty && !_matchesAny(include, name)) return false;
    return !_matchesAny(exclude, name);
  }

  Map<String, dynamic> toJson() => {
    if (include.isNotEmpty) 'include': include,
    if (exclude.isNotEmpty) 'exclude': exclude,
  };

  factory ConnectorToolSelection.fromJson(Object? json) {
    if (json is! Map) return ConnectorToolSelection.all;
    return ConnectorToolSelection(
      include: _patterns(json['include']),
      exclude: _patterns(json['exclude']),
    );
  }

  /// Whether [pattern] matches [toolName] case-insensitively.
  ///
  /// `*` matches any run of characters and `?` matches one character; every
  /// other character is literal, so a pattern is never a regular expression.
  static bool matches(String pattern, String toolName) {
    final trimmed = pattern.trim();
    if (trimmed.isEmpty) return false;
    final buffer = StringBuffer('^');
    for (final rune in trimmed.runes) {
      final character = String.fromCharCode(rune);
      switch (character) {
        case '*':
          buffer.write('.*');
        case '?':
          buffer.write('.');
        default:
          buffer.write(RegExp.escape(character));
      }
    }
    buffer.write(r'$');
    return RegExp(buffer.toString(), caseSensitive: false).hasMatch(toolName);
  }

  static bool _matchesAny(List<String> patterns, String toolName) =>
      patterns.any((pattern) => matches(pattern, toolName));

  static List<String> _patterns(Object? value) => value is List
      ? value.map((item) => item.toString()).toList(growable: false)
      : const <String>[];
}

/// One catalog entry with this Agent's connection state.
class ConnectorCatalogEntrySummary {
  const ConnectorCatalogEntrySummary({
    required this.id,
    required this.name,
    required this.description,
    required this.category,
    required this.connectionState,
    required this.authorization,
    required this.toolSelection,
    this.transportKind,
    this.setupNote,
    this.postConnect,
    this.source,
    this.scopes = const <String>[],
    this.grantedScopes = const <String>[],
    this.redirect,
    this.requiresClientSecret = false,
    this.clientSecretConfigured = false,
    this.installedScope,
    this.declaredIcon,
  });

  /// Stable connector id; also the connector configuration name.
  final String id;
  final String name;
  final String description;

  /// The daemon category token, projected into [outcomeGroup].
  final String category;
  final ConnectorConnectionState connectionState;
  final ConnectorAuthorizationKind authorization;
  final ConnectorToolSelection toolSelection;
  final String? transportKind;

  /// Advisory text the entry shows before it is authorized.
  final String? setupNote;

  /// Advisory text the entry shows after it is connected.
  final String? postConnect;

  /// Where the endpoint and its authorization model are documented.
  final String? source;

  final List<String> scopes;

  /// The scopes the provider reported granting, when it reported any.
  ///
  /// The display source is this list; when it is empty the surface falls back
  /// to [scopes] and labels them as requested rather than granted.
  final List<String> grantedScopes;

  /// The exact redirect this provider accepts, when it matches exactly.
  final ConnectorRedirect? redirect;

  /// Whether the entry declares that the user must also supply the client
  /// secret the provider issued.
  ///
  /// The catalog carries the requirement only; a value a user types goes to the
  /// Agent vault over the connect command and never returns to this surface.
  final bool requiresClientSecret;

  /// Whether this Agent already holds the secret the entry requires.
  ///
  /// A presence fact only: the value stays in the Agent vault. It exists because
  /// revoking a connector deletes its client secret while keeping its client ID,
  /// so an installed entry can still need the secret again.
  final bool clientSecretConfigured;

  /// The scope a matching configuration was found in, when one exists.
  final String? installedScope;

  /// An icon name a future catalog may declare.
  ///
  /// The Client never resolves an icon over the network; an unrecognized name
  /// falls through to the entry's first letter.
  final String? declaredIcon;

  ConnectorOutcomeGroup get outcomeGroup =>
      ConnectorOutcomeGroup.fromCategory(category);

  bool get needsClientId => authorization.needsUserSuppliedClient;

  /// Whether connecting must also collect a client secret.
  ///
  /// Only a user-supplied client can carry one: a dynamic registration issues
  /// its own credentials, and a no-auth entry has no client at all. A secret the
  /// Agent already holds is never asked for again, so reauthorizing asks for
  /// nothing while a revocation — which deletes the secret — asks once more.
  bool get needsClientSecret =>
      authorization.needsUserSuppliedClient &&
      requiresClientSecret &&
      !clientSecretConfigured;

  /// The scopes this surface shows and whether the provider confirmed them.
  ///
  /// The granted list wins; a provider that reports nothing falls back to the
  /// declared scopes, which the surface labels as requested instead of granted.
  ({List<String> values, bool granted}) get displayedScopes =>
      grantedScopes.isNotEmpty
      ? (values: grantedScopes, granted: true)
      : (values: scopes, granted: false);

  /// Whether [query] selects this entry by name, id, or description.
  bool matchesQuery(String query) {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return true;
    return name.toLowerCase().contains(needle) ||
        id.toLowerCase().contains(needle) ||
        description.toLowerCase().contains(needle);
  }

  factory ConnectorCatalogEntrySummary.fromJson(Map<String, dynamic> json) {
    final transport = json['transport'];
    final authorization = json['authorization'];
    return ConnectorCatalogEntrySummary(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? json['id']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      category: json['category']?.toString() ?? '',
      connectionState: ConnectorConnectionState.fromWire(
        json['connection_state'],
      ),
      authorization: ConnectorAuthorizationKind.fromWire(
        authorization is Map ? authorization['kind'] : null,
      ),
      toolSelection: ConnectorToolSelection.fromJson(json['tool_selection']),
      transportKind: transport is Map ? transport['kind']?.toString() : null,
      setupNote: authorization is Map
          ? authorization['setup_note']?.toString()
          : null,
      postConnect: json['post_connect']?.toString(),
      source: json['source']?.toString(),
      scopes: json['scopes'] is List
          ? (json['scopes'] as List)
                .map((item) => item.toString())
                .toList(growable: false)
          : const <String>[],
      grantedScopes: json['granted_scopes'] is List
          ? (json['granted_scopes'] as List)
                .map((item) => item.toString())
                .toList(growable: false)
          : const <String>[],
      redirect: authorization is Map
          ? ConnectorRedirect.fromJson(authorization['redirect'])
          : null,
      requiresClientSecret:
          authorization is Map &&
          authorization['requires_client_secret'] == true,
      clientSecretConfigured: json['client_secret_configured'] == true,
      installedScope: json['installed_scope']?.toString(),
      declaredIcon: json['icon']?.toString(),
    );
  }
}

/// The catalog with this Agent's connection state, as one read.
class ConnectorCatalogSnapshot {
  const ConnectorCatalogSnapshot({
    required this.entries,
    this.workspaceId,
    this.catalogSize = 0,
    this.skippedEntries = 0,
  });

  static const ConnectorCatalogSnapshot empty = ConnectorCatalogSnapshot(
    entries: <ConnectorCatalogEntrySummary>[],
  );

  final List<ConnectorCatalogEntrySummary> entries;
  final String? workspaceId;

  /// The number of entries the daemon's catalog holds.
  final int catalogSize;

  /// The number of catalog documents the daemon skipped as invalid.
  final int skippedEntries;

  ConnectorCatalogEntrySummary? entryById(String id) =>
      entries.where((entry) => entry.id == id).firstOrNull;

  /// The entries grouped by outcome, in the directory's fixed order.
  Map<ConnectorOutcomeGroup, List<ConnectorCatalogEntrySummary>> grouped() {
    final groups = <ConnectorOutcomeGroup, List<ConnectorCatalogEntrySummary>>{};
    for (final entry in entries) {
      groups.putIfAbsent(entry.outcomeGroup, () => []).add(entry);
    }
    return groups;
  }

  factory ConnectorCatalogSnapshot.fromJson(Map<String, dynamic> json) =>
      ConnectorCatalogSnapshot(
        workspaceId: json['workspace_id']?.toString(),
        catalogSize: json['catalog_size'] is int
            ? json['catalog_size'] as int
            : 0,
        skippedEntries: json['skipped_entries'] is int
            ? json['skipped_entries'] as int
            : 0,
        entries: (json['entries'] as List? ?? const [])
            .whereType<Map>()
            .map(
              (entry) => ConnectorCatalogEntrySummary.fromJson(
                Map<String, dynamic>.from(entry),
              ),
            )
            .toList(growable: false),
      );
}

/// The outcome of revoking one connector's authorization.
class ConnectorRevocationResult {
  const ConnectorRevocationResult({
    required this.entryId,
    required this.connectionState,
    this.removed = const <String>[],
    this.snapshot,
  });

  final String entryId;
  final ConnectorConnectionState connectionState;

  /// Non-secret categories the daemon cleared, for the completion message.
  final List<String> removed;

  final Map<String, dynamic>? snapshot;

  factory ConnectorRevocationResult.fromJson(Map<String, dynamic> json) {
    final snapshot = json['snapshot'];
    return ConnectorRevocationResult(
      entryId: json['entry_id']?.toString() ?? '',
      connectionState: ConnectorConnectionState.fromWire(
        json['connection_state'],
      ),
      removed: json['removed'] is List
          ? (json['removed'] as List)
                .map((item) => item.toString())
                .toList(growable: false)
          : const <String>[],
      snapshot: snapshot is Map
          ? Map<String, dynamic>.from(snapshot)
          : null,
    );
  }
}

/// The outcome of connecting one catalog entry.
///
/// A no-auth entry is connected immediately and carries the saved snapshot. An
/// OAuth entry carries the started flow plus the ordinary connector
/// configuration the Client returns through `complete_mcp_oauth`.
class ConnectorConnectResult {
  const ConnectorConnectResult({
    required this.entryId,
    required this.connectionState,
    required this.authorization,
    required this.config,
    this.toolSelection = ConnectorToolSelection.all,
    this.oauth,
    this.snapshot,
  });

  final String entryId;
  final ConnectorConnectionState connectionState;
  final ConnectorAuthorizationKind authorization;

  /// The tool selection the daemon resolved for this entry.
  ///
  /// It is the selection a client returns through `complete_mcp_oauth`, because
  /// the ordinary configuration model carries no selection and a completion
  /// that dropped it would widen the connector to every tool the server offers.
  final ConnectorToolSelection toolSelection;

  /// The redacted configuration the daemon resolved for this entry.
  final Map<String, dynamic> config;

  /// The started authorization flow, when the entry needs consent.
  final Map<String, dynamic>? oauth;

  /// The saved snapshot, present when the entry connected without consent.
  final Map<String, dynamic>? snapshot;

  factory ConnectorConnectResult.fromJson(Map<String, dynamic> json) {
    final oauth = json['oauth'];
    final snapshot = json['snapshot'];
    final config = json['config'] is Map
        ? Map<String, dynamic>.from(json['config'] as Map)
        : const <String, dynamic>{};
    return ConnectorConnectResult(
      entryId: json['entry_id']?.toString() ?? '',
      connectionState: ConnectorConnectionState.fromWire(
        json['connection_state'],
      ),
      authorization: ConnectorAuthorizationKind.fromWire(
        json['authorization'],
      ),
      // The daemon reports the resolved selection beside the configuration; a
      // daemon that only carries it inside the configuration is read the same
      // way, so an older Agent and a newer Client still agree.
      toolSelection: ConnectorToolSelection.fromJson(
        json['tool_selection'] ?? config['toolSelection'],
      ),
      config: config,
      oauth: oauth is Map ? Map<String, dynamic>.from(oauth) : null,
      snapshot: snapshot is Map ? Map<String, dynamic>.from(snapshot) : null,
    );
  }
}
