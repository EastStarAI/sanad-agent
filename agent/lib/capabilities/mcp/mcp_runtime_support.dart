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

// A registry name with a version, range or tag, not an alias, URL or path.
final _npmRegistrySelection = RegExp(
  r'^((?:@[a-zA-Z0-9_~-][a-zA-Z0-9._~-]*/)?[a-zA-Z0-9_~-][a-zA-Z0-9._~-]*)@(?:[a-zA-Z0-9_~-][a-zA-Z0-9._~-]*|[vV0-9*~^<>=][a-zA-Z0-9.*+~^<>=| -]*)$',
);

String? _npmPackageIdentity(String? target) => target == null
    ? null
    : _npmRegistrySelection.firstMatch(target)?.group(1) ?? target;

/// The program a stdio connector actually runs.
///
/// For the package runners (`npx`, `uvx`, ...) and the script interpreters
/// the executed target is chosen inside the arguments, so connector identity
/// must name it there as well as in the command: `npx -y pkg-a` and
/// `npx -y pkg-b` run different programs under one command. Each launcher
/// family contributes a small table of options that name a package or source
/// or take a value before the target; those named values and the target
/// itself are the program. Ordinary arguments after the target are not part
/// of it, and each part keeps its mode: a value named by an option
/// (`-m foo`, `--from foo`) is not the same part as the same word standing
/// alone (`foo`). When the program cannot be determined with certainty —
/// an unknown option before the target or before a subcommand, an unknown
/// launcher form — the identity is the whole argument list, so any change
/// to the arguments drops the stored secrets instead of keeping them.
/// Commands that only start another program (`docker`, `podman`, `sh`,
/// `bash`, `zsh`, `env`, `cmd`, `powershell`, `pwsh`) are not parsed at
/// all: their
/// identity is the whole argument list, so any change drops the stored
/// secrets. Returns null only when the command chooses no target inside its
/// arguments and is not a known launcher or program-starting command.
String? executedMcpProgram(McpServerConfig config) {
  final command = config.command?.trim() ?? '';
  if (command.isEmpty) return null;
  var executable = command.split(RegExp(r'[/\\]')).last.toLowerCase();
  if (executable.endsWith('.exe')) {
    executable = executable.substring(0, executable.length - 4);
  }
  final args = config.args;
  if (args.isEmpty) return null;

  // Scans launcher options from [start] up to the executed target using one
  // family's table: [valueFlags] take the next token, [countFlags] are the
  // value flags whose operand names code and joins the identity,
  // [targetFlags] name the program inline (a module); [wholeListFlags]
  // (eval forms) leave the program undetermined, and [boolFlags] stand
  // alone. `--flag=value` forms are self-contained.
  // A named part keeps the flag that named it; the positional target has
  // an empty flag, so `-m foo` and `foo` are different identities.
  ({List<({String flag, String value})> named, ({String flag, String value})? target, bool determined}) scan(
    int start, {
    required Set<String> valueFlags,
    Set<String> countFlags = const {},
    Set<String> targetFlags = const {},
    Set<String> wholeListFlags = const {},
    Set<String> boolFlags = const {},
  }) {
    final named = <({String flag, String value})>[];
    var i = start;
    while (i < args.length) {
      final arg = args[i];
      if (arg == '--') {
        return (
          named: named,
          target: i + 1 < args.length ? (flag: '', value: args[i + 1]) : null,
          determined: true,
        );
      }
      if (!arg.startsWith('-') || arg == '-') {
        return (named: named, target: (flag: '', value: arg), determined: true);
      }
      final eq = arg.indexOf('=');
      final flag = eq < 0 ? arg : arg.substring(0, eq);
      if (eq >= 0) {
        if (wholeListFlags.contains(flag)) {
          return (named: named, target: null, determined: false);
        }
        if (targetFlags.contains(flag)) {
          return (
            named: named,
            target: (flag: flag, value: arg.substring(eq + 1)),
            determined: true,
          );
        }
        if (countFlags.contains(flag)) {
          named.add((flag: flag, value: arg.substring(eq + 1)));
        }
        if (countFlags.contains(flag) ||
            valueFlags.contains(flag) ||
            boolFlags.contains(flag)) {
          i++;
          continue;
        }
        return (named: named, target: null, determined: false);
      }
      if (targetFlags.contains(flag) ||
          valueFlags.contains(flag) ||
          wholeListFlags.contains(flag)) {
        if (wholeListFlags.contains(flag)) {
          return (named: named, target: null, determined: false);
        }
        if (i + 1 >= args.length) {
          return (named: named, target: null, determined: true);
        }
        if (targetFlags.contains(flag)) {
          return (
            named: named,
            target: (flag: flag, value: args[i + 1]),
            determined: true,
          );
        }
        if (countFlags.contains(flag)) {
          named.add((flag: flag, value: args[i + 1]));
        }
        i += 2;
        continue;
      }
      // Attached short form, e.g. `-ppkg-a`, `-mmod`, `-Wignore`.
      if (!arg.startsWith('--') && arg.length > 2) {
        final short = arg.substring(0, 2);
        final operand = arg.substring(2);
        if (wholeListFlags.contains(short)) {
          return (named: named, target: null, determined: false);
        }
        if (targetFlags.contains(short)) {
          return (
            named: named,
            target: (flag: short, value: operand),
            determined: true,
          );
        }
        if (countFlags.contains(short)) {
          named.add((flag: short, value: operand));
        }
        if (valueFlags.contains(short) || countFlags.contains(short)) {
          i++;
          continue;
        }
      }
      if (boolFlags.contains(arg)) {
        i++;
        continue;
      }
      return (named: named, target: null, determined: false);
    }
    return (named: named, target: null, determined: true);
  }

  // The fail-closed identity for an undetermined program: the whole
  // argument list, verbatim, so any change to it drops the secrets.
  String wholeArgsIdentity() => 'argv\u0000${args.join('\u0000')}';

  String? identity(
    ({List<({String flag, String value})> named, ({String flag, String value})? target, bool determined}) result, {
    bool npmNames = false,
    String subcommand = '',
  }) {
    if (!result.determined) return wholeArgsIdentity();
    String part(String value) =>
        npmNames ? _npmPackageIdentity(value) ?? value : value;
    String namedPart(({String flag, String value}) named) =>
        '${named.flag}=${part(named.value)}';
    final target = result.target;
    final parts = [
      if (subcommand.isNotEmpty) subcommand,
      for (final named in result.named) namedPart(named),
      if (target != null)
        target.flag.isEmpty ? part(target.value) : namedPart(target),
    ];
    return parts.isEmpty ? wholeArgsIdentity() : parts.join('\u0000');
  }

  String? npmFamily(int start) => identity(
    scan(
      start,
      valueFlags: const {'-p', '--package'},
      countFlags: const {'-p', '--package'},
      boolFlags: const {'-y', '--yes', '-q', '--quiet'},
    ),
    npmNames: true,
    subcommand: args.sublist(0, start).join(' '),
  );

  String? uvFamily(int start) => identity(
    scan(
      start,
      valueFlags: const {
        '--from',
        '--with',
        '-w',
        '--spec',
        '--python',
        '-p',
        '--pip-args',
      },
      countFlags: const {'--from', '--with', '-w', '--spec'},
      boolFlags: const {'-q', '--quiet', '--no-progress', '--isolated'},
    ),
    subcommand: args.sublist(0, start).join(' '),
  );

  final isPython =
      executable == 'py' ||
      RegExp(r'^python\d*(\.\d+)*$').hasMatch(executable);
  // A launcher token later in the arguments starts a second program whose
  // target this table cannot see (`npx pkg node <script>`): the real
  // program is not certain, so the whole argument list is the identity.
  if (isPython || _launcherExecutables.contains(executable)) {
    for (final arg in args) {
      var token = arg.split(RegExp(r'[/\\]')).last.toLowerCase();
      token = _npmPackageIdentity(token)!;
      if (token.endsWith('.exe')) {
        token = token.substring(0, token.length - 4);
      }
      if (token == 'py' ||
          RegExp(r'^python\d*(\.\d+)*$').hasMatch(token) ||
          _launcherExecutables.contains(token) ||
          _programStartingExecutables.contains(token)) {
        return wholeArgsIdentity();
      }
    }
  }
  if (isPython) {
    return identity(
      scan(
        0,
        valueFlags: const {'-W', '-X'},
        targetFlags: const {'-m'},
        wholeListFlags: const {'-c'},
        boolFlags: const {
          '-u',
          '-i',
          '-B',
          '-s',
          '-E',
          '-S',
          '-v',
          '-q',
          '-O',
          '-OO',
          '--check-hash-based-pycs',
        },
      ),
    );
  }

  switch (executable) {
    case 'npx':
    case 'bunx':
      return npmFamily(0);
    case 'npm':
      return (args.first == 'exec' || args.first == 'x')
          ? npmFamily(1)
          : wholeArgsIdentity();
    case 'pnpm':
    case 'yarn':
      return (args.first == 'dlx' || args.first == 'exec')
          ? npmFamily(1)
          : wholeArgsIdentity();
    case 'uvx':
      return uvFamily(0);
    case 'uv':
      return (args.length > 1 && args[0] == 'tool' && args[1] == 'run')
          ? uvFamily(2)
          : wholeArgsIdentity();
    case 'pipx':
      return args.first == 'run' ? uvFamily(1) : wholeArgsIdentity();
    case 'node':
      return identity(
        scan(
          0,
          valueFlags: const {
            '-r',
            '--require',
            '--import',
            '--env-file',
            '--input-type',
          },
          countFlags: const {'-r', '--require', '--import'},
          wholeListFlags: const {'-e', '--eval', '-p', '--print'},
        ),
      );
    case 'deno':
      if (args.first == 'eval') {
        return wholeArgsIdentity();
      }
      return args.first == 'run'
          ? identity(
              scan(
                1,
                valueFlags: const {
                  '--config',
                  '--import-map',
                  '--lock',
                  '--cert',
                  '--location',
                  '--seed',
                  '--v8-flags',
                },
                boolFlags: const {
                  '-A',
                  '--allow-all',
                  '-q',
                  '--quiet',
                  '--no-config',
                  '--frozen',
                },
              ),
              subcommand: 'run',
            )
          : wholeArgsIdentity();
    case 'bun':
      final start = args.first == '--bun' && args.length > 1 && args[1] == 'run'
          ? 2
          : args.first == 'run'
          ? 1
          : 0;
      return identity(
        scan(
          start,
          valueFlags: const {
            '--env-file',
            '--preload',
            '--tsconfig-override',
            '--config',
          },
          countFlags: const {'--preload'},
          wholeListFlags: const {'-e', '--eval'},
          boolFlags: const {'--bun', '--smol', '--watch', '-w', '--hot'},
        ),
        subcommand: args.sublist(0, start).join(' '),
      );
    default:
      return _programStartingExecutables.contains(executable)
          ? wholeArgsIdentity()
          : null;
  }
}

/// The redacted placeholder a stored secret argument keeps in its place.
const String mcpSecretArgumentPlaceholder = '<secret>';

/// Bounded code a refusal to bind an unmatched placeholder carries to the
/// client, where it maps to localized copy instead of the raw message.
const String mcpSecretArgumentRequiredCode = 'secret_argument_required';

/// A draft holds `<secret>` where no stored secret binds to it. The message
/// names a flag only in its known form without an `=` value, otherwise the
/// argument index; a value is never echoed.
final class McpSecretArgumentRequiredException extends FormatException {
  const McpSecretArgumentRequiredException(super.message);
}

/// Executables that only start another program; never parsed for a target.
const _programStartingExecutables = {
  'docker',
  'podman',
  'sh',
  'bash',
  'zsh',
  'env',
  'cmd',
  'powershell',
  'pwsh',
};

/// Launchers whose executed target the scan below can name.
const _launcherExecutables = {
  'npx',
  'npm',
  'pnpm',
  'yarn',
  'bunx',
  'bun',
  'uvx',
  'uv',
  'pipx',
  'node',
  'deno',
};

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

Never _requireSecretArgument(String label) {
  throw McpSecretArgumentRequiredException(
    'A secret value for $label is required; enter it again.',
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
