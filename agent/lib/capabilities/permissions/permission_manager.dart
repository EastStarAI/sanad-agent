import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'package:sanad_agent/capabilities/hooks/lifecycle_hooks.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/core/di.dart';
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
    String? approvalIdentity,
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
        approvalIdentity: approvalIdentity,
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
    String? approvalIdentity,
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

    if (_sessionDeny[context.sessionId]?.contains(approvalKey) ?? false) {
      _dropAnsweredAsk(callKey);
      throw ToolPermissionDeniedException(
        'Tool ${tool.name} is denied for this session.',
      );
    }

    if (_sessionAllow[context.sessionId]?.contains(approvalKey) ?? false) {
      _dropAnsweredAsk(callKey);
      return;
    }

    final identity = await _computeCallIdentity(
      toolName: tool.name,
      sessionId: context.sessionId,
      toolCallId: context.toolCallId,
      // Bind provider identity without replaying it as a tool argument.
      arguments: approvalIdentity == null
          ? arguments
          : {...arguments, 'approval_identity': approvalIdentity},
      metadata: sessionMetadata,
    );
    if (await _useAnsweredAsk(
      callKey: callKey,
      identity: identity,
      approvalKey: approvalKey,
      toolName: tool.name,
      sessionId: context.sessionId,
      workspaceId: policyKey,
    )) {
      return;
    }

    final defaultScope =
        tool.approval['scope']?.toString() ??
        (policyKey != null ? 'workspace' : 'once');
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
      'call_identity': identity?.toJson(),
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
    // Beside-the-conversation hooks: fired, never awaited, so they cannot
    // delay or answer this request; their output is ignored.
    if (getIt.isRegistered<LifecycleHookService>()) {
      final lifecycleHooks = getIt<LifecycleHookService>();
      unawaited(
        lifecycleHooks.runPermissionRequest(
          sessionId: context.sessionId,
          toolName: tool.name,
          toolInput: arguments,
        ),
      );
      unawaited(
        lifecycleHooks.runNotification(
          sessionId: context.sessionId,
          kind: LifecycleHookService.kindPermission,
          message: 'Waiting for permission to run ${tool.name}.',
        ),
      );
    }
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
    final identity = _CallIdentity.fromJson(
      permissionPayload['call_identity'],
    );
    // An old request or an unknown identity authorizes nothing.
    if (identity == null) {
      return;
    }
    final callKey = _callKeyFor(identity.sessionId, identity.toolCallId);
    if (decision['allowed'] != true) {
      _answeredAsk.remove(callKey);
      return;
    }
    // The choice stays pending and unstored until the waiting call matches.
    _answeredAsk[callKey] = _AnsweredAsk(
      identity: identity,
      scope: decision['scope']?.toString() ?? 'once',
    );
  }

  /// The identity of the waiting call, with a tool's working directory
  /// resolved; null when a root is given but cannot be resolved, or when a
  /// tool with a working directory has no root.
  Future<_CallIdentity?> _computeCallIdentity({
    required String toolName,
    required String sessionId,
    required String? toolCallId,
    required Map<String, dynamic> arguments,
    required Map<String, dynamic> metadata,
  }) async {
    final call = toolCallId?.trim() ?? '';
    if (sessionId.isEmpty || call.isEmpty) {
      return null;
    }
    final rawRoot = WorkspacePolicyScope.toolRoot(metadata);
    String? root;
    if (rawRoot != null) {
      root = await _realDirectory(rawRoot);
      if (root == null) {
        return null;
      }
    }
    String? workingDirectory;
    if (toolName == 'shell_execute') {
      if (root == null) {
        return null;
      }
      final rawCwd = arguments['cwd']?.toString() ?? '';
      if (rawCwd.trim().isEmpty) {
        workingDirectory = root;
      } else {
        final candidate = p.isAbsolute(rawCwd)
            ? rawCwd
            : p.join(rawRoot!, rawCwd);
        workingDirectory = await _realDirectory(candidate, trim: false);
        if (workingDirectory == null ||
            (workingDirectory != root &&
                !p.isWithin(root, workingDirectory))) {
          return null;
        }
      }
    }
    return _CallIdentity(
      sessionId: sessionId,
      toolCallId: call,
      toolName: toolName,
      argumentsHash: _argumentsHash(arguments),
      executionRoot: root,
      workingDirectory: workingDirectory,
    );
  }

  /// The first rule: the answer is used only for the same identity; all
  /// resolution is awaited first, then the denial check, the one spend and
  /// the broader choice share one synchronous boundary.
  Future<bool> _useAnsweredAsk({
    required String callKey,
    required _CallIdentity? identity,
    required String approvalKey,
    required String toolName,
    required String sessionId,
    required String? workspaceId,
  }) async {
    final answered = _answeredAsk[callKey];
    if (answered == null ||
        identity == null ||
        !answered.identity.sameAs(identity)) {
      return false;
    }
    final current = await _policyStore.resolveForRoot(identity.executionRoot);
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
    _answeredAsk.remove(callKey);
    await _persistDecision(
      allowed: true,
      scope: answered.scope,
      approvalKey: approvalKey,
      sessionId: sessionId,
      workspaceId: workspaceId,
    );
    return true;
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

  static Future<String?> _realDirectory(
    String? rawPath, {
    bool trim = true,
  }) async {
    final path = trim ? (rawPath?.trim() ?? '') : (rawPath ?? '');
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
    var effectiveScope = scope;
    if (scope == 'workspace') {
      if (workspaceId != null) {
        try {
          await _policyStore.recordDecision(
            workspaceId,
            approvalKey: approvalKey,
            allowed: allowed,
            preserveDenial: true,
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

}

/// The identity of the waiting tool call: session, call, tool, hash of all
/// arguments, canonical execution root (null when the conversation has no
/// root), and for a tool with a working directory its resolved directory.
class _CallIdentity {
  const _CallIdentity({
    required this.sessionId,
    required this.toolCallId,
    required this.toolName,
    required this.argumentsHash,
    required this.executionRoot,
    required this.workingDirectory,
  });

  final String sessionId;
  final String toolCallId;
  final String toolName;
  final String argumentsHash;
  final String? executionRoot;
  final String? workingDirectory;

  bool sameAs(_CallIdentity other) =>
      sessionId == other.sessionId &&
      toolCallId == other.toolCallId &&
      toolName == other.toolName &&
      argumentsHash == other.argumentsHash &&
      executionRoot == other.executionRoot &&
      workingDirectory == other.workingDirectory;

  Map<String, dynamic> toJson() => {
    'session_id': sessionId,
    'tool_call_id': toolCallId,
    'tool_name': toolName,
    'arguments_hash': argumentsHash,
    'execution_root': executionRoot,
    if (workingDirectory != null) 'working_directory': workingDirectory,
  };

  static _CallIdentity? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final sessionId = raw['session_id']?.toString().trim() ?? '';
    final toolCallId = raw['tool_call_id']?.toString().trim() ?? '';
    final toolName = raw['tool_name']?.toString().trim() ?? '';
    final argumentsHash = raw['arguments_hash']?.toString().trim() ?? '';
    final executionRoot = raw['execution_root']?.toString() ?? '';
    final workingDirectory = raw['working_directory']?.toString();
    if (sessionId.isEmpty ||
        toolCallId.isEmpty ||
        toolName.isEmpty ||
        argumentsHash.isEmpty ||
        (executionRoot.isNotEmpty && !p.isAbsolute(executionRoot))) {
      return null;
    }
    if (toolName == 'shell_execute' &&
        (workingDirectory == null || !p.isAbsolute(workingDirectory))) {
      return null;
    }
    return _CallIdentity(
      sessionId: sessionId,
      toolCallId: toolCallId,
      toolName: toolName,
      argumentsHash: argumentsHash,
      executionRoot: executionRoot.isEmpty ? null : executionRoot,
      workingDirectory: toolName == 'shell_execute' ? workingDirectory : null,
    );
  }
}

/// The answer waiting for its call: its identity and the chosen scope, which
/// is stored only when the identity matches and the answer is spent.
class _AnsweredAsk {
  _AnsweredAsk({required this.identity, required this.scope});

  final _CallIdentity identity;
  final String scope;
}
