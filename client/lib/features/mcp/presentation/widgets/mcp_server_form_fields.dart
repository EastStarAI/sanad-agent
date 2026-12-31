import 'package:flutter/material.dart';

import 'package:sanad_client/features/mcp/domain/models/mcp_server_config.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_failure_copy.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';

/// Which kind of MCP server the draft form describes.
enum McpServerFormType { remote, stdio }

/// Renders the typed draft fields of an MCP server form.
///
/// `AddMcpServerScreen` owns every controller, list, and flag of the draft;
/// this widget only renders them and reports intent through typed callbacks.
class McpServerFormFields extends StatelessWidget {
  const McpServerFormFields({
    super.key,
    required this.name,
    required this.description,
    required this.url,
    required this.command,
    required this.bearer,
    required this.oauthClientId,
    required this.oauthClientSecret,
    required this.args,
    required this.env,
    required this.headers,
    required this.serverType,
    required this.authType,
    required this.transport,
    required this.isEditing,
    required this.bearerConfigured,
    required this.oauthConfigured,
    required this.removeBearer,
    required this.obscureBearer,
    required this.obscureOAuthSecret,
    required this.onServerTypeChanged,
    required this.onTransportChanged,
    required this.onAuthTypeChanged,
    required this.onRemoveBearer,
    required this.onToggleObscureBearer,
    required this.onToggleObscureOAuthSecret,
    required this.onPasteArguments,
    required this.onAddArgument,
    required this.onRemoveArgument,
    required this.onAddEnvRow,
    required this.onAddHeaderRow,
    required this.onRowSecretToggled,
    required this.onRowRemoved,
    required this.onFieldChanged,
  });

  final TextEditingController name;
  final TextEditingController description;
  final TextEditingController url;
  final TextEditingController command;
  final TextEditingController bearer;
  final TextEditingController oauthClientId;
  final TextEditingController oauthClientSecret;
  final List<TextEditingController> args;
  final List<McpKeyValueRowState> env;
  final List<McpKeyValueRowState> headers;
  final McpServerFormType serverType;
  final McpAuthType authType;
  final McpTransportType transport;
  final bool isEditing;
  final bool bearerConfigured;
  final bool oauthConfigured;
  final bool removeBearer;
  final bool obscureBearer;
  final bool obscureOAuthSecret;
  final ValueChanged<McpServerFormType> onServerTypeChanged;
  final ValueChanged<McpTransportType> onTransportChanged;
  final ValueChanged<McpAuthType> onAuthTypeChanged;
  final VoidCallback onRemoveBearer;
  final VoidCallback onToggleObscureBearer;
  final VoidCallback onToggleObscureOAuthSecret;
  final VoidCallback onPasteArguments;
  final VoidCallback onAddArgument;
  final ValueChanged<int> onRemoveArgument;
  final VoidCallback onAddEnvRow;
  final VoidCallback onAddHeaderRow;
  final ValueChanged<McpKeyValueRowState> onRowSecretToggled;
  final ValueChanged<McpKeyValueRowState> onRowRemoved;
  final VoidCallback onFieldChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SegmentedButton<McpServerFormType>(
          key: Key('mcp_form_segment_btn'),
          segments: [
            ButtonSegment(
              value: McpServerFormType.remote,
              label: Text(AppLocalizations.of(context)!.mcpRemoteServer),
              icon: Icon(Icons.cloud_outlined),
            ),
            ButtonSegment(
              value: McpServerFormType.stdio,
              label: Text(AppLocalizations.of(context)!.mcpLocalCommand),
              icon: Icon(Icons.terminal),
            ),
          ],
          selected: {serverType},
          onSelectionChanged: (value) => onServerTypeChanged(value.first),
        ),
        const SizedBox(height: 24),
        Text(
          AppLocalizations.of(context)!.mcpServerDetails,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 4),
        Text(
          isEditing
              ? AppLocalizations.of(context)!.mcpServerIdentity
              : AppLocalizations.of(context)!.mcpServerIdentityHint,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        _field(
          context,
          name,
          AppLocalizations.of(context)!.mcpServerName,
          key: const Key('mcp_form_name_input'),
          hint: AppLocalizations.of(context)!.mcpNameHint,
          prefixIcon: const Icon(Icons.badge_outlined),
          enabled: !isEditing,
          required: true,
        ),
        const SizedBox(height: 12),
        _field(
          context,
          description,
          AppLocalizations.of(context)!.mcpServerDescription,
          key: const Key('mcp_form_description_input'),
          hint: AppLocalizations.of(context)!.mcpServerDescriptionHint,
          prefixIcon: const Icon(Icons.description_outlined),
          maxLines: 2,
        ),
        const SizedBox(height: 24),
        if (serverType == McpServerFormType.remote) ..._remoteFields(context),
        if (serverType == McpServerFormType.stdio) ..._stdioFields(context),
      ],
    );
  }

  List<Widget> _remoteFields(BuildContext context) => [
    Text(
      AppLocalizations.of(context)!.mcpConnection,
      style: Theme.of(context).textTheme.titleMedium,
    ),
    const SizedBox(height: 4),
    Text(
      AppLocalizations.of(context)!.mcpRemoteServerHint,
      style: Theme.of(context).textTheme.bodySmall,
    ),
    const SizedBox(height: 12),
    _field(
      context,
      url,
      AppLocalizations.of(context)!.mcpServerUrl,
      key: const Key('mcp_form_url_input'),
      hint: 'https://example.com/mcp',
      prefixIcon: const Icon(Icons.link),
      textDirection: TextDirection.ltr,
      required: true,
      validator: (value) {
        final uri = Uri.tryParse(value?.trim() ?? '');
        return uri != null && (uri.scheme == 'http' || uri.scheme == 'https')
            ? null
            : AppLocalizations.of(context)!.mcpUrlHint;
      },
    ),
    const SizedBox(height: 12),
    DropdownButtonFormField<McpTransportType>(
      initialValue: transport,
      decoration: InputDecoration(
        labelText: AppLocalizations.of(context)!.mcpTransport,
        border: const OutlineInputBorder(),
        prefixIcon: const Icon(Icons.swap_calls_outlined),
      ),
      items: const [
        McpTransportType.auto,
        McpTransportType.streamableHttp,
        McpTransportType.sse,
      ]
          .map(
            (value) => DropdownMenuItem(
              value: value,
                  child: Text(
                    AppLocalizations.of(context)!.mcpTransportLabel(value),
                  ),
            ),
          )
          .toList(growable: false),
      onChanged: (value) => onTransportChanged(value ?? McpTransportType.auto),
    ),
    const SizedBox(height: 24),
    Text(
      AppLocalizations.of(context)!.mcpCredentials,
      style: Theme.of(context).textTheme.titleMedium,
    ),
    const SizedBox(height: 4),
    Text(
      AppLocalizations.of(context)!.mcpSelectCredentials,
      style: Theme.of(context).textTheme.bodySmall,
    ),
    const SizedBox(height: 12),
    DropdownButtonFormField<McpAuthType>(
          key: const Key('mcp_form_auth_type_dropdown'),
      initialValue: authType,
      decoration: InputDecoration(
        labelText: AppLocalizations.of(context)!.mcpAuthentication,
        border: const OutlineInputBorder(),
        prefixIcon: const Icon(Icons.security_outlined),
      ),
      items: McpAuthType.values
          .map(
            (value) => DropdownMenuItem(
                  key: Key('mcp_form_auth_type_${value.name}'),
              value: value,
                  child: Text(
                    AppLocalizations.of(context)!.mcpAuthTypeLabel(value),
                  ),
            ),
          )
          .toList(),
      onChanged: (value) => onAuthTypeChanged(value ?? McpAuthType.none),
    ),
    if (authType == McpAuthType.bearer) ...[
      const SizedBox(height: 12),
      if (bearerConfigured && !removeBearer)
        _configuredSecret(
          context,
          AppLocalizations.of(context)!.mcpBearerToken,
          onRemove: onRemoveBearer,
        ),
      _field(
        context,
        bearer,
        bearerConfigured
            ? AppLocalizations.of(context)!.mcpReplaceBearerToken
            : AppLocalizations.of(context)!.mcpBearerToken,
        key: const Key('mcp_form_bearer_token_input'),
        hint: AppLocalizations.of(context)!.mcpEnterTokenString,
        prefixIcon: const Icon(Icons.vpn_key_outlined),
        obscure: obscureBearer,
        isObscured: obscureBearer,
        onToggleObscure: onToggleObscureBearer,
      ),
    ],
    if (authType == McpAuthType.oauth) ...[
      const SizedBox(height: 12),
      _field(
        context,
        oauthClientId,
        AppLocalizations.of(context)!.mcpOAuthClientId,
            key: const Key('mcp_form_oauth_client_id_input'),
        hint: AppLocalizations.of(context)!.mcpClientIdHint,
        prefixIcon: const Icon(Icons.badge_outlined),
      ),
      const SizedBox(height: 12),
      if (oauthConfigured)
        _configuredSecret(
          context,
          AppLocalizations.of(context)!.mcpOAuthCredentials,
          onRemove: () {},
        ),
      _field(
        context,
        oauthClientSecret,
        AppLocalizations.of(context)!.mcpReplaceClientSecret,
            key: const Key('mcp_form_oauth_client_secret_input'),
        hint: AppLocalizations.of(context)!.mcpEnterClientSecret,
        prefixIcon: const Icon(Icons.vpn_key_outlined),
        obscure: obscureOAuthSecret,
        isObscured: obscureOAuthSecret,
        onToggleObscure: onToggleObscureOAuthSecret,
      ),
    ],
    if (authType == McpAuthType.customHeaders) ...[
      const SizedBox(height: 24),
      Text(
        AppLocalizations.of(context)!.mcpHeaders,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 8),
      ..._rows(headers),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: onAddHeaderRow,
          icon: const Icon(Icons.add),
          label: Text(AppLocalizations.of(context)!.mcpAddHeader),
        ),
      ),
    ],
  ];

  List<Widget> _stdioFields(BuildContext context) => [
    Text(
      AppLocalizations.of(context)!.mcpLocalCommand,
      style: Theme.of(context).textTheme.titleMedium,
    ),
    const SizedBox(height: 4),
    Text(
      AppLocalizations.of(context)!.mcpCommandHint,
      style: Theme.of(context).textTheme.bodySmall,
    ),
    const SizedBox(height: 12),
    _field(
      context,
      command,
      AppLocalizations.of(context)!.mcpCommand,
      key: const Key('mcp_form_command_input'),
      hint: AppLocalizations.of(context)!.mcpBinaryHint,
      prefixIcon: const Icon(Icons.terminal_outlined),
      textDirection: TextDirection.ltr,
      required: true,
    ),
    const SizedBox(height: 24),
    Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                AppLocalizations.of(context)!.mcpArguments,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 4),
              Text(
                AppLocalizations.of(context)!.mcpCmdArgsHint,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        TextButton.icon(
          onPressed: onPasteArguments,
          icon: const Icon(Icons.content_paste, size: 16),
          label: Text(AppLocalizations.of(context)!.mcpPaste),
        ),
      ],
    ),
    const SizedBox(height: 12),
    ...args.asMap().entries.map(
      (entry) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          children: [
            Expanded(
              child: _field(
                context,
                entry.value,
                AppLocalizations.of(context)!.mcpArgumentNumber(entry.key + 1),
                hint: AppLocalizations.of(context)!.mcpArgsHint,
                prefixIcon: const Icon(Icons.code_outlined),
                textDirection: TextDirection.ltr,
                isDense: true,
              ),
            ),
            const SizedBox(width: 4),
            IconButton(
              tooltip: AppLocalizations.of(context)!.mcpRemoveArgument,
              onPressed: () => onRemoveArgument(entry.key),
              icon: const Icon(Icons.remove_circle_outline),
            ),
          ],
        ),
      ),
    ),
    Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: onAddArgument,
        icon: const Icon(Icons.add),
        label: Text(AppLocalizations.of(context)!.mcpAddArgument),
      ),
    ),
    const SizedBox(height: 24),
    Text(
      AppLocalizations.of(context)!.mcpEnvVariables,
      style: Theme.of(context).textTheme.titleMedium,
    ),
    const SizedBox(height: 4),
    Text(
      AppLocalizations.of(context)!.mcpEnvHint,
      style: Theme.of(context).textTheme.bodySmall,
    ),
    const SizedBox(height: 12),
    ..._rows(env),
    Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: onAddEnvRow,
        icon: const Icon(Icons.add),
        label: Text(AppLocalizations.of(context)!.mcpAddVariable),
      ),
    ),
  ];

  List<Widget> _rows(List<McpKeyValueRowState> rows) => rows
      .where((row) => !row.removed)
      .map(
        (row) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final fields = [
                Expanded(
                  child: _field(
                    context,
                    row.key,
                    AppLocalizations.of(context)!.mcpKeyLabel,
                    hint: 'KEY_NAME',
                    prefixIcon: const Icon(Icons.label_outline, size: 18),
                    textDirection: TextDirection.ltr,
                    isDense: true,
                    required: row.value.text.isNotEmpty || row.configured,
                  ),
                ),
                const SizedBox(width: 8, height: 8),
                Expanded(
                  child: _field(
                    context,
                    row.value,
                    row.configured
                        ? AppLocalizations.of(context)!.mcpConfiguredEnterReplacement
                        : AppLocalizations.of(context)!.mcpValueLabel,
                    hint: AppLocalizations.of(context)!.mcpValueHint,
                    prefixIcon: Icon(
                      row.secret ? Icons.lock_outline : Icons.text_fields_outlined,
                      size: 18,
                    ),
                    textDirection: TextDirection.ltr,
                    isDense: true,
                    obscure: row.secret,
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: row.secret
                      ? AppLocalizations.of(context)!.mcpSecretValue
                      : AppLocalizations.of(context)!.mcpVisibleValue,
                  onPressed: () => onRowSecretToggled(row),
                  icon: Icon(
                    row.secret ? Icons.lock_outline : Icons.lock_open_outlined,
                  ),
                ),
                IconButton(
                  tooltip: AppLocalizations.of(context)!.mcpRemoveRow,
                  onPressed: () => onRowRemoved(row),
                  icon: const Icon(Icons.delete_outline),
                ),
              ];
              return constraints.maxWidth < 560
                  ? Column(
                      children: [
                        Row(children: [fields[0]]),
                        const SizedBox(height: 8),
                        Row(children: fields.sublist(2)),
                      ],
                    )
                  : Row(children: fields);
            },
          ),
        ),
      )
      .toList(growable: false);

  Widget _configuredSecret(
    BuildContext context,
    String label, {
    required VoidCallback onRemove,
  }) =>
      Container(
    margin: const EdgeInsets.only(bottom: 12),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.25),
          ),
      color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.25),
    ),
    child: ListTile(
      dense: true,
          leading: const Icon(
            Icons.check_circle_outline,
            color: Colors.green,
            size: 20,
          ),
      title: Text(
        AppLocalizations.of(context)!.mcpSecretConfigured(label),
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
      ),
      trailing: TextButton(
        onPressed: onRemove,
        child: Text(AppLocalizations.of(context)!.mcpRemove),
      ),
    ),
  );

  Widget _field(
    BuildContext context,
    TextEditingController controller,
    String label, {
    Key? key,
    String? hint,
    bool required = false,
    bool obscure = false,
    bool? isObscured,
    VoidCallback? onToggleObscure,
    bool enabled = true,
    bool isDense = false,
    int maxLines = 1,
    Widget? prefixIcon,
    Widget? suffixIcon,
    TextDirection? textDirection,
    String? Function(String?)? validator,
  }) => TextFormField(
    cursorOpacityAnimates: ActivityAnimationPolicy.allowCaretOpacityAnimation,

    key: key,
    controller: controller,
    enabled: enabled,
    obscureText: obscure,
    textDirection: textDirection,
    maxLines: obscure ? 1 : maxLines,
    decoration: InputDecoration(
      labelText: label,
      hintText: hint,
      isDense: isDense,
      border: const OutlineInputBorder(),
      prefixIcon: prefixIcon,
      suffixIcon: onToggleObscure != null
          ? IconButton(
              onPressed: onToggleObscure,
              icon: Icon(
                (isObscured ?? true) ? Icons.visibility_outlined : Icons.visibility_off_outlined,
              ),
            )
          : suffixIcon,
    ),
    validator:
        validator ??
        (required
            ? (value) => value?.trim().isEmpty == true
                  ? AppLocalizations.of(context)!.mcpFieldRequired(label)
                  : null
            : null),
    onChanged: (_) => onFieldChanged(),
  );
}

/// Mutable row state for one key/value pair of an MCP server draft.
class McpKeyValueRowState {
  McpKeyValueRowState({
    String key = '',
    String value = '',
    this.secret = false,
    this.configured = false,
  })  : key = TextEditingController(text: key),
      value = TextEditingController(text: value);

  final TextEditingController key;
  final TextEditingController value;
  bool secret;
  bool configured;

  /// The stored secret was emptied for a changed program: deleting this
  /// row still submits its removal even though it no longer reads as
  /// configured.
  bool clearedStoredSecret = false;
  bool removed = false;

  void dispose() {
    value.clear();
    key.dispose();
    value.dispose();
  }
}

/// The plain (non-secret) values of [rows], keyed as typed.
Map<String, String> mcpPlainRowValues(List<McpKeyValueRowState> rows) => {
  for (final row in rows)
    if (!row.removed && !row.secret && row.key.text.trim().isNotEmpty)
      row.key.text.trim(): row.value.text,
};

/// The entered secret values of [rows], keyed as typed. A configured row
/// with no replacement text contributes nothing.
Map<String, String> mcpSecretRowValues(List<McpKeyValueRowState> rows) => {
  for (final row in rows)
    if (!row.removed &&
        row.secret &&
        row.key.text.trim().isNotEmpty &&
        row.value.text.isNotEmpty)
      row.key.text.trim(): row.value.text,
};

/// The secret mutations one form draft submits: entered replacements,
/// explicit removals of configured rows, and the bearer/OAuth secrets.
Map<String, dynamic> mcpSecretMutations({
  required McpAuthType authType,
  required TextEditingController bearer,
  required bool removeBearer,
  required List<McpKeyValueRowState> env,
  required List<McpKeyValueRowState> headers,
  required TextEditingController oauthClientSecret,
}) {
  final secretEnv = mcpSecretRowValues(env);
  final secretHeaders = mcpSecretRowValues(headers);
  return {
    if (authType == McpAuthType.bearer && bearer.text.isNotEmpty)
      'bearer_token': bearer.text,
    if (removeBearer) 'remove_bearer': true,
    if (secretEnv.isNotEmpty) 'secret_env': secretEnv,
    if (secretHeaders.isNotEmpty) 'secret_headers': secretHeaders,
    if (env.any((row) => row.removed && (row.configured || row.clearedStoredSecret)))
      'remove_secret_env': [
        for (final row in env)
          if (row.removed && (row.configured || row.clearedStoredSecret))
            row.key.text.trim(),
      ],
    if (headers.any((row) => row.removed && row.configured))
      'remove_secret_headers': [
        for (final row in headers)
          if (row.removed && row.configured) row.key.text.trim(),
      ],
    if (authType == McpAuthType.oauth && oauthClientSecret.text.isNotEmpty)
      'oauth': {'client_secret': oauthClientSecret.text},
  };
}

/// Empties every stored-secret marker of the local command: configured
/// environment rows stop reading as configured (remembering the stored
/// secret so deleting the row still removes it) and `<secret>` argument
/// placeholders clear (an inline `--flag=<secret>` keeps its flag), so a
/// changed program asks for each value again instead of carrying the old
/// secret to the new program. Remote header rows are not a local
/// program's secrets and keep their marks.
void clearStoredSecretsForNewProgram({
  required List<McpKeyValueRowState> env,
  required List<TextEditingController> args,
}) {
  for (final row in env) {
    if (row.configured) {
      row.configured = false;
      row.clearedStoredSecret = true;
    }
  }
  for (final arg in args) {
    final value = arg.text.trim();
    if (value == '<secret>') {
      arg.text = '';
    } else if (value.endsWith('=<secret>')) {
      arg.text = value.substring(0, value.length - '<secret>'.length);
    }
  }
}

/// Splits pasted [text] into argument slots on whitespace, keeping
/// single- or double-quoted spans together and stripping their quotes.
List<String> parseMcpPastedArguments(String text) => RegExp(
  r'''(?:[^\s"']+|"[^"]*"|'[^']*')+''',
).allMatches(text).map(
  (match) => match.group(0)!.replaceAll(RegExp(r'''^["']|["']$'''), ''),
).toList(growable: false);

/// Applies one program-change transition to the stored-secret marks and
/// returns the new cleared state: clears when [programChanged] newly
/// holds, restores when it newly stops holding, and otherwise leaves
/// every mark untouched.
bool refreshStoredSecretMarks({
  required bool programChanged,
  required bool cleared,
  required List<McpKeyValueRowState> env,
  required List<TextEditingController> args,
  required List<String> initialArgs,
}) {
  if (programChanged == cleared) return cleared;
  if (programChanged) {
    clearStoredSecretsForNewProgram(env: env, args: args);
  } else {
    restoreStoredSecretMarks(env: env, args: args, initialArgs: initialArgs);
  }
  return programChanged;
}

/// Restores the stored-secret marks [clearStoredSecretsForNewProgram]
/// emptied, for the fields still empty: a program typed and put back is
/// the saved program again, so its secrets are configured as before.
void restoreStoredSecretMarks({
  required List<McpKeyValueRowState> env,
  required List<TextEditingController> args,
  required List<String> initialArgs,
}) {
  for (final row in env) {
    if (row.clearedStoredSecret && !row.removed && row.value.text.isEmpty) {
      row.configured = true;
      row.clearedStoredSecret = false;
    }
  }
  for (var i = 0; i < args.length && i < initialArgs.length; i++) {
    final original = initialArgs[i];
    final current = args[i].text.trim();
    if (original == '<secret>' && current.isEmpty) {
      args[i].text = original;
    } else if (original.endsWith('=<secret>') &&
        current ==
            original.substring(0, original.length - '<secret>'.length)) {
      args[i].text = original;
    }
  }
}

/// The draft's argument slots as typed: interior empty slots keep their
/// position (a cleared secret value stays where it was, so the following
/// argument never shifts into its place); trailing empty rows drop, as
/// they only await typing.
List<String> mcpDraftArgs(List<TextEditingController> args) {
  final values = args.map((arg) => arg.text.trim()).toList(growable: true);
  while (values.isNotEmpty && values.last.isEmpty) {
    values.removeLast();
  }
  return values;
}

/// Whether [command] launches its program from the argument list, the
/// same launcher and interpreter set the agent treats as program
/// identity: for these, an argument edit is a program change.
bool mcpCommandIsLauncher(String command) {
  var executable = command.trim().split(RegExp(r'[/\\]')).last.toLowerCase();
  if (executable.endsWith('.exe')) {
    executable = executable.substring(0, executable.length - 4);
  }
  return _mcpLauncherExecutables.contains(executable) ||
      RegExp(r'^python\d*(\.\d+)*$').hasMatch(executable);
}

const _mcpLauncherExecutables = {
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

/// Whether the draft runs another program than [initial]: a different
/// command, or — for a launcher — a different argument list. Cleared
/// secret slots compare equal to their saved placeholders, so putting
/// the program back reads as the saved program again.
bool mcpProgramChanged({
  required String command,
  required List<TextEditingController> args,
  required McpServerConfig initial,
}) {
  if (command.trim() != (initial.command ?? '').trim()) return true;
  if (!mcpCommandIsLauncher(command)) return false;
  List<String> normalized(Iterable<String> values) {
    final result = values
        .map(
          (value) => value == '<secret>'
              ? ''
              : value.endsWith('=<secret>')
              ? value.substring(0, value.length - '<secret>'.length)
              : value,
        )
        .toList(growable: true);
    while (result.isNotEmpty && result.last.isEmpty) {
      result.removeLast();
    }
    return result;
  }

  final current = normalized(args.map((arg) => arg.text.trim()));
  final expected = normalized(initial.args);
  if (current.length != expected.length) return true;
  for (var i = 0; i < current.length; i++) {
    if (current[i] != expected[i]) return true;
  }
  return false;
}
