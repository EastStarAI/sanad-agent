import 'dart:async';
import 'dart:convert';

import 'package:mcp_client/mcp_client.dart';

import '../../engine/runtime/run_cancellation_scope.dart';
import '../models/local_tool_spec.dart';
import 'mcp_secret_store.dart';
import 'mcp_server_config.dart';

/// Raised when a run-scoped cancellation ends a managed MCP operation.
class McpToolCancelled implements Exception {
  const McpToolCancelled();

  @override
  String toString() => 'MCP tool execution was cancelled.';
}

/// Completes with [future] unless [scope] closes first.
///
/// The underlying MCP transport future may settle later, but the serialized
/// call no longer waits for it, so a cancelled run can release its per-server
/// execution tail immediately.
Future<T> raceMcpCancellation<T>(
  Future<T> future,
  RunCancellationScope? scope,
) {
  if (scope == null) return future;
  if (!scope.isPublicationOpen) {
    return Future<T>.error(const McpToolCancelled());
  }
  return Future.any<T>([
    future,
    scope.whenCancelled.then<T>((_) => throw const McpToolCancelled()),
  ]);
}

/// The argument-dependent part of a STDIO connector's program identity.
/// For launchers, compare the entire list without trying to infer their target.
/// A direct executable has no argument-dependent identity.
String? executedMcpProgram(McpServerConfig config) {
  final command = config.command?.trim() ?? '';
  var executable = command.split(RegExp(r'[/\\]')).last.toLowerCase();
  if (executable.endsWith('.exe')) {
    executable = executable.substring(0, executable.length - 4);
  }
  return _launcherExecutables.contains(executable) || _pythonExecutable.hasMatch(executable)
      ? jsonEncode(config.args)
      : null;
}

final _pythonExecutable = RegExp(r'^python\d*(\.\d+)*$');

const _launcherExecutables = {
  'bash',
  'bun',
  'bunx',
  'cmd',
  'deno',
  'docker',
  'env',
  'node',
  'npm',
  'npx',
  'pipx',
  'pnpm',
  'podman',
  'powershell',
  'pwsh',
  'py',
  'sh',
  'uv',
  'uvx',
  'yarn',
  'zsh',
};

/// Whether [draft] runs the same program as [stored]: the same command
/// and, for a launcher or interpreter, the identical argument list. This
/// is the one comparison secret inheritance and re-entry both follow.
bool sameMcpProgram(McpServerConfig stored, McpServerConfig draft) =>
    stored.command == draft.command &&
    executedMcpProgram(stored) == executedMcpProgram(draft);

/// The redacted placeholder a stored secret argument keeps in its place.
const String mcpSecretArgumentPlaceholder = '<secret>';

/// Bounded code a refusal to bind an unmatched placeholder carries to the
/// client, where it maps to localized copy instead of the raw message.
const String mcpSecretArgumentRequiredCode = 'secret_argument_required';

/// Bounded code for the refusal whose next token begins with `-`: the
/// value must be written as `--flag=<value>` instead. Maps to its own
/// localized guidance like [mcpSecretArgumentRequiredCode].
const String mcpSecretFlagValueRequiredCode = 'secret_flag_value_required';

/// A draft holds `<secret>` where no stored secret binds to it. The message
/// names a flag only in its known form without an `=` value, otherwise the
/// argument index; a value is never echoed. [writtenAsFlagValue] marks the
/// dash-leading token case, whose message asks for `--flag=<value>` form
/// (still without echoing the entered token).
final class McpSecretArgumentRequiredException extends FormatException {
  const McpSecretArgumentRequiredException(
    super.message, {
    this.writtenAsFlagValue = false,
  });

  final bool writtenAsFlagValue;
}

/// Argument flags whose values are secrets: vaulted before any file write,
/// redacted from every answer, preview, export, and error. One list, used
/// by binding, migration, and redaction alike.
const mcpSecretArgumentFlags = {
  '--api-key',
  '--apikey',
  '--api_key',
  '--token',
  '--access-token',
  '--access_token',
  '--client-secret',
  '--client_secret',
  '--password',
};

/// The flag [argument] names and its inline `=value`, if any. `--flag=value`
/// and `--flag value` are the same flag; a value in either form is a newly
/// typed value, only the placeholder binds a stored secret.
({String flag, String? inlineValue})? mcpArgumentFlag(String argument) {
  if (argument.length < 2 || !argument.startsWith('-')) return null;
  final eq = argument.indexOf('=');
  return (
    flag: eq < 0 ? argument : argument.substring(0, eq),
    inlineValue: eq < 0 ? null : argument.substring(eq + 1),
  );
}

/// A token which owns a credential slot cannot also be the previous slot's value.
bool ownsMcpArgumentValue(String argument) {
  final parsed = mcpArgumentFlag(argument);
  return parsed != null &&
      (parsed.inlineValue != null ||
          mcpSecretArgumentFlags.contains(parsed.flag.toLowerCase()));
}

final _knownFlagForm = RegExp(r'^(--[A-Za-z][A-Za-z0-9_-]*|-[A-Za-z])$');

Never _requireSecretArgument(String label, {bool asFlagValue = false}) {
  throw McpSecretArgumentRequiredException(
    asFlagValue
        ? 'A secret value for $label is required; '
              'enter it again as $label=<value>.'
        : 'A secret value for $label is required; enter it again.',
    writtenAsFlagValue: asFlagValue,
  );
}

/// Refuses a program change that carries no replacement for a stored
/// secret.
///
/// Stored secrets belong to the program that was edited: when [draft]
/// runs another program ([sameMcpProgram]), every stored secret
/// environment value and secret argument must be entered again, unless
/// the draft supplies a new value for that field (a typed argument, a
/// [secretMutations] `secret_env` entry, or a plain environment value)
///     or removes the field outright. A stored argument secret is matched
/// to the draft by its owning flag's name and occurrence, never by
/// index, so moving other arguments does not detach it; removing the
/// flag removes its secret. An explicit inline `--flag=<value>` counts
/// as the replacement even when the value begins with `-`; a separate
/// dash-leading token does not, and its refusal asks for the
/// `--flag=<value>` form. The refusal names the field — the environment
/// key, a flag in its known form, or the argument index — and never
/// echoes a value.
void requireMcpSecretsForProgramChange({
  required McpServerConfig stored,
  required McpServerConfig draft,
  Map<String, dynamic> secretMutations = const {},
}) {
  if (sameMcpProgram(stored, draft)) return;
  // A draft that is no longer a local program carries none of the
  // local-only fields: switching transport removes them and their
  // secrets instead of asking for values the form no longer shows.
  if (draft.transport != McpTransportType.stdio) return;
  bool typed(String? value) =>
      value != null &&
      value.isNotEmpty &&
      value != mcpSecretArgumentPlaceholder &&
      !McpSecretStore.isReference(value);
  // A flag token is never the missing value's replacement: when an
  // empty slot is dropped, the following flag shifts into the secret
  // position and must not be taken (or vaulted) as the typed value.
  bool argTyped(String? value) =>
      typed(value) && mcpArgumentFlag(value!) == null;
  final providedEnv = <String>{
    for (final entry in draft.env.entries)
      if (typed(entry.value)) entry.key,
  };
  final mutationsEnv = secretMutations['secret_env'];
  if (mutationsEnv is Map) {
    for (final entry in mutationsEnv.entries) {
      if (typed(entry.value?.toString())) {
        providedEnv.add(entry.key.toString());
      }
    }
  }
  final removedEnv = secretMutations['remove_secret_env'];
  if (removedEnv is List) {
    providedEnv.addAll(removedEnv.map((name) => name.toString()));
  }
  for (final key in stored.secretEnv.keys) {
    if (!providedEnv.contains(key)) _requireSecretArgument(key);
  }
  // Ownership mirrors bindMcpSecretArguments: each stored reference
  // belongs to its inline flag's token, the bare flag before it, or its
  // position. Flagged secrets match the same occurrence of the same
  // flag in the draft, wherever other arguments moved it.
  final storedFlagOccurrence = <int, ({String flag, int occurrence})>{};
  final storedOccurrences = <String, int>{};
  for (var i = 0; i < stored.args.length; i++) {
    final parsed = mcpArgumentFlag(stored.args[i]);
    if (parsed == null) continue;
    storedFlagOccurrence[i] = (
      flag: parsed.flag,
      occurrence:
          storedOccurrences[parsed.flag] =
              (storedOccurrences[parsed.flag] ?? 0) + 1,
    );
  }
  final draftFlagIndex = <String, int>{};
  final draftOccurrences = <String, int>{};
  for (var i = 0; i < draft.args.length; i++) {
    final parsed = mcpArgumentFlag(draft.args[i]);
    if (parsed == null) continue;
    final occurrence =
        draftOccurrences[parsed.flag] =
            (draftOccurrences[parsed.flag] ?? 0) + 1;
    draftFlagIndex['${parsed.flag}#$occurrence'] = i;
  }
  for (final entry in stored.secretArgs.entries) {
    final index = entry.key;
    if (index < 0 || index >= stored.args.length) continue;
    final own = mcpArgumentFlag(stored.args[index]);
    final previous = index > 0
        ? mcpArgumentFlag(stored.args[index - 1])
        : null;
    final owner = own != null && own.inlineValue != null
        ? storedFlagOccurrence[index]
        : previous != null && previous.inlineValue == null
        ? storedFlagOccurrence[index - 1]
        : null;
    if (owner == null) {
      final draftValue = index < draft.args.length ? draft.args[index] : null;
      if (!argTyped(draftValue)) _requireSecretArgument('argument $index');
      continue;
    }
    final draftIndex = draftFlagIndex['${owner.flag}#${owner.occurrence}'];
    if (draftIndex == null) continue;
    final parsed = mcpArgumentFlag(draft.args[draftIndex])!;
    if (parsed.inlineValue != null) {
      if (!typed(parsed.inlineValue)) {
        _requireSecretArgument('argument $draftIndex');
      }
      continue;
    }
    final next = draftIndex + 1 < draft.args.length
        ? draft.args[draftIndex + 1]
        : null;
    if (argTyped(next)) continue;
    final knownForm = _knownFlagForm.hasMatch(draft.args[draftIndex]);
    _requireSecretArgument(
      knownForm ? draft.args[draftIndex] : 'argument ${draftIndex + 1}',
      asFlagValue:
          knownForm &&
          next != null &&
          next.isNotEmpty &&
          next != mcpSecretArgumentPlaceholder &&
          mcpArgumentFlag(next) != null,
    );
  }
}

/// Whether [draft] still names the connector stored as [stored].
///
/// Identity is the resource address, a stated token address, the transport,
/// the kind of sign-in, and the executed program: the command plus all of
/// its arguments for known launchers ([executedMcpProgram]). Credentials
/// and daemon-owned OAuth state belong to that identity, so any difference
/// means a different connector. An omitted token address is inherited; an
/// explicitly null one is a change.
bool _sameConnectorIdentity(
  McpServerConfig stored,
  McpServerConfig draft,
  Map<String, dynamic> json,
) {
  final oauth = json['oauth'];
  final statesTokenUrl =
      json.containsKey('oauthTokenUrl') ||
      (oauth is Map && oauth.containsKey('tokenUrl'));
  return stored.serverUrl == draft.serverUrl &&
      sameMcpProgram(stored, draft) &&
      (!statesTokenUrl || stored.oauthTokenUrl == draft.oauthTokenUrl) &&
      stored.transport == draft.transport &&
      stored.authType == draft.authType;
}

/// [draft] bound to the connector stored as [stored].
///
/// Stored credentials and omitted OAuth fields belong to the identity
/// above: they are inherited only while it is unchanged. A changed
/// identity keeps the draft's own settings and fresh completion metadata
/// but never the stored references or omitted grant state; the caller
/// cleans what is left unreferenced. A stored HTTPS connector is refused
/// when the draft says HTTP.
McpServerConfig bindMcpDraftToStored(
  McpServerConfig stored,
  McpServerConfig draft,
  Map<String, dynamic> json, {
  Map<String, dynamic> secretMutations = const {},
}) {
  _requireNoSchemeDowngrade(stored, draft);
  requireMcpSecretsForProgramChange(
    stored: stored,
    draft: draft,
    secretMutations: secretMutations,
  );
  final oauth = json['oauth'];
  bool states(String field) =>
      json.containsKey(
        field == 'tokenExpiry'
            ? field
            : 'oauth${field[0].toUpperCase()}${field.substring(1)}',
      ) ||
      (oauth is Map &&
          (oauth.containsKey(field) ||
              (field == 'authUrl' && oauth.containsKey('authorizationUrl'))));
  T? inherit<T>(String field, T? storedValue) =>
      states(field) ? null : storedValue;
  final bound = _sameConnectorIdentity(stored, draft, json)
      ? bindMcpSecretArguments(draft, stored: stored).copyWith(
          bearerTokenRef: stored.bearerTokenRef,
          secretEnv: {...stored.secretEnv, ...draft.secretEnv},
          secretHeaders: {...stored.secretHeaders, ...draft.secretHeaders},
          oauthClientSecretRef: stored.oauthClientSecretRef,
          oauthAccessTokenRef: stored.oauthAccessTokenRef,
          oauthRefreshTokenRef: stored.oauthRefreshTokenRef,
          oauthResourceUrl: inherit('resourceUrl', stored.oauthResourceUrl),
          oauthClientId: inherit('clientId', stored.oauthClientId),
          oauthAuthUrl: inherit('authUrl', stored.oauthAuthUrl),
          oauthTokenUrl: inherit('tokenUrl', stored.oauthTokenUrl),
          oauthGrantedScopes: inherit('grantedScopes', stored.oauthGrantedScopes),
          oauthTokenEndpointAuthMethod: inherit(
            'tokenEndpointAuthMethod',
            stored.oauthTokenEndpointAuthMethod,
          ),
          oauthResourceIndicatorsSupported: inherit(
            'resourceIndicatorsSupported',
            stored.oauthResourceIndicatorsSupported,
          ),
          tokenExpiry: inherit('tokenExpiry', stored.tokenExpiry),
        )
      : bindMcpSecretArguments(draft);
  return bound.copyWith(
    // Per-server preferences follow the name, not the connector identity.
    toolSelection: json.containsKey('toolSelection')
        ? null
        : stored.toolSelection,
    protocolEra: json.containsKey('protocolEra') ? null : stored.protocolEra,
  );
}

/// Refuses a draft that would move a stored HTTPS connector to plain HTTP.
void _requireNoSchemeDowngrade(
  McpServerConfig stored,
  McpServerConfig draft,
) {
  if (Uri.tryParse(stored.serverUrl)?.scheme != 'https' ||
      Uri.tryParse(draft.serverUrl)?.scheme != 'http') {
    return;
  }
  throw const FormatException(
    'An HTTPS connector cannot be changed to HTTP. Remove it and add the '
    'plain-HTTP address as a new server.',
  );
}

/// Rebinds the stored secret arguments of [stored] to the placeholders of
/// [draft] when both run the same program.
///
/// A stored secret follows its flag rather than its position: the n-th
/// occurrence of a flag keeps the n-th stored secret of that flag while the
/// draft still holds the placeholder there, in `--flag <secret>` and in
/// `--flag=<secret>` alike, so adding, removing, or reordering ordinary
/// arguments before it only changes the index. A placeholder without a flag
/// keeps a stored secret only at the same index. [stored] is null when the
/// draft is another program, so no old value follows it. A placeholder with
/// no stored secret is refused instead of being saved or sent as a value,
/// asking the caller to enter the value again.
McpServerConfig bindMcpSecretArguments(
  McpServerConfig draft, {
  McpServerConfig? stored,
}) {
  final storedByFlag = <String, List<String?>>{};
  final storedUnflagged = <int, String>{};
  if (stored != null) {
    // One ownership pass over the stored secrets: each reference belongs to
    // the flag that holds it — an inline flag's own token, or the bare flag
    // before it — or to its position when neither applies. Keying every
    // reference by its owner keeps an inline secret from ever being read as
    // the next bare flag's value or as a positional argument.
    final flagOccurrence = <int, ({String flag, int occurrence})>{};
    final occurrences = <String, int>{};
    for (var i = 0; i < stored.args.length; i++) {
      final parsed = mcpArgumentFlag(stored.args[i]);
      if (parsed == null) continue;
      flagOccurrence[i] = (
        flag: parsed.flag,
        occurrence: occurrences[parsed.flag] =
            (occurrences[parsed.flag] ?? 0) + 1,
      );
    }
    for (final entry in stored.secretArgs.entries) {
      final index = entry.key;
      if (index < 0 || index >= stored.args.length) continue;
      final own = mcpArgumentFlag(stored.args[index]);
      final previousFlag =
          index > 0 ? mcpArgumentFlag(stored.args[index - 1]) : null;
      final owner = own != null && own.inlineValue != null
          ? flagOccurrence[index]
          : previousFlag != null && previousFlag.inlineValue == null
          ? flagOccurrence[index - 1]
          : null;
      if (owner == null) {
        storedUnflagged[index] = entry.value;
        continue;
      }
      final refs = storedByFlag[owner.flag] ??= <String?>[];
      while (refs.length < owner.occurrence) {
        refs.add(null);
      }
      refs[owner.occurrence - 1] = entry.value;
    }
  }
  String? nthRef(String flag, int occurrence) {
    final refs = storedByFlag[flag];
    return refs != null && occurrence <= refs.length
        ? refs[occurrence - 1]
        : null;
  }

  final bound = <int, String>{};
  final occurrences = <String, int>{};
  for (var i = 0; i < draft.args.length; i++) {
    final argument = draft.args[i];
    final parsed = mcpArgumentFlag(argument);
    if (parsed != null) {
      final occurrence = occurrences[parsed.flag] =
          (occurrences[parsed.flag] ?? 0) + 1;
      if (parsed.inlineValue != null) {
        if (parsed.inlineValue == mcpSecretArgumentPlaceholder) {
          final ref = nthRef(parsed.flag, occurrence);
          if (ref == null) _requireSecretArgument('argument $i');
          bound[i] = ref;
        }
        continue;
      }
      if (i + 1 < draft.args.length &&
          draft.args[i + 1] == mcpSecretArgumentPlaceholder) {
        final ref = nthRef(parsed.flag, occurrence);
        if (ref == null) {
          _requireSecretArgument(
            _knownFlagForm.hasMatch(argument)
                ? argument
                : 'argument ${i + 1}',
          );
        }
        bound[i + 1] = ref;
      }
      continue;
    }
    if (argument != mcpSecretArgumentPlaceholder) continue;
    // A placeholder after a bare flag belongs to that flag, handled above.
    if (i > 0) {
      final previous = mcpArgumentFlag(draft.args[i - 1]);
      if (previous != null && previous.inlineValue == null) continue;
    }
    final ref = storedUnflagged[i];
    if (ref == null) _requireSecretArgument('argument $i');
    bound[i] = ref;
  }
  return draft.copyWith(secretArgs: bound);
}

/// [args] with every recognised secret-flag value replaced by the
/// placeholder, in `--flag value` and `--flag=value` alike. The one
/// redaction every projection (preview, export, answers) passes through:
/// a token owned by its own inline flag is never consumed as another
/// flag's value, and placeholders, references, and empty values stay.
List<String> redactMcpSecretArgumentValues(List<String> args) {
  bool hidden(String value) =>
      value.isEmpty ||
      value == mcpSecretArgumentPlaceholder ||
      McpSecretStore.isReference(value);
  final redacted = List<String>.of(args);
  for (var i = 0; i < args.length; i++) {
    final parsed = mcpArgumentFlag(args[i]);
    if (parsed == null ||
        !mcpSecretArgumentFlags.contains(parsed.flag.toLowerCase())) {
      continue;
    }
    if (parsed.inlineValue != null) {
      if (!hidden(parsed.inlineValue!)) {
        final eq = args[i].indexOf('=');
        redacted[i] =
            '${args[i].substring(0, eq + 1)}$mcpSecretArgumentPlaceholder';
      }
      continue;
    }
    if (i + 1 >= args.length) continue;
    final next = args[i + 1];
    if (hidden(next) || ownsMcpArgumentValue(next)) continue;
    redacted[i + 1] = mcpSecretArgumentPlaceholder;
  }
  return redacted;
}

/// Returns true when two connector configs cannot share a live connection.
bool isMcpConnectionConfigChanged(
  McpServerConfig oldConfig,
  McpServerConfig newConfig,
) {
  if (oldConfig.command != newConfig.command ||
      oldConfig.serverUrl != newConfig.serverUrl ||
      oldConfig.transport != newConfig.transport ||
      oldConfig.protocolEra != newConfig.protocolEra ||
      oldConfig.authType != newConfig.authType ||
      oldConfig.bearerTokenRef != newConfig.bearerTokenRef ||
      oldConfig.oauthAccessTokenRef != newConfig.oauthAccessTokenRef ||
      oldConfig.oauthRefreshTokenRef != newConfig.oauthRefreshTokenRef ||
      oldConfig.oauthClientSecretRef != newConfig.oauthClientSecretRef) {
    return true;
  }
  Map<String, String> encodableSecretArgs(Map<int, String> values) => {
    for (final entry in values.entries) entry.key.toString(): entry.value,
  };
  return jsonEncode(oldConfig.args) != jsonEncode(newConfig.args) ||
      jsonEncode(encodableSecretArgs(oldConfig.secretArgs)) !=
          jsonEncode(encodableSecretArgs(newConfig.secretArgs)) ||
      jsonEncode(oldConfig.env) != jsonEncode(newConfig.env) ||
      jsonEncode(oldConfig.secretEnv) != jsonEncode(newConfig.secretEnv) ||
      jsonEncode(oldConfig.headers) != jsonEncode(newConfig.headers) ||
      jsonEncode(oldConfig.secretHeaders) !=
          jsonEncode(newConfig.secretHeaders);
}

/// Cached tool offerings for one connector under its configuration fingerprint.
final class McpServerToolSpecsCacheEntry {
  const McpServerToolSpecsCacheEntry({
    required this.fingerprint,
    required this.specs,
    this.failed = false,
  });

  final String fingerprint;
  final List<LocalToolSpec> specs;

  /// True when the last discovery for this configuration failed, so the empty
  /// [specs] is an error answer rather than a connector exposing no tools.
  final bool failed;
}

/// Projects one connector's discovered tools into the per-turn tool specs.
///
/// A tool the connector selection excludes is absent from the offering, so the
/// model-facing catalog and executor see the same set.
List<LocalToolSpec> mcpToolSpecsForServer(
  McpServerConfig server,
  List<Tool> tools,
) => [
  for (final tool in tools)
    if (server.isToolSelected(tool.name))
      LocalToolSpec(
        name: 'mcp__${server.name}__${tool.name}',
        displayName: tool.name,
        description: tool.description ?? '',
        inputSchema: Map<String, dynamic>.from(tool.inputSchema),
        source: {
          'type': 'mcp_server',
          'id': server.name,
          'original_name': tool.name,
        },
        category: 'mcp',
        workspaceRequired: false,
        approval: const {'mode': 'default', 'sensitive': true},
        execution: const {'target': 'local_runtime', 'timeout_ms': 60000},
        serverName: server.name,
      ),
];

/// Splits `mcp__<server>__<tool>` into its server and tool names.
({String serverName, String toolName}) resolveMcpToolName(
  String namespacedToolName,
) {
  if (!namespacedToolName.startsWith('mcp__')) {
    throw FormatException(
      'Expected an MCP tool name, got: $namespacedToolName',
    );
  }

  final segments = namespacedToolName.split('__');
  if (segments.length < 3) {
    throw FormatException('Invalid MCP tool namespace: $namespacedToolName');
  }

  return (serverName: segments[1], toolName: segments.sublist(2).join('__'));
}

/// Formats a tool result content list into text or compact JSON metadata.
String formatMcpToolResult(
  dynamic result,
  String toolName,
  String serverName,
) {
  final buffer = StringBuffer();
  for (final chunk in result.content) {
    String? text;
    try {
      text = (chunk as dynamic).text?.toString();
    } catch (_) {}
    text ??= chunk.toString();
    final cleanText = text.trim();
    if (cleanText.isNotEmpty) {
      if (buffer.isNotEmpty) {
        buffer.writeln();
      }
      buffer.write(cleanText);
    }
  }

  if (buffer.isEmpty) {
    return jsonEncode({
      'ok': result.isError != true,
      'tool': toolName,
      'server': serverName,
    });
  }
  return buffer.toString().trimRight();
}

final RegExp _credentialPattern = RegExp(
  r'(ghp_[A-Za-z0-9_]{1,255}|sk-[A-Za-z0-9_]{1,255}|Bearer\s+\S+|token=[^\s&,;"]+|password=[^\s&,;"]+|API_KEY=[^\s&,;"]+|secret=[^\s&,;"]+)',
  caseSensitive: false,
);

final _flagCredentialPattern = RegExp(
  r'(--[\w-]*(?:api[-_]?key|token|secret|password|passwd|credential)[\w-]*)(=|\s+)\S+',
  caseSensitive: false,
);

/// Replaces credential-looking substrings in [error] with `[REDACTED]`,
/// including space-separated and inline flag values (`--api-key <value>`,
/// `--token=<value>`), keeping the flag itself.
String sanitizeMcpError(dynamic error) {
  final text = error.toString();
  return text
      .replaceAllMapped(
        _flagCredentialPattern,
        (match) => '${match[1]}${match[2]}[REDACTED]',
      )
      .replaceAll(_credentialPattern, '[REDACTED]');
}

/// Bounded, credential-sanitized description of an underlying failure.
///
/// Never surfaces a server's arbitrary `data` payload: it can echo answer
/// values. Keeps the runtime type, protocol code, and message only.
String describeMcpFailureCause(
  Object error, {
  required int maxLength,
}) {
  final raw = error is McpError
      ? '${error.code != null ? '${error.code} ' : ''}${error.message}'
      : error.toString();
  final sanitized = sanitizeMcpError(
    raw,
  ).replaceAll(RegExp(r'\s+'), ' ').trim();
  return '${error.runtimeType}: ${_boundCauseText(sanitized, maxLength)}';
}

String _boundCauseText(String value, int maxLength) {
  if (value.isEmpty) return '(no message)';
  if (value.length <= maxLength) return value;
  final buffer = StringBuffer();
  final limit = maxLength - 3;
  var length = 0;
  for (final rune in value.runes) {
    final runeLength = rune > 0xFFFF ? 2 : 1;
    if (length + runeLength > limit) break;
    buffer.writeCharCode(rune);
    length += runeLength;
  }
  return '${buffer.toString().trimRight()}...';
}
