import 'dart:typed_data';

import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:equatable/equatable.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/recovered_draft_attachment.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';

enum DraftAttachmentSource { picker, paste, drop }

enum DraftAttachmentStatus { validating, uploading, ready, failed }

enum DraftAttachmentErrorKind {
  unsupported,
  tooLarge,
  tooMany,
  totalTooLarge,
  sendFailed,
  readFailed,

  /// The daemon refused a recovered file's re-admission (an expired or
  /// invalidated grant, or an ownership mismatch). The draft is kept intact.
  recoveryRefused,

  /// The hosted relay cannot mix a recovered file with fresh bytes
  /// (`recovery_hosted_mixed_unsupported`); nothing was sent.
  recoveryHostedMixed,

  /// The hosted route cannot mix restored files with new bytes at all, so the
  /// composer refuses before reading, assembling, or sending anything.
  recoveryHostedBlocked,

  /// A surfaced file has no replayable grant. The send is refused before
  /// dispatch instead of going out incomplete; the text and rows stay, and the
  /// blocked row remains removable.
  recoveryNotRestored,

  /// The daemon may already own a durable Stop/restart recovery for files this
  /// composer admitted, but this Client has not projected it yet. Resending
  /// those same rows would mint a second admission for the same bytes, so the
  /// send is paused until the recovery surfaces (or its attempt fails) instead
  /// of racing it.
  recoveryProjectionPending,
}

/// Transient, typed attachment rejection. Presentation localizes it with the
/// [limit] that was actually enforced; it is never part of a cached draft.
class DraftAttachmentError extends Equatable {
  const DraftAttachmentError(this.kind, {this.limit = 0});

  final DraftAttachmentErrorKind kind;

  /// Bytes for [DraftAttachmentErrorKind.tooLarge]/[DraftAttachmentErrorKind.totalTooLarge],
  /// a file count for [DraftAttachmentErrorKind.tooMany], unused otherwise.
  final int limit;

  @override
  List<Object?> get props => [kind, limit];
}

/// The one draft-attachment admission rule shared by the composer and the
/// inline editor. Limits come from the agent [Capability], falling back to the
/// canonical defaults when the agent advertises none.
abstract final class DraftAttachmentPolicy {
  static int maxFileBytes(Capability capability) => capability.attachmentMaxFileBytes > 0
      ? capability.attachmentMaxFileBytes
      : Capability.defaultAttachmentMaxFileBytes;

  static int maxFiles(Capability capability) => capability.attachmentMaxFilesPerMessage > 0
      ? capability.attachmentMaxFilesPerMessage
      : Capability.defaultAttachmentMaxFilesPerMessage;

  static int maxTotalBytes(Capability capability) => capability.attachmentMaxTotalBytesPerMessage > 0
      ? capability.attachmentMaxTotalBytesPerMessage
      : Capability.defaultAttachmentMaxTotalBytesPerMessage;

  /// Rejection for adding [nextBytes] to [existingCount] retained files of
  /// [existingBytes] total, or `null` when admissible.
  static DraftAttachmentError? check({
    required Capability capability,
    required int existingCount,
    required int existingBytes,
    required int nextBytes,
  }) {
    if (!capability.supportsAttachments) return const DraftAttachmentError(DraftAttachmentErrorKind.unsupported);
    final fileLimit = maxFileBytes(capability);
    if (nextBytes > fileLimit) return DraftAttachmentError(DraftAttachmentErrorKind.tooLarge, limit: fileLimit);
    final countLimit = maxFiles(capability);
    if (existingCount >= countLimit) return DraftAttachmentError(DraftAttachmentErrorKind.tooMany, limit: countLimit);
    final totalLimit = maxTotalBytes(capability);
    if (existingBytes + nextBytes > totalLimit) {
      return DraftAttachmentError(DraftAttachmentErrorKind.totalTooLarge, limit: totalLimit);
    }
    return null;
  }
}

class DraftAttachment extends Equatable {
  const DraftAttachment({
    required this.id,
    required this.name,
    required this.bytes,
    required this.source,
    this.status = DraftAttachmentStatus.validating,
    this.error,
  });

  final String id;
  final String name;
  final Uint8List bytes;
  final DraftAttachmentSource source;
  final DraftAttachmentStatus status;
  final String? error;

  int get sizeBytes => bytes.length;
  bool get isImage => RegExp(r'\.(png|jpe?g|gif|webp)$', caseSensitive: false).hasMatch(name);

  DraftAttachment copyWith({
    DraftAttachmentStatus? status,
    String? error,
    bool clearError = false,
  }) => DraftAttachment(
    id: id,
    name: name,
    bytes: bytes,
    source: source,
    status: status ?? this.status,
    error: clearError ? null : error ?? this.error,
  );

  @override
  List<Object?> get props => [id, name, sizeBytes, source, status, error];
}

class ConversationInputState extends Equatable {
  final bool isProcessing;
  final String? activeSessionId;
  final String? nextMessageProviderId;
  final String? nextMessageModel;
  final String? confirmedNextMessageProviderId;
  final String? confirmedNextMessageModel;
  final String? pendingNextMessageProviderId;
  final String? pendingNextMessageModel;
  final String? nextMessageThinkingMode;
  final List<DeviceWorkspace> availableWorkspaces;
  final DeviceWorkspace? selectedWorkspace;
  final bool isLoadingWorkspaces;
  final bool requiresWorkspace;
  final WorkspacePermissionMode permissionMode;
  final bool isLoadingPermissionMode;
  final DeviceSuspendedRequest? pendingSuspendedRequest;
  final RuntimeNotice? runtimeNotice;
  final SessionExecutionSnapshot? executionSnapshot;
  final SessionAttentionState? attentionState;
  final bool isAwaitingMessageAcceptance;
  final List<DraftAttachment> draftAttachments;

  /// Metadata-only files restored with Stop draft recovery for this scope.
  ///
  /// Their bytes stay in the daemon; the composer renders and removes them and
  /// never reads a file handle. A row whose grant was not linked yet renders as
  /// not restored instead of being silently sent or dropped.
  final List<RecoveredDraftAttachment> recoveredAttachments;

  /// Restored rows that can render an actual thumbnail retained by this Client.
  ///
  /// Empty for a cold Client, a second Client, or another device: those keep
  /// the labelled chip because the daemon payload is metadata only.
  final Set<String> restoredPreviewIds;
  final DraftAttachmentError? attachmentError;
  final List<CanonicalEvent> queuedMessages;
  final Set<String> queuedMutationRequestIds;
  final Set<String> pendingSteerCancellationRequestIds;
  final String? error;

  const ConversationInputState({
    this.isProcessing = false,
    this.activeSessionId,
    this.nextMessageProviderId,
    this.nextMessageModel,
    this.confirmedNextMessageProviderId,
    this.confirmedNextMessageModel,
    this.pendingNextMessageProviderId,
    this.pendingNextMessageModel,
    this.nextMessageThinkingMode,
    this.availableWorkspaces = const [],
    this.selectedWorkspace,
    this.isLoadingWorkspaces = false,
    this.requiresWorkspace = false,
    this.permissionMode = WorkspacePermissionMode.defaultMode,
    this.isLoadingPermissionMode = false,
    this.pendingSuspendedRequest,
    this.runtimeNotice,
    this.executionSnapshot,
    this.attentionState,
    this.isAwaitingMessageAcceptance = false,
    this.draftAttachments = const [],
    this.recoveredAttachments = const [],
    this.restoredPreviewIds = const {},
    this.attachmentError,
    this.queuedMessages = const [],
    this.queuedMutationRequestIds = const {},
    this.pendingSteerCancellationRequestIds = const {},
    this.error,
  });

  /// Projects the session-messages state into the composer's own state.
  ///
  /// The composer keeps its draft files, restored rows, and transient
  /// attachment feedback locally, so those are not taken from [state]; every
  /// other field is a direct projection.
  factory ConversationInputState.fromMessages(
    SessionMessagesState state, {
    bool isAwaitingMessageAcceptance = false,
  }) {
    return ConversationInputState(
      isProcessing: state.isProcessing,
      activeSessionId: state.activeSessionId,
      nextMessageProviderId: state.nextMessageProviderId,
      nextMessageModel: state.nextMessageModel,
      confirmedNextMessageProviderId: state.confirmedNextMessageProviderId,
      confirmedNextMessageModel: state.confirmedNextMessageModel,
      pendingNextMessageProviderId: state.pendingNextMessageProviderId,
      pendingNextMessageModel: state.pendingNextMessageModel,
      nextMessageThinkingMode: state.nextMessageThinkingMode,
      availableWorkspaces: state.availableWorkspaces,
      selectedWorkspace: state.selectedWorkspace,
      isLoadingWorkspaces: state.isLoadingWorkspaces,
      requiresWorkspace: state.requiresWorkspace,
      permissionMode: state.permissionMode,
      isLoadingPermissionMode: state.isLoadingPermissionMode,
      pendingSuspendedRequest: state.pendingSuspendedRequest,
      runtimeNotice: state.runtimeNotice,
      executionSnapshot: state.executionSnapshot,
      attentionState: state.attentionState,
      isAwaitingMessageAcceptance: isAwaitingMessageAcceptance,
      queuedMessages: state.queuedMessages,
      queuedMutationRequestIds: state.queuedMutationRequestIds,
      pendingSteerCancellationRequestIds: state.pendingSteerCancellationRequestIds,
      error: state.error,
    );
  }

  ConversationInputState copyWith({
    bool? isProcessing,
    String? activeSessionId,
    bool clearActiveSessionId = false,
    String? nextMessageProviderId,
    bool clearNextMessageProviderId = false,
    String? nextMessageModel,
    bool clearNextMessageModel = false,
    String? confirmedNextMessageProviderId,
    bool clearConfirmedNextMessageProviderId = false,
    String? confirmedNextMessageModel,
    bool clearConfirmedNextMessageModel = false,
    String? pendingNextMessageProviderId,
    bool clearPendingNextMessageProviderId = false,
    String? pendingNextMessageModel,
    bool clearPendingNextMessageModel = false,
    String? nextMessageThinkingMode,
    bool clearNextMessageThinkingMode = false,
    List<DeviceWorkspace>? availableWorkspaces,
    DeviceWorkspace? selectedWorkspace,
    bool clearSelectedWorkspace = false,
    bool? isLoadingWorkspaces,
    bool? requiresWorkspace,
    WorkspacePermissionMode? permissionMode,
    bool? isLoadingPermissionMode,
    DeviceSuspendedRequest? pendingSuspendedRequest,
    bool clearPendingSuspendedRequest = false,
    RuntimeNotice? runtimeNotice,
    bool clearRuntimeNotice = false,
    SessionExecutionSnapshot? executionSnapshot,
    bool clearExecutionSnapshot = false,
    SessionAttentionState? attentionState,
    bool clearAttentionState = false,
    bool? isAwaitingMessageAcceptance,
    List<DraftAttachment>? draftAttachments,
    List<RecoveredDraftAttachment>? recoveredAttachments,
    Set<String>? restoredPreviewIds,
    DraftAttachmentError? attachmentError,
    bool clearAttachmentError = false,
    List<CanonicalEvent>? queuedMessages,
    Set<String>? queuedMutationRequestIds,
    Set<String>? pendingSteerCancellationRequestIds,
    String? error,
    bool clearError = false,
  }) {
    return ConversationInputState(
      isProcessing: isProcessing ?? this.isProcessing,
      activeSessionId: clearActiveSessionId ? null : activeSessionId ?? this.activeSessionId,
      nextMessageProviderId: clearNextMessageProviderId ? null : nextMessageProviderId ?? this.nextMessageProviderId,
      nextMessageModel: clearNextMessageModel ? null : nextMessageModel ?? this.nextMessageModel,
      confirmedNextMessageProviderId: clearConfirmedNextMessageProviderId
          ? null
          : confirmedNextMessageProviderId ?? this.confirmedNextMessageProviderId,
      confirmedNextMessageModel: clearConfirmedNextMessageModel
          ? null
          : confirmedNextMessageModel ?? this.confirmedNextMessageModel,
      pendingNextMessageProviderId: clearPendingNextMessageProviderId
          ? null
          : pendingNextMessageProviderId ?? this.pendingNextMessageProviderId,
      pendingNextMessageModel: clearPendingNextMessageModel
          ? null
          : pendingNextMessageModel ?? this.pendingNextMessageModel,
      nextMessageThinkingMode: clearNextMessageThinkingMode
          ? null
          : nextMessageThinkingMode ?? this.nextMessageThinkingMode,
      availableWorkspaces: availableWorkspaces ?? this.availableWorkspaces,
      selectedWorkspace: clearSelectedWorkspace ? null : selectedWorkspace ?? this.selectedWorkspace,
      isLoadingWorkspaces: isLoadingWorkspaces ?? this.isLoadingWorkspaces,
      requiresWorkspace: requiresWorkspace ?? this.requiresWorkspace,
      permissionMode: permissionMode ?? this.permissionMode,
      isLoadingPermissionMode: isLoadingPermissionMode ?? this.isLoadingPermissionMode,
      pendingSuspendedRequest: clearPendingSuspendedRequest
          ? null
          : pendingSuspendedRequest ?? this.pendingSuspendedRequest,
      runtimeNotice: clearRuntimeNotice ? null : runtimeNotice ?? this.runtimeNotice,
      executionSnapshot: clearExecutionSnapshot ? null : executionSnapshot ?? this.executionSnapshot,
      attentionState: clearAttentionState ? null : attentionState ?? this.attentionState,
      isAwaitingMessageAcceptance: isAwaitingMessageAcceptance ?? this.isAwaitingMessageAcceptance,
      draftAttachments: draftAttachments ?? this.draftAttachments,
      recoveredAttachments: recoveredAttachments ?? this.recoveredAttachments,
      restoredPreviewIds: restoredPreviewIds ?? this.restoredPreviewIds,
      attachmentError: clearAttachmentError ? null : attachmentError ?? this.attachmentError,
      queuedMessages: queuedMessages ?? this.queuedMessages,
      queuedMutationRequestIds: queuedMutationRequestIds ?? this.queuedMutationRequestIds,
      pendingSteerCancellationRequestIds: pendingSteerCancellationRequestIds ?? this.pendingSteerCancellationRequestIds,
      error: clearError ? null : error ?? this.error,
    );
  }

  @override
  List<Object?> get props => [
    isProcessing,
    activeSessionId,
    nextMessageProviderId,
    nextMessageModel,
    confirmedNextMessageProviderId,
    confirmedNextMessageModel,
    pendingNextMessageProviderId,
    pendingNextMessageModel,
    nextMessageThinkingMode,
    availableWorkspaces,
    selectedWorkspace,
    isLoadingWorkspaces,
    requiresWorkspace,
    permissionMode,
    isLoadingPermissionMode,
    pendingSuspendedRequest,
    runtimeNotice,
    executionSnapshot,
    attentionState,
    isAwaitingMessageAcceptance,
    draftAttachments,
    recoveredAttachments,
    restoredPreviewIds,
    attachmentError,
    queuedMessages,
    queuedMutationRequestIds,
    pendingSteerCancellationRequestIds,
    error,
  ];
}
