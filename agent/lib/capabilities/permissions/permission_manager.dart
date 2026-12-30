import 'dart:async';
import 'dart:convert';
import 'dart:io';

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

  /// Answered-ask permissions, bound to one call, one approval key and the
  /// real directory the ask named; the resuming execution spends one once.
  final Map<String, Set<({String approvalKey, String root})>> _answeredAllow =
      {};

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
        _dropAnsweredAllow(callKey, approvalKey);
        throw ToolPermissionDeniedException(
          'Tool ${tool.name} is denied by workspace policy.',
        );
      }
      if (workspacePolicy.permissionMode ==
          WorkspacePermissionMode.fullAccess) {
        _dropAnsweredAllow(callKey, approvalKey);
        return;
      }

      if (workspacePolicy.permissions.allow.contains(approvalKey)) {
        _dropAnsweredAllow(callKey, approvalKey);
        return;
      }
    }

    // A turn-level bypass is honored only when transport ingress stamped the
    // turn as owner authority (for example `sanad run --allow-all-tools` or an authenticated client). Turn
    // payload content can never claim it.
    if (_isOwnerBypass(sessionMetadata)) {
      _dropAnsweredAllow(callKey, approvalKey);
      return;
    }

    if (_sessionAllow[context.sessionId]?.contains(approvalKey) ?? false) {
      _dropAnsweredAllow(callKey, approvalKey);
      return;
    }

    if (_sessionDeny[context.sessionId]?.contains(approvalKey) ?? false) {
      _dropAnsweredAllow(callKey, approvalKey);
      throw ToolPermissionDeniedException(
        'Tool ${tool.name} is denied for this session.',
      );
    }

    if (await _consumeAnsweredAllow(
      callKey,
      approvalKey,
      policyKey,
      sessionMetadata,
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
      _dropAnsweredAllow(callKey, approvalKey);
      return;
    }
    // The answer authorizes only the call that asked, once, in the directory
    // it was asked for; a missing call id or directory is a new question.
    if (sessionId.isEmpty || toolCallId.isEmpty) {
      return;
    }
    final root = await _askedRealRoot(permissionPayload);
    if (root == null) {
      return;
    }
    _answeredAllow
        .putIfAbsent(callKey, () => <({String approvalKey, String root})>{})
        .add((approvalKey: approvalKey, root: root));
  }

  /// Spends the answered permission only for the asking call, approval key and
  /// real directory; an unknown directory never authorizes.
  Future<bool> _consumeAnsweredAllow(
    String callKey,
    String approvalKey,
    String? policyKey,
    Map<String, dynamic> metadata,
  ) async {
    final grants = _answeredAllow[callKey];
    if (grants == null || grants.isEmpty) {
      return false;
    }
    final root = await _callRealRoot(policyKey, metadata);
    if (root == null ||
        !grants.remove((approvalKey: approvalKey, root: root))) {
      return false;
    }
    if (grants.isEmpty) {
      _answeredAllow.remove(callKey);
    }
    return true;
  }

  void _dropAnsweredAllow(String callKey, String approvalKey) {
    final grants = _answeredAllow[callKey];
    if (grants == null) return;
    grants.removeWhere((grant) => grant.approvalKey == approvalKey);
    if (grants.isEmpty) {
      _answeredAllow.remove(callKey);
    }
  }

  Future<String?> _askedRealRoot(Map<String, dynamic> payload) async {
    for (final key in [payload['policy_key'], payload['workspace_id']]) {
      final root = await _realRootForKey(key?.toString());
      if (root != null) return root;
    }
    return _realDirectory(payload['workspace_path']?.toString());
  }

  Future<String?> _callRealRoot(
    String? policyKey,
    Map<String, dynamic> metadata,
  ) async {
    final byKey = await _realRootForKey(policyKey);
    if (byKey != null) return byKey;
    return _realDirectory(WorkspacePolicyScope.toolRoot(metadata));
  }

  /// The canonical real directory a policy key binds to, so an `exec_root:`
  /// key and a registered workspace of the same folder are one root.
  Future<String?> _realRootForKey(String? key) async {
    final id = key?.trim() ?? '';
    if (id.isEmpty) return null;
    final binding = await _policyStore.resolveBinding(id);
    return _realDirectory(binding?.canonicalPath);
  }

  static String? _realDirectory(String? rawPath) {
    final path = rawPath?.trim() ?? '';
    if (path.isEmpty || !p.isAbsolute(path)) return null;
    try {
      final dir = Directory(path);
      if (!dir.existsSync()) return null;
      return dir.resolveSymbolicLinksSync();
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
