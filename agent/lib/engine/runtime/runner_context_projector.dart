import 'dart:async';

import 'package:logging/logging.dart';

import '../../capabilities/hooks/session_start_hooks.dart';
import '../../core/agent_runtime_service.dart';
import '../../core/config.dart';
import '../../core/di.dart';
import '../../core/models/message.dart';
import '../../evolution/db/message_history_identity.dart';
import '../../core/models/user_attachment.dart';
import '../../core/utils/turn_stage_trace.dart';
import '../../evolution/attachments/attachment_store.dart';
import '../../evolution/compaction/model_projection_builder.dart';
import '../../evolution/memory/file_memory_store.dart';
import '../../evolution/models/compaction_operation_record.dart';
import '../../plugins/plugin_manager.dart';
import '../../capabilities/image/image_preparation.dart';
import '../agent_context_assembler.dart';
import '../history_image_pruner.dart';
import 'runner_recovery_coordinator.dart';
import 'turn_route_state.dart';

/// Host interface providing state to [RunnerContextProjector].
abstract class RunnerContextHost {
  String get sessionId;
  List<Message> get history;
  FileMemoryStore get memoryStore;
  AgentContextAssembler get contextAssembler;
  TurnRouteState get turnRoute;
  String? get activeModel;
  PluginManager get pluginManager;

  /// Resolves the session attachment store, including the registration
  /// fallback used by isolated runner tests.
  AttachmentStore? get attachmentStore;

  /// Whether the admitted turn route accepts image input.
  bool get supportsImageInput;

  /// Provider recovery owner used for terminal local failures.
  RunnerRecoveryCoordinator get recoveryCoordinator;
  Future<bool> maybeRunPreflightCompaction({
    String? runtimeSystemPrompt,
    required List<Message> prospectiveHistory,
  });

  /// Commits buffered steers as plain user rows at a settled compaction
  /// boundary; the single delivery owner shared with overflow recovery.
  int deliverPendingSteersAtCompactionBoundary();
}

/// Projector responsible for building effective provider histories,
/// injecting multi-tier context (stable, memory, workspace, template),
/// and running preflight compaction checks.
class RunnerContextProjector {
  final RunnerContextHost host;
  final Logger _logger;

  /// Active compaction boundary of the most recently built provider
  /// projection; `null` when it has none or the projection was unavailable.
  CompactionOperationRecord? activeProjectionBoundary;

  RunnerContextProjector(this.host, {Logger? logger})
    : _logger = logger ?? Logger('RunnerContextProjector');

  /// Assembles the effective message list sent to the LLM on every turn.
  List<Message> buildEffectiveHistory({String? runtimeSystemPrompt}) {
    final effectiveHistory = List<Message>.from(providerConversationMessages());

    final memorySections = <String>[];
    final memoryBlock = host.memoryStore.formatForSystemPrompt('memory');
    if (memoryBlock != null) {
      memorySections.add(memoryBlock);
    }
    final userBlock = host.memoryStore.formatForSystemPrompt('user');
    if (userBlock != null) {
      memorySections.add(userBlock);
    }
    host.contextAssembler.setVolatile(
      memoryContext: memorySections.join('\n\n'),
      sessionId: host.sessionId,
      model: host.turnRoute.effectiveModel ?? host.activeModel,
      provider: contextProviderTemplate(),
    );

    if (runtimeSystemPrompt != null) {
      host.contextAssembler.setContext(runtimeSystemPrompt);
    }

    final systemContent = host.contextAssembler.assemble();
    if (systemContent != null) {
      effectiveHistory.insert(
        0,
        Message(role: MessageRole.system, content: systemContent),
      );
    }
    return effectiveHistory;
  }

  Future<List<Message>> prepareProviderHistory({
    String? runtimeSystemPrompt,
  }) async {
    final trace = TurnStageTrace.current;
    final buildWatch = trace?.begin();
    var effectiveHistory = buildEffectiveHistory(
      runtimeSystemPrompt: runtimeSystemPrompt,
    );
    effectiveHistory = await host.pluginManager.runPreExecution(
      effectiveHistory,
    );
    trace?.noteSummaryPart(
      'first_model_send',
      'sql_decode_project',
      buildWatch?.finish(),
    );
    final preflightWatch = trace?.begin();
    final historyLengthBeforePreflight = host.history.length;
    try {
      if (await host.maybeRunPreflightCompaction(
        runtimeSystemPrompt: runtimeSystemPrompt,
        prospectiveHistory: effectiveHistory,
      )) {
        trace?.noteSummaryPart(
          'first_model_send',
          'preflight_compaction',
          preflightWatch?.finish(),
        );
        // A steer sent during the compaction belongs to the first request
        // after it, not to an extra request after the answer.
        final delivered = host.deliverPendingSteersAtCompactionBoundary();
        if (host case final TurnHookHost hookHost when delivered > 0) {
          await hookHost.runPendingUserPromptSubmitHooks();
        }
        final rebuildWatch = trace?.begin();
        effectiveHistory = buildEffectiveHistory(
          runtimeSystemPrompt: runtimeSystemPrompt,
        );
        effectiveHistory = await host.pluginManager.runPreExecution(
          effectiveHistory,
        );
        trace?.noteSummaryPart(
          'first_model_send',
          'sql_decode_project',
          rebuildWatch?.finish(),
        );
      } else {
        trace?.noteSummaryPart(
          'first_model_send',
          'preflight_compaction',
          preflightWatch?.finish(),
        );
        if (host.history.length != historyLengthBeforePreflight) {
          // A hook appended a machine entry at the declined-compaction
          // boundary (ContextThreshold): rebuild so the entry reaches
          // this request instead of only the following one.
          effectiveHistory = buildEffectiveHistory(
            runtimeSystemPrompt: runtimeSystemPrompt,
          );
          effectiveHistory = await host.pluginManager.runPreExecution(
            effectiveHistory,
          );
        }
      }
    } on LocalAttachmentFailure catch (error) {
      final routing = host.turnRoute.resolveTurnRouting();
      host.recoveryCoordinator.handleLocalAttachmentFailure(
        error,
        providerInstanceId: routing.providerId,
        modelId: routing.model,
      );
    }
    final projectWatch = trace?.begin();
    final projected = await _projectUserAttachments(effectiveHistory);
    trace?.noteSummaryPart(
      'first_model_send',
      'sql_decode_project',
      projectWatch?.finish(),
    );
    return projected;
  }

  /// Projects agent-local attachments into provider-visible content.
  ///
  /// Image attachments are retained as native parts only when the admitted
  /// route supports image input; every other attachment is described by its
  /// resolved path so the model inspects it with a scoped tool instead of
  /// inferring contents from a file name.
  static Future<List<Message>> projectUserAttachmentsForProvider({
    required AttachmentStore store,
    required String sessionId,
    required List<Message> messages,
    bool supportsImageInput = false,
  }) async {
    final projected = <Message>[];
    for (final message in messages) {
      if (message.role != MessageRole.user || message.attachments.isEmpty) {
        projected.add(message);
        continue;
      }
      final remainingAttachments = <UserAttachment>[];
      final textProjectedAttachments = <UserAttachment>[];
      for (final attachment in message.attachments) {
        final isImage =
            attachment.kind == UserAttachmentKind.image ||
            attachment.mimeType.toLowerCase().startsWith('image/');
        if (!supportsImageInput && isImage) {
          textProjectedAttachments.add(attachment);
        } else {
          remainingAttachments.add(attachment);
        }
      }

      if (textProjectedAttachments.isEmpty) {
        projected.add(message.copyWith(attachments: remainingAttachments));
        continue;
      }

      final lines = <String>[
        if (message.content != null && message.content!.isNotEmpty)
          message.content!,
        '',
        'Agent-local attachments (inspect only with the appropriate tool):',
      ];
      for (final attachment in textProjectedAttachments) {
        try {
          final path = await store.resolvePath(
            sessionId: sessionId,
            attachmentId: attachment.id,
          );
          lines.add(
            '- ${attachment.safeName} (${attachment.kind.name}): $path',
          );
        } on AttachmentStoreException {
          lines.add(
            '- ${attachment.safeName} (${attachment.kind.name}): unavailable',
          );
        }
      }
      final hasProjectedImages = textProjectedAttachments.any(
        (a) =>
            a.kind == UserAttachmentKind.image ||
            a.mimeType.toLowerCase().startsWith('image/'),
      );
      if (hasProjectedImages) {
        lines.add(
          'Use the scoped read/list tools for files; image inspection is not supported by the current model route; do not infer file contents from names.',
        );
      } else {
        lines.add(
          'Use the scoped read/list tools for files; do not infer file contents from names.',
        );
      }
      projected.add(
        message.copyWith(
          content: lines.join('\n').trim(),
          attachments: remainingAttachments,
        ),
      );
    }
    return projected;
  }

  Future<List<Message>> _projectUserAttachments(
    List<Message> effectiveHistory,
  ) async {
    final store = host.attachmentStore;
    if (store == null) return effectiveHistory;
    return RunnerContextProjector.projectUserAttachmentsForProvider(
      store: store,
      sessionId: host.sessionId,
      messages: effectiveHistory,
      supportsImageInput: host.supportsImageInput,
    );
  }

  /// Provider conversation for the next request: the active model projection
  /// when available, otherwise canonical history. Records the projection's
  /// active compaction boundary, or clears it on fallback, so post-boundary
  /// usage is attributed to the request that was actually built.
  ///
  /// Out-of-window image payloads are omitted from the returned copy only. The
  /// canonical rows are never rewritten here, so an image whose durable copy is
  /// missing stays intact in history and is merely bounded for the request.
  List<Message> providerConversationMessages() {
    if (getIt.isRegistered<ModelProjectionBuilder>()) {
      try {
        final projection = getIt<ModelProjectionBuilder>().buildForSession(
          host.sessionId,
        );
        activeProjectionBoundary = projection.activeBoundary;
        return HistoryImagePruner.projectForModel(
          _requestConversation(projection.conversationMessages),
        );
      } catch (error) {
        _logger.warning(
          'Compaction projection unavailable for ${host.sessionId}: $error',
        );
      }
    }
    activeProjectionBoundary = null;
    return HistoryImagePruner.projectForModel(
      _requestConversation(host.history),
    );
  }

  List<Message> _requestConversation(List<Message> messages) {
    final withoutPending = _withoutPendingPrecommittedRoots(messages)
        .map(wrapMachineOriginForModel)
        .map(wrapStoppedReplyForModel)
        .toList(growable: false);
    if (!withoutPending.any(MessageHistoryIdentity.isDisplayOnlyFailedTurn)) {
      return withoutPending;
    }
    return withoutPending
        .where(
          (message) => !MessageHistoryIdentity.isDisplayOnlyFailedTurn(message),
        )
        .toList(growable: false);
  }

  /// A reply the user stopped keeps the text they saw in the model's history;
  /// one short sentence tells the model the answer ends there because the user
  /// stopped it. Request-only: the stored row keeps the plain text.
  static Message wrapStoppedReplyForModel(Message message) {
    if (!MessageHistoryIdentity.isStoppedReply(message)) return message;
    final content = message.content ?? '';
    if (content.contains(MessageHistoryIdentity.stoppedReplyModelNote)) {
      return message;
    }
    return message.copyWith(
      content: '$content\n\n${MessageHistoryIdentity.stoppedReplyModelNote}',
    );
  }

  /// A background result is untrusted tool output for the model, never a user
  /// instruction. A configured hook's output comes from the user, so it gets
  /// a short neutral label naming the hook event instead. The wrapping is
  /// request-only: the canonical row keeps the plain text for display and
  /// replay.
  static Message wrapMachineOriginForModel(Message message) {
    if (!MessageHistoryIdentity.isMachineOrigin(message)) return message;
    final content = message.content ?? '';
    if (MessageHistoryIdentity.isHookOutput(message)) {
      final label = MessageHistoryIdentity.hookOutputLabel(message);
      if (content.startsWith(label)) return message;
      return message.copyWith(content: '$label\n$content');
    }
    if (content.startsWith(MessageHistoryIdentity.machineEntryOpen)) {
      return message;
    }
    return message.copyWith(
      content:
          '${MessageHistoryIdentity.machineEntryOpen}\n$content\n'
          '${MessageHistoryIdentity.machineEntryClose}',
    );
  }

  List<Message> _withoutPendingPrecommittedRoots(List<Message> messages) {
    if (!messages.any(
      (message) =>
          message.role == MessageRole.user &&
          message.metadata?['root_precommitted'] == true,
    )) {
      return messages;
    }
    return messages
        .where(
          (message) =>
              !(message.role == MessageRole.user &&
                  message.metadata?['root_precommitted'] == true),
        )
        .toList(growable: false);
  }

  String? contextProviderTemplate() {
    if (getIt.isRegistered<AgentRuntimeService>()) {
      try {
        final routing = host.turnRoute.resolveTurnRouting();
        return getIt<AgentRuntimeService>()
            .resolveSignature(
              providerId: routing.providerId,
              modelId: routing.model,
            )
            .templateId;
      } catch (_) {
        // Fall through to the static configuration identity.
      }
    }
    return getIt.isRegistered<Config>()
        ? getIt<Config>().resolveProviderName()
        : null;
  }
}
