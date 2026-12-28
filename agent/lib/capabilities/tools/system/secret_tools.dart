import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/runtime/interactive_user_input.dart';
import 'package:sanad_agent/capabilities/runtime/workspace_path_resolver.dart';
import 'package:sanad_agent/capabilities/runtime/workspace_tools/sanad_owned_paths.dart';
import 'package:sanad_agent/capabilities/secrets/secret_acquisition.dart';
import 'package:sanad_agent/capabilities/secrets/user_secret_catalog.dart';
import 'package:sanad_agent/capabilities/secrets/user_secret_vault.dart';
import 'package:sanad_agent/capabilities/tools/background_call_arguments.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/runtime/spec_backed_tool.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';

const _systemSource = {'type': 'builtin_local', 'id': 'sanad-agent.system'};

bool _isOwner(ToolContext? context) => CommandAuthority.fromStamped(
  context?.metadata[CommandAuthority.payloadKey],
).isOwner;

ToolExecutionResult _ownerRequired() => ToolExecutionResult.text(
  jsonEncode({
    'status': 'refused',
    'message':
        'User secrets are available only on a turn from the device '
        'owner.',
  }),
  isError: true,
  errorCode: ToolResultErrorCode.permissionDenied,
);

/// One model-facing tool for the owner's stored secrets (Task 947).
///
/// `list` returns names only. `request` asks the user for secrets through the
/// Sanad Client form; its pending request keeps the Plan 84
/// `system_request_secret` tool name so existing Clients and checkpoints keep
/// working. `save` stores a secret from a file and deletes that file only when
/// it is inside the system temporary folder. `delete` removes names the user
/// approves. No path returns a value: results, the permission card, checkpoints
/// of the form, logs and errors carry names and outcomes only.
class SystemSecretsTool extends SpecBackedTool {
  SystemSecretsTool({
    required InteractiveUserInput userInput,
    required PermissionManager permissionManager,
    UserSecretVault? userSecrets,
    String? workspacePath,
    WorkspacePathResolver pathResolver = const WorkspacePathResolver(),
  }) : _userInput = userInput,
       _permissionManager = permissionManager,
       _userSecrets = userSecrets ?? UserSecretVault(),
       _workspacePath = workspacePath,
       _pathResolver = pathResolver;

  final InteractiveUserInput _userInput;
  final PermissionManager _permissionManager;
  final UserSecretVault _userSecrets;
  final String? _workspacePath;
  final WorkspacePathResolver _pathResolver;

  static const maxReasonLength = 500;
  static const maxNames = 16;

  /// One stored value in UTF-8 can take at most four bytes per code unit,
  /// plus one trailing line break.
  static const int _maxValueFileBytes = UserSecretVault.maxValueLength * 4 + 2;

  /// A secret form can outlive its turn: it continues in the background while
  /// the user fills the form. `save`, `delete` and `list` never move.
  @override
  bool get backgroundCapable => true;

  @override
  bool backgroundCapableFor(Map<String, dynamic> arguments) =>
      arguments['action'] == SecretToolNames.actionRequest;

  /// Only `list` reads and may safely run again after a crash.
  @override
  bool restartReplaySafeFor(Map<String, dynamic> arguments) =>
      arguments['action'] == SecretToolNames.actionList;

  @override
  BackgroundWording get backgroundWording =>
      BackgroundCallArguments.secretFormWording;

  @override
  LocalToolSpec get toolSpec => const LocalToolSpec(
    name: SecretToolNames.tool,
    displayName: 'Secrets',
    description:
        'Manage user secrets in the vault. list returns names. request asks the '
        'user to type secrets in a secure form; use it instead of writing it '
        'into a command when the user has the value or typed it in the '
        'conversation. delete removes approved names. save uses name and '
        'value_file: write the value alone into a temporary file with a '
        'command that does not print it (from the clipboard or another file, '
        'move it there the same way); the tool deletes that file. Never print '
        'a value. Background: request only.',
    inputSchema: {
      'type': 'object',
      'properties': {
        'action': {
          'type': 'string',
          'enum': ['list', 'request', 'save', 'delete'],
        },
        'reason': {'type': 'string', 'description': 'request: why needed.'},
        'fields': {
          'type': 'array',
          'minItems': 1,
          'maxItems': SecretRequestField.maxFields,
          'items': {
            'type': 'object',
            'properties': {
              'name': {
                'type': 'string',
                'description': 'Environment variable name.',
              },
              'label': {'type': 'string', 'description': 'Shown in the form.'},
              'description': {
                'type': 'string',
                'description': 'Where to find it.',
              },
              'masked': {
                'type': 'boolean',
                'description': 'Hide input (default true).',
              },
              'required': {
                'type': 'boolean',
                'description': 'Required (default true).',
              },
            },
            'required': ['name', 'label'],
            'additionalProperties': false,
          },
        },
        'name': {'type': 'string'},
        'value_file': {'type': 'string'},
        'names': {
          'type': 'array',
          'minItems': 1,
          'maxItems': maxNames,
          'items': {'type': 'string'},
        },
      },
      'required': ['action'],
      'additionalProperties': false,
    },
    source: _systemSource,
    category: 'system',
    workspaceRequired: false,
    approval: {
      'mode': 'default',
      'sensitive': true,
      'scope': 'once',
      'permission_class': 'secret_management',
    },
    execution: {'target': 'local_runtime', 'timeout_ms': 60000},
    serverName: 'system',
  );

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async {
    if (!_isOwner(context)) return _ownerRequired();
    final action = args['action'];
    if (action is! String || !SecretToolNames.actions.contains(action)) {
      throw const FormatException(
        'action must be one of: list, request, save, delete.',
      );
    }
    return switch (action) {
      SecretToolNames.actionList => _list(),
      SecretToolNames.actionRequest => _request(args, context),
      SecretToolNames.actionSave =>
        context == null ? _ownerRequired() : _save(args, context),
      _ => context == null ? _ownerRequired() : _delete(args, context),
    };
  }

  Future<ToolExecutionResult> _list() async {
    final names = _userSecrets.names();
    return ToolExecutionResult.text(
      jsonEncode({'secrets': names, 'count': names.length}),
    );
  }

  Future<ToolExecutionResult> _request(
    Map<String, dynamic> args,
    ToolContext? context,
  ) async {
    final fields = SecretRequestField.parseAll(args['fields']);
    final reason = args['reason'];
    if (reason is! String ||
        reason.trim().isEmpty ||
        reason.length > maxReasonLength) {
      throw const FormatException(
        'reason must be text of at most $maxReasonLength characters.',
      );
    }
    if (!_userSecrets.available) {
      final failed = SecretAcquisition.resultFor(const {
        SecretAcquisition.outcomeKey: 'failed',
      });
      return ToolExecutionResult.text(
        failed.text,
        isError: true,
        errorCode: ToolResultErrorCode.executionFailed,
      );
    }
    final stored = _userSecrets.names().toSet();
    // The pending form keeps the Plan 84 tool name so existing Clients, an
    // older phone app and checkpoints saved before this tool keep working.
    final decision = await _userInput.request(
      toolName: SecretToolNames.request,
      checkpointPrefix: 'secret',
      context: context,
      args: args,
      fields: {
        'reason': reason.trim(),
        'fields': [for (final field in fields) field.toJson()],
        'replaces': [
          for (final field in fields)
            if (stored.contains(field.name)) field.name,
        ],
      },
    );
    // Only the bridge-sanitized shape counts; any other decision (for
    // example a terminal handler's plain allow) stored nothing.
    final result = SecretAcquisition.resultFor(decision, arguments: args);
    return ToolExecutionResult.text(
      result.text,
      isError: result.isError,
      errorCode: result.isError ? ToolResultErrorCode.executionFailed : null,
    );
  }

  Future<ToolExecutionResult> _save(
    Map<String, dynamic> args,
    ToolContext context,
  ) async {
    final name = args['name'];
    if (name is! String || UserSecretVault.nameRejection(name) != null) {
      throw const FormatException('name must be a valid secret name.');
    }
    final rawFile = args['value_file'];
    if (args.containsKey('value')) {
      throw const FormatException(
        'save takes value_file only; an inline value is not accepted. Write '
        'the value alone into a temporary file and call save again.',
      );
    }
    if (rawFile == null) {
      throw const FormatException(
        'save needs value_file. If this call was restored while waiting for '
        'approval, call save again.',
      );
    }
    final filePath = await _resolveValueFile(_requirePathText(rawFile));
    if (!_userSecrets.available) {
      return _failed('The Agent credential vault is not available.');
    }
    final replaced = _userSecrets.names().contains(name);
    final displayArguments = <String, dynamic>{
      'name': name,
      'value_file': filePath,
      'replaces': ?(replaced ? [name] : null),
    };
    // The key names the action, the secret, and its file source; never a
    // value, so one grant covers only that save.
    final approvalKey =
        '${SecretToolNames.tool}::${SecretToolNames.actionSave}'
        '::name=$name::file=$filePath';
    await _permissionManager.ensureAuthorized(
      tool: _approvalSpec('Save Secret'),
      arguments: {
        'action': SecretToolNames.actionSave,
        'name': name,
        'replaces': [if (replaced) name],
      },
      context: context,
      approvalKeyOverride: approvalKey,
      permissionDisplayArguments: displayArguments,
    );
    final currentPath = await _resolveValueFile(_requirePathText(rawFile));
    if (!p.equals(currentPath, filePath)) {
      throw const FormatException(
        'value_file changed after approval and no longer resolves to the '
        'approved path.',
      );
    }
    final value = await _readValueFile(currentPath, name);
    try {
      await _userSecrets.store({name: value});
    } catch (error) {
      return _failed('The Agent vault could not store the secret.');
    }
    final deletion = await _deleteIfTemporary(filePath);
    return ToolExecutionResult.text(
      jsonEncode({
        'status': 'saved',
        'name': name,
        'replaced': replaced,
        'file_deleted': deletion.deleted,
        if (deletion.remains)
          'message': 'The secret was saved, but the temporary file remains.',
      }),
    );
  }

  Future<ToolExecutionResult> _delete(
    Map<String, dynamic> args,
    ToolContext context,
  ) async {
    final raw = args['names'];
    if (raw is! List ||
        raw.isEmpty ||
        raw.length > maxNames ||
        raw.any(
          (name) =>
              name is! String || UserSecretVault.nameRejection(name) != null,
        )) {
      throw const FormatException(
        'names must list between 1 and $maxNames valid secret names.',
      );
    }
    final names = (raw.cast<String>().toSet().toList()..sort());
    // One grant is for this exact set only: it never covers another name or
    // the save of a name it deletes.
    final approvalKey =
        '${SecretToolNames.tool}::${SecretToolNames.actionDelete}'
        '::names=${names.join(',')}';
    await _permissionManager.ensureAuthorized(
      tool: _approvalSpec('Delete Secret'),
      arguments: {'action': SecretToolNames.actionDelete, 'names': names},
      context: context,
      approvalKeyOverride: approvalKey,
      permissionDisplayArguments: {'names': names},
    );
    final List<String> deleted;
    try {
      deleted = await _userSecrets.remove(names);
    } catch (error) {
      return _failed('The Agent vault could not delete the secrets.');
    }
    return ToolExecutionResult.text(
      jsonEncode({
        'status': 'deleted',
        'deleted': deleted,
        'not_found': [
          for (final name in names)
            if (!deleted.contains(name)) name,
        ],
      }),
    );
  }

  /// The tool spec the permission card renders, with its own display name.
  LocalToolSpec _approvalSpec(String displayName) {
    final base = toolSpec;
    return LocalToolSpec(
      name: base.name,
      displayName: displayName,
      description: base.description,
      inputSchema: base.inputSchema,
      source: base.source,
      category: base.category,
      workspaceRequired: base.workspaceRequired,
      approval: base.approval,
      execution: base.execution,
      availability: base.availability,
      serverName: base.serverName,
    );
  }

  /// Deletes [resolvedPath] only when it lies inside a system temporary folder
  /// and is still a regular file. A swapped link or another folder is never
  /// deleted; a deletion failure is reported with [remains].
  Future<({bool deleted, bool remains})> _deleteIfTemporary(
    String resolvedPath,
  ) async {
    if (!await _isInsideSystemTemp(resolvedPath)) {
      return (deleted: false, remains: false);
    }
    try {
      final type = await FileSystemEntity.type(
        resolvedPath,
        followLinks: false,
      );
      if (type == FileSystemEntityType.notFound) {
        return (deleted: false, remains: false);
      }
      if (type != FileSystemEntityType.file) {
        return (deleted: false, remains: true);
      }
      await File(resolvedPath).delete();
      return (deleted: true, remains: false);
    } on FileSystemException {
      final exists = await File(resolvedPath).exists();
      return (deleted: !exists, remains: exists);
    }
  }

  static Future<bool> _isInsideSystemTemp(String resolvedPath) async {
    final roots = <String>{};
    Future<void> addRoot(String path) async {
      try {
        final dir = Directory(path);
        if (await dir.exists()) {
          roots.add(await dir.resolveSymbolicLinks());
        }
      } on FileSystemException {
        // An unresolvable root is never trusted for deletion.
      }
    }

    await addRoot(Directory.systemTemp.path);
    if (Platform.isMacOS || Platform.isLinux) await addRoot('/tmp');
    return roots.any((root) => p.isWithin(root, resolvedPath));
  }

  static ToolExecutionResult _failed(String message) =>
      ToolExecutionResult.text(
        jsonEncode({'status': 'failed', 'message': message}),
        isError: true,
        errorCode: ToolResultErrorCode.executionFailed,
      );

  static String _requirePathText(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) {
      throw const FormatException('value_file must be a path.');
    }
    return raw.trim();
  }

  static void _refuseValue(String name, String value) {
    if (UserSecretCatalog.valueRejection(value) != null) {
      throw FormatException(
        'The value for $name is empty, longer than '
        '${UserSecretVault.maxValueLength} characters, or a redaction '
        'sentinel.',
      );
    }
  }

  /// Resolves [inputPath]: an absolute path is used as it is and a relative
  /// one resolves from the workspace. Links are resolved before the Sanad-owned
  /// refusal; the file must be a bounded regular file.
  Future<String> _resolveValueFile(String inputPath) async {
    final workspacePath = _workspacePath?.trim();
    String? workspaceRoot;
    if (workspacePath != null && workspacePath.isNotEmpty) {
      try {
        workspaceRoot = await _pathResolver.normalizeWorkspaceRootAsync(
          workspacePath,
        );
      } on FileSystemException {
        workspaceRoot = null;
      }
    }
    final String resolved;
    if (p.isAbsolute(inputPath)) {
      resolved = await _resolveAbsoluteExisting(inputPath);
    } else {
      if (workspaceRoot == null) {
        throw const FormatException(
          'value_file needs a workspace for a relative path; use an absolute '
          'path.',
        );
      }
      final WorkspacePathResolution resolution;
      try {
        resolution = await _pathResolver.classifyExistingPathAsync(
          workspaceRoot: workspaceRoot,
          inputPath: inputPath,
        );
      } on FileSystemException {
        throw const FormatException('value_file does not exist.');
      }
      workspaceRoot = resolution.workspaceRoot;
      resolved = resolution.resolvedPath;
    }
    if (await SanadOwnedPaths.isProtected(
      workspaceRoot: workspaceRoot ?? '',
      target: resolved,
    )) {
      throw const FormatException('value_file is a path Sanad owns.');
    }
    final stat = await FileStat.stat(resolved);
    if (stat.type != FileSystemEntityType.file) {
      throw const FormatException('value_file is not a regular file.');
    }
    if (stat.size == 0) {
      throw const FormatException('value_file is empty.');
    }
    if (stat.size > _maxValueFileBytes) {
      throw FormatException(
        'value_file is larger than the '
        '${UserSecretVault.maxValueLength}-character secret limit.',
      );
    }
    return resolved;
  }

  static Future<String> _resolveAbsoluteExisting(String inputPath) async {
    final candidate = p.normalize(inputPath);
    final type = await FileSystemEntity.type(candidate, followLinks: true);
    if (type == FileSystemEntityType.notFound) {
      throw const FormatException('value_file does not exist.');
    }
    try {
      return type == FileSystemEntityType.directory
          ? await Directory(candidate).resolveSymbolicLinks()
          : await File(candidate).resolveSymbolicLinks();
    } on FileSystemException {
      throw const FormatException('value_file does not exist.');
    }
  }

  /// Reads the approved value file up to the limit plus one byte, so an
  /// oversized file is refused without reading it whole. One trailing line
  /// break is stripped, and the vault's own value rules apply to what remains.
  Future<String> _readValueFile(String resolvedPath, String name) async {
    final RandomAccessFile handle;
    try {
      handle = await File(resolvedPath).open();
    } on FileSystemException {
      throw const FormatException('value_file could not be read.');
    }
    final bytes = <int>[];
    try {
      while (bytes.length <= _maxValueFileBytes) {
        final chunk = await handle.read(_maxValueFileBytes + 1 - bytes.length);
        if (chunk.isEmpty) break;
        bytes.addAll(chunk);
      }
    } on FileSystemException {
      throw const FormatException('value_file could not be read.');
    } finally {
      try {
        await handle.close();
      } on FileSystemException {
        // The bounded read already completed; a close failure changes nothing.
      }
    }
    if (bytes.length > _maxValueFileBytes) {
      throw FormatException(
        'value_file is larger than the '
        '${UserSecretVault.maxValueLength}-character secret limit.',
      );
    }
    final String raw;
    try {
      raw = utf8.decode(bytes);
    } on FormatException {
      throw const FormatException('value_file must contain UTF-8 text.');
    }
    var value = raw;
    if (value.endsWith('\r\n')) {
      value = value.substring(0, value.length - 2);
    } else if (value.endsWith('\n') || value.endsWith('\r')) {
      value = value.substring(0, value.length - 1);
    }
    if (value.isEmpty) {
      throw const FormatException('value_file is empty.');
    }
    _refuseValue(name, value);
    return value;
  }
}
