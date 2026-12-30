import 'package:get_it/get_it.dart';

import '../capabilities/hooks/lifecycle_hooks.dart';
import '../capabilities/hooks/session_start_hooks.dart';
import '../capabilities/hooks/tool_hooks.dart';
import '../capabilities/hooks/turn_hooks.dart';
import '../core/models/message.dart';
import '../evolution/db/conversation_hooks_repository.dart';
import '../evolution/session_manager.dart';
import '../interfaces/gateway_manager.dart';

/// Registers the process-wide hook services: configured SessionStart hooks
/// (one owner keeps the once-per-conversation gate across rebuilt or
/// evicted runners), the tool-event hooks (the tool runner resolves this
/// singleton for root and sub-agent calls alike), and the turn-boundary and
/// beside-the-conversation hooks. All share the same workspace resolution.
void registerHookServices(GetIt getIt) {
  Map<String, dynamic>? sessionMetadataFor(String sessionId) =>
      getIt.isRegistered<SessionManager>()
      ? getIt<SessionManager>().getSessionMetadata(sessionId)
      : null;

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

  // Provenance is the table: only local admission writes a
  // `conversation_hooks` row, so a document planted in session metadata
  // (a pre-upgrade row or any generic metadata write) is never read back
  // as hooks. Conversations without hooks pay no second metadata read —
  // this resolver never touches session metadata at all.
  Map<String, dynamic>? hookConversationHooksFor(String sessionId) {
    if (!getIt.isRegistered<SessionManager>()) return null;
    return ConversationHooksRepository(
      getIt<SessionManager>().db.state,
    ).documentFor(sessionId);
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
