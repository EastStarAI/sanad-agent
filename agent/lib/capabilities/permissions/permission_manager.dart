import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/runtime/interactive_request_answer.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';

import 'command_authority.dart';
import 'workspace_policy.dart';
import 'workspace_policy_scope.dart';
import 'workspace_policy_store.dart';

/// The user or workspace policy refused a tool call; the tool never ran.
///
/// Keeps the exact model-facing text of the previous plain exception.
class ToolPermissionDeniedException implements Exception {
  const ToolPermissionDeniedException(this.message);

  final String message;

  @override
  String toString() => 'Exception: $message';
}

class PermissionManager {
  PermissionManager({
    WorkspacePolicyStore? policyStore,
    PlatformRuntimeBridge? platformRuntimeBridge,
    SuspendedCheckpointStore? checkpointStore,
    void Function(String sessionId, String toolCallId)? onApprovalWaitStarted,
    void Function(String sessionId, String toolCallId)? onApprovalWaitEnded,
  }) : _policyStore = policyStore ?? WorkspacePolicyStore(),
       _platformRuntimeBridge =
           platformRuntimeBridge ?? PlatformRuntimeBridge(),
       _checkpointStore = checkpointStore ?? SuspendedCheckpointStore(),
       _onApprovalWaitStarted = onApprovalWaitStarted,
       _onApprovalWaitEnded = onApprovalWaitEnded;

  final WorkspacePolicyStore _policyStore;
  final PlatformRuntimeBridge _platformRuntimeBridge;
  final SuspendedCheckpointStore _checkpointStore;

  /// A call's deadline is paused while it waits for an approval: the wait is
  /// never counted in `timeout_ms`.
  final void Function(String sessionId, String toolCallId)?
  _onApprovalWaitStarted;
  final void Function(String sessionId, String toolCallId)?
  _onApprovalWaitEnded;

  final Map<String, Set<String>> _sessionAllow = {};
  final Map<String, Set<String>> _sessionDeny = {};

  /// Answered asks, bound to the waiting call's exact tool, arguments and
  /// canonical execution root; the resuming execution spends one once.
  final Map<String, _AnsweredAsk> _answeredAsk = {};

  /// One pending approval per call, never one per session: a backgrounded
  /// permission does not block another call's permission.
  final Map<String, Future<void>> _approvalTails = {};

  Future<void> ensureAuthorized({
    required LocalToolSpec tool,
    required Map<String, dynamic> arguments,
    required ToolContext context,
    String? approvalKeyOverride,
    Map<String, dynamic>? permissionDisplayArguments,
  }) {
    if (!_requiresApproval(tool)) {
      return Future<void>.value();
    }

    return _serializeApproval(
      _callKey(context),
      () => _ensureAuthorized(
        tool: tool,
        arguments: arguments,
        context: context,
        approvalKeyOverride: approvalKeyOverride,
        permissionDisplayArguments: permissionDisplayArguments,
      ),
    );
  }

  /// The per-call identity of one approval wait.
  ///
  /// A call id is unique inside its session; without one (a direct legacy
  /// caller) the session remains the only available identity.
  static String _callKey(ToolContext context) =>
      _callKeyFor(context.sessionId, context.toolCallId);

  static String _callKeyFor(String sessionId, String? toolCallId) {
    final id = toolCallId?.trim();
    return id == null || id.isEmpty
        ? 'session:$sessionId'
        : 'call:$sessionId:$id';
  }

  Future<void> _ensureAuthorized({
    required LocalToolSpec tool,
    required Map<String, dynamic> arguments,
    required ToolContext context,
    String? approvalKeyOverride,
    Map<String, dynamic>? permissionDisplayArguments,
  }) async {
    final sessionMetadata = context.metadata;
    final workspaceScope = WorkspacePolicyScope.fromMetadata(sessionMetadata);
    final workspacePath = workspaceScope.path;
    final workspaceId = workspaceScope.id;
    final workspaceName = workspaceScope.name;
    final approvalKey = approvalKeyOverride ?? _approvalKey(tool, arguments);
    final callKey = _callKey(context);
    final permissionClass =
        tool.approval['permission_class']?.toString() ?? tool.category;

    final effective = await _policyStore.resolveForRoot(
      WorkspacePolicyScope.toolRoot(sessionMetadata),
    );
    final policyKey = effective?.key;
    if (effective != null) {
      final workspacePolicy = effective.policy;
      if (workspacePolicy.permissions.deny.contains(approvalKey)) {
        _dropAnsweredAsk(callKey);
        throw ToolPermissionDeniedException(
          'Tool ${tool.name} is denied by workspace policy.',
        );
      }
      if (workspacePolicy.permissionMode ==
          WorkspacePermissionMode.fullAccess) {
        _dropAnsweredAsk(callKey);
        return;
      }

      if (workspacePolicy.permissions.allow.contains(approvalKey)) {
        _dropAnsweredAsk(callKey);
        return;
      }
    }

    // A turn-level bypass is honored only when transport ingress stamped the
    // turn as owner authority (for example `sanad run --allow-all-tools` or an authenticated client). Turn
    // payload content can never claim it.
    if (_isOwnerBypass(sessionMetadata)) {
      _dropAnsweredAsk(callKey);
      return;
    }

    if (_sessionAllow[context.sessionId]?.contains(approvalKey) ?? false) {
      _dropAnsweredAsk(callKey);
      return;
    }

    if (_sessionDeny[context.sessionId]?.contains(approvalKey) ?? false) {
      _dropAnsweredAsk(callKey);
      throw ToolPermissionDeniedException(
        'Tool ${tool.name} is denied for this session.',
      );
    }

    if (await _spendAnsweredAsk(
      callKey: callKey,
      sessionId: context.sessionId,
      toolCallId: context.toolCallId,
      toolName: tool.name,
      arguments: arguments,
      approvalKey: approvalKey,
      metadata: sessionMetadata,
    )) {
      return;
    }

    final defaultScope =
        tool.approval['scope']?.toString() ??
        (policyKey != null ? 'workspace' : 'once');
    final canonicalRoot = await _realDirectory(
      WorkspacePolicyScope.toolRoot(sessionMetadata),
    );
    final requestId = _nextPermissionRequestId();
    final toolCallId = context.toolCallId ?? 'toolcall-$requestId';
    final permissionPayload = <String, dynamic>{
      'request_id': requestId,
      'tool_call_id': toolCallId,
      'tool_name': tool.name,
      'permission_class': permissionClass,
      'scope': defaultScope,
      'workspace_id': workspaceId,
      'policy_key': policyKey,
      'workspace_name': workspaceName,
      'workspace_path': workspacePath,
      'session_id': context.sessionId,
      'tool_input': permissionDisplayArguments ?? arguments,
      'approval_key': approvalKey,
      'canonical_execution_root': canonicalRoot,
      'arguments_hash': _argumentsHash(arguments),
      'tool': tool.toJson(),
    };

    await _checkpointStore.save(
      SuspendedCheckpoint(
        checkpointId: 'perm-$requestId',
        sessionId: context.sessionId,
        requestId: requestId,
        toolCallId: toolCallId,
        toolName: tool.name,
        status: 'awaiting_permission',
        toolArguments: Map<String, dynamic>.from(arguments),
        permissionPayload: permissionPayload,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );

    Map<String, dynamic> decision;
    // A per-call cancel (the tool-row x, `background_task stop`) cancels the
    // task scope; end the pending permission card instead of leaving it open.
    RunCancellationResourceHandle? cancellationHandle;
    final cancellationScope = context.cancellationScope;
    if (cancellationScope != null) {
      cancellationHandle = cancellationScope.register(
        'permission:$requestId',
        () async {
          _platformRuntimeBridge.cancelPermissionRequest(
            requestId: requestId,
            sessionId: context.sessionId,
          );
        },
      );
    }
    _onApprovalWaitStarted?.call(context.sessionId, toolCallId);
    try {
      decision = await _platformRuntimeBridge.requestToolPermission(
        sessionId: context.sessionId,
        payload: permissionPayload,
      );
    } finally {
      cancellationHandle?.release();
      _onApprovalWaitEnded?.call(context.sessionId, toolCallId);
    }

    final isAllowed = decision['allowed'] == true;
    final scope = decision['scope']?.toString() ?? 'once';
    if (!isAllowed) {
      throw ToolPermissionDeniedException(
        InteractiveRequestAnswer.forDecision(
          toolName: tool.name,
          arguments: arguments,
          decision: decision,
          timedOut:
              cancellationScope?.reason == RunCancellationReason.timeout,
        ).text,
      );
    }

    // The side-effect gate: before the allowed call can start, its checkpoint
    // must say it started. A crash after this write never replays the tool.
    await _checkpointStore.updateStatus(
      requestId: requestId,
      status: 'executing_tool',
    );
    await _persistDecision(
      allowed: true,
      scope: scope,
      approvalKey: approvalKey,
      sessionId: context.sessionId,
      workspaceId: policyKey,
    );
  }

  Future<void> _serializeApproval(
    String approvalKey,
    Future<void> Function() action,
  ) async {
    final predecessor = _approvalTails[approvalKey] ?? Future<void>.value();
    final completion = Completer<void>();
    final currentTail = completion.future;
    _approvalTails[approvalKey] = currentTail;

    await predecessor;
    try {
      await action();
    } finally {
      completion.complete();
      if (identical(_approvalTails[approvalKey], currentTail)) {
        _approvalTails.remove(approvalKey);
      }
    }
  }

  Future<void> applyResolvedDecision({
    required Map<String, dynamic> permissionPayload,
    required Map<String, dynamic> decision,
  }) async {
    final toolPayload = permissionPayload['tool'];
    if (toolPayload is! Map) {
      return;
    }

    final tool = _toolFromJson(Map<String, dynamic>.from(toolPayload));
    final arguments = Map<String, dynamic>.from(
      permissionPayload['tool_input'] as Map? ?? const {},
    );
    final sessionId = permissionPayload['session_id']?.toString().trim() ?? '';
    final toolCallId =
        permissionPayload['tool_call_id']?.toString().trim() ?? '';
    final approvalKey =
        permissionPayload['approval_key']?.toString() ??
        _approvalKey(tool, arguments);
    final callKey = _callKeyFor(sessionId, toolCallId);

    if (decision['allowed'] != true) {
      _answeredAsk.remove(callKey);
      return;
    }
    final scope = decision['scope']?.toString() ?? 'once';
    // The user's broader choice is stored by the same owner as the live path.
    if (sessionId.isNotEmpty) {
      final rawWorkspaceId =
          (permissionPayload['policy_key'] ??
                  permissionPayload['workspace_id'])
              ?.toString()
              .trim();
      await _persistDecision(
        allowed: true,
        scope: scope,
        approvalKey: approvalKey,
        sessionId: sessionId,
        workspaceId: rawWorkspaceId == null || rawWorkspaceId.isEmpty
            ? null
            : rawWorkspaceId,
      );
    }
    // The one-shot is for the waiting call only, bound to the root and
    // arguments captured at the ask; an older stored request has neither.
    final storedRoot =
        permissionPayload['canonical_execution_root']?.toString().trim() ?? '';
    final storedHash =
        permissionPayload['arguments_hash']?.toString().trim() ?? '';
    if (sessionId.isEmpty ||
        toolCallId.isEmpty ||
        storedRoot.isEmpty ||
        !p.isAbsolute(storedRoot) ||
        storedHash.isEmpty) {
      return;
    }
    _answeredAsk[callKey] = _AnsweredAsk(
      sessionId: sessionId,
      toolCallId: toolCallId,
      toolName: tool.name,
      argumentsHash: storedHash,
      executionRoot: storedRoot,
    );
  }

  /// Spends the answered ask only for the exact waiting call; the stored
  /// denial is read last, in the same synchronous boundary as the spend.
  Future<bool> _spendAnsweredAsk({
    required String callKey,
    required String sessionId,
    required String? toolCallId,
    required String toolName,
    required Map<String, dynamic> arguments,
    required String approvalKey,
    required Map<String, dynamic> metadata,
  }) async {
    final answered = _answeredAsk[callKey];
    if (answered == null) {
      return false;
    }
    final root = await _realDirectory(WorkspacePolicyScope.toolRoot(metadata));
    final current = await _policyStore.resolveForRoot(
      root ?? WorkspacePolicyScope.toolRoot(metadata),
    );
    if (_sessionDeny[sessionId]?.contains(approvalKey) ?? false) {
      _answeredAsk.remove(callKey);
      throw ToolPermissionDeniedException(
        'Tool $toolName is denied for this session.',
      );
    }
    if (current?.policy.permissions.deny.contains(approvalKey) ?? false) {
      _answeredAsk.remove(callKey);
      throw ToolPermissionDeniedException(
        'Tool $toolName is denied by workspace policy.',
      );
    }
    final spent = answered.spend(
      sessionId: sessionId,
      toolCallId: toolCallId,
      toolName: toolName,
      argumentsHash: _argumentsHash(arguments),
      executionRoot: root,
    );
    if (spent) {
      _answeredAsk.remove(callKey);
    }
    return spent;
  }

  void _dropAnsweredAsk(String callKey) {
    _answeredAsk.remove(callKey);
  }

  static String _argumentsHash(Map<String, dynamic> arguments) {
    final canonical = jsonEncode(_canonicalValue(arguments));
    return sha256.convert(utf8.encode(canonical)).toString();
  }

  static Object? _canonicalValue(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((key) => '$key').toList()..sort();
      return {for (final key in keys) key: _canonicalValue(value[key])};
    }
    if (value is List) {
      return [for (final item in value) _canonicalValue(item)];
    }
    return value;
  }

  static Future<String?> _realDirectory(String? rawPath) async {
    final path = rawPath?.trim() ?? '';
    if (path.isEmpty || !p.isAbsolute(path)) return null;
    try {
      final type = await FileSystemEntity.type(path, followLinks: true);
      if (type != FileSystemEntityType.directory) return null;
      return await Directory(path).resolveSymbolicLinks();
    } on FileSystemException {
      return null;
    }
  }

  bool _requiresApproval(LocalToolSpec tool) {
    final sensitive = tool.approval['sensitive'] == true;
    if (sensitive) {
      return true;
    }

    final mode = tool.approval['mode']?.toString();
    return mode == 'ask' || mode == 'always';
  }

  Future<void> _persistDecision({
    required bool allowed,
    required String scope,
    required String approvalKey,
    required String sessionId,
    required String? workspaceId,
  }) async {
    // A stored denial always wins over a later allow.
    if (allowed && (_sessionDeny[sessionId]?.contains(approvalKey) ?? false)) {
      return;
    }
    var effectiveScope = scope;
    if (scope == 'workspace') {
      if (workspaceId != null) {
        try {
          if (allowed &&
              (await _policyStore.readPolicy(
                workspaceId,
              )).permissions.deny.contains(approvalKey)) {
            return;
          }
          await _policyStore.recordDecision(
            workspaceId,
            approvalKey: approvalKey,
            allowed: allowed,
          );
          return;
        } on StateError {
          // The workspace is no longer registered or storage is unavailable;
          // keep the decision for this session instead of dropping it.
        }
      }
      effectiveScope = 'session';
    }

    if (effectiveScope == 'session' || effectiveScope == 'thread') {
      final cache = allowed ? _sessionAllow : _sessionDeny;
      cache.putIfAbsent(sessionId, () => <String>{}).add(approvalKey);
    }
  }

  static bool _isOwnerBypass(Map<String, dynamic> metadata) {
    final requested =
        metadata['allow_all_tools'] == true ||
        metadata['allow_all_tools'] == 'true';
    return requested &&
        CommandAuthority.fromStamped(
          metadata[CommandAuthority.payloadKey],
        ).isOwner;
  }

  String _approvalKey(LocalToolSpec tool, Map<String, dynamic> arguments) {
    if (tool.name == 'shell_execute') {
      final command = arguments['command']?.toString().trim();
      if (command != null && command.isNotEmpty) {
        // A grant never extends to stored secrets it was not given for.
        final secrets = arguments['secrets'];
        if (secrets is List && secrets.isNotEmpty) {
          final names = secrets.map((name) => '$name').toSet().toList()..sort();
          return 'shell_execute::$command::secrets=${names.join(',')}';
        }
        return 'shell_execute::$command';
      }
    }

    final action = arguments['action']?.toString().trim();
    if (action != null && action.isNotEmpty) {
      return '${tool.name}::$action';
    }

    final fingerprint = const JsonEncoder().convert(arguments);
    return '${tool.name}::$fingerprint';
  }

  String _nextPermissionRequestId() {
    return 'permission-${DateTime.now().microsecondsSinceEpoch}';
  }

  LocalToolSpec _toolFromJson(Map<String, dynamic> json) {
    return LocalToolSpec(
      name: json['name']?.toString() ?? 'unknown',
      displayName: json['display_name']?.toString() ?? 'Unknown',
      description: json['description']?.toString() ?? '',
      inputSchema: Map<String, dynamic>.from(
        json['input_schema'] as Map? ?? const {},
      ),
      source: Map<String, dynamic>.from(json['source'] as Map? ?? const {}),
      category: json['category']?.toString() ?? 'unknown',
      workspaceRequired: json['workspace_required'] == true,
      approval: Map<String, dynamic>.from(json['approval'] as Map? ?? const {}),
      execution: Map<String, dynamic>.from(
        json['execution'] as Map? ?? const {},
      ),
      availability: Map<String, dynamic>.from(
        json['availability'] as Map? ?? const {'status': 'available'},
      ),
      serverName: json['server_name']?.toString(),
    );
  }
}

/// The one permission answered for a waiting tool call, bound to its session,
/// call, tool, full arguments and exact canonical execution root; spent once.
class _AnsweredAsk {
  _AnsweredAsk({
    required this.sessionId,
    required this.toolCallId,
    required this.toolName,
    required this.argumentsHash,
    required this.executionRoot,
  });

  final String sessionId;
  final String toolCallId;
  final String toolName;
  final String argumentsHash;
  final String executionRoot;

  bool _spent = false;

  bool spend({
    required String sessionId,
    required String? toolCallId,
    required String toolName,
    required String argumentsHash,
    required String? executionRoot,
  }) {
    if (_spent) return false;
    if (sessionId != this.sessionId ||
        (toolCallId?.trim() ?? '') != this.toolCallId ||
        toolName != this.toolName ||
        argumentsHash != this.argumentsHash ||
        executionRoot != this.executionRoot) {
      return false;
    }
    _spent = true;
    return true;
  }
}
