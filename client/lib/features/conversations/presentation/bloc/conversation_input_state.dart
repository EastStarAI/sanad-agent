import 'dart:typed_data';

import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:equatable/equatable.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';

enum DraftAttachmentSource { picker, paste, drop, recovered }

enum DraftAttachmentStatus { validating, uploading, ready, failed }

enum DraftAttachmentErrorKind { unsupported, tooLarge, tooMany, totalTooLarge, sendFailed, readFailed }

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

/// Per-item outcome of one draft attachment admission attempt.
///
/// The cubit still emits the same UI state as before; this typed result lets a
/// caller route a batch without inferring outcomes from shared error/text state.
enum DraftAttachmentAdmissionKind { added, duplicate, rejected }

class DraftAttachmentAdmission {
  const DraftAttachmentAdmission.added()
    : kind = DraftAttachmentAdmissionKind.added,
      error = null;

  const DraftAttachmentAdmission.duplicate()
    : kind = DraftAttachmentAdmissionKind.duplicate,
      error = null;

  const DraftAttachmentAdmission.rejected(DraftAttachmentError this.error)
    : kind = DraftAttachmentAdmissionKind.rejected;

  final DraftAttachmentAdmissionKind kind;
  final DraftAttachmentError? error;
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
    this.uploadProgress,
  });

  final String id;
  final String name;
  final Uint8List bytes;
  final DraftAttachmentSource source;
  final DraftAttachmentStatus status;
  final String? error;

  /// Hosted upload progress in 0..1; `null` means indeterminate (the local
  /// single-request admission path or a not-yet-started transfer). Transient
  /// like [status], never persisted in the draft cache.
  final double? uploadProgress;

  int get sizeBytes => bytes.length;
  bool get isImage => RegExp(r'\.(png|jpe?g|gif|webp)$', caseSensitive: false).hasMatch(name);

  /// A failed file with no bytes cannot be sent or retried: the rail names it
  /// unavailable and Send/Enter explain that the user must remove it.
  bool get isUnavailable => status == DraftAttachmentStatus.failed && bytes.isEmpty;

  DraftAttachment copyWith({
    DraftAttachmentStatus? status,
    String? error,
    bool clearError = false,
    double? uploadProgress,
    bool clearUploadProgress = false,
  }) => DraftAttachment(
    id: id,
    name: name,
    bytes: bytes,
    source: source,
    status: status ?? this.status,
    error: clearError ? null : error ?? this.error,
    uploadProgress: clearUploadProgress ? null : uploadProgress ?? this.uploadProgress,
  );

  @override
  List<Object?> get props => [id, name, sizeBytes, source, status, error, uploadProgress];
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
  final List<DeviceSuspendedRequest> pendingSuspendedRequests;
  final RuntimeNotice? runtimeNotice;
  final SessionExecutionSnapshot? executionSnapshot;
  final SessionAttentionState? attentionState;
  final bool isAwaitingMessageAcceptance;

  /// True from the submit gesture until attachment admission/dispatch
  /// settles or the authoritative acceptance wait begins. Cubit-owned so a
  /// draft-cache snapshot can never clear the send button's sending state
  /// while an upload is still in flight.
  final bool isSubmittingMessage;
  final List<DraftAttachment> draftAttachments;
  final DraftAttachmentError? attachmentError;
  final List<CanonicalEvent> queuedMessages;
  final Set<String> queuedMutationRequestIds;
  final Set<String> pendingSteerCancellationRequestIds;
  final Set<String> pendingSteerSendNowInFlightMessageIds;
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
    this.pendingSuspendedRequests = const [],
    this.runtimeNotice,
    this.executionSnapshot,
    this.attentionState,
    this.isAwaitingMessageAcceptance = false,
    this.isSubmittingMessage = false,
    this.draftAttachments = const [],
    this.attachmentError,
    this.queuedMessages = const [],
    this.queuedMutationRequestIds = const {},
    this.pendingSteerCancellationRequestIds = const {},
    this.pendingSteerSendNowInFlightMessageIds = const {},
    this.error,
  });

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
    List<DeviceSuspendedRequest>? pendingSuspendedRequests,
    bool clearPendingSuspendedRequest = false,
    RuntimeNotice? runtimeNotice,
    bool clearRuntimeNotice = false,
    SessionExecutionSnapshot? executionSnapshot,
    bool clearExecutionSnapshot = false,
    SessionAttentionState? attentionState,
    bool clearAttentionState = false,
    bool? isAwaitingMessageAcceptance,
    bool? isSubmittingMessage,
    List<DraftAttachment>? draftAttachments,
    DraftAttachmentError? attachmentError,
    bool clearAttachmentError = false,
    List<CanonicalEvent>? queuedMessages,
    Set<String>? queuedMutationRequestIds,
    Set<String>? pendingSteerCancellationRequestIds,
    Set<String>? pendingSteerSendNowInFlightMessageIds,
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
      pendingSuspendedRequests: pendingSuspendedRequests ?? (clearPendingSuspendedRequest ? const [] : this.pendingSuspendedRequests),
      runtimeNotice: clearRuntimeNotice ? null : runtimeNotice ?? this.runtimeNotice,
      executionSnapshot: clearExecutionSnapshot ? null : executionSnapshot ?? this.executionSnapshot,
      attentionState: clearAttentionState ? null : attentionState ?? this.attentionState,
      isAwaitingMessageAcceptance: isAwaitingMessageAcceptance ?? this.isAwaitingMessageAcceptance,
      isSubmittingMessage: isSubmittingMessage ?? this.isSubmittingMessage,
      draftAttachments: draftAttachments ?? this.draftAttachments,
      attachmentError: clearAttachmentError ? null : attachmentError ?? this.attachmentError,
      queuedMessages: queuedMessages ?? this.queuedMessages,
      queuedMutationRequestIds: queuedMutationRequestIds ?? this.queuedMutationRequestIds,
      pendingSteerCancellationRequestIds: pendingSteerCancellationRequestIds ?? this.pendingSteerCancellationRequestIds,
      pendingSteerSendNowInFlightMessageIds:
          pendingSteerSendNowInFlightMessageIds ?? this.pendingSteerSendNowInFlightMessageIds,
      error: clearError ? null : error ?? this.error,
    );
  }

  List<DeviceSuspendedRequest> get effectivePendingSuspendedRequests => pendingSuspendedRequests.isNotEmpty
      ? pendingSuspendedRequests
      : (pendingSuspendedRequest != null ? [pendingSuspendedRequest!] : const []);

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
    pendingSuspendedRequests,
    runtimeNotice,
    executionSnapshot,
    attentionState,
    isAwaitingMessageAcceptance,
    isSubmittingMessage,
    draftAttachments,
    attachmentError,
    queuedMessages,
    queuedMutationRequestIds,
    pendingSteerCancellationRequestIds,
    pendingSteerSendNowInFlightMessageIds,
    error,
  ];
}
