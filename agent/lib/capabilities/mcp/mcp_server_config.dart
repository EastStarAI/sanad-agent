import 'package:uuid/uuid.dart';

import 'mcp_oauth_client_auth.dart';
import 'tool_selection.dart';

enum McpAuthType {
  none('None'),
  bearer('Bearer token'),
  oauth('OAuth'),
  customHeaders('Custom headers');

  final String displayName;
  const McpAuthType(this.displayName);
}

enum McpTransportType {
  auto('Auto-detect'),
  streamableHttp('Streamable HTTP'),
  sse('SSE'),
  stdio('STDIO');

  final String displayName;
  const McpTransportType(this.displayName);
}

/// Which protocol era a managed connection may negotiate with its server.
///
/// [auto] is the default: probe with `server/discover` and fall back to the
/// `initialize` handshake when the server is not 2026-07-28. [legacy] and
/// [modern] are explicit per-server overrides for a server that misbehaves
/// during negotiation.
enum McpProtocolEra {
  auto,
  legacy,
  modern;

  /// Parses a stored value leniently; an unreadable value means [auto].
  static McpProtocolEra parse(Object? raw) => tryParse(raw) ?? auto;

  /// Parses an exact configured value, or null when it is outside the set.
  static McpProtocolEra? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in McpProtocolEra.values) {
      if (value.name == normalized) return value;
    }
    return null;
  }

  /// Whether [raw] is one of the documented override spellings.
  static bool isValid(Object? raw) => tryParse(raw) != null;
}

class McpServerConfig {
  McpServerConfig({
    String? id,
    required this.name,
    this.description,
    this.serverUrl = '',
    this.authType = McpAuthType.none,
    this.transport = McpTransportType.auto,
    this.protocolEra = McpProtocolEra.auto,
    DateTime? createdAt,
    this.enabled = true,
    this.disabledTools = const [],
    this.toolSelection,
    this.command,
    this.args = const [],
    this.secretArgs = const {},
    this.env = const {},
    this.secretEnv = const {},
    this.headers = const {},
    this.secretHeaders = const {},
    this.bearerTokenRef,
    this.oauthClientId,
    this.oauthClientSecretRef,
    this.oauthAuthUrl,
    this.oauthTokenUrl,
    this.oauthResourceUrl,
    this.oauthAccessTokenRef,
    this.oauthRefreshTokenRef,
    this.oauthGrantedScopes = const [],
    this.oauthTokenEndpointAuthMethod,
    this.oauthResourceIndicatorsSupported = false,
    this.tokenExpiry,
  }) : id = id ?? const Uuid().v4(),
       createdAt = createdAt ?? DateTime.now().toUtc();

  final String id;
  final String name;
  final String? description;
  final String serverUrl;
  final McpAuthType authType;
  final McpTransportType transport;

  /// Protocol era negotiation override; [McpProtocolEra.auto] by default.
  final McpProtocolEra protocolEra;
  final DateTime createdAt;
  final bool enabled;
  final List<String> disabledTools;

  /// The glob-aware tool selection this connector carries, or `null` when it
  /// declares none (which means every tool, unless a catalog default applies).
  final McpToolSelection? toolSelection;
  final String? command;
  final List<String> args;
  final Map<int, String> secretArgs;
  final Map<String, String> env;
  final Map<String, String> secretEnv;
  final Map<String, String> headers;
  final Map<String, String> secretHeaders;
  final String? bearerTokenRef;
  final String? oauthClientId;
  final String? oauthClientSecretRef;
  final String? oauthAuthUrl;
  final String? oauthTokenUrl;

  /// The resource address the saved sign-in was obtained for.
  ///
  /// Non-secret: it is the server URL at the moment the grant was completed, so
  /// a later address change can be told apart from the sign-in's own address.
  /// Older documents may not carry it.
  final String? oauthResourceUrl;
  final String? oauthAccessTokenRef;
  final String? oauthRefreshTokenRef;

  /// The scopes the provider reported granting, when it reported any.
  ///
  /// Non-secret metadata: a scope name is a permission label, never a
  /// credential, so it is safe in configuration and in a snapshot.
  final List<String> oauthGrantedScopes;

  /// How this client authenticates to the token endpoint.
  ///
  /// Non-secret flow metadata recorded from registration or the chosen client
  /// identity, so a refresh sends the confidential secret the same way the
  /// token exchange did.
  final McpOAuthTokenEndpointAuthMethod? oauthTokenEndpointAuthMethod;

  /// Whether this connector's authorization server accepted RFC 8707 resource
  /// indicators, recorded from the flow that obtained the grant.
  ///
  /// Non-secret flow metadata: it keeps a refresh from introducing a token
  /// parameter the provider never accepted in the first place.
  final bool oauthResourceIndicatorsSupported;
  final DateTime? tokenExpiry;

  McpTransportType get detectedTransport => transport;
  bool get hasConfiguredBearer => bearerTokenRef != null;

  /// Whether a usable OAuth sign-in is stored: credentials bound to this
  /// connector's current address.
  bool get hasConfiguredOAuth =>
      (oauthAccessTokenRef != null || oauthRefreshTokenRef != null) &&
      oauthSignInMatchesServer;

  /// Whether the saved sign-in was given for this connector's exact address.
  ///
  /// The grant records the resource URI it was approved for, and the whole URI
  /// is the identity: MCP Authorization 2025-11-25 and RFC 8707 name the
  /// resource, not the issuer, so scheme, host, port, path, and query all
  /// count. A missing, invalid, or different binding means not signed in: no
  /// token is attached, no refresh is attempted, and no address is backfilled
  /// or purged - the user signs in again.
  bool get oauthSignInMatchesServer =>
      oauthResourceUrl != null && sameOAuthResource(oauthResourceUrl!, serverUrl);

  /// Whether [a] and [b] name the same exact OAuth resource address.
  static bool sameOAuthResource(String a, String b) {
    final first = Uri.tryParse(a);
    final second = Uri.tryParse(b);
    if (first == null || second == null) return false;
    if (!_isResourceAddress(first) || !_isResourceAddress(second)) {
      return false;
    }
    return first.toString() == second.toString();
  }

  static bool _isResourceAddress(Uri value) =>
      (value.scheme == 'http' || value.scheme == 'https') &&
      value.host.isNotEmpty &&
      !value.hasFragment;

  Map<String, dynamic> toConfigJson() {
    final json = <String, dynamic>{
      if (description?.trim().isNotEmpty == true) 'description': description,
      if (!enabled) 'disabled': true,
      if (disabledTools.isNotEmpty) 'disabledTools': disabledTools,
      if (toolSelection != null) 'toolSelection': toolSelection!.toJson(),
      if (protocolEra != McpProtocolEra.auto) 'protocolEra': protocolEra.name,
      'transport': transport.name,
      'authType': authType.name,
    };
    if (transport == McpTransportType.stdio) {
      json['command'] = command;
      if (args.isNotEmpty) json['args'] = args;
      if (secretArgs.isNotEmpty) {
        json['secretArgs'] = {
          for (final entry in secretArgs.entries)
            entry.key.toString(): entry.value,
        };
      }
      if (env.isNotEmpty) json['env'] = env;
      if (secretEnv.isNotEmpty) json['secretEnv'] = secretEnv;
    } else {
      json['url'] = serverUrl;
      if (headers.isNotEmpty) json['headers'] = headers;
      if (secretHeaders.isNotEmpty) json['secretHeaders'] = secretHeaders;
      if (bearerTokenRef != null) json['bearerTokenRef'] = bearerTokenRef;
      final oauth = <String, dynamic>{
        if (oauthClientId?.isNotEmpty == true) 'clientId': oauthClientId,
        if (oauthClientSecretRef != null)
          'clientSecretRef': oauthClientSecretRef,
        if (oauthAuthUrl?.isNotEmpty == true) 'authUrl': oauthAuthUrl,
        if (oauthTokenUrl?.isNotEmpty == true) 'tokenUrl': oauthTokenUrl,
        if (oauthResourceUrl?.isNotEmpty == true)
          'resourceUrl': oauthResourceUrl,
        if (oauthAccessTokenRef != null) 'accessTokenRef': oauthAccessTokenRef,
        if (oauthRefreshTokenRef != null)
          'refreshTokenRef': oauthRefreshTokenRef,
        if (oauthGrantedScopes.isNotEmpty) 'grantedScopes': oauthGrantedScopes,
        if (oauthTokenEndpointAuthMethod != null)
          'tokenEndpointAuthMethod': oauthTokenEndpointAuthMethod!.wireName,
        if (oauthResourceIndicatorsSupported)
          'resourceIndicatorsSupported': true,
        if (tokenExpiry != null)
          'tokenExpiry': tokenExpiry!.toUtc().toIso8601String(),
      };
      if (oauth.isNotEmpty) json['oauth'] = oauth;
    }
    return json;
  }

  Map<String, dynamic> toSnapshotJson() {
    final json = toConfigJson();
    if (bearerTokenRef != null) {
      json.remove('bearerTokenRef');
      json['bearerConfigured'] = true;
    }
    if (secretArgs.isNotEmpty) {
      json['secretArgs'] = {
        for (final index in secretArgs.keys)
          index.toString(): const {'configured': true},
      };
    }
    if (secretEnv.isNotEmpty) {
      json['secretEnv'] = {
        for (final key in secretEnv.keys) key: const {'configured': true},
      };
    }
    if (secretHeaders.isNotEmpty) {
      json['secretHeaders'] = {
        for (final key in secretHeaders.keys) key: const {'configured': true},
      };
    }
    final oauth = json['oauth'];
    if (oauth is Map<String, dynamic>) {
      final configured =
          oauth.containsKey('clientSecretRef') ||
          oauth.containsKey('accessTokenRef') ||
          oauth.containsKey('refreshTokenRef');
      oauth
        ..remove('clientSecretRef')
        ..remove('accessTokenRef')
        ..remove('refreshTokenRef');
      if (configured) oauth['configured'] = true;
    }
    return json;
  }

  factory McpServerConfig.fromJson(Map<String, dynamic> json) {
    final oauth = _stringMapDynamic(json['oauth']);
    final hasCommand = _string(json['command'])?.isNotEmpty == true;
    final transport = _parseTransport(json, hasCommand: hasCommand);
    return McpServerConfig(
      id: _string(json['id']),
      name: _string(json['name']) ?? '',
      description: _string(json['description']),
      serverUrl: _string(json['serverUrl']) ?? _string(json['url']) ?? '',
      authType: _parseAuth(json, oauth),
      transport: transport,
      protocolEra: McpProtocolEra.parse(json['protocolEra']),
      createdAt: _date(json['createdAt']),
      enabled: json['disabled'] != true,
      disabledTools: _stringList(json['disabledTools']),
      toolSelection: _toolSelection(json['toolSelection']),
      command: _string(json['command']),
      args: _stringList(json['args']),
      secretArgs: _secretArgRefMap(json['secretArgs']),
      env: _stringMap(json['env']),
      secretEnv: _secretRefMap(json['secretEnv']),
      headers: _stringMap(json['headers']),
      secretHeaders: _secretRefMap(json['secretHeaders']),
      bearerTokenRef: _string(json['bearerTokenRef']),
      oauthClientId:
          _string(json['oauthClientId']) ?? _string(oauth['clientId']),
      oauthClientSecretRef:
          _string(json['oauthClientSecretRef']) ??
          _string(oauth['clientSecretRef']),
      oauthAuthUrl:
          _string(json['oauthAuthUrl']) ??
          _string(oauth['authUrl']) ??
          _string(oauth['authorizationUrl']),
      oauthTokenUrl:
          _string(json['oauthTokenUrl']) ?? _string(oauth['tokenUrl']),
      oauthResourceUrl:
          _string(json['oauthResourceUrl']) ?? _string(oauth['resourceUrl']),
      oauthAccessTokenRef:
          _string(json['oauthAccessTokenRef']) ??
          _string(oauth['accessTokenRef']),
      oauthRefreshTokenRef:
          _string(json['oauthRefreshTokenRef']) ??
          _string(oauth['refreshTokenRef']),
      oauthGrantedScopes: _stringList(
        json['oauthGrantedScopes'] ?? oauth['grantedScopes'],
      ),
      oauthTokenEndpointAuthMethod: McpOAuthTokenEndpointAuthMethod.fromWire(
        json['oauthTokenEndpointAuthMethod'] ??
            oauth['tokenEndpointAuthMethod'],
      ),
      oauthResourceIndicatorsSupported:
          json['oauthResourceIndicatorsSupported'] == true ||
          oauth['resourceIndicatorsSupported'] == true,
      tokenExpiry: _date(json['tokenExpiry'] ?? oauth['tokenExpiry']),
    );
  }

  McpServerConfig copyWith({
    String? name,
    String? description,
    String? serverUrl,
    McpAuthType? authType,
    McpTransportType? transport,
    McpProtocolEra? protocolEra,
    bool? enabled,
    List<String>? disabledTools,
    McpToolSelection? toolSelection,
    bool clearToolSelection = false,
    String? command,
    List<String>? args,
    Map<int, String>? secretArgs,
    Map<String, String>? env,
    Map<String, String>? secretEnv,
    Map<String, String>? headers,
    Map<String, String>? secretHeaders,
    String? bearerTokenRef,
    bool clearBearerToken = false,
    String? oauthClientId,
    String? oauthClientSecretRef,
    String? oauthAuthUrl,
    String? oauthTokenUrl,
    String? oauthResourceUrl,
    String? oauthAccessTokenRef,
    String? oauthRefreshTokenRef,
    List<String>? oauthGrantedScopes,
    McpOAuthTokenEndpointAuthMethod? oauthTokenEndpointAuthMethod,
    bool? oauthResourceIndicatorsSupported,
    DateTime? tokenExpiry,
    bool clearOAuthCredentials = false,
    bool clearOAuthRefreshToken = false,
    bool clearOAuthClientSecret = false,
  }) => McpServerConfig(
    id: id,
    name: name ?? this.name,
    description: description ?? this.description,
    serverUrl: serverUrl ?? this.serverUrl,
    authType: authType ?? this.authType,
    transport: transport ?? this.transport,
    protocolEra: protocolEra ?? this.protocolEra,
    createdAt: createdAt,
    enabled: enabled ?? this.enabled,
    disabledTools: disabledTools ?? this.disabledTools,
    toolSelection: clearToolSelection
        ? null
        : toolSelection ?? this.toolSelection,
    command: command ?? this.command,
    args: args ?? this.args,
    secretArgs: secretArgs ?? this.secretArgs,
    env: env ?? this.env,
    secretEnv: secretEnv ?? this.secretEnv,
    headers: headers ?? this.headers,
    secretHeaders: secretHeaders ?? this.secretHeaders,
    bearerTokenRef: clearBearerToken
        ? null
        : bearerTokenRef ?? this.bearerTokenRef,
    oauthClientId: oauthClientId ?? this.oauthClientId,
    oauthClientSecretRef: clearOAuthCredentials || clearOAuthClientSecret
        ? null
        : oauthClientSecretRef ?? this.oauthClientSecretRef,
    oauthAuthUrl: oauthAuthUrl ?? this.oauthAuthUrl,
    oauthTokenUrl: oauthTokenUrl ?? this.oauthTokenUrl,
    oauthResourceUrl: oauthResourceUrl ?? this.oauthResourceUrl,
    // A revoked authorization clears every credential the connector held,
    // while its client identity, endpoints, and tool selection stay: the user
    // signs in again instead of recreating the configuration.
    oauthAccessTokenRef: clearOAuthCredentials
        ? null
        : oauthAccessTokenRef ?? this.oauthAccessTokenRef,
    oauthRefreshTokenRef: clearOAuthCredentials || clearOAuthRefreshToken
        ? null
        : oauthRefreshTokenRef ?? this.oauthRefreshTokenRef,
    oauthGrantedScopes: clearOAuthCredentials
        ? const []
        : oauthGrantedScopes ?? this.oauthGrantedScopes,
    oauthTokenEndpointAuthMethod:
        oauthTokenEndpointAuthMethod ?? this.oauthTokenEndpointAuthMethod,
    oauthResourceIndicatorsSupported:
        oauthResourceIndicatorsSupported ??
        this.oauthResourceIndicatorsSupported,
    tokenExpiry: clearOAuthCredentials ? null : tokenExpiry ?? this.tokenExpiry,
  );

  bool isToolDisabled(String toolName) =>
      disabledTools.contains(toolName.trim());

  /// Whether this connector exposes [toolName] to the model and the executor.
  ///
  /// The exact-name [disabledTools] list stays authoritative for the existing
  /// per-server toggles, and a glob-aware [toolSelection] narrows it further.
  /// A tool is selected only when both owners agree, so a disabled tool can
  /// never re-enter through a broader include pattern.
  bool isToolSelected(String toolName) {
    if (isToolDisabled(toolName)) return false;
    final selection = toolSelection;
    return selection == null || selection.includes(toolName);
  }

  static McpTransportType _parseTransport(
    Map<String, dynamic> json, {
    required bool hasCommand,
  }) {
    final raw =
        _string(json['transport']) ??
        _string(json['detectedTransport']) ??
        _string(json['type']);
    for (final value in McpTransportType.values) {
      if (value.name.toLowerCase() == raw?.toLowerCase()) return value;
    }
    if (raw?.toLowerCase() == 'http') return McpTransportType.streamableHttp;
    if (hasCommand) return McpTransportType.stdio;
    return McpTransportType.auto;
  }

  static McpAuthType _parseAuth(
    Map<String, dynamic> json,
    Map<String, dynamic> oauth,
  ) {
    final raw = _string(json['authType']) ?? _string(json['auth']);
    for (final value in McpAuthType.values) {
      if (value.name.toLowerCase() == raw?.toLowerCase()) return value;
    }
    if (raw == 'noAuth' || raw == 'none') return McpAuthType.none;
    if (raw == 'header') return McpAuthType.bearer;
    if (oauth.isNotEmpty) return McpAuthType.oauth;
    if (_string(json['bearerTokenRef']) != null) return McpAuthType.bearer;
    if (_stringMap(json['headers']).isNotEmpty ||
        _secretRefMap(json['secretHeaders']).isNotEmpty) {
      return McpAuthType.customHeaders;
    }
    return McpAuthType.none;
  }

  static String? _string(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static DateTime? _date(Object? value) {
    final raw = _string(value);
    return raw == null ? null : DateTime.tryParse(raw);
  }

  static List<String> _stringList(Object? value) => value is List
      ? value.map((item) => item.toString()).toList(growable: false)
      : const [];

  /// A stored selection this build cannot read fails closed to "no tool".
  static McpToolSelection? _toolSelection(Object? value) =>
      value == null ? null : McpToolSelection.parseStored(value);

  static Map<String, String> _stringMap(Object? value) => value is Map
      ? value.map((key, item) => MapEntry(key.toString(), item.toString()))
      : const {};

  static Map<String, dynamic> _stringMapDynamic(Object? value) =>
      value is Map ? Map<String, dynamic>.from(value) : const {};

  static Map<int, String> _secretArgRefMap(Object? value) {
    if (value is! Map) return const {};
    final result = <int, String>{};
    for (final entry in value.entries) {
      final index = int.tryParse(entry.key.toString());
      if (index != null && entry.value is String) {
        result[index] = entry.value as String;
      }
    }
    return result;
  }

  static Map<String, String> _secretRefMap(Object? value) {
    if (value is! Map) return const {};
    final result = <String, String>{};
    for (final entry in value.entries) {
      if (entry.value is String) {
        result[entry.key.toString()] = entry.value as String;
      }
    }
    return result;
  }
}
