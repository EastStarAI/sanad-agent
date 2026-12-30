import 'dart:async';

import 'package:get_it/get_it.dart';

import '../capabilities/hooks/hook_settings.dart';
import '../capabilities/hooks/lifecycle_hooks.dart';
import '../capabilities/hooks/session_start_hooks.dart';
import '../capabilities/hooks/tool_hooks.dart';
import '../capabilities/hooks/turn_hooks.dart';
import '../core/models/message.dart';
import '../evolution/session_manager.dart';
import '../interfaces/gateway_manager.dart';

/// Registers the process-wide hook services: configured SessionStart hooks
/// (one owner keeps the once-per-conversation gate across rebuilt or
/// evicted runners), the tool-event hooks (the tool runner resolves this
/// singleton for root and sub-agent calls alike), and the turn-boundary and
/// beside-the-conversation hooks. All share the same workspace resolution.
void registerHookServices(GetIt getIt) {
  // One metadata read serves both resolvers below: a seat resolves the
  // workspace path and the conversation document back to back in the same
  // synchronous stretch, so the read is memoized until the microtask queue
  // turns and the next event re-reads it (Task 720: no new DB read, and a
  // replaced document applies at the next matching event).
  String? memoSessionId;
  Map<String, dynamic>? memoMetadata;
  Map<String, dynamic>? sessionMetadataFor(String sessionId) {
    if (memoSessionId == sessionId && memoMetadata != null) {
      return memoMetadata;
    }
    if (!getIt.isRegistered<SessionManager>()) return null;
    final metadata = getIt<SessionManager>().getSessionMetadata(sessionId);
    memoSessionId = sessionId;
    memoMetadata = metadata;
    scheduleMicrotask(() {
      memoSessionId = null;
      memoMetadata = null;
    });
    return metadata;
  }

  String? hookWorkspacePathFor(String sessionId) {
    final metadata = sessionMetadataFor(sessionId);
    if (metadata == null) return null;
    for (final key in const ['workspace_path', 'execution_root']) {
      final value = metadata[key]?.toString().trim() ?? '';
      if (value.isNotEmpty) return value;
    }
    final workspaceId = metadata['workspace_id']?.toString().trim() ?? '';
    if (workspaceId.isEmpty) return null;
    final path =
        getIt<SessionManager>().db
            .getWorkspaceById(workspaceId)?['path']
            ?.toString()
            .trim() ??
        '';
    return path.isEmpty ? null : path;
  }

  Map<String, dynamic>? hookConversationHooksFor(String sessionId) {
    final document = sessionMetadataFor(
      sessionId,
    )?[conversationHooksMetadataKey];
    return document is Map ? Map<String, dynamic>.from(document) : null;
  }

  void publishHookEntry(String sessionId, Message message) {
    if (!getIt.isRegistered<GatewayManager>()) return;
    getIt<GatewayManager>().publishFamilyEvent(
      SessionStartHookService.entryEvent(sessionId, message),
    );
  }

  getIt.registerLazySingleton<SessionStartHookService>(
    () => SessionStartHookService(
      workspacePathFor: hookWorkspacePathFor,
      conversationHooksFor: hookConversationHooksFor,
      onEntryAppended: publishHookEntry,
    ),
  );
  getIt.registerLazySingleton<ToolHookService>(
    () => ToolHookService(
      workspacePathFor: hookWorkspacePathFor,
      conversationHooksFor: hookConversationHooksFor,
    ),
  );
  getIt.registerLazySingleton<TurnHookService>(
    () => TurnHookService(
      workspacePathFor: hookWorkspacePathFor,
      conversationHooksFor: hookConversationHooksFor,
      onEntryAppended: publishHookEntry,
    ),
  );
  getIt.registerLazySingleton<LifecycleHookService>(
    () => LifecycleHookService(
      workspacePathFor: hookWorkspacePathFor,
      conversationHooksFor: hookConversationHooksFor,
      onSessionEnd: (sessionId) =>
          getIt<TurnHookService>().resetStopContinuations(sessionId),
    ),
  );
}
