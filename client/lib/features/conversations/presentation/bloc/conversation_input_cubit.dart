import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import 'package:sanad_client/features/conversations/presentation/bloc/session_workspace_coordinator.dart';
import 'package:sanad_client/features/conversations/domain/models/device_conversation_cache_snapshot.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_draft.dart';
import 'package:sanad_client/features/conversations/domain/models/recovered_draft_attachment.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/compaction_event_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/turn_replay_result.dart';
import 'package:sanad_client/features/conversations/domain/models/session_fork_result.dart';
import 'package:sanad_client/features/conversations/presentation/utils/composer_restored_ledger.dart';

import 'conversation_input_state.dart';
import 'session_messages_cubit.dart';
import 'session_messages_state.dart';

class ConversationInputCubit extends Cubit<ConversationInputState> {
  static const missingProviderModelError = 'Select a provider and model before sending a message.';

  final SessionMessagesCubit messagesCubit;

  /// The conversation cache that owns persisted drafts. It supplies the
  /// restored Stop-recovery files and their removal; a composer mounted without
  /// a cache simply shows none.
  final ConversationCacheRepository? conversationCacheRepository;
  StreamSubscription? _messagesSubscription;
  /// Draft attachments per device/session scope. The attachment error is
  /// transient feedback and is deliberately not part of this cache.
  final Map<String, List<DraftAttachment>> _draftsByScope = {};
  String _draftScope = '';
  String? _boundDeviceId;
  String? _boundSessionId;
  StreamSubscription<DeviceConversationCacheSnapshot>? _cacheSubscription;

  /// The files this composer submitted and the scope that now shows them.
  ///
  /// They stay visible and editable until the daemon durably accepts the whole
  /// input: issuing a request id, admitting attachments, or writing to the
  /// socket is dispatch, not acceptance. The record also carries the files
  /// across the New-conversation rebind so the created session shows the same
  /// previews instead of a fresh empty scope.
  _SubmittedDraft? _submittedDraft;

  /// Verified submitted identity and the bounded thumbnails a recovered row
  /// uses to show the pixels this same Client chose.
  final ComposerRestoredAttachmentLedger _restoredLedger = ComposerRestoredAttachmentLedger();

  ConversationInputCubit({
    required this.messagesCubit,
    this.conversationCacheRepository,
  }) : super(_stateFromMessages(messagesCubit.state)) {
    _messagesSubscription = messagesCubit.stream.listen((state) {
      emit(
        _stateFromMessages(
          state,
          isAwaitingMessageAcceptance: this.state.isAwaitingMessageAcceptance,
        ).copyWith(
          draftAttachments: this.state.draftAttachments,
          recoveredAttachments: this.state.recoveredAttachments,
          attachmentError: this.state.attachmentError,
        ),
      );
    });
    _cacheSubscription = conversationCacheRepository?.snapshotStream.listen((_) {
      _reconcileSubmittedDraft();
      _syncRecoveredAttachments();
    });
  }

  @override
  Future<void> close() async {
    await _messagesSubscription?.cancel();
    await _cacheSubscription?.cancel();
    return super.close();
  }

  /// The draft scope key for a device/session (New conversation when
  /// [sessionId] is empty).
  static String draftScopeKey({required String? deviceId, required String? sessionId}) =>
      '${deviceId ?? ''}\u0000${sessionId ?? ''}';

  /// The draft scope the composer is currently bound to.
  String get draftScope => _draftScope;

  void setDraftScope({required String? deviceId, required String? sessionId}) {
    final nextScope = draftScopeKey(deviceId: deviceId, sessionId: sessionId);
    if (nextScope == _draftScope) return;
    if (_draftScope.isNotEmpty) {
      _draftsByScope[_draftScope] = state.draftAttachments;
    }
    _draftScope = nextScope;
    _boundDeviceId = deviceId;
    _boundSessionId = sessionId;
    emit(
      state.copyWith(
        draftAttachments: _draftsByScope[nextScope] ?? const [],
        recoveredAttachments: _recoveredForScope(),
        clearAttachmentError: true,
      ),
    );
    // A recovery or an admission may have landed while another scope was
    // bound; the newly bound scope reconciles before it renders.
    _syncRecoveredAttachments();
  }

  /// Restored files belong to the persisted session draft, not to this cubit.
  ///
  /// Reading them from the cache keeps one owner and means a receipt, a removal,
  /// or a grant link that lands while the composer is open is projected without
  /// a second store.
  List<RecoveredDraftAttachment> _recoveredForScope() {
    final repository = conversationCacheRepository;
    final deviceId = _boundDeviceId;
    final sessionId = _boundSessionId;
    if (repository == null ||
        deviceId == null ||
        sessionId == null ||
        sessionId.isEmpty) {
      return const [];
    }
    final draft = repository.sessionDraft(deviceId, sessionId);
    final recovered = draft?.recoveredAttachments ?? const <RecoveredDraftAttachment>[];
    if (recovered.length < 2) return recovered;
    return [...recovered]..sort((left, right) => left.order.compareTo(right.order));
  }

  void _syncRecoveredAttachments() {
    if (isClosed || _draftScope.isEmpty) return;
    final recovered = _recoveredForScope();
    final collapsed = _restoredLedger.collapse(
      scope: _draftScope,
      recoveredIds: {for (final row in recovered) row.attachmentId},
    );
    if (collapsed.isNotEmpty) {
      final current = _scopeAttachments(_draftScope);
      _setScopeAttachments(
        _draftScope,
        current
            .where((attachment) => !collapsed.contains(attachment.id))
            .toList(growable: false),
      );
    }
    final previewIds = _restoredPreviewIds(recovered);
    if (listEquals(recovered, state.recoveredAttachments) &&
        setEquals(previewIds, state.restoredPreviewIds)) {
      return;
    }
    emit(
      state.copyWith(
        recoveredAttachments: recovered,
        restoredPreviewIds: previewIds,
      ),
    );
  }

  /// The recovered rows in the bound scope whose preview this Client retained.
  Set<String> _restoredPreviewIds(List<RecoveredDraftAttachment> recovered) {
    final deviceId = _boundDeviceId;
    final sessionId = _boundSessionId;
    if (deviceId == null || sessionId == null || sessionId.isEmpty) {
      return const {};
    }
    final ids = _restoredLedger.previewIds(
      deviceId: deviceId,
      sessionId: sessionId,
      scope: _draftScope,
      recovered: recovered,
    );
    return ids;
  }

  void _refreshRestoredPreviews() {
    if (isClosed || _draftScope.isEmpty) return;
    final ids = _restoredPreviewIds(state.recoveredAttachments);
    if (setEquals(ids, state.restoredPreviewIds)) return;
    emit(state.copyWith(restoredPreviewIds: ids));
  }

  /// The retained thumbnail for a restored row, or `null` when this Client has
  /// none (a cold Client, another device, a non-image, or an evicted entry).
  Uint8List? restoredPreview(String attachmentId) {
    final deviceId = _boundDeviceId;
    final sessionId = _boundSessionId;
    if (deviceId == null || sessionId == null || sessionId.isEmpty) return null;
    return _restoredLedger.preview(deviceId, sessionId, attachmentId);
  }

  /// Clears exactly the files that were submitted once their draft is gone.
  ///
  /// Canonical acceptance removes the owning draft; a released wait (a refused
  /// or blocked turn) keeps it, so the files stay editable for the retry.
  void _reconcileSubmittedDraft() {
    final submitted = _submittedDraft;
    final repository = conversationCacheRepository;
    if (submitted == null || repository == null) return;
    final separator = submitted.scope.indexOf('\u0000');
    if (separator < 0) {
      _submittedDraft = null;
      return;
    }
    final deviceId = submitted.scope.substring(0, separator);
    final sessionId = submitted.scope.substring(separator + 1);
    final draft = sessionId.isEmpty
        ? repository.newConversationDraft(deviceId)
        : repository.sessionDraft(deviceId, sessionId);
    final draftIsGone = sessionId.isEmpty
        ? draft == null || draft.isEmpty
        : draft == null;
    if (!draftIsGone) return;
    _submittedDraft = null;
    _setScopeAttachments(
      submitted.scope,
      _scopeAttachments(submitted.scope)
          .where((attachment) => !submitted.ids.contains(attachment.id))
          .toList(growable: false),
    );
    _restoredLedger.forget(submitted.scope, submitted.ids);
    _refreshRestoredPreviews();
  }

  /// The scope that should own the files of a send started at [submittedScope].
  ///
  /// A New-conversation send creates its session before admission, so the
  /// composer may already be rebound when the send returns. The created session
  /// is the durable owner in both cases.
  String _submittedTargetScope(String submittedScope) {
    final created = _createdSessionScope(submittedScope);
    if (created != null) return created;
    final submittedSeparator = submittedScope.indexOf('\u0000');
    final boundSeparator = _draftScope.indexOf('\u0000');
    final submittedIsNew =
        submittedSeparator >= 0 && submittedSeparator == submittedScope.length - 1;
    final boundIsNew =
        boundSeparator >= 0 && boundSeparator == _draftScope.length - 1;
    if (submittedIsNew &&
        !boundIsNew &&
        _draftScope.isNotEmpty &&
        _draftScope.substring(0, boundSeparator) ==
            submittedScope.substring(0, submittedSeparator)) {
      return _draftScope;
    }
    return submittedScope;
  }

  /// Moves submitted files into the created session so a refusal or a remount
  /// never strands them in the New-conversation scope.
  void _carrySubmittedToCreatedScope(String submittedScope, Set<String> ids) {
    final target = _submittedTargetScope(submittedScope);
    if (target != submittedScope) {
      _moveDraftAttachments(ids, from: submittedScope, to: target);
    }
  }

  /// Discards one restored file the user removed from the composer.
  Future<void> removeRecoveredDraftAttachment(String attachmentId) async {
    final repository = conversationCacheRepository;
    final deviceId = _boundDeviceId;
    final sessionId = _boundSessionId;
    if (repository == null || deviceId == null || sessionId == null || sessionId.isEmpty) {
      return;
    }
    emit(
      state.copyWith(
        recoveredAttachments: List.unmodifiable(
          state.recoveredAttachments.where(
            (attachment) => attachment.attachmentId != attachmentId,
          ),
        ),
        clearAttachmentError: true,
      ),
    );
    await repository.removeRecoveredAttachmentAndFlush(deviceId, sessionId, attachmentId);
    _refreshRestoredPreviews();
  }

  void setMessageAcceptancePending(bool isPending) {
    if (state.isAwaitingMessageAcceptance == isPending) return;
    emit(state.copyWith(isAwaitingMessageAcceptance: isPending));
  }

  Future<void> addDraftAttachment({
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
      return;
    }
    // The same file pasted or dropped twice stays one attachment.
    if (_containsSameContent(current, bytes)) return;
    final item = DraftAttachment(
      id: const Uuid().v4(),
      name: _safeDraftName(name),
      bytes: bytes,
      source: source,
    );
    _setScopeAttachments(target, [...current, item]);
    if (target == _draftScope) emit(state.copyWith(clearAttachmentError: true));
    await Future<void>.delayed(Duration.zero);
    if (isClosed) return;
    _setScopeAttachments(target, [
      for (final attachment in _scopeAttachments(target))
        attachment.id == item.id
            ? attachment.copyWith(
                status: DraftAttachmentStatus.ready,
                clearError: true,
              )
            : attachment,
    ]);
  }

  void removeDraftAttachment(String id) {
    emit(
      state.copyWith(
        draftAttachments: List.unmodifiable(
          state.draftAttachments.where((attachment) => attachment.id != id),
        ),
        clearAttachmentError: true,
      ),
    );
    _restoredLedger.forget(_draftScope, [id]);
    _refreshRestoredPreviews();
  }

  void setAttachmentError(DraftAttachmentError error) {
    emit(state.copyWith(attachmentError: error));
  }

  void clearAttachmentError() {
    emit(state.copyWith(clearAttachmentError: true));
  }

  void retryDraftAttachment(String id) {
    emit(
      state.copyWith(
        draftAttachments: List.unmodifiable([
          for (final attachment in state.draftAttachments)
            attachment.id == id
                ? attachment.copyWith(
                    status: DraftAttachmentStatus.ready,
                    clearError: true,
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

  Future<void> sendMessage(String text, {MessageDeliveryIntent intent = MessageDeliveryIntent.auto}) async {
    final trimmedText = text.trim();
    final attachments = state.draftAttachments;
    final recovered = state.recoveredAttachments;
    // A row whose grant was never linked stays visible and removable; it is
    // reported as not restored instead of being invented or silently dropped.
    final restorableRecovered = [
      for (final attachment in recovered)
        if (attachment.isRestorable) attachment,
    ];
    final submittedScope = _draftScope;
    final submittedIds = attachments.map((attachment) => attachment.id).toSet();
    if (trimmedText.isEmpty && attachments.isEmpty) return;
    if (state.pendingSuspendedRequest != null) {
      emit(
        state.copyWith(
          error: 'Resolve the pending clarifying question or permission request before sending another message.',
        ),
      );
      return;
    }
    if (!_hasText(state.nextMessageProviderId) || !_hasText(state.nextMessageModel)) {
      emit(state.copyWith(error: missingProviderModelError));
      return;
    }
    if (state.requiresWorkspace && state.selectedWorkspace == null) {
      emit(state.copyWith(error: 'Select a workspace before sending your first Sanad Agent message.'));
      return;
    }

    if (recovered.isNotEmpty && restorableRecovered.length != recovered.length) {
      // Never auto-submit an incomplete draft: a requested restored file that
      // cannot be reattached keeps the whole input here until the user removes
      // that row explicitly or the daemon can restore it.
      emit(
        state.copyWith(
          attachmentError: const DraftAttachmentError(
            DraftAttachmentErrorKind.recoveryNotRestored,
          ),
        ),
      );
      return;
    }
    // Sending is a new user action: earlier rejection feedback is stale.
    if (state.attachmentError != null) emit(state.copyWith(clearAttachmentError: true));
    try {
      List<String>? admittedIds;
      final accepted = await messagesCubit.sendMessage(
        trimmedText,
        intent: intent,
        omitThinkingMode: _routeOmitsThinking(),
        onAttachmentIdsAdmitted: (ids) => admittedIds = ids,
        attachments: [
          for (final attachment in attachments)
            {
              'name': attachment.name,
              'size_bytes': attachment.sizeBytes,
              'sha256': sha256.convert(attachment.bytes).toString(),
              'data_base64': base64Encode(attachment.bytes),
            },
        ],
        recoveredAttachments: restorableRecovered,
      );
      if (attachments.isNotEmpty && admittedIds != null) {
        // Admission is the one moment this Client knows the daemon's exact id
        // for each file it chose. Record it (and, for images, a bounded
        // thumbnail) before any acceptance handling, because a Stop can land
        // between admission and acceptance and the recovered row must then take
        // over the row it already owns.
        await _recordAdmittedAttachments(
          submittedScope: submittedScope,
          attachments: attachments,
          admittedIds: admittedIds!,
        );
      }
      if (!accepted && attachments.isNotEmpty) {
        // A refused first send in a New conversation has already created the
        // session and moved the text there: the attachments move with it, so
        // nothing submitted stays behind in the New draft.
        final createdScope = _createdSessionScope(submittedScope);
        _carrySubmittedToCreatedScope(submittedScope, submittedIds);
        // Never refuse silently: the attachments stay in the draft and the
        // composer states that the send did not go through.
        if (_draftScope == submittedScope || _draftScope == createdScope) {
          emit(state.copyWith(attachmentError: const DraftAttachmentError(DraftAttachmentErrorKind.sendFailed)));
        }
      }
      if (accepted && attachments.isNotEmpty) {
        // A request id is dispatch, not acceptance: the submitted previews stay
        // visible (and editable) until the daemon clears their draft.
        final target = _submittedTargetScope(submittedScope);
        if (target != submittedScope) {
          _moveDraftAttachments(submittedIds, from: submittedScope, to: target);
        }
        _submittedDraft = _SubmittedDraft(scope: target, ids: submittedIds);
        // The acceptance that matters may already have landed for an earlier
        // send; reconcile now instead of waiting for the next snapshot.
        _reconcileSubmittedDraft();
      }
    } on AttachmentAdmissionException catch (error) {
      // A New send already created its session; the refusal must not strand the
      // submitted files in the previous scope.
      if (attachments.isNotEmpty) {
        _carrySubmittedToCreatedScope(submittedScope, submittedIds);
      }
      // The draft, its text, and every restored file stay exactly as they were.
      // Standalone restored files are re-admitted on every connection; the
      // only hosted-specific refusal is mixing them with new bytes.
      emit(
        state.copyWith(
          attachmentError: error.code == 'recovery_hosted_mixed_unsupported'
              ? const DraftAttachmentError(DraftAttachmentErrorKind.recoveryHostedMixed)
              : const DraftAttachmentError(DraftAttachmentErrorKind.recoveryRefused),
        ),
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  /// Records the daemon id of every admitted file of one send.
  ///
  /// Admission is the one moment this Client knows the exact staged row for
  /// each file it chose, so the mapping (and, for images, a bounded thumbnail)
  /// is captured before any acceptance handling: a Stop can land between
  /// admission and acceptance, and the recovered row must then take over the
  /// row it already owns.
  Future<void> _recordAdmittedAttachments({
    required String submittedScope,
    required List<DraftAttachment> attachments,
    required List<String> admittedIds,
  }) async {
    final target = _submittedTargetScope(submittedScope);
    final separator = target.indexOf('\u0000');
    if (separator < 0) return;
    final deviceId = target.substring(0, separator);
    final sessionId = target.substring(separator + 1);
    if (sessionId.isEmpty) return;
    final mapping = _restoredLedger.record(
      scope: target,
      attachments: attachments,
      admittedIds: admittedIds,
    );
    if (mapping == null) return;
    await _restoredLedger.retainThumbnails(
      deviceId: deviceId,
      sessionId: sessionId,
      attachments: attachments,
      daemonIdByDraftId: mapping,
    );
    _syncRecoveredAttachments();
    _refreshRestoredPreviews();
  }

  /// The scope of the session a New-conversation send at [submittedScope]
  /// created, or `null` when the send targeted an existing session or created
  /// none.
  String? _createdSessionScope(String submittedScope) {
    final separator = submittedScope.indexOf('\u0000');
    if (separator < 0 || separator != submittedScope.length - 1) return null;
    final created = messagesCubit.state.activeSessionId?.trim();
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

  Future<SessionCompactResult> compactSession() async {
    try {
      return await messagesCubit.compactSession();
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
      return const SessionCompactResult(outcome: 'failed');
    }
  }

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

  Future<void> approvePendingSuspendedRequest({
    required DeviceSuspendedRequest request,
    required String scope,
  }) async {
    try {
      await messagesCubit.respondToSuspendedRequest(
        request,
        allow: true,
        scope: scope,
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  Future<void> denyPendingSuspendedRequest({
    required DeviceSuspendedRequest request,
    String? comment,
  }) async {
    try {
      await messagesCubit.respondToSuspendedRequest(
        request,
        allow: false,
        scope: request.scope,
        comment: comment,
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  /// Sends secret values for a `system_request_secret` form. The values go
  /// only into the response command and are never kept in Client state.
  Future<void> submitSecretRequest({
    required DeviceSuspendedRequest request,
    required Map<String, String> values,
  }) async {
    try {
      await messagesCubit.respondToSuspendedRequest(
        request,
        allow: true,
        scope: 'once',
        secretValues: values,
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  Future<void> answerPendingSuspendedRequest({
    required DeviceSuspendedRequest request,
    required String answer,
  }) async {
    try {
      await messagesCubit.respondToSuspendedRequest(
        request,
        allow: true,
        answer: answer,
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
}

/// The files of one submitted draft that are still waiting for acceptance.
class _SubmittedDraft {
  _SubmittedDraft({required this.scope, required this.ids});

  /// The draft scope that currently owns the submitted files.
  final String scope;

  /// The draft attachment ids that belong to the submitted input.
  final Set<String> ids;
}
