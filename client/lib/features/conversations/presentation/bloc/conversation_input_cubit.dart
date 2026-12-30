import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import 'package:sanad_client/features/conversations/presentation/bloc/session_workspace_coordinator.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_draft.dart';
import 'package:sanad_client/features/conversations/domain/models/recovered_draft_attachments.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/turn_replay_result.dart';
import 'package:sanad_client/features/conversations/domain/models/session_fork_result.dart';

import 'conversation_input_state.dart';
import 'conversation_input_suspended_answers.dart';
import 'recovered_draft_attachment_adoption.dart';
import 'session_messages_cubit.dart';
import 'session_messages_state.dart';

class ConversationInputCubit extends Cubit<ConversationInputState>
    with ConversationInputSuspendedAnswers {
  static const missingProviderModelError = 'Select a provider and model before sending a message.';

  @override
  final SessionMessagesCubit messagesCubit;
  StreamSubscription? _messagesSubscription;
  /// Draft attachments per device/session scope. The attachment error is
  /// transient feedback and is deliberately not part of this cache.
  final Map<String, List<DraftAttachment>> _draftsByScope = {};
  String _draftScope = '';
  final UserAttachmentMediaLoader Function(String deviceId)? _attachmentMediaLoaderFor;
  StreamSubscription<RecoveredDraftAttachments>? _recoveredAttachmentsSubscription;
  StreamSubscription<({String deviceId, String sessionId})>? _deletedSessionsSubscription;
  late final RecoveredDraftAttachmentAdopter _recoveredAttachmentAdopter;

  /// True from the submit gesture until admission/dispatch settles. Cubit-owned
  /// so draft snapshots cannot clear the sending indicator mid-upload.
  bool _isSubmitting = false;
  String? _submittedOriginScope;
  String? _submittedCreatedSessionId;
  String? _submittingScope;
  Set<String> _submittingIds = {};
  Set<String> _failedSubmissionIds = {};

  ConversationInputCubit({
    required this.messagesCubit,
    UserAttachmentMediaLoader Function(String deviceId)? attachmentMediaLoaderFor,
    Stream<({String deviceId, String sessionId})>? deletedSessions,
  }) : _attachmentMediaLoaderFor = attachmentMediaLoaderFor,
       super(_stateFromMessages(messagesCubit.state)) {
    _recoveredAttachmentAdopter = RecoveredDraftAttachmentAdopter(
      readScopeAttachments: _scopeAttachments,
      writeScopeAttachments: _setScopeAttachments,
      addAttachment: ({
        required name,
        required bytes,
        required source,
        required capability,
        required scope,
      }) => addDraftAttachment(
        name: name,
        bytes: bytes,
        source: source,
        capability: capability,
        scope: scope,
      ),
      reportRejection: (scope, error) {
        if (!isClosed && scope == _draftScope) emit(state.copyWith(attachmentError: error));
      },
      isClosed: () => isClosed,
      scopeKeyFor: (agentId, sessionId) => draftScopeKey(deviceId: agentId, sessionId: sessionId),
      attachmentMediaLoaderFor: _attachmentMediaLoaderFor,
    );
    _recoveredAttachmentsSubscription = messagesCubit.recoveredDraftAttachments.listen(
      (recovered) => unawaited(_recoveredAttachmentAdopter.adopt(recovered)),
    );
    _deletedSessionsSubscription = deletedSessions?.listen((deleted) {
      _recoveredAttachmentAdopter.cancelScope(
        draftScopeKey(deviceId: deleted.deviceId, sessionId: deleted.sessionId),
      );
    });
    _messagesSubscription = messagesCubit.stream.listen((state) {
      final movedAttachments = _moveSubmittedToCreatedSessionScope(state.activeSessionId);
      emit(
        _stateFromMessages(
          state,
          isAwaitingMessageAcceptance: this.state.isAwaitingMessageAcceptance,
          isSubmittingMessage: _isSubmitting,
        ).copyWith(
          draftAttachments: movedAttachments ?? this.state.draftAttachments,
          attachmentError: this.state.attachmentError,
        ),
      );
    });
  }

  /// Moves in-flight submitted attachments from a New-conversation scope to
  /// the session it created, so the composer keeps showing the uploading image
  /// after navigation rebinds the draft scope. Returns the new active list when
  /// the moved scope is the active one.
  List<DraftAttachment>? _moveSubmittedToCreatedSessionScope(String? activeSessionId) {
    final submittingScope = _submittingScope;
    if (!_isSubmitting || submittingScope == null) return null;
    final recordedCreatedId = _submittedCreatedSessionId;
    if (recordedCreatedId == null || activeSessionId == null || activeSessionId.trim() != recordedCreatedId) {
      return null;
    }
    final created = _createdSessionScope(submittingScope);
    if (created == null) return null;
    final source = _scopeAttachments(submittingScope);
    final moving = source.where((item) => _submittingIds.contains(item.id)).toList(growable: false);
    if (moving.isEmpty) return null;
    final remaining = List<DraftAttachment>.unmodifiable(
      source.where((item) => !_submittingIds.contains(item.id)),
    );
    final target = _scopeAttachments(created);
    final present = target.map((item) => item.id).toSet();
    final targetNext = List<DraftAttachment>.unmodifiable([
      ...target,
      ...moving.where((item) => !present.contains(item.id)),
    ]);
    if (remaining.isEmpty) {
      _draftsByScope.remove(submittingScope);
    } else {
      _draftsByScope[submittingScope] = remaining;
    }
    _submittingScope = created;
    if (created == _draftScope) {
      return targetNext;
    }
    _draftsByScope[created] = targetNext;
    if (submittingScope == _draftScope) {
      _draftScope = created;
      _draftsByScope.remove(created);
      return targetNext;
    }
    return null;
  }

  /// The draft scope key for a device/session (New conversation when
  /// [sessionId] is empty).
  static String draftScopeKey({required String? deviceId, required String? sessionId}) =>
      '${deviceId ?? ''}\u0000${sessionId ?? ''}';

  /// The draft scope the composer is currently bound to.
  String get draftScope => _draftScope;

  /// Draft attachments currently retained for [scope].
  List<DraftAttachment> scopedDraftAttachments(String scope) => _scopeAttachments(scope);

  /// First typed rejection that would occur if [attachments] were all added to
  /// [scope] right now, without mutating any state.
  ///
  /// Duplicates of already retained content are skipped, matching
  /// [addDraftAttachment]'s dedupe behavior.
  DraftAttachmentError? preflightDraftAttachments({
    required List<({String name, Uint8List bytes})> attachments,
    required Capability capability,
    String? scope,
  }) {
    final target = scope ?? _draftScope;
    final current = _scopeAttachments(target);
    final seenBytes = [for (final item in current) item.bytes];
    var count = current.length;
    var totalBytes = current.fold<int>(0, (sum, item) => sum + item.sizeBytes);
    for (final attachment in attachments) {
      final duplicate = seenBytes.any(
        (bytes) =>
            bytes.length == attachment.bytes.length &&
            sha256.convert(bytes) == sha256.convert(attachment.bytes),
      );
      if (duplicate) continue;
      final rejection = DraftAttachmentPolicy.check(
        capability: capability,
        existingCount: count,
        existingBytes: totalBytes,
        nextBytes: attachment.bytes.length,
      );
      if (rejection != null) return rejection;
      count += 1;
      totalBytes += attachment.bytes.length;
      seenBytes.add(attachment.bytes);
    }
    return null;
  }

  void setDraftScope({required String? deviceId, required String? sessionId}) {
    final nextScope = draftScopeKey(deviceId: deviceId, sessionId: sessionId);
    if (nextScope == _draftScope) return;
    if (_isSubmitting &&
        _draftScope == _submittingScope &&
        nextScope == _submittedOriginScope) {
      return;
    }
    if (_draftScope.isNotEmpty) {
      _draftsByScope[_draftScope] = state.draftAttachments;
    }
    _draftScope = nextScope;
    emit(
      state.copyWith(
        draftAttachments: _draftsByScope[nextScope] ?? const [],
        clearAttachmentError: true,
      ),
    );
  }

  void setMessageAcceptancePending(bool isPending) {
    if (state.isAwaitingMessageAcceptance == isPending) return;
    emit(state.copyWith(isAwaitingMessageAcceptance: isPending));
  }

  Future<DraftAttachmentAdmission> addDraftAttachment({
    required String name,
    required Uint8List bytes,
    required DraftAttachmentSource source,
    required Capability capability,
    String? scope,
  }) async {
    // A multi-file paste/drop completes into the scope that started it, even
    // when the composer rebinds to another conversation while files are read.
    final target = scope ?? _draftScope;
    final current = _scopeAttachments(target);
    final rejection = DraftAttachmentPolicy.check(
      capability: capability,
      existingCount: current.length,
      existingBytes: current.fold<int>(0, (sum, item) => sum + item.sizeBytes),
      nextBytes: bytes.length,
    );
    if (rejection != null) {
      if (target == _draftScope) emit(state.copyWith(attachmentError: rejection));
      return DraftAttachmentAdmission.rejected(rejection);
    }
    // The same file pasted or dropped twice stays one attachment.
    if (_containsSameContent(current, bytes)) {
      return const DraftAttachmentAdmission.duplicate();
    }
    final item = DraftAttachment(
      id: const Uuid().v4(),
      name: _safeDraftName(name),
      bytes: bytes,
      source: source,
    );
    _setScopeAttachments(target, [...current, item]);
    if (target == _draftScope) emit(state.copyWith(clearAttachmentError: true));
    await Future<void>.delayed(Duration.zero);
    if (isClosed) return const DraftAttachmentAdmission.added();
    _setScopeAttachments(target, [
      for (final attachment in _scopeAttachments(target))
        attachment.id == item.id
            ? attachment.copyWith(
                status: DraftAttachmentStatus.ready,
                clearError: true,
              )
            : attachment,
    ]);
    return const DraftAttachmentAdmission.added();
  }

  /// Returns the files of one applied draft recovery to their own draft
  /// scope through [RecoveredDraftAttachmentAdopter], which owns the
  /// descriptor-first admission checks and the in-flight read cancellation.
  ///
  /// shortcut: the recovered bytes live in memory only, so a Client restart
  /// before sending keeps the persisted recovered text but not these files.
  Future<void> adoptRecoveredAttachments(RecoveredDraftAttachments recovered) =>
      _recoveredAttachmentAdopter.adopt(recovered);

  void removeDraftAttachment(String id) {
    emit(
      state.copyWith(
        draftAttachments: List.unmodifiable(
          state.draftAttachments.where((attachment) => attachment.id != id),
        ),
        clearAttachmentError: true,
      ),
    );
  }

  void setAttachmentError(DraftAttachmentError error) {
    emit(state.copyWith(attachmentError: error));
  }

  void clearAttachmentError() {
    emit(state.copyWith(clearAttachmentError: true));
  }

  void retryDraftAttachment(String id) {
    if (_isSubmitting) return;
    if (!state.draftAttachments.any(
      (attachment) => attachment.id == id && attachment.status == DraftAttachmentStatus.failed,
    )) {
      return;
    }
    _failedSubmissionIds.remove(id);
    emit(
      state.copyWith(
        draftAttachments: List.unmodifiable([
          for (final attachment in state.draftAttachments)
            attachment.id == id && attachment.status == DraftAttachmentStatus.failed
                ? attachment.copyWith(
                    status: DraftAttachmentStatus.ready,
                    clearError: true,
                    clearUploadProgress: true,
                  )
                : attachment,
        ]),
        clearAttachmentError: true,
      ),
    );
  }

  /// Manual Retry from a failed tile: re-arms only the images that failed in
  /// the same failed submission batch, so the full retained message can be
  /// re-dispatched once through the same save/acceptance path as Send.
  void retryFailedSubmission(String id) {
    if (_isSubmitting) return;
    if (!state.draftAttachments.any(
      (attachment) => attachment.id == id && attachment.status == DraftAttachmentStatus.failed,
    )) {
      return;
    }
    final targets = _failedSubmissionIds.contains(id) ? Set<String>.of(_failedSubmissionIds) : <String>{id};
    _failedSubmissionIds.removeAll(targets);
    emit(
      state.copyWith(
        draftAttachments: List.unmodifiable([
          for (final attachment in state.draftAttachments)
            attachment.isImage &&
                    attachment.status == DraftAttachmentStatus.failed &&
                    targets.contains(attachment.id)
                ? attachment.copyWith(
                    status: DraftAttachmentStatus.ready,
                    clearError: true,
                    clearUploadProgress: true,
                  )
                : attachment,
        ]),
        clearAttachmentError: true,
      ),
    );
  }

  static bool _containsSameContent(List<DraftAttachment> attachments, Uint8List bytes) {
    final sameSize = attachments.where((item) => item.bytes.length == bytes.length).toList(growable: false);
    if (sameSize.isEmpty) return false;
    final digest = sha256.convert(bytes);
    return sameSize.any((item) => sha256.convert(item.bytes) == digest);
  }

  static String _safeDraftName(String input) {
    final name = input.split(RegExp(r'[/\\]')).last.trim();
    return name.isEmpty || name == '.' || name == '..' ? 'attachment' : name;
  }

  /// The route whose resolved thinking control cannot carry a selection.
  ///
  /// Published by the route's thinking selector once it resolves the
  /// authoritative descriptor (`noControl` or `unknown`). It is not emitted as
  /// state and never touches stored thinking preferences.
  ({String providerId, String modelId})? _routeWithoutThinkingControl;

  /// Records whether the resolved thinking control for the route
  /// [providerId]/[modelId] can carry a user selection.
  void reportRouteThinkingAdmission({
    required String? providerId,
    required String? modelId,
    required bool admitsSelection,
  }) {
    final provider = providerId?.trim();
    final model = modelId?.trim();
    if (provider == null || provider.isEmpty || model == null || model.isEmpty) {
      return;
    }
    _routeWithoutThinkingControl = admitsSelection ? null : (providerId: provider, modelId: model);
  }

  /// Whether the next send targets a route whose control offers no selection,
  /// so the hidden carried-over thinking value must not be sent or persisted.
  bool _routeOmitsThinking() {
    final route = _routeWithoutThinkingControl;
    return route != null &&
        route.providerId == state.nextMessageProviderId?.trim() &&
        route.modelId == state.nextMessageModel?.trim();
  }

  Future<void> sendMessage(
    String text, {
    MessageDeliveryIntent intent = MessageDeliveryIntent.auto,
    SendLatencyStamp? sendStamp,
  }) async {
    final trimmedText = text.trim();
    final attachments = state.draftAttachments;
    final submittedScope = _draftScope;
    final submittedIds = attachments.map((attachment) => attachment.id).toSet();
    if (trimmedText.isEmpty && attachments.isEmpty) return;
    if (_isSubmitting) return;
    if (!_hasText(state.nextMessageProviderId) || !_hasText(state.nextMessageModel)) {
      emit(state.copyWith(error: missingProviderModelError));
      return;
    }
    if (state.requiresWorkspace && state.selectedWorkspace == null) {
      emit(state.copyWith(error: 'Select a workspace before sending your first Sanad Agent message.'));
      return;
    }
    if (attachments.any((attachment) => attachment.status != DraftAttachmentStatus.ready)) {
      return;
    }

    // Sending is a new user action: earlier rejection feedback is stale. The
    // image upload state and the sending state start synchronously after the
    // guards and before the first await, so an early error can never leave a
    // stuck uploading tile.
    _isSubmitting = true;
    _submittedOriginScope = submittedScope;
    _submittedCreatedSessionId = null;
    _submittingScope = submittedScope;
    _submittingIds = submittedIds;
    _failedSubmissionIds = {};
    final stagedAttachments = List<DraftAttachment>.unmodifiable([
      for (final attachment in attachments)
        attachment.isImage
            ? attachment.copyWith(
                status: DraftAttachmentStatus.uploading,
                clearError: true,
                clearUploadProgress: true,
              )
            : attachment,
    ]);
    if (submittedScope == _draftScope) {
      emit(
        state.copyWith(
          draftAttachments: stagedAttachments,
          isSubmittingMessage: true,
          clearAttachmentError: true,
        ),
      );
    } else {
      _draftsByScope[submittedScope] = stagedAttachments;
      emit(state.copyWith(isSubmittingMessage: true, clearAttachmentError: true));
    }

    void reportProgress(int fileIndex, double progress) {
      if (isClosed || !_isSubmitting) return;
      if (fileIndex < 0 || fileIndex >= attachments.length) return;
      final submitted = attachments[fileIndex];
      if (!submitted.isImage) return;
      _updateSubmittedAttachment(
        submitted.id,
        (attachment) => attachment.copyWith(
          status: DraftAttachmentStatus.uploading,
          uploadProgress: progress.clamp(0.0, 1.0).toDouble(),
        ),
      );
    }

    try {
      final accepted = await messagesCubit.sendMessage(
        trimmedText,
        intent: intent,
        omitThinkingMode: _routeOmitsThinking(),
        sendStamp: sendStamp,
        attachments: [
          for (final attachment in attachments)
            {
              'name': attachment.name,
              'size_bytes': attachment.sizeBytes,
              'sha256': sha256.convert(attachment.bytes).toString(),
              'data_base64': base64Encode(attachment.bytes),
            },
        ],
        onAttachmentUploadProgress: reportProgress,
        onSessionCreated: (sessionId) => _submittedCreatedSessionId = sessionId,
      );
      if (!accepted && attachments.isNotEmpty) {
        _settleSubmissionFailure(
          submittedScope: submittedScope,
          submittedIds: submittedIds,
          errorText: null,
        );
      } else if (accepted && attachments.isNotEmpty) {
        _recoveredAttachmentAdopter.cancelScope(submittedScope);
        _settleSubmissionSuccess(submittedIds);
      } else {
        if (accepted) _recoveredAttachmentAdopter.cancelScope(submittedScope);
        _isSubmitting = false;
        _submittedOriginScope = null;
        _submittedCreatedSessionId = null;
        _submittingScope = null;
        _submittingIds = {};
        emit(state.copyWith(isSubmittingMessage: false));
      }
    } catch (e) {
      _settleSubmissionFailure(
        submittedScope: submittedScope,
        submittedIds: submittedIds,
        errorText: e.toString(),
      );
    }
  }

  void _updateSubmittedAttachment(
    String id,
    DraftAttachment Function(DraftAttachment) update,
  ) {
    var activeChanged = false;
    final active = [
      for (final attachment in state.draftAttachments)
        if (attachment.id == id)
          (() {
            activeChanged = true;
            return update(attachment);
          })()
        else
          attachment,
    ];
    for (final key in _draftsByScope.keys.toList(growable: false)) {
      final cached = _draftsByScope[key]!;
      if (!cached.any((attachment) => attachment.id == id)) continue;
      _draftsByScope[key] = List.unmodifiable([
        for (final attachment in cached) attachment.id == id ? update(attachment) : attachment,
      ]);
    }
    if (activeChanged) {
      emit(state.copyWith(draftAttachments: List.unmodifiable(active)));
    }
  }

  void _settleSubmissionSuccess(Set<String> submittedIds) {
    final activeRemaining = List<DraftAttachment>.unmodifiable(
      state.draftAttachments.where((item) => !submittedIds.contains(item.id)),
    );
    for (final key in _draftsByScope.keys.toList(growable: false)) {
      final cached = _draftsByScope[key]!;
      final remaining = cached.where((item) => !submittedIds.contains(item.id)).toList(growable: false);
      if (remaining.isEmpty) {
        _draftsByScope.remove(key);
      } else if (remaining.length != cached.length) {
        _draftsByScope[key] = List.unmodifiable(remaining);
      }
    }
    _isSubmitting = false;
    _submittedOriginScope = null;
    _submittedCreatedSessionId = null;
    _submittingScope = null;
    _submittingIds = {};
    _failedSubmissionIds = {};
    emit(
      state.copyWith(
        draftAttachments: activeRemaining,
        isSubmittingMessage: false,
        clearAttachmentError: activeRemaining.isEmpty,
      ),
    );
  }

  void _settleSubmissionFailure({
    required String submittedScope,
    required Set<String> submittedIds,
    required String? errorText,
  }) {
    // A refused first send in a New conversation has already created the
    // session and moved the text there: the attachments move with it, so
    // nothing submitted stays behind in the New draft.
    final createdScope = _createdSessionScope(submittedScope);
    if (createdScope != null) {
      _moveDraftAttachments(submittedIds, from: submittedScope, to: createdScope);
    }
    DraftAttachment markFailed(DraftAttachment attachment) =>
        attachment.isImage && submittedIds.contains(attachment.id)
            ? attachment.copyWith(
                status: DraftAttachmentStatus.failed,
                clearError: true,
                clearUploadProgress: true,
              )
            : attachment;
    final active = List<DraftAttachment>.unmodifiable(state.draftAttachments.map(markFailed));
    for (final key in _draftsByScope.keys.toList(growable: false)) {
      _draftsByScope[key] = List.unmodifiable(_draftsByScope[key]!.map(markFailed));
    }
    _failedSubmissionIds = {
      for (final attachment in [
        ...active,
        for (final cached in _draftsByScope.values) ...cached,
      ])
        if (attachment.isImage && submittedIds.contains(attachment.id)) attachment.id,
    };
    _isSubmitting = false;
    _submittedOriginScope = null;
    _submittedCreatedSessionId = null;
    _submittingScope = null;
    _submittingIds = {};
    final activeScopeOwnsSubmission = _draftScope == submittedScope || _draftScope == createdScope;
    emit(
      state.copyWith(
        draftAttachments: active,
        isSubmittingMessage: false,
        isAwaitingMessageAcceptance: false,
        attachmentError: activeScopeOwnsSubmission
            ? const DraftAttachmentError(DraftAttachmentErrorKind.sendFailed)
            : state.attachmentError,
        error: errorText,
      ),
    );
  }

  /// The scope of the session a New-conversation send at [submittedScope]
  /// created, or `null` when the send targeted an existing session or created
  /// none.
  String? _createdSessionScope(String submittedScope) {
    final separator = submittedScope.indexOf('\u0000');
    if (separator < 0 || separator != submittedScope.length - 1) return null;
    final created = _submittedCreatedSessionId?.trim();
    if (created == null || created.isEmpty) return null;
    return '${submittedScope.substring(0, separator)}\u0000$created';
  }

  List<DraftAttachment> _scopeAttachments(String scope) =>
      scope == _draftScope ? state.draftAttachments : _draftsByScope[scope] ?? const [];

  void _setScopeAttachments(String scope, List<DraftAttachment> attachments) {
    final value = List<DraftAttachment>.unmodifiable(attachments);
    if (scope == _draftScope) {
      emit(state.copyWith(draftAttachments: value));
    } else if (value.isEmpty) {
      _draftsByScope.remove(scope);
    } else {
      _draftsByScope[scope] = value;
    }
  }

  /// Moves the attachments with [ids] from scope [from] to scope [to],
  /// wherever each scope currently lives (the active state or the cache).
  void _moveDraftAttachments(Set<String> ids, {required String from, required String to}) {
    final source = _scopeAttachments(from);
    final moving = source.where((item) => ids.contains(item.id)).toList(growable: false);
    if (moving.isEmpty) return;
    _setScopeAttachments(from, source.where((item) => !ids.contains(item.id)).toList(growable: false));
    final target = _scopeAttachments(to);
    final present = target.map((item) => item.id).toSet();
    _setScopeAttachments(to, [...target, ...moving.where((item) => !present.contains(item.id))]);
  }

  /// Applies the daemon-owned route, preserving user intent unless the caller
  /// has just completed provider setup and owns the authoritative replacement.
  void initializeProviderSelection({
    String? providerId,
    String? model,
    bool replaceExisting = false,
  }) {
    if (!replaceExisting && _hasText(state.nextMessageProviderId) && _hasText(state.nextMessageModel)) {
      return;
    }
    if (!_hasText(providerId) || !_hasText(model)) return;
    messagesCubit.setNextMessagePreferences(
      providerId: providerId!.trim(),
      model: model!.trim(),
    );
  }

  static bool _hasText(String? value) => value?.trim().isNotEmpty == true;

  Future<void> steerMessage(String text, {required String requestId}) async {
    try {
      await messagesCubit.steerMessage(text, requestId: requestId);
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  Future<void> deleteQueuedMessage({required String requestId}) =>
      messagesCubit.deleteQueuedMessage(requestId: requestId);

  Future<void> cancelPendingSteer({required String requestId}) =>
      messagesCubit.cancelPendingSteer(requestId: requestId);

  Future<void> sendPendingSteerNow({required String messageId}) =>
      messagesCubit.sendPendingSteerNow(messageId: messageId);

  Future<void> requestToolBackground({required String toolCallId}) =>
      messagesCubit.requestToolBackground(toolCallId: toolCallId);

  Future<bool> cancelToolCall({required String toolCallId}) =>
      messagesCubit.cancelToolCall(toolCallId: toolCallId);

  Future<void> stop() async {
    await messagesCubit.stop();
  }

  Future<TurnReplayResult> replayTurn({
    required String targetRequestId,
    String? targetMessageId,
    String? targetTurnId,
    int? expectedHistoryRevision,
    required TurnReplayAction action,
    String? message,
    bool confirmedReplayUnsafe = false,
    bool confirmedDropSteers = false,
    bool requireLatestRoot = false,
  }) async {
    try {
      return await messagesCubit.replayTurn(
        targetRequestId: targetRequestId,
        targetMessageId: targetMessageId,
        targetTurnId: targetTurnId,
        expectedHistoryRevision: expectedHistoryRevision,
        action: action,
        message: message,
        confirmedReplayUnsafe: confirmedReplayUnsafe,
        confirmedDropSteers: confirmedDropSteers,
        requireLatestRoot: requireLatestRoot,
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
      return const TurnReplayResult(
        outcome: 'failed',
        safety: TurnReplaySafety.unknown,
        requiresConfirmation: false,
      );
    }
  }

  Future<void> compactSession() => messagesCubit.compactSession();

  Future<SessionForkResult> forkSession({
    required String targetMessageId,
    required String targetTurnId,
  }) async {
    try {
      return await messagesCubit.forkSession(
        targetMessageId: targetMessageId,
        targetTurnId: targetTurnId,
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
      return const SessionForkResult(outcome: 'failed');
    }
  }

  Future<void> retryRuntimeNotice() async {
    try {
      await messagesCubit.retryRuntimeNotice();
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  Future<void> continueWithProvider({
    required String providerInstanceId,
    String? modelId,
  }) async {
    try {
      await messagesCubit.continueWithProvider(
        providerInstanceId: providerInstanceId,
        modelId: modelId,
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  Future<void> updateSessionPreferences({
    String? providerId,
    String? model,
    String? thinkingMode,
  }) async {
    try {
      await messagesCubit.updateSessionPreferences(
        providerId: providerId,
        model: model,
        thinkingMode: thinkingMode,
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  /// Admits the route's effective thinking selection for display and the next
  /// send without persisting it (see
  /// [SessionMessagesCubit.admitNextMessageThinkingMode]).
  void admitRouteThinkingMode(String? thinkingMode) {
    messagesCubit.admitNextMessageThinkingMode(thinkingMode);
  }

  /// The explicit (user-chosen or conversation-stored) thinking value, without
  /// a route default admitted only for display and the next send. This is the
  /// only thinking value a New Conversation draft may persist.
  String? get explicitNextMessageThinkingMode => messagesCubit.explicitNextMessageThinkingMode;

  /// Restores a New Conversation draft route. Only a complete provider+model
  /// route replaces the current one; a partial or empty draft route is ignored
  /// so the device route or readiness default stays in effect.
  void restoreNewConversationPreferences({
    String? providerId,
    String? model,
    String? thinkingMode,
  }) {
    if (!ConversationDraft.isCompleteRoute(providerId, model)) return;
    messagesCubit.replaceNextMessagePreferences(
      providerId: providerId,
      model: model,
      thinkingMode: thinkingMode,
    );
  }

  Future<void> selectModel({
    required CapabilityValueScope scope,
    String? providerId,
    String? model,
  }) async {
    try {
      if (state.runtimeNotice != null) {
        messagesCubit.setNextMessagePreferences(
          providerId: providerId,
          model: model,
        );
        return;
      }

      final activeSessionId = messagesCubit.state.activeSessionId;
      final effectiveScope = (activeSessionId != null && activeSessionId.isNotEmpty)
          ? CapabilityValueScope.session
          : scope;

      switch (effectiveScope) {
        case CapabilityValueScope.session:
          messagesCubit.stagePendingRouteSelection(
            providerId: providerId,
            model: model,
          );
          await messagesCubit.updateSessionPreferences(
            providerId: providerId,
            model: model,
          );
          break;
        case CapabilityValueScope.message:
          messagesCubit.setNextMessagePreferences(
            providerId: providerId,
            model: model,
          );
          break;
        case CapabilityValueScope.none:
          messagesCubit.setNextMessagePreferences(
            providerId: providerId,
            model: model,
          );
          break;
      }
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  Future<void> selectThinkingMode({
    required CapabilityValueScope scope,
    String? thinkingMode,
  }) async {
    try {
      // Null/empty means provider default (Task 43 Gate H). Pass an empty
      // string so setNextMessagePreferences clears local + persisted preference.
      final normalized = thinkingMode?.trim() ?? '';
      messagesCubit.setNextMessagePreferences(thinkingMode: normalized);

      final activeSessionId = messagesCubit.state.activeSessionId;
      if (activeSessionId != null && activeSessionId.isNotEmpty) {
        await messagesCubit.updateSessionPreferences(
          thinkingMode: normalized,
        );
      }
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  void clearError() {
    emit(state.copyWith(clearError: true));
  }

  Future<void> refreshWorkspaces() async {
    try {
      await messagesCubit.refreshWorkspaces();
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  void selectWorkspace(DeviceWorkspace workspace) {
    messagesCubit.selectWorkspace(workspace);
  }

  void clearWorkspace() {
    messagesCubit.clearWorkspace();
  }

  Future<List<SlashCommandEntry>> searchSlashCommands({String? query}) {
    return messagesCubit.searchSlashCommands(query: query);
  }

  Future<WorkspaceTreeSnapshot> browseWorkspaceTree({String? path}) {
    return messagesCubit.browseWorkspaceTree(path: path);
  }

  Future<DeviceWorkspace?> createWorkspace({
    String? path,
    String? name,
    String? description,
  }) async {
    try {
      return await messagesCubit.createWorkspace(
        path: path,
        name: name,
        description: description,
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
      return null;
    }
  }

  /// Returns why the change was not applied, for the caller to show.
  Future<WorkspacePolicyChangeFailure?> setWorkspacePermissionMode(WorkspacePermissionMode permissionMode) async {
    try {
      return await messagesCubit.setWorkspacePermissionMode(permissionMode);
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
      return WorkspacePolicyChangeFailure.failed;
    }
  }

  static ConversationInputState _stateFromMessages(
    SessionMessagesState state, {
    bool isAwaitingMessageAcceptance = false,
    bool isSubmittingMessage = false,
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
      pendingSuspendedRequests: state.effectivePendingSuspendedRequests,
      runtimeNotice: state.runtimeNotice,
      executionSnapshot: state.executionSnapshot,
      attentionState: state.attentionState,
      isAwaitingMessageAcceptance: isAwaitingMessageAcceptance,
      isSubmittingMessage: isSubmittingMessage,
      queuedMessages: state.queuedMessages,
      queuedMutationRequestIds: state.queuedMutationRequestIds,
      pendingSteerCancellationRequestIds: state.pendingSteerCancellationRequestIds,
      pendingSteerSendNowInFlightMessageIds: state.pendingSteerSendNowInFlightMessageIds,
      error: state.error,
    );
  }

  @override
  Future<void> close() async {
    _recoveredAttachmentAdopter.cancelAll();
    await _recoveredAttachmentsSubscription?.cancel();
    await _deletedSessionsSubscription?.cancel();
    await _messagesSubscription?.cancel();
    return super.close();
  }
}
