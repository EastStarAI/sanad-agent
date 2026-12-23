import 'package:sanad_agent/capabilities/mcp/mcp_oauth_client_auth.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_oauth_failure.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/tool_selection.dart';

/// A catalog entry that failed validation, with a bounded reason.
///
/// The reason names a schema field or a rule, never a value, a path, or
/// content: a rejected entry is diagnostic evidence, not a data leak.
class ConnectorCatalogRejection implements Exception {
  const ConnectorCatalogRejection(this.code, this.message);

  /// Stable, machine-readable rejection reason.
  final String code;

  /// One bounded sentence for the daemon log.
  final String message;

  @override
  String toString() => '$code: $message';
}

/// How a catalog connector reaches its server.
enum ConnectorTransportKind {
  streamableHttp('streamable_http'),
  sse('sse'),
  stdio('stdio');

  const ConnectorTransportKind(this.wireName);

  final String wireName;

  bool get isRemote => this != ConnectorTransportKind.stdio;

  McpTransportType get mcpTransport => switch (this) {
    ConnectorTransportKind.streamableHttp => McpTransportType.streamableHttp,
    ConnectorTransportKind.sse => McpTransportType.sse,
    ConnectorTransportKind.stdio => McpTransportType.stdio,
  };

  static ConnectorTransportKind? fromWire(Object? value) {
    for (final kind in values) {
      if (kind.wireName == value) return kind;
    }
    return null;
  }
}

/// How a catalog connector obtains an authorized session.
enum ConnectorAuthorizationKind {
  /// The server requires no authorization.
  none('none'),

  /// OAuth 2.1 with dynamic client registration: the daemon registers itself.
  dynamicRegistration('oauth_dynamic_registration'),

  /// OAuth against a client the user created, referenced by name only.
  userSuppliedClient('oauth_user_client');

  const ConnectorAuthorizationKind(this.wireName);

  final String wireName;

  bool get requiresClientId => this == ConnectorAuthorizationKind.userSuppliedClient;

  McpAuthType get mcpAuthType =>
      this == ConnectorAuthorizationKind.none ? McpAuthType.none : McpAuthType.oauth;

  static ConnectorAuthorizationKind? fromWire(Object? value) {
    for (final kind in values) {
      if (kind.wireName == value) return kind;
    }
    return null;
  }
}

/// The closed set of catalog categories a connector may declare.
///
/// A category names what a connector contributes, never how it is transported
/// or which vendor ships it. The Client groups the directory by user outcome on
/// top of this vocabulary, so the set covers mail and calendars, files and docs,
/// chat, work tracking, code, and data instead of enumerating products.
enum ConnectorCategory {
  mailCalendar('mail_calendar'),
  documentation('documentation'),
  chat('chat'),
  projectManagement('project_management'),
  developerTools('developer_tools'),
  observability('observability'),
  data('data');

  const ConnectorCategory(this.wireName);

  final String wireName;

  static ConnectorCategory? fromWire(Object? value) {
    for (final category in values) {
      if (category.wireName == value) return category;
    }
    return null;
  }
}

/// A local command the daemon itself declares.
///
/// A catalog entry may only name one of these by id. It can never carry an
/// executable, arguments, environment, or an install step, because a reviewed
/// code change — not a data file — is the only way to add a local command.
class ConnectorLocalCommand {
  const ConnectorLocalCommand({
    required this.id,
    required this.executable,
    this.arguments = const <String>[],
  });

  final String id;
  final String executable;
  final List<String> arguments;
}

/// The pre-declared local commands a catalog entry may reference.
///
/// Empty on purpose: no connector in the shipped catalog runs a local process.
/// Adding one is a reviewed code change that also names the executable in the
/// daemon, so no catalog edit can introduce executable authority.
const Map<String, ConnectorLocalCommand> connectorLocalCommands =
    <String, ConnectorLocalCommand>{};

/// One validated connector catalog entry.
///
/// An entry describes identity, transport, authorization kind, non-secret
/// scope metadata, an optional default tool selection, and advisory text. It
/// carries no secret, no executable text, and no installation or bootstrap
/// instruction; [parse] rejects every one of those.
class ConnectorCatalogEntry {
  const ConnectorCatalogEntry({
    required this.id,
    required this.name,
    required this.description,
    required this.category,
    required this.transport,
    required this.authorization,
    required this.source,
    this.rank,
    this.url,
    this.commandId,
    this.scopes = const <String>[],
    this.defaultToolSelection,
    this.setupNote,
    this.redirectHost,
    this.redirectPort,
    this.requiresClientSecret = false,
    this.resourceIndicator = false,
    this.offlineAccess = false,
    this.registrationClientName,
    this.registrationTokenEndpointAuthMethod,
    this.postConnect,
  });

  /// The supported entry schema version.
  static const int schemaVersion = 1;

  /// The largest entry document the catalog accepts.
  static const int maxDocumentBytes = 16 * 1024;

  /// The largest catalog the daemon will load.
  static const int maxEntries = 200;

  /// Stable connector id, also the connector configuration name.
  final String id;
  final String name;
  final String description;
  final ConnectorCategory category;
  final ConnectorTransportKind transport;
  final ConnectorAuthorizationKind authorization;

  /// Where the endpoint and its authorization model are documented.
  final String source;

  /// Reviewed popularity order; lower renders first, absent last.
  final int? rank;

  /// Remote endpoint, present exactly for a remote transport.
  final String? url;

  /// Pre-declared local command id, present exactly for `stdio`.
  final String? commandId;

  /// Required scopes as non-secret metadata.
  final List<String> scopes;

  /// The catalog default tool selection, when the entry declares one.
  final McpToolSelection? defaultToolSelection;

  /// Advisory text shown before the connector is authorized.
  final String? setupNote;

  /// The exact loopback host a provider with an exact-match requirement
  /// demands, declared with [redirectPort].
  final String? redirectHost;

  /// The exact loopback port that provider demands.
  final int? redirectPort;

  /// The pinned redirect this entry requires, or `null` when any loopback
  /// address is acceptable.
  McpOAuthRedirect? get oauthRedirect =>
      redirectHost == null || redirectPort == null
      ? null
      : McpOAuthRedirect(host: redirectHost!, port: redirectPort);

  /// Whether the user must also supply the client secret the provider issued.
  ///
  /// This is a requirement, never a value: the secret a user types goes to the
  /// Agent vault, and the configuration keeps only its opaque reference. A
  /// provider with no dynamic registration and no public-client mode (Google's
  /// hosted MCP endpoints are one) rejects a token exchange without it, so the
  /// catalog must be able to say so before the surface asks for anything.
  final bool requiresClientSecret;

  /// Whether this entry asks for RFC 8707 resource indicators even when the
  /// authorization server does not advertise them.
  ///
  /// The default is off, because a strict provider rejects an unknown token
  /// parameter. It exists for a reviewed provider that needs the indicator but
  /// publishes no advertisement, so no runtime heuristic has to guess.
  final bool resourceIndicator;

  /// Whether this entry asks for an authorization the daemon can renew without
  /// a browser.
  ///
  /// The default is off, so a connector that does not declare it sends exactly
  /// the authorization request it sent before. It is a capability, never a
  /// provider list: an entry whose provider issues a refresh token only for an
  /// offline grant declares it here, and the daemon adds the offline marker to
  /// that one authorization request.
  final bool offlineAccess;

  /// The reviewed registration client name, or `null` for the daemon default.
  final String? registrationClientName;

  /// The reviewed registration authentication method, or `null` to follow the
  /// authorization server metadata.
  final McpOAuthTokenEndpointAuthMethod? registrationTokenEndpointAuthMethod;

  /// Advisory text shown after the connector is connected.
  final String? postConnect;

  static final RegExp _idPattern = RegExp(r'^[a-z0-9][a-z0-9-]{1,62}$');
  static final RegExp _scopePattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._:/-]{0,63}$');
  static final RegExp _controlCharacters = RegExp(r'[\u0000-\u001f\u007f]');

  static const int _maxNameLength = 64;
  static const int _maxDescriptionLength = 280;
  static const int _maxAdvisoryLength = 400;
  static const int _maxSourceLength = 300;
  static const int _maxUrlLength = 2048;
  static const int _maxScopes = 16;
  static const int _maxRegistrationClientNameLength = 64;
  static const int _maxRank = 999;

  static const Set<String> _entryKeys = <String>{
    'schema_version',
    'id',
    'name',
    'description',
    'category',
    'rank',
    'transport',
    'authorization',
    'scopes',
    'tools',
    'post_connect',
    'source',
  };
  static const Set<String> _remoteTransportKeys = <String>{'kind', 'url'};
  static const Set<String> _localTransportKeys = <String>{'kind', 'command_id'};
  static const Set<String> _authorizationKeys = <String>{
    'kind',
    'setup_note',
    'redirect',
    'requires_client_secret',
    'resource_indicator',
    'offline_access',
    'registration',
  };
  static const Set<String> _redirectKeys = <String>{'host', 'port'};
  static const Set<String> _registrationKeys = <String>{
    'client_name',
    'token_endpoint_auth_method',
  };
  static const Set<String> _toolsKeys = <String>{'include', 'exclude'};

  /// Field names that would grant a catalog entry execution authority.
  static const Set<String> _executionAuthorityKeys = <String>{
    'install',
    'install_steps',
    'install_step',
    'setup',
    'setup_steps',
    'bootstrap',
    'bootstrap_command',
    'command',
    'command_line',
    'args',
    'arguments',
    'exec',
    'executable',
    'script',
    'run',
    'preinstall',
    'postinstall',
    'clone',
    'clone_url',
    'repository',
    'repository_url',
    'repo',
    'git',
    'env',
    'environment',
    'headers',
  };

  /// Field names that would carry secret material.
  static const Set<String> _secretKeys = <String>{
    'secret',
    'secrets',
    'client_secret',
    'token',
    'access_token',
    'refresh_token',
    'bearer',
    'bearer_token',
    'password',
    'passphrase',
    'api_key',
    'apikey',
    'credential',
    'credentials',
    'private_key',
  };

  /// Value shapes that are credential material rather than metadata.
  static final List<RegExp> _secretValuePatterns = <RegExp>[
    RegExp(r'\bsk-[A-Za-z0-9_-]{8,}'),
    RegExp(r'\bghp_[A-Za-z0-9]{8,}'),
    RegExp(r'\bgithub_pat_[A-Za-z0-9_]{8,}'),
    RegExp(r'\bxox[baprs]-[A-Za-z0-9-]{8,}'),
    RegExp(r'\bBearer\s+\S+'),
    RegExp(r'-----BEGIN [A-Z ]+-----'),
    RegExp(r'mcp-secret://'),
  ];

  /// Parses and strictly validates one entry document.
  ///
  /// Throws [ConnectorCatalogRejection]; an unsupported `schema_version` is
  /// rejected with [unsupportedSchemaVersion] so the catalog can skip it
  /// without failing.
  static ConnectorCatalogEntry parse(Object? document) {
    if (document is! Map) {
      throw const ConnectorCatalogRejection(
        'malformed_document',
        'A catalog entry must be a JSON object.',
      );
    }
    final json = <String, Object?>{};
    for (final entry in document.entries) {
      json[entry.key.toString()] = entry.value;
    }

    final version = json['schema_version'];
    if (version is! int) {
      throw const ConnectorCatalogRejection(
        'invalid_schema_version',
        'A catalog entry must declare an integer schema_version.',
      );
    }
    if (version > schemaVersion) {
      throw ConnectorCatalogRejection(
        unsupportedSchemaVersion,
        'Catalog entry schema_version $version is newer than the supported '
        '$schemaVersion.',
      );
    }
    if (version < 1) {
      throw const ConnectorCatalogRejection(
        'invalid_schema_version',
        'Catalog entry schema_version must be at least 1.',
      );
    }

    _rejectForbiddenKeys(json.keys, scope: 'entry');
    _rejectUnknownKeys(json.keys, _entryKeys, scope: 'entry');
    _rejectSecretValues(json);

    final id = _text(json, 'id', maxLength: 63, code: 'invalid_id');
    if (!_idPattern.hasMatch(id)) {
      throw const ConnectorCatalogRejection(
        'invalid_id',
        'A catalog entry id must be lowercase kebab-case.',
      );
    }
    final name = _text(json, 'name', maxLength: _maxNameLength);
    final description = _text(
      json,
      'description',
      maxLength: _maxDescriptionLength,
    );
    final source = _text(json, 'source', maxLength: _maxSourceLength);
    final sourceUri = Uri.tryParse(source);
    if (sourceUri == null ||
        sourceUri.scheme != 'https' ||
        sourceUri.host.isEmpty) {
      throw const ConnectorCatalogRejection(
        'invalid_source',
        'A catalog entry source must be an https documentation URL.',
      );
    }

    final category = ConnectorCategory.fromWire(json['category']);
    if (category == null) {
      throw const ConnectorCatalogRejection(
        'unknown_category',
        'A catalog entry category is not a known connector category.',
      );
    }

    final transport = _parseTransport(json['transport']);
    final authorization = _parseAuthorization(json['authorization']);
    if (authorization.requiresClientSecret &&
        authorization.kind != ConnectorAuthorizationKind.userSuppliedClient) {
      throw const ConnectorCatalogRejection(
        'invalid_authorization',
        'Only a connector that needs a user-supplied client can require a '
        'client secret.',
      );
    }
    final scopes = _parseScopes(json['scopes']);
    final rank = _parseRank(json['rank']);
    final defaultToolSelection = _parseTools(json['tools']);

    final postConnect = _optionalText(
      json,
      'post_connect',
      maxLength: _maxAdvisoryLength,
    );

    if (authorization.kind == ConnectorAuthorizationKind.userSuppliedClient &&
        authorization.setupNote == null) {
      throw const ConnectorCatalogRejection(
        'missing_setup_note',
        'A connector that needs a user-supplied client must explain how to '
        'create one.',
      );
    }

    return ConnectorCatalogEntry(
      id: id,
      name: name,
      description: description,
      category: category,
      transport: transport.kind,
      authorization: authorization.kind,
      source: source,
      rank: rank,
      url: transport.url,
      commandId: transport.commandId,
      scopes: scopes,
      defaultToolSelection: defaultToolSelection,
      setupNote: authorization.setupNote,
      redirectHost: authorization.redirect?.host,
      redirectPort: authorization.redirect?.port,
      requiresClientSecret: authorization.requiresClientSecret,
      resourceIndicator: authorization.resourceIndicator,
      offlineAccess: authorization.offlineAccess,
      registrationClientName: authorization.registrationClientName,
      registrationTokenEndpointAuthMethod:
          authorization.registrationTokenEndpointAuthMethod,
      postConnect: postConnect,
    );
  }

  /// The rejection code that means "this entry is newer than this build".
  static const String unsupportedSchemaVersion = 'unsupported_schema_version';

  /// Builds the ordinary connector configuration this entry describes.
  ///
  /// There is one configuration model: a catalog entry only fills the fields
  /// of [McpServerConfig], so a connected catalog connector is an ordinary
  /// connector that the existing save, inspect, and tool paths already own.
  McpServerConfig toServerConfig({
    McpToolSelection? toolSelection,
    String? clientId,
  }) => McpServerConfig(
    name: id,
    description: description,
    serverUrl: url ?? '',
    transport: transport.mcpTransport,
    authType: authorization.mcpAuthType,
    command: commandId == null ? null : _localCommand(commandId!).executable,
    args: commandId == null
        ? const <String>[]
        : _localCommand(commandId!).arguments,
    oauthClientId: clientId,
    toolSelection: toolSelection,
  );

  /// The catalog-declared entry projection, safe to send to a client.
  Map<String, dynamic> toCatalogJson() => {
    'id': id,
    'name': name,
    'description': description,
    'category': category.wireName,
    if (rank != null) 'rank': rank,
    'transport': {
      'kind': transport.wireName,
      if (url != null) 'url': url,
      if (commandId != null) 'command_id': commandId,
    },
    'authorization': {
      'kind': authorization.wireName,
      if (setupNote != null) 'setup_note': setupNote,
      // The requirement travels, the value never does: the surface needs to
      // know whether to ask for a secret, and nothing here can carry one.
      if (requiresClientSecret) 'requires_client_secret': true,
      if (registrationClientName != null ||
          registrationTokenEndpointAuthMethod != null)
        'registration': {
          if (registrationClientName != null)
            'client_name': registrationClientName,
          if (registrationTokenEndpointAuthMethod != null)
            'token_endpoint_auth_method':
                registrationTokenEndpointAuthMethod!.wireName,
        },
      // A provider with an exact-match requirement states the one address it
      // will accept, so the surface can show the exact value before sign-in
      // instead of after a failed attempt.
      if (oauthRedirect case final redirect?)
        'redirect': {
          'host': redirect.host,
          'port': redirect.port,
          'uri': redirect.pinnedUri.toString(),
        },
    },
    if (scopes.isNotEmpty) 'scopes': scopes,
    if (defaultToolSelection != null)
      'default_tool_selection': defaultToolSelection!.toJson(),
    if (postConnect != null) 'post_connect': postConnect,
    'source': source,
  };

  static ConnectorLocalCommand _localCommand(String id) {
    final command = connectorLocalCommands[id];
    if (command == null) {
      throw ConnectorCatalogRejection(
        'unknown_local_command',
        'Local command "$id" is not pre-declared by the daemon.',
      );
    }
    return command;
  }

  static ({ConnectorTransportKind kind, String? url, String? commandId})
  _parseTransport(Object? raw) {
    if (raw is! Map) {
      throw const ConnectorCatalogRejection(
        'invalid_transport',
        'A catalog entry must declare a transport object.',
      );
    }
    final json = <String, Object?>{};
    for (final entry in raw.entries) {
      json[entry.key.toString()] = entry.value;
    }
    _rejectForbiddenKeys(json.keys, scope: 'transport');
    final kind = ConnectorTransportKind.fromWire(json['kind']);
    if (kind == null) {
      throw const ConnectorCatalogRejection(
        'unknown_transport',
        'A catalog entry transport kind is not supported.',
      );
    }
    if (kind.isRemote) {
      _rejectUnknownKeys(json.keys, _remoteTransportKeys, scope: 'transport');
      final url = _text(
        json,
        'url',
        maxLength: _maxUrlLength,
        code: 'invalid_transport_url',
      );
      final uri = Uri.tryParse(url);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty) {
        throw const ConnectorCatalogRejection(
          'invalid_transport_url',
          'A remote catalog transport needs an https URL without credentials.',
        );
      }
      return (kind: kind, url: url, commandId: null);
    }
    _rejectUnknownKeys(json.keys, _localTransportKeys, scope: 'transport');
    final commandId = _text(
      json,
      'command_id',
      maxLength: 64,
      code: 'invalid_local_command',
    );
    if (!connectorLocalCommands.containsKey(commandId)) {
      throw ConnectorCatalogRejection(
        'unknown_local_command',
        'Local command "$commandId" is not pre-declared by the daemon.',
      );
    }
    return (kind: kind, url: null, commandId: commandId);
  }

  static ({
    ConnectorAuthorizationKind kind,
    String? setupNote,
    McpOAuthRedirect? redirect,
    bool requiresClientSecret,
    bool resourceIndicator,
    bool offlineAccess,
    String? registrationClientName,
    McpOAuthTokenEndpointAuthMethod? registrationTokenEndpointAuthMethod,
  })
  _parseAuthorization(Object? raw) {
    if (raw is! Map) {
      throw const ConnectorCatalogRejection(
        'invalid_authorization',
        'A catalog entry must declare an authorization object.',
      );
    }
    final json = <String, Object?>{};
    for (final entry in raw.entries) {
      json[entry.key.toString()] = entry.value;
    }
    _rejectForbiddenKeys(json.keys, scope: 'authorization');
    _rejectUnknownKeys(json.keys, _authorizationKeys, scope: 'authorization');
    final kind = ConnectorAuthorizationKind.fromWire(json['kind']);
    if (kind == null) {
      throw const ConnectorCatalogRejection(
        'unknown_authorization',
        'A catalog entry authorization kind is not supported.',
      );
    }
    final redirect = _parseRedirect(json['redirect'], kind: kind);
    final registration = _parseRegistration(
      json['registration'],
      kind: kind,
    );
    return (
      kind: kind,
      setupNote: _optionalText(
        json,
        'setup_note',
        maxLength: _maxAdvisoryLength,
      ),
      redirect: redirect,
      requiresClientSecret: _flag(
        json,
        'requires_client_secret',
        scope: 'authorization',
      ),
      resourceIndicator: _flag(
        json,
        'resource_indicator',
        scope: 'authorization',
      ),
      offlineAccess: _flag(
        json,
        'offline_access',
        scope: 'authorization',
      ),
      registrationClientName: registration?.clientName,
      registrationTokenEndpointAuthMethod: registration?.authMethod,
    );
  }

  /// The optional reviewed registration declaration.
  ///
  /// Only a dynamic-registration entry may declare it, and only a closed set of
  /// authentication methods and a bounded client name are accepted. No
  /// hostname is checked in code: the data states which reviewed name or method
  /// the provider requires.
  static ({String? clientName, McpOAuthTokenEndpointAuthMethod? authMethod})?
  _parseRegistration(
    Object? raw, {
    required ConnectorAuthorizationKind kind,
  }) {
    if (raw == null) return null;
    if (kind != ConnectorAuthorizationKind.dynamicRegistration) {
      throw const ConnectorCatalogRejection(
        'invalid_registration',
        'Only a connector with dynamic registration can declare registration '
        'settings.',
      );
    }
    if (raw is! Map) {
      throw const ConnectorCatalogRejection(
        'invalid_registration',
        'A catalog entry registration declaration must be an object.',
      );
    }
    final json = <String, Object?>{};
    for (final entry in raw.entries) {
      json[entry.key.toString()] = entry.value;
    }
    _rejectForbiddenKeys(json.keys, scope: 'registration');
    _rejectUnknownKeys(json.keys, _registrationKeys, scope: 'registration');
    final rawName = json['client_name'];
    final rawMethod = json['token_endpoint_auth_method'];
    if (rawName == null && rawMethod == null) {
      throw const ConnectorCatalogRejection(
        'invalid_registration',
        'A registration declaration must set a client name or an '
        'authentication method.',
      );
    }
    String? clientName;
    if (rawName != null) {
      if (rawName is! String) {
        throw const ConnectorCatalogRejection(
          'invalid_registration',
          'A registration client name must be text.',
        );
      }
      final trimmed = rawName.trim();
      if (trimmed.isEmpty ||
          trimmed.length > _maxRegistrationClientNameLength ||
          _hasUnsafeRegistrationName(trimmed)) {
        throw const ConnectorCatalogRejection(
          'invalid_registration',
          'A registration client name is empty, too long, or contains '
          'control or invisible formatting characters.',
        );
      }
      clientName = trimmed;
    }
    McpOAuthTokenEndpointAuthMethod? authMethod;
    if (rawMethod != null) {
      authMethod = McpOAuthTokenEndpointAuthMethod.fromWire(rawMethod);
      if (authMethod == null) {
        throw const ConnectorCatalogRejection(
          'invalid_registration',
          'A registration authentication method is not supported.',
        );
      }
    }
    return (clientName: clientName, authMethod: authMethod);
  }

  /// Whether a registration client name carries a control, bidi, tag, or
  /// invisible formatting character.
  ///
  /// The name travels to a provider registration allowlist and is projected to
  /// the surface, so ASCII controls, C1 controls, surrogates, line
  /// separators, bidi overrides, zero-width characters, and Unicode tag
  /// characters are refused instead of letting one name read as another.
  static bool _hasUnsafeRegistrationName(String value) {
    for (final rune in value.runes) {
      if (rune <= 0x1F || (rune >= 0x7F && rune <= 0x9F)) return true;
      if (rune >= 0xD800 && rune <= 0xDFFF) return true;
      if (rune >= 0xE0000 && rune <= 0xE007F) return true;
      if (rune >= 0x202A && rune <= 0x202E) return true;
      if (rune >= 0x2066 && rune <= 0x2069) return true;
      if (rune == 0x200E || rune == 0x200F || rune == 0x061C) return true;
      if (rune == 0x200B || rune == 0x2060 || rune == 0xFEFF) return true;
      if (rune == 0x2028 || rune == 0x2029) return true;
      if (rune >= 0xFFF9 && rune <= 0xFFFB) return true;
    }
    return false;
  }

  /// An optional boolean declaration.
  ///
  /// A requirement is a flag, never a value: a document that supplies anything
  /// other than a boolean is rejected instead of being read as "truthy", so a
  /// pasted credential can never be accepted as a requirement.
  static bool _flag(
    Map<String, Object?> json,
    String key, {
    required String scope,
  }) {
    final value = json[key];
    if (value == null) return false;
    if (value is! bool) {
      throw ConnectorCatalogRejection(
        'invalid_authorization',
        'A catalog entry $scope field "$key" must be a boolean.',
      );
    }
    return value;
  }

  /// The exact loopback redirect a provider with an exact-match requirement
  /// demands.
  ///
  /// Only the loopback literal of the machine the daemon runs on is accepted,
  /// so a catalog edit can never point a sign-in at another host while the
  /// surface states the browser must run beside the daemon.
  static McpOAuthRedirect? _parseRedirect(
    Object? raw, {
    required ConnectorAuthorizationKind kind,
  }) {
    if (raw == null) return null;
    if (kind == ConnectorAuthorizationKind.none) {
      throw const ConnectorCatalogRejection(
        'invalid_redirect',
        'A catalog entry without authorization cannot declare a redirect.',
      );
    }
    if (raw is! Map) {
      throw const ConnectorCatalogRejection(
        'invalid_redirect',
        'A catalog entry redirect must be an object.',
      );
    }
    final json = <String, Object?>{};
    for (final entry in raw.entries) {
      json[entry.key.toString()] = entry.value;
    }
    _rejectForbiddenKeys(json.keys, scope: 'redirect');
    _rejectUnknownKeys(json.keys, _redirectKeys, scope: 'redirect');
    final host = json['host'];
    final port = json['port'];
    if (host is! String || port is! int) {
      throw const ConnectorCatalogRejection(
        'invalid_redirect',
        'A catalog entry redirect must declare a host and an integer port.',
      );
    }
    if (!McpOAuthRedirect.isLoopbackHost(host) ||
        port < 1024 ||
        port > 65535) {
      throw const ConnectorCatalogRejection(
        'invalid_redirect',
        'A catalog entry redirect must name a loopback host of the machine '
        'the daemon runs on.',
      );
    }
    return McpOAuthRedirect(host: host, port: port);
  }

  /// A reviewed ordering hint: an integer rank, lower first.
  static int? _parseRank(Object? raw) {
    if (raw == null) return null;
    if (raw is! int || raw < 1 || raw > _maxRank) {
      throw const ConnectorCatalogRejection(
        'invalid_rank',
        'A catalog entry rank must be an integer between 1 and 999.',
      );
    }
    return raw;
  }

  static List<String> _parseScopes(Object? raw) {
    if (raw == null) return const <String>[];
    if (raw is! List || raw.length > _maxScopes) {
      throw const ConnectorCatalogRejection(
        'invalid_scopes',
        'A catalog entry declares too many or malformed scopes.',
      );
    }
    final scopes = <String>[];
    for (final item in raw) {
      if (item is! String || !_scopePattern.hasMatch(item.trim())) {
        throw const ConnectorCatalogRejection(
          'invalid_scopes',
          'A catalog entry scope must be a short token.',
        );
      }
      scopes.add(item.trim());
    }
    return List<String>.unmodifiable(scopes);
  }

  static McpToolSelection? _parseTools(Object? raw) {
    if (raw == null) return null;
    if (raw is! Map) {
      throw const ConnectorCatalogRejection(
        'invalid_tools',
        'A catalog entry tools field must be an object.',
      );
    }
    final json = <String, Object?>{};
    for (final entry in raw.entries) {
      json[entry.key.toString()] = entry.value;
    }
    _rejectForbiddenKeys(json.keys, scope: 'tools');
    _rejectUnknownKeys(json.keys, _toolsKeys, scope: 'tools');
    try {
      return McpToolSelection.parse(json);
    } on FormatException {
      throw const ConnectorCatalogRejection(
        'invalid_tools',
        'A catalog entry tool selection is malformed.',
      );
    }
  }

  static void _rejectForbiddenKeys(Iterable<String> keys, {required String scope}) {
    for (final key in keys) {
      final normalized = key.trim().toLowerCase();
      if (_secretKeys.contains(normalized)) {
        throw ConnectorCatalogRejection(
          'secret_material_forbidden',
          'A catalog entry $scope field "$normalized" would carry secret '
          'material.',
        );
      }
      if (_executionAuthorityKeys.contains(normalized)) {
        throw ConnectorCatalogRejection(
          'execution_authority_forbidden',
          'A catalog entry $scope field "$normalized" would grant execution '
          'authority.',
        );
      }
    }
  }

  static void _rejectUnknownKeys(
    Iterable<String> keys,
    Set<String> allowed,
    {required String scope}
  ) {
    for (final key in keys) {
      if (allowed.contains(key)) continue;
      throw ConnectorCatalogRejection(
        'unknown_key',
        'A catalog entry $scope declares an unsupported field "$key".',
      );
    }
  }

  static void _rejectSecretValues(Object? value, {int depth = 0}) {
    if (depth > 6) return;
    if (value is String) {
      for (final pattern in _secretValuePatterns) {
        if (pattern.hasMatch(value)) {
          throw const ConnectorCatalogRejection(
            'secret_material_forbidden',
            'A catalog entry contains credential material.',
          );
        }
      }
      return;
    }
    if (value is Map) {
      for (final item in value.values) {
        _rejectSecretValues(item, depth: depth + 1);
      }
      return;
    }
    if (value is List) {
      for (final item in value) {
        _rejectSecretValues(item, depth: depth + 1);
      }
    }
  }

  static String _text(
    Map<String, Object?> json,
    String key, {
    required int maxLength,
    String? code,
  }) {
    final value = json[key];
    if (value is! String) {
      throw ConnectorCatalogRejection(
        code ?? 'invalid_$key',
        'A catalog entry must declare text for "$key".',
      );
    }
    final trimmed = value.trim();
    if (trimmed.isEmpty ||
        trimmed.length > maxLength ||
        _controlCharacters.hasMatch(trimmed)) {
      throw ConnectorCatalogRejection(
        code ?? 'invalid_$key',
        'A catalog entry "$key" is empty, too long, or contains control '
        'characters.',
      );
    }
    return trimmed;
  }

  static String? _optionalText(
    Map<String, Object?> json,
    String key, {
    required int maxLength,
  }) {
    if (json[key] == null) return null;
    return _text(json, key, maxLength: maxLength);
  }
}
