import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_visual_state.dart';
import 'package:sanad_client/features/home/presentation/widgets/new_chat_view.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input_panel.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_tap_dismiss_region.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_activity_bar.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_activity_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/user_message_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/tool_group_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/turn_replay_confirmation_dialog.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/turn_replay_result.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/controllers/slash_command_text_controller.dart';
import 'package:sanad_client/features/conversations/presentation/utils/draft_attachment_error_text.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/l10n/app_localizations_en.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/utils/toast_utils.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_clock_scope.dart';
import '../widgets/sidebar/sidebar_composition.dart';

/// Displays the live conversation timeline as a stream of `CanonicalEvent`s
/// sourced from the active conversation repository.
///
/// Scroll behaviour
/// ─────────────────
/// • Opening active work → starts at the latest event.
/// • Opening an idle session → restores its last manual viewport anchor, then
///   falls back to the last user message.
/// • Eligible tail content follows only after reaching the composer boundary.
/// • The first user message is top-anchored; later user messages are revealed
///   only by the minimum direct offset needed above the composer.
class BrainActivityView extends StatefulWidget {
  static ValueChanged<String>? debugOnReplayError;

  final Stream<List<CanonicalEvent>>? messagesStream;
  final List<CanonicalEvent> initialMessages;
  final void Function(String, {MessageDeliveryIntent intent}) onSendMessage;
  final VoidCallback? onStop;
  final String? sessionId;
  final String? composerSessionId;
  final String? initialViewportAnchorEventId;
  final bool followLatestOnOpen;
  final ValueChanged<String>? onViewportAnchorChanged;
  final ConversationVisualState visualState;
  final bool activityEligible;
  final SessionExecutionSnapshot? executionSnapshot;
  final Set<String> pendingSteerCancellationRequestIds;
  final bool hasOlderHistory;
  final bool isOlderHistoryLoading;
  final String? olderHistoryError;
  final Future<void> Function()? onLoadOlderHistory;
  final bool hasNewerHistory;
  final bool isNewerHistoryLoading;
  final String? newerHistoryError;
  final Future<void> Function()? onLoadNewerHistory;
  final Future<void> Function(String eventId)? onLoadAnchoredHistory;
  final Future<List<InlineEditAttachmentSelection>> Function()? pickEditAttachmentFiles;

  /// The presented device's attachment capability, read when an inline-edit
  /// attachment is validated so it enforces the same limits as the composer.
  /// `null` applies the canonical default limits.
  final Capability Function()? attachmentCapability;
  final ViewImageMediaLoader? viewImageMediaLoader;
  final UserAttachmentMediaLoader? userAttachmentMediaLoader;

  const BrainActivityView({
    super.key,
    this.messagesStream,
    this.initialMessages = const [],
    required this.onSendMessage,
    this.onStop,
    this.sessionId,
    this.composerSessionId,
    this.initialViewportAnchorEventId,
    this.followLatestOnOpen = false,
    this.onViewportAnchorChanged,
    this.visualState = ConversationVisualState.newConversation,
    this.activityEligible = false,
    this.executionSnapshot,
    this.pendingSteerCancellationRequestIds = const {},
    this.hasOlderHistory = false,
    this.isOlderHistoryLoading = false,
    this.olderHistoryError,
    this.onLoadOlderHistory,
    this.hasNewerHistory = false,
    this.isNewerHistoryLoading = false,
    this.newerHistoryError,
    this.onLoadNewerHistory,
    this.onLoadAnchoredHistory,
    this.pickEditAttachmentFiles,
    this.attachmentCapability,
    this.viewImageMediaLoader,
    this.userAttachmentMediaLoader,
  });

  @override
  State<BrainActivityView> createState() => _BrainActivityViewState();
}

class _BrainActivityViewState extends State<BrainActivityView> {
  static const double _bottomFollowThreshold = 1;
  static const Duration _newAgentFollowScrollDuration = Duration(milliseconds: 280);
  static const int _maxAutomaticHistoryFillPages = 3;
  static const int _maxHistoryRetryAttempts = 3;

  final ScrollController _scrollController = ScrollController(
    keepScrollOffset: false,
  );
  final GlobalKey _conversationAnchorKey = GlobalKey();
  final GlobalKey _scrollViewportKey = GlobalKey();
  final GlobalKey _composerKey = GlobalKey();
  final Map<String, GlobalKey> _eventViewportKeys = {};
  double _composerHeight = 140.0;
  bool _hasMeasuredComposer = false;
  double _visibleContentTopInset = 0;
  double _visibleContentBottomInset = 0;
  int _scrollGeneration = 0;
  ScrollMetrics? _lastScrollMetrics;
  bool _awaitingLocalUserMessage = false;
  bool _hasPendingManualScrollAnchor = false;
  bool _isOpeningSession = true;
  List<CanonicalEvent> _messages = [];
  List<ConversationTimelineItem> _timelineItems = [];
  StreamSubscription<List<CanonicalEvent>>? _messagesSubscription;
  final Set<String> _expandedEventIds = {};
  final Set<String> _explicitlyInteractedEventIds = {};
  final Set<String> _explicitlyInteractedToolGroupIds = {};
  late final ValueNotifier<DateTime> _clockNotifier = ValueNotifier<DateTime>(DateTime.now());
  Timer? _clockTimer;
  final Set<String> _pendingEntranceEventIds = {};

  /// Renders file references as icon+name chips, like the composer, and
  /// exports them back to their exact link text on save.
  SlashCommandTextController? _editController;
  String? _editingEventId;
  List<InlineEditAttachment> _editAttachments = const [];
  String? _editAttachmentError;
  String? _replayPendingEventId;
  String? _forkPendingEventId;
  int _openAnchorIndex = 0;
  bool _openAtTail = false;
  bool _hasResolvedOpeningTailAlignment = true;
  double? _openingTailAnchorPixels;
  bool _autoFollowEligible = false;
  bool _isFollowingTail = false;
  String? _attemptedAnchorEventId;
  int _automaticOlderHistoryFillPages = 0;
  int _automaticNewerHistoryFillPages = 0;
  int _olderHistoryFailureCount = 0;
  int _newerHistoryFailureCount = 0;
  bool _olderHistoryRequestPending = false;
  bool _newerHistoryRequestPending = false;
  bool _preferOlderAutoFill = true;

  @override
  void initState() {
    super.initState();
    _messages = List.from(widget.initialMessages);
    _timelineItems = projectConversationTimeline(
      _messages,
      activityEligible: widget.activityEligible,
      includeActivityItem: false,
    );
    _prepareInitialSessionPosition();
    _isOpeningSession = _timelineItems.isEmpty;
    _subscribeToMessages();
    _syncClockTimer();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _updateComposerHeight();
      _requestMissingSavedAnchor();
      _maybeAutoFillHistory();
    });
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _clockNotifier.dispose();
    unawaited(_messagesSubscription?.cancel());
    _editController?.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _updateComposerHeight() {
    if (!mounted) return;
    final renderBox = _composerKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null) return;
    final height = renderBox.size.height;
    final isFirstMeasurement = !_hasMeasuredComposer;
    if (!isFirstMeasurement && height == _composerHeight) return;
    setState(() {
      _composerHeight = height;
      _hasMeasuredComposer = true;
    });
    if (isFirstMeasurement) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _maybeAutoFillHistory());
    }
    if (!isFirstMeasurement && _isFollowingTail) {
      _scrollToBottom();
    }
  }

  void _requestMissingSavedAnchor() {
    if (!mounted) return;
    final anchorEventId = widget.initialViewportAnchorEventId;
    if (anchorEventId == null || anchorEventId == _attemptedAnchorEventId) {
      return;
    }
    if (!_isRestorableHistoryAnchor(anchorEventId)) {
      _attemptedAnchorEventId = anchorEventId;
      final replacement = _nearestRestorableHistoryAnchor();
      if (replacement != null) {
        widget.onViewportAnchorChanged?.call(replacement);
      }
      return;
    }
    if (widget.followLatestOnOpen) return;
    if (widget.onLoadAnchoredHistory == null ||
        _messages.any(
          (event) => event.id == anchorEventId || event.eventId == anchorEventId,
        )) {
      return;
    }
    _attemptedAnchorEventId = anchorEventId;
    unawaited(widget.onLoadAnchoredHistory!(anchorEventId));
  }

  bool _isRestorableHistoryAnchor(String eventId) {
    final sessionId = widget.sessionId;
    return sessionId != null && eventId.startsWith('history:$sessionId:');
  }

  String? _restorableHistoryAnchorFor(ConversationTimelineItem item) {
    for (final event in item.events) {
      final eventId = event.eventId;
      if (eventId != null && _isRestorableHistoryAnchor(eventId)) {
        return eventId;
      }
    }
    return null;
  }

  int? _nearestRestorableHistoryIndex(int origin) {
    if (_timelineItems.isEmpty) return null;
    final boundedOrigin = origin.clamp(0, _timelineItems.length - 1).toInt();
    for (var distance = 0; distance < _timelineItems.length; distance++) {
      final before = boundedOrigin - distance;
      if (before >= 0 && _restorableHistoryAnchorFor(_timelineItems[before]) != null) {
        return before;
      }
      final after = boundedOrigin + distance;
      if (distance > 0 && after < _timelineItems.length && _restorableHistoryAnchorFor(_timelineItems[after]) != null) {
        return after;
      }
    }
    return null;
  }

  String? _nearestRestorableHistoryAnchor() {
    final index = _nearestRestorableHistoryIndex(_openAnchorIndex);
    return index == null ? null : _restorableHistoryAnchorFor(_timelineItems[index]);
  }

  void _maybeAutoFillHistory() {
    if (!mounted || !_scrollController.hasClients) return;
    final position = _scrollController.position;
    final contentExtent = position.maxScrollExtent - position.minScrollExtent;
    if (contentExtent > position.viewportDimension + 1) return;
    final canLoadOlder =
        _automaticOlderHistoryFillPages < _maxAutomaticHistoryFillPages &&
        widget.hasOlderHistory &&
        !widget.isOlderHistoryLoading &&
        !_olderHistoryRequestPending &&
        widget.olderHistoryError == null &&
        widget.onLoadOlderHistory != null;
    final canLoadNewer =
        _automaticNewerHistoryFillPages < _maxAutomaticHistoryFillPages &&
        widget.hasNewerHistory &&
        !widget.isNewerHistoryLoading &&
        !_newerHistoryRequestPending &&
        widget.newerHistoryError == null &&
        widget.onLoadNewerHistory != null;
    if (!canLoadOlder && !canLoadNewer) return;

    if (canLoadOlder && (!canLoadNewer || _preferOlderAutoFill)) {
      _automaticOlderHistoryFillPages++;
      _preferOlderAutoFill = false;
      _requestOlderHistory();
      return;
    }
    _automaticNewerHistoryFillPages++;
    _preferOlderAutoFill = true;
    _requestNewerHistory();
  }

  // ── Stream subscription ──────────────────────────────────────────────────

  void _subscribeToMessages() {
    unawaited(_messagesSubscription?.cancel());
    if (widget.messagesStream == null) return;

    _messagesSubscription = widget.messagesStream!.listen((messages) {
      if (!mounted) return;
      final isInitialSessionLoad = _messages.isEmpty && messages.isNotEmpty && !_awaitingLocalUserMessage;
      _applyMessages(messages, isOpeningSession: isInitialSessionLoad);
    });
  }

  // ── Widget update (same widget instance, different props) ────────────────

  @override
  void didUpdateWidget(covariant BrainActivityView oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.messagesStream != widget.messagesStream) {
      _subscribeToMessages();
    }

    final sessionChanged =
        oldWidget.sessionId != widget.sessionId || oldWidget.composerSessionId != widget.composerSessionId;
    if (sessionChanged) {
      _cancelInlineEdit(notify: false);
      _attemptedAnchorEventId = null;
      _automaticOlderHistoryFillPages = 0;
      _automaticNewerHistoryFillPages = 0;
      _olderHistoryFailureCount = 0;
      _newerHistoryFailureCount = 0;
      _olderHistoryRequestPending = false;
      _newerHistoryRequestPending = false;
      _preferOlderAutoFill = true;
      _forkPendingEventId = null;
    }
    if (!sessionChanged && oldWidget.isOlderHistoryLoading && !widget.isOlderHistoryLoading) {
      _olderHistoryRequestPending = false;
      _olderHistoryFailureCount = widget.olderHistoryError == null
          ? 0
          : _olderHistoryFailureCount < _maxHistoryRetryAttempts
          ? _olderHistoryFailureCount + 1
          : _maxHistoryRetryAttempts;
    }
    if (!sessionChanged && oldWidget.isNewerHistoryLoading && !widget.isNewerHistoryLoading) {
      _newerHistoryRequestPending = false;
      _newerHistoryFailureCount = widget.newerHistoryError == null
          ? 0
          : _newerHistoryFailureCount < _maxHistoryRetryAttempts
          ? _newerHistoryFailureCount + 1
          : _maxHistoryRetryAttempts;
    }
    if (!sessionChanged &&
        oldWidget.olderHistoryError != null &&
        widget.olderHistoryError == null &&
        !widget.isOlderHistoryLoading) {
      _olderHistoryFailureCount = 0;
      _olderHistoryRequestPending = false;
    }
    if (!sessionChanged &&
        oldWidget.newerHistoryError != null &&
        widget.newerHistoryError == null &&
        !widget.isNewerHistoryLoading) {
      _newerHistoryFailureCount = 0;
      _newerHistoryRequestPending = false;
    }
    final messagesChanged = !listEquals(oldWidget.initialMessages, widget.initialMessages);
    final activityChanged = oldWidget.activityEligible != widget.activityEligible;
    final savedAnchor = widget.initialViewportAnchorEventId;
    final anchorBecameAvailable =
        savedAnchor != null &&
        !oldWidget.initialMessages.any(
          (event) => event.id == savedAnchor || event.eventId == savedAnchor,
        ) &&
        widget.initialMessages.any(
          (event) => event.id == savedAnchor || event.eventId == savedAnchor,
        );
    if (sessionChanged || messagesChanged || activityChanged) {
      _applyMessages(
        widget.initialMessages,
        isOpeningSession: sessionChanged || _isOpeningSession || anchorBecameAvailable,
        isHistoricalAppend: oldWidget.isNewerHistoryLoading && !widget.isNewerHistoryLoading,
      );
    } else if (oldWidget.isOlderHistoryLoading != widget.isOlderHistoryLoading ||
        oldWidget.hasOlderHistory != widget.hasOlderHistory ||
        oldWidget.olderHistoryError != widget.olderHistoryError ||
        oldWidget.isNewerHistoryLoading != widget.isNewerHistoryLoading ||
        oldWidget.hasNewerHistory != widget.hasNewerHistory ||
        oldWidget.newerHistoryError != widget.newerHistoryError) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _maybeAutoFillHistory());
    }
    _syncClockTimer();
  }

  bool get _activityEligible =>
      widget.activityEligible && widget.sessionId != null && widget.sessionId == widget.composerSessionId;

  void _syncClockTimer() {
    final hasRunningWork = _activityEligible || _messages.any((m) => m.status == EventStatus.running);
    if (hasRunningWork) {
      if (_clockTimer == null || !_clockTimer!.isActive) {
        _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
          if (!mounted) return;
          _clockNotifier.value = DateTime.now();
        });
      }
    } else {
      _clockTimer?.cancel();
      _clockTimer = null;
    }
  }

  bool _isEventExpanded(CanonicalEvent event) =>
      _expandedEventIds.contains(event.id) ||
      (!_explicitlyInteractedEventIds.contains(event.id) && event.isMediaToolEvent);

  bool _isToolGroupExpanded(ConversationTimelineItem item) {
    final id = _toolGroupExpansionId(item);
    if (_explicitlyInteractedToolGroupIds.contains(id)) {
      return _expandedEventIds.contains(id);
    }
    if (item.events.any((event) => event.isMediaToolEvent)) return true;
    final firstEventId = item.events.firstOrNull?.id;
    if (firstEventId != null) {
      return _expandedEventIds.contains(firstEventId);
    }
    return false;
  }

  void _onToolGroupToggleExpanded(ConversationTimelineItem item, bool expanded) {
    setState(() {
      final id = _toolGroupExpansionId(item);
      _explicitlyInteractedToolGroupIds.add(id);
      if (expanded) {
        _expandedEventIds.add(id);
      } else {
        _expandedEventIds.remove(id);
      }
    });
  }

  // ── Scroll helpers ───────────────────────────────────────────────────────

  void _applyMessages(
    List<CanonicalEvent> messages, {
    required bool isOpeningSession,
    bool isHistoricalAppend = false,
  }) {
    final previousMessages = _messages;
    final previousWasEmpty = previousMessages.isEmpty;
    final wasFollowingTail = _isFollowingTail;
    final previousIds = previousMessages.map((message) => message.id).toSet();
    final lastExistingIndex = previousIds.isEmpty
        ? -1
        : messages.lastIndexWhere((message) => previousIds.contains(message.id));
    final appendedNewEvents = <CanonicalEvent>[];
    for (var index = lastExistingIndex + 1; index < messages.length; index++) {
      final message = messages[index];
      if (!previousIds.contains(message.id)) appendedNewEvents.add(message);
    }
    if (isHistoricalAppend) appendedNewEvents.clear();
    final containsNewUserMessage = appendedNewEvents.any(
      (message) => message.kind == EventKind.userMessage,
    );
    final containsNewAgentEvent = appendedNewEvents.any(
      (message) => message.kind != EventKind.userMessage,
    );
    final newUserIndex = containsNewUserMessage
        ? messages.lastIndexWhere(
            (message) => !previousIds.contains(message.id) && message.kind == EventKind.userMessage,
          )
        : -1;
    final nextTimelineItems = projectConversationTimeline(
      messages,
      previousItems: _timelineItems,
      activityEligible: widget.activityEligible,
      includeActivityItem: false,
    );
    final previousAnchorEventIds = _openAnchorIndex >= 0 && _openAnchorIndex < _timelineItems.length
        ? _timelineItems[_openAnchorIndex].events.map((event) => event.id).toSet()
        : const <String>{};

    setState(() {
      _messages = List.from(messages);
      _timelineItems = nextTimelineItems;
      if (!isOpeningSession && newUserIndex < 0 && _timelineItems.isNotEmpty) {
        final projectedAnchor = _timelineItems.indexWhere(
          (item) => item.events.any(
            (event) => previousAnchorEventIds.contains(event.id),
          ),
        );
        _openAnchorIndex = projectedAnchor >= 0
            ? projectedAnchor
            : _openAnchorIndex.clamp(0, _timelineItems.length - 1).toInt();
      }
      if (!isOpeningSession) {
        _pendingEntranceEventIds.addAll(
          appendedNewEvents.where((event) => event.kind != EventKind.userMessage).map((event) => event.id),
        );
      }
      if (isOpeningSession) {
        _prepareInitialSessionPosition();
        _isOpeningSession = false;
      } else if (newUserIndex >= 0) {
        if (previousWasEmpty) {
          _openAtTail = false;
          _openAnchorIndex = _timelineItems.indexWhere(
            (item) => item.containsEventId(messages[newUserIndex].id),
          );
          if (_openAnchorIndex < 0) _openAnchorIndex = 0;
          _openingTailAnchorPixels = null;
          _hasResolvedOpeningTailAlignment = true;
        }
        // Sending reveals only the user row, but grants follow eligibility for
        // subsequent streamed growth until the user manually scrolls away.
        _autoFollowEligible = true;
        _isFollowingTail = false;
      }
    });
    _syncClockTimer();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _requestMissingSavedAnchor();
      _maybeAutoFillHistory();
    });

    if (isOpeningSession || _timelineItems.isEmpty) return;

    if (containsNewUserMessage) {
      _awaitingLocalUserMessage = false;
      if (previousWasEmpty) {
        _scrollGeneration++;
      } else {
        _revealUserMessage(messages[newUserIndex].id);
      }
      return;
    }

    // In-place stream growth never performs an unconditional tail jump. It may
    // minimally reveal the followed row, or activate follow only when eligible
    // growth first reaches the composer boundary.
    if (!containsNewAgentEvent) {
      if (wasFollowingTail) {
        _revealFollowedEvent(_timelineItems.last.id);
      } else if (_autoFollowEligible) {
        _activateTailFollowAtBoundary();
      } else {
        _scrollGeneration++;
      }
      return;
    }

    if (wasFollowingTail) {
      _animateToBottomForNewAgentEvent();
      return;
    }
    if (_autoFollowEligible) {
      _activateTailFollowAtBoundary();
    }
  }

  int _latestReplayableRootIndex(List<CanonicalEvent> messages) {
    final latestCompletedCompaction = messages.lastIndexWhere(
      (event) => event.metadata?['compaction_event'] == true && event.metadata?['compaction_status'] == 'completed',
    );
    for (int i = messages.length - 1; i > latestCompletedCompaction; i--) {
      if (messages[i].isReplayableRootTurn) return i;
    }
    return -1;
  }

  void _prepareInitialSessionPosition() {
    final opensAtForkMarker =
        _timelineItems.isNotEmpty &&
        _timelineItems.last.events.any(
          (event) => event.metadata?['informational_kind'] == 'session_fork',
        );
    _openAtTail = widget.followLatestOnOpen || opensAtForkMarker;
    _openingTailAnchorPixels = null;
    _hasResolvedOpeningTailAlignment = true;
    _autoFollowEligible = false;
    _isFollowingTail = false;
    if (_timelineItems.isEmpty) {
      _openAnchorIndex = 0;
      return;
    }
    if (_openAtTail &&
        _timelineItems.last.events.length == 1 &&
        _timelineItems.last.event.kind == EventKind.userMessage) {
      _openAtTail = false;
      _openAnchorIndex = _timelineItems.length - 1;
      return;
    }
    if (_openAtTail) {
      _hasResolvedOpeningTailAlignment = false;
      _autoFollowEligible = true;
      // Keep older history in the upward-growing sliver, but place the latest
      // projected item after the center so streamed content grows downward.
      _openAnchorIndex = _timelineItems.length - 1;
      return;
    }
    final savedAnchorEventId = widget.initialViewportAnchorEventId;
    if (savedAnchorEventId != null && !_isRestorableHistoryAnchor(savedAnchorEventId)) {
      final transientIndex = _timelineItems.indexWhere(
        (item) => item.containsEventId(savedAnchorEventId),
      );
      final replacementIndex = _nearestRestorableHistoryIndex(
        transientIndex < 0 ? _timelineItems.length - 1 : transientIndex,
      );
      if (replacementIndex != null) {
        _openAnchorIndex = replacementIndex;
        return;
      }
    }
    final restoredIndex = savedAnchorEventId == null || !_isRestorableHistoryAnchor(savedAnchorEventId)
        ? -1
        : _timelineItems.indexWhere(
            (item) => item.containsEventId(savedAnchorEventId),
          );
    if (restoredIndex >= 0) {
      _openAnchorIndex = restoredIndex;
      return;
    }
    final userMessageIndex = _lastUserTimelineItemIndex();
    _openAnchorIndex = userMessageIndex == -1 ? _timelineItems.length - 1 : userMessageIndex;
  }

  int _lastUserTimelineItemIndex() {
    for (var index = _timelineItems.length - 1; index >= 0; index--) {
      if (_timelineItems[index].events.any(
        (event) => event.kind == EventKind.userMessage,
      )) {
        return index;
      }
    }
    return -1;
  }

  void _resolveOpeningTailAlignment() {
    if (!mounted ||
        !_openAtTail ||
        _hasResolvedOpeningTailAlignment ||
        !_hasMeasuredComposer ||
        _timelineItems.isEmpty) {
      return;
    }

    final viewport = _scrollViewportKey.currentContext?.findRenderObject() as RenderBox?;
    final latestBox = _eventViewportKeys[_timelineItems.last.id]?.currentContext?.findRenderObject() as RenderBox?;
    if (viewport == null || !viewport.attached || latestBox == null || !latestBox.attached) {
      return;
    }

    final viewportOrigin = viewport.localToGlobal(Offset.zero).dy;
    final visibleTop = viewportOrigin + _visibleContentTopInset;
    final visibleBottom = viewportOrigin + viewport.size.height - _visibleContentBottomInset;
    final latestBottom = latestBox.localToGlobal(Offset.zero).dy + latestBox.size.height;
    final bottomAnchorPixels = viewport.size.height - _visibleContentBottomInset;
    final tailCorrection = latestBottom - visibleBottom;
    final tailAnchorPixels = bottomAnchorPixels - tailCorrection;

    final firstBox = _eventViewportKeys[_timelineItems.first.id]?.currentContext?.findRenderObject() as RenderBox?;
    final firstTopAfterTailCorrection = firstBox == null || !firstBox.attached
        ? null
        : firstBox.localToGlobal(Offset.zero).dy - tailCorrection;
    final emptyUpperGap = firstTopAfterTailCorrection == null ? 0.0 : firstTopAfterTailCorrection - visibleTop;
    final hasEmptyUpperViewport = emptyUpperGap > 0.5;
    final resolvedAnchorPixels = tailAnchorPixels - (hasEmptyUpperViewport ? emptyUpperGap : 0);

    setState(() {
      _openingTailAnchorPixels = resolvedAnchorPixels.clamp(0.0, bottomAnchorPixels).toDouble();
      _hasResolvedOpeningTailAlignment = true;
      _isFollowingTail = !hasEmptyUpperViewport;
    });
  }

  bool get _isAtBottom {
    if (!_scrollController.hasClients) return true;
    final position = _scrollController.position;
    return position.maxScrollExtent - position.pixels <= _bottomFollowThreshold;
  }

  void _requestOlderHistory() {
    if (!widget.hasOlderHistory ||
        widget.isOlderHistoryLoading ||
        _olderHistoryRequestPending ||
        _olderHistoryFailureCount >= _maxHistoryRetryAttempts ||
        widget.onLoadOlderHistory == null) {
      return;
    }
    _olderHistoryRequestPending = true;
    unawaited(widget.onLoadOlderHistory!().whenComplete(() => _olderHistoryRequestPending = false));
  }

  void _requestNewerHistory() {
    if (!widget.hasNewerHistory ||
        widget.isNewerHistoryLoading ||
        _newerHistoryRequestPending ||
        _newerHistoryFailureCount >= _maxHistoryRetryAttempts ||
        widget.onLoadNewerHistory == null) {
      return;
    }
    _newerHistoryRequestPending = true;
    unawaited(widget.onLoadNewerHistory!().whenComplete(() => _newerHistoryRequestPending = false));
  }

  void _prefetchNearEdge(
    ScrollMetrics metrics, {
    required bool towardOlder,
  }) {
    if (towardOlder) {
      if (metrics.pixels - metrics.minScrollExtent <= 600) {
        _requestOlderHistory();
      }
      return;
    }
    if (metrics.maxScrollExtent - metrics.pixels <= 600) {
      _requestNewerHistory();
    }
  }

  bool _recordScrollMetrics(ScrollMetrics metrics) {
    final previous = _lastScrollMetrics;
    _lastScrollMetrics = metrics;
    return previous != null &&
        metrics.viewportDimension < previous.viewportDimension &&
        previous.maxScrollExtent - previous.pixels <= _bottomFollowThreshold;
  }

  bool _handleScrollNotification(Notification notification) {
    if (notification is ScrollMetricsNotification) {
      if (!AppPlatform.isMobile) return false;
      final shouldPin = notification.depth == 0 && _recordScrollMetrics(notification.metrics);
      if (shouldPin) _scrollToBottom();
      return false;
    }
    if (notification is! ScrollNotification) return false;
    if (notification.depth == 0) _recordScrollMetrics(notification.metrics);
    if (notification is UserScrollNotification && notification.direction != ScrollDirection.idle) {
      _hasPendingManualScrollAnchor = true;
      _prefetchNearEdge(
        notification.metrics,
        towardOlder: notification.direction == ScrollDirection.forward,
      );
      _autoFollowEligible = false;
      _isFollowingTail = false;
      _scrollGeneration++;
    }
    if (notification is ScrollUpdateNotification) {
      final delta = notification.scrollDelta;
      if (delta != null && delta != 0) {
        _prefetchNearEdge(notification.metrics, towardOlder: delta < 0);
      }
    }
    if (notification is OverscrollNotification) {
      if (notification.overscroll < 0) {
        _requestOlderHistory();
      } else if (notification.overscroll > 0) {
        _requestNewerHistory();
      }
    }
    if (notification is ScrollEndNotification && _hasPendingManualScrollAnchor) {
      _hasPendingManualScrollAnchor = false;
      final returnedToTail = _isAtBottom;
      _autoFollowEligible = returnedToTail;
      _isFollowingTail = false;
      if (returnedToTail) {
        _activateTailFollowAtBoundary();
      }
      WidgetsBinding.instance.addPostFrameCallback((_) => _persistTopVisibleEvent());
    }
    return false;
  }

  void _persistTopVisibleEvent() {
    if (!mounted || widget.sessionId == null || widget.onViewportAnchorChanged == null) return;
    final viewport = _scrollViewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewport == null || !viewport.attached) return;

    final viewportOrigin = viewport.localToGlobal(Offset.zero).dy;
    final viewportTop = viewportOrigin + _visibleContentTopInset;
    final viewportBottom = viewportOrigin + viewport.size.height - _visibleContentBottomInset;
    String? topEventId;
    double? topEventPosition;

    for (final item in _timelineItems) {
      final eventBox = _eventViewportKeys[item.id]?.currentContext?.findRenderObject() as RenderBox?;
      if (eventBox == null || !eventBox.attached) continue;
      final eventTop = eventBox.localToGlobal(Offset.zero).dy;
      final eventBottom = eventTop + eventBox.size.height;
      if (eventBottom <= viewportTop || eventTop >= viewportBottom) continue;
      final anchorEventId = _restorableHistoryAnchorFor(item);
      if (anchorEventId == null) continue;
      final visibleTop = eventTop < viewportTop ? viewportTop : eventTop;
      if (topEventPosition == null || visibleTop < topEventPosition) {
        topEventPosition = visibleTop;
        topEventId = anchorEventId;
      }
    }

    _eventViewportKeys.removeWhere((_, key) => key.currentContext == null);
    if (topEventId != null) widget.onViewportAnchorChanged!(topEventId);
  }

  void _revealUserMessage(String eventId) {
    final generation = ++_scrollGeneration;
    _scheduleEventReveal(
      eventId,
      generation: generation,
      remainingFrames: 20,
      probedForLayout: false,
    );
  }

  void _revealFollowedEvent(String eventId) {
    final generation = ++_scrollGeneration;
    _scheduleEventReveal(
      eventId,
      generation: generation,
      remainingFrames: 3,
      probedForLayout: false,
    );
  }

  void _handleConversationActivityDisplayed(String eventId) {
    if (!mounted) return;
    if (_isFollowingTail) {
      _revealFollowedEvent(eventId);
    } else if (_autoFollowEligible) {
      _activateTailFollowAtBoundary();
    }
  }

  void _scheduleEventReveal(
    String eventId, {
    required int generation,
    required int remainingFrames,
    required bool probedForLayout,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _scrollGeneration || !_scrollController.hasClients) {
        return;
      }

      final viewport = _scrollViewportKey.currentContext?.findRenderObject() as RenderBox?;
      if (viewport == null || !viewport.attached) {
        if (remainingFrames > 1) {
          _scheduleEventReveal(
            eventId,
            generation: generation,
            remainingFrames: remainingFrames - 1,
            probedForLayout: probedForLayout,
          );
        }
        return;
      }

      final eventBox = _eventViewportKeys[eventId]?.currentContext?.findRenderObject() as RenderBox?;
      if (eventBox == null || !eventBox.attached) {
        final position = _scrollController.position;
        final probeTarget = position.maxScrollExtent;
        if ((probeTarget - position.pixels).abs() > 0.5) {
          _scrollController.jumpTo(probeTarget);
        }
        if (remainingFrames > 1) {
          _scheduleEventReveal(
            eventId,
            generation: generation,
            remainingFrames: remainingFrames - 1,
            probedForLayout: true,
          );
        }
        return;
      }

      final viewportOrigin = viewport.localToGlobal(Offset.zero).dy;
      final visibleTop = viewportOrigin + _visibleContentTopInset;
      final visibleBottom = viewportOrigin + viewport.size.height - _visibleContentBottomInset;
      final eventTop = eventBox.localToGlobal(Offset.zero).dy;
      final eventBottom = eventTop + eventBox.size.height;
      final fullyVisible = eventTop >= visibleTop - 0.5 && eventBottom <= visibleBottom + 0.5;
      if (fullyVisible && !probedForLayout) return;
      if (eventBottom <= visibleBottom + 0.5 && !probedForLayout) return;

      final position = _scrollController.position;
      final target = (position.pixels + eventBottom - visibleBottom).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if ((target - position.pixels).abs() > 0.5) {
        _scrollController.jumpTo(target);
      }
    });
  }

  void _animateToBottomForNewAgentEvent() {
    if (!mounted || _timelineItems.isEmpty) return;
    final generation = ++_scrollGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _scrollGeneration || !_scrollController.hasClients) {
        return;
      }
      final target = _scrollController.position.maxScrollExtent;
      if ((target - _scrollController.offset).abs() <= 0.5) return;
      unawaited(_runNewAgentFollowScroll(generation, target));
    });
  }

  Future<void> _runNewAgentFollowScroll(int generation, double target) async {
    await _scrollController.animateTo(target, duration: _newAgentFollowScrollDuration, curve: Curves.easeOutCubic);
    if (!mounted || generation != _scrollGeneration || !_scrollController.hasClients) {
      return;
    }
    _jumpToBottomNow();
  }

  void _scrollToBottom({int remainingFrames = 3}) {
    if (!mounted || _timelineItems.isEmpty) return;
    final generation = ++_scrollGeneration;
    _scheduleBottomSettle(generation, remainingFrames);
  }

  void _scheduleBottomSettle(int generation, int remainingFrames) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (generation != _scrollGeneration) return;
      if (!mounted || !_scrollController.hasClients) return;
      _jumpToBottomNow();
      if (remainingFrames > 1) {
        _scheduleBottomSettle(generation, remainingFrames - 1);
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _jumpToBottomNow() {
    if (!_scrollController.hasClients) return;
    _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
  }

  void _activateTailFollowAtBoundary({int remainingFrames = 2}) {
    if (!mounted ||
        !_autoFollowEligible ||
        _isFollowingTail ||
        (_openAtTail && !_hasResolvedOpeningTailAlignment) ||
        _timelineItems.isEmpty) {
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_autoFollowEligible || _isFollowingTail) return;
      final reachedBoundary = _latestContentReachedComposerBoundary();
      if (reachedBoundary == null && remainingFrames > 1) {
        _activateTailFollowAtBoundary(remainingFrames: remainingFrames - 1);
        return;
      }
      if (reachedBoundary != true) return;
      _isFollowingTail = true;
      _revealFollowedEvent(_timelineItems.last.id);
    });
  }

  bool? _latestContentReachedComposerBoundary() {
    if (_timelineItems.isEmpty) return false;
    final viewport = _scrollViewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewport == null || !viewport.attached) return null;

    final latestBox = _eventViewportKeys[_timelineItems.last.id]?.currentContext?.findRenderObject() as RenderBox?;
    if (latestBox != null && latestBox.attached) {
      final viewportBottom = viewport.localToGlobal(Offset.zero).dy + viewport.size.height - _visibleContentBottomInset;
      final latestBottom = latestBox.localToGlobal(Offset.zero).dy + latestBox.size.height;
      return latestBottom >= viewportBottom - 0.5;
    }

    if (!_scrollController.hasClients) return null;
    final position = _scrollController.position;
    return position.maxScrollExtent - position.pixels > 0.5;
  }

  void _beginInlineEdit(CanonicalEvent event) {
    _editController?.dispose();
    setState(() {
      _editController = SlashCommandTextController()..setDraftText(event.text);
      _editingEventId = event.id;
      _editAttachments = List.unmodifiable(event.userAttachments.map(InlineEditAttachment.existing));
      _editAttachmentError = null;
    });
  }

  void _cancelInlineEdit({bool notify = true}) {
    _editController?.dispose();
    _editController = null;
    _editingEventId = null;
    _editAttachments = const [];
    _editAttachmentError = null;
    if (notify && mounted) setState(() {});
  }

  Future<void> _addInlineEditAttachments() async {
    List<InlineEditAttachmentSelection> selections;
    try {
      selections = await (widget.pickEditAttachmentFiles?.call() ?? _pickInlineEditAttachments());
    } on Object {
      if (mounted) {
        setState(() => _editAttachmentError = _attachmentL10n.attachmentErrorOpenFailed);
      }
      return;
    }
    for (final selection in selections) {
      if (!mounted || _editingEventId == null) return;
      final bytes = selection.bytes;
      final name = _safeAttachmentName(selection.name);
      final error = _inlineAttachmentValidationError(bytes.length);
      final item = InlineEditAttachment(
        id: const Uuid().v4(),
        name: name,
        sizeBytes: bytes.length,
        isImage: RegExp(
          r'\.(png|jpe?g|gif|webp)$',
          caseSensitive: false,
        ).hasMatch(name),
        isExisting: false,
        bytes: bytes,
        status: error == null ? InlineEditAttachmentStatus.ready : InlineEditAttachmentStatus.failed,
        error: error,
      );
      setState(() {
        _editAttachments = List.unmodifiable([..._editAttachments, item]);
        _editAttachmentError = error;
      });
    }
  }

  Future<List<InlineEditAttachmentSelection>> _pickInlineEditAttachments() async {
    final files = await openFiles();
    final selections = <InlineEditAttachmentSelection>[];
    for (final file in files) {
      selections.add(
        InlineEditAttachmentSelection(
          name: file.name,
          bytes: await file.readAsBytes(),
        ),
      );
    }
    return selections;
  }

  /// Fallback when no device capability is wired: the canonical limits.
  static const Capability _defaultAttachmentCapability = Capability(supportsAttachments: true);

  String? _inlineAttachmentValidationError(
    int nextBytes, {
    String? excludingId,
  }) {
    final retained = _editAttachments.where((attachment) => attachment.id != excludingId).toList(growable: false);
    final rejection = DraftAttachmentPolicy.check(
      // Inline edit edits an already-admitted turn, so it always admits
      // attachments and applies only the device's size and count limits.
      capability: _inlineAttachmentLimits(),
      existingCount: retained.length,
      existingBytes: retained.fold<int>(0, (sum, item) => sum + item.sizeBytes),
      nextBytes: nextBytes,
    );
    if (rejection == null) return null;
    return DraftAttachmentErrorText.describe(_attachmentL10n, rejection);
  }

  AppLocalizations get _attachmentL10n => AppLocalizations.of(context) ?? AppLocalizationsEn();

  Capability _inlineAttachmentLimits() {
    final capability = widget.attachmentCapability?.call();
    if (capability == null) return _defaultAttachmentCapability;
    return Capability(
      supportsAttachments: true,
      attachmentMaxFileBytes: capability.attachmentMaxFileBytes,
      attachmentMaxFilesPerMessage: capability.attachmentMaxFilesPerMessage,
      attachmentMaxTotalBytesPerMessage: capability.attachmentMaxTotalBytesPerMessage,
    );
  }

  void _dismissInlineEditAttachmentError() {
    if (_editAttachmentError == null) return;
    setState(() => _editAttachmentError = null);
  }

  static String _safeAttachmentName(String input) {
    final name = input.split(RegExp(r'[/\\]')).last.trim();
    return name.isEmpty || name == '.' || name == '..' ? 'attachment' : name;
  }

  void _removeInlineEditAttachment(String id) {
    setState(() {
      _editAttachments = List.unmodifiable(
        _editAttachments.where((attachment) => attachment.id != id),
      );
      _editAttachmentError = null;
    });
  }

  void _retryInlineEditAttachment(String id) {
    final index = _editAttachments.indexWhere((attachment) => attachment.id == id);
    if (index < 0) return;
    final item = _editAttachments[index];
    final error = item.bytes == null
        ? _attachmentL10n.attachmentErrorReadFailed
        : _inlineAttachmentValidationError(
            item.bytes!.length,
            excludingId: item.id,
          );
    setState(() {
      _editAttachments = List.unmodifiable([
        for (var i = 0; i < _editAttachments.length; i++)
          if (i == index)
            InlineEditAttachment(
              id: item.id,
              name: item.name,
              sizeBytes: item.sizeBytes,
              isImage: item.isImage,
              isExisting: item.isExisting,
              attachment: item.attachment,
              bytes: item.bytes,
              status: error == null ? InlineEditAttachmentStatus.ready : InlineEditAttachmentStatus.failed,
              error: error,
            )
          else
            _editAttachments[i],
      ]);
      _editAttachmentError = error;
    });
  }

  List<Map<String, dynamic>> _serializeInlineEditAttachments() => List.unmodifiable(
    _editAttachments.map((attachment) {
      if (attachment.isExisting) {
        return <String, dynamic>{'reference_id': attachment.id};
      }
      final bytes = attachment.bytes!;
      return <String, dynamic>{
        'name': attachment.name,
        'size_bytes': bytes.length,
        'sha256': sha256.convert(bytes).toString(),
        'data_base64': base64Encode(bytes),
      };
    }),
  );

  Future<void> _replayTurn(
    CanonicalEvent event, {
    required TurnReplayAction action,
    String? message,
  }) async {
    final requestId = event.requestId;
    if (requestId == null || requestId.isEmpty || !event.isReplayableRootTurn || _replayPendingEventId != null) {
      return;
    }
    setState(() => _replayPendingEventId = event.id);
    final messagesCubit = context.read<SessionMessagesCubit>();
    final attachmentEdits = action == TurnReplayAction.edit ? _serializeInlineEditAttachments() : null;
    var confirmedUnsafe = false;
    var confirmedDropSteers = false;
    var retriedAfterRevisionMismatch = false;
    late TurnReplayResult result;
    try {
      while (true) {
        result = await messagesCubit.replayTurn(
          targetRequestId: requestId,
          targetMessageId: event.messageId,
          targetTurnId: event.turnId,
          action: action,
          message: message,
          attachmentEdits: attachmentEdits,
          confirmedReplayUnsafe: confirmedUnsafe,
          confirmedDropSteers: confirmedDropSteers,
        );
        if (!mounted) return;
        if (result.outcome == 'history_revision_mismatch' &&
            !retriedAfterRevisionMismatch &&
            result.historyRevision != null) {
          retriedAfterRevisionMismatch = true;
          continue;
        }
        final needsUnsafeConfirmation = result.requiresConfirmation && !confirmedUnsafe;
        final needsSteerDropConfirmation =
            (result.requiresSteerDropConfirmation || result.containsSteers) && !confirmedDropSteers;
        if (needsUnsafeConfirmation || needsSteerDropConfirmation) {
          final confirmed = await _confirmReplay(
            action: action,
            safety: result.safety,
            confirmsUnsafe: needsUnsafeConfirmation,
            confirmsSteerDrop: needsSteerDropConfirmation,
          );
          if (!mounted) return;
          if (!confirmed) {
            return;
          }
          confirmedUnsafe = confirmedUnsafe || needsUnsafeConfirmation;
          confirmedDropSteers = confirmedDropSteers || needsSteerDropConfirmation;
          continue;
        }
        break;
      }
      if (result.isAccepted) {
        _cancelInlineEdit(notify: false);
      } else {
        final error = _turnReplayError(result.outcome);
        BrainActivityView.debugOnReplayError?.call(error);
        ToastUtils.showError(context, error);
      }
    } catch (_) {
      if (mounted) {
        const error = 'Replay outcome could not be confirmed. Check conversation history before retrying.';
        BrainActivityView.debugOnReplayError?.call(error);
        ToastUtils.showError(
          context,
          error,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _replayPendingEventId = null);
      }
    }
  }

  Future<void> _forkSession(CanonicalEvent event) async {
    if (!event.isForkableFinalAnswer ||
        _forkPendingEventId != null ||
        event.messageId == null ||
        event.turnId == null) {
      return;
    }
    setState(() => _forkPendingEventId = event.id);
    final cubit = context.read<ConversationInputCubit>();
    final result = await cubit.forkSession(
      targetMessageId: event.messageId!,
      targetTurnId: event.turnId!,
    );
    if (!mounted) return;
    setState(() => _forkPendingEventId = null);
    if (result.navigationFailed) {
      ToastUtils.showError(
        context,
        'Fork created, but it could not be opened. Select it from the sidebar.',
      );
    } else if (!result.isAccepted) {
      ToastUtils.showError(context, 'Could not fork this conversation.');
    }
  }

  Future<bool> _confirmReplay({
    required TurnReplayAction action,
    required TurnReplaySafety safety,
    required bool confirmsUnsafe,
    required bool confirmsSteerDrop,
  }) async {
    return await showDialog<bool>(
          context: context,
          builder: (_) => TurnReplayConfirmationDialog(
            action: action,
            safety: safety,
            confirmsUnsafe: confirmsUnsafe,
            confirmsSteerDrop: confirmsSteerDrop,
          ),
        ) ??
        false;
  }

  String _turnReplayError(String outcome) => switch (outcome) {
    'not_latest_turn' => 'Only the latest user turn can be edited or retried.',
    'turn_boundary_not_found' => 'This message does not have a reliable turn boundary.',
    'session_not_idle' => 'Sanad could not finish stopping the active turn.',
    'already_in_progress' => 'A message edit or retry is already in progress.',
    'target_not_replayable_input' => 'Steering messages cannot be edited or retried.',
    'history_revision_mismatch' => 'This conversation changed before the edit could start.',
    'target_precedes_compaction' => 'Messages before context compaction cannot be edited or retried.',
    'identity_incomplete' => 'This message does not have a reliable turn boundary.',
    'steer_reinjection_confirmation_required' => 'Retrying this turn will not send its steering messages again.',
    'ownership_mismatch' => 'Attachment ownership could not be verified for replay.',
    'attachments_unsupported' => 'Attachment replay is not supported on this connection.',
    'missing_session' => 'No active conversation found for replay.',
    'disconnected' => 'Disconnected from agent. Reconnect and check conversation history before retrying.',
    'invalid_response' => 'Replay outcome could not be confirmed. Check conversation history before retrying.',
    'timeout' => 'Replay request timed out. Check conversation history before retrying.',
    'unconfirmed' => 'Replay outcome could not be confirmed. Check conversation history before retrying.',
    _ => 'Sanad could not edit or retry this message.',
  };

  void _handleSendMessage(String message, {MessageDeliveryIntent intent = MessageDeliveryIntent.auto}) {
    _awaitingLocalUserMessage = true;
    widget.onSendMessage(message, intent: intent);
  }

  // ── Build ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final topPadding = MediaQuery.paddingOf(context).top + 48.0;
    final bottomPadding = _composerHeight + 12.0;
    _visibleContentTopInset = topPadding;
    _visibleContentBottomInset = bottomPadding;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _updateComposerHeight();
      _resolveOpeningTailAlignment();
    });

    if (widget.visualState.isNewConversation) {
      return Container(
        color: Colors.transparent,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: SidebarBreakpoints.maxConversationWidth),
            child: NewChatView(
              onSendMessage: _handleSendMessage,
              onStop: widget.onStop,
            ),
          ),
        ),
      );
    }

    return ConversationClockScope(
      clock: _clockNotifier,
      child: Container(
        color: Colors.transparent,
        padding: const EdgeInsets.symmetric(horizontal: 8.0),
        child: Stack(
          children: [
            Positioned.fill(
              child: !_hasMeasuredComposer || _timelineItems.isEmpty
                  ? const SizedBox.shrink()
                  : Opacity(
                      opacity: !_openAtTail || _hasResolvedOpeningTailAlignment ? 1 : 0,
                      child: Container(
                        key: const Key('chat_messages_list'),
                        child: ShaderMask(
                          shaderCallback: (Rect rect) {
                            return const LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.transparent,
                                Colors.black,
                                Colors.black,
                                Colors.transparent,
                              ],
                              stops: [0.0, 0.03, 0.97, 1.0],
                            ).createShader(rect);
                          },
                          blendMode: BlendMode.dstIn,
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final viewportHeight = constraints.maxHeight;
                              final anchorPixels = _openAtTail
                                  ? _openingTailAnchorPixels ?? viewportHeight - bottomPadding
                                  : topPadding;
                              final anchor = viewportHeight > 0
                                  ? (anchorPixels / viewportHeight).clamp(0.0, 1.0).toDouble()
                                  : 0.0;

                              return SizedBox.expand(
                                key: _scrollViewportKey,
                                child: NotificationListener<Notification>(
                                  onNotification: _handleScrollNotification,
                                  child: ComposerTapDismissRegion(
                                    key: ValueKey(
                                      'conversation-timeline:${widget.sessionId ?? 'new'}',
                                    ),
                                    child: CustomScrollView(
                                      key: const Key('conversation_timeline_scroll'),
                                      controller: _scrollController,
                                      center: _conversationAnchorKey,
                                      anchor: anchor,
                                      slivers: [
                                        SliverPadding(
                                          padding: EdgeInsets.fromLTRB(8, topPadding, 8, 0),
                                          sliver: SliverList.builder(
                                            itemCount: _openAnchorIndex,
                                            itemBuilder: (context, index) {
                                              final itemIndex = _openAnchorIndex - index - 1;
                                              final item = _timelineItems[itemIndex];
                                              return Center(
                                                child: ConstrainedBox(
                                                  constraints: const BoxConstraints(
                                                    maxWidth: SidebarBreakpoints.maxConversationWidth,
                                                  ),
                                                  child: _buildViewportTrackedItem(item),
                                                ),
                                              );
                                            },
                                          ),
                                        ),
                                        SliverPadding(
                                          key: _conversationAnchorKey,
                                          padding: EdgeInsets.fromLTRB(8, 8, 8, bottomPadding),
                                          sliver: SliverList.builder(
                                            itemCount: _timelineItems.length - _openAnchorIndex,
                                            itemBuilder: (context, index) {
                                              final itemIndex = _openAnchorIndex + index;
                                              final item = _timelineItems[itemIndex];
                                              return Center(
                                                child: ConstrainedBox(
                                                  constraints: const BoxConstraints(
                                                    maxWidth: SidebarBreakpoints.maxConversationWidth,
                                                  ),
                                                  child: _buildViewportTrackedItem(item),
                                                ),
                                              );
                                            },
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
            ),
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: SizeChangedLayoutNotifier(
                child: NotificationListener<SizeChangedLayoutNotification>(
                  onNotification: (notification) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      _updateComposerHeight();
                    });
                    return true;
                  },
                  child: Container(
                    key: _composerKey,
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: SidebarBreakpoints.maxConversationWidth,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_activityEligible)
                              SizedBox(
                                height: 38,
                                child: OverflowBox(
                                  minHeight: 52,
                                  maxHeight: 52,
                                  alignment: Alignment.topCenter,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 24),
                                    child: ConversationActivityBar(
                                      key: const Key('fixed_conversation_activity_bar'),
                                      clock: _clockNotifier,
                                      activity: resolveCurrentActivity(
                                        _messages,
                                        activityEligible: _activityEligible,
                                      ),
                                      latestDescription: resolveLatestToolDescription(_messages),
                                      executionSnapshot: widget.executionSnapshot,
                                      isRtl: resolveConversationIsRtl(_messages),
                                    ),
                                  ),
                                ),
                              ),
                            ConversationInputPanel(
                              onSendMessage: _handleSendMessage,
                              onStop: widget.onStop,
                              sessionId: widget.composerSessionId ?? widget.sessionId,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildViewportTrackedItem(ConversationTimelineItem item) {
    final entranceEvent = item.isActivity ? item.activity!.event : item.events.first;
    final animateEntrance =
        entranceEvent != null &&
        entranceEvent.kind != EventKind.userMessage &&
        _pendingEntranceEventIds.remove(entranceEvent.id) &&
        !item.isActivity;
    for (final event in item.events.skip(1)) {
      _pendingEntranceEventIds.remove(event.id);
    }
    return SizedBox(
      key: _eventViewportKeys.putIfAbsent(item.id, () => GlobalKey()),
      width: double.infinity,
      child: _AgentEventEntrance(
        key: ValueKey('agent-event-entrance:${item.id}'),
        animate: animateEntrance,
        child: item.isActivity
            ? ConversationActivityTile(
                activity: item.activity!,
                executionSnapshot: widget.executionSnapshot,
                onDisplayed: () => _handleConversationActivityDisplayed(
                  item.id,
                ),
              )
            : item.isToolGroup
            ? ToolGroupTile(
                key: ValueKey('tool-group:${item.id}'),
                item: item,
                isExpanded: _isToolGroupExpanded(item),
                onToggleExpanded: (expanded) => _onToolGroupToggleExpanded(item, expanded),
                expandedChildEventIds: {
                  for (final event in item.events)
                    if (_isEventExpanded(event)) event.id,
                },
                viewImageMediaLoader: widget.viewImageMediaLoader,
                userAttachmentMediaLoader: widget.userAttachmentMediaLoader,
                onChildToggleExpanded: (eventId, expanded) {
                  _explicitlyInteractedEventIds.add(eventId);
                  if (expanded) {
                    _expandedEventIds.add(eventId);
                  } else {
                    _expandedEventIds.remove(eventId);
                  }
                },
              )
            : _buildEventTile(item.event),
      ),
    );
  }

  String _toolGroupExpansionId(ConversationTimelineItem item) => 'tool-group:${item.id}';

  Widget _buildEventTile(CanonicalEvent event) {
    final latestRootIndex = _latestReplayableRootIndex(_messages);
    final canReplay = !widget.hasNewerHistory && latestRootIndex >= 0 && _messages[latestRootIndex].id == event.id;
    final canFork = event.isForkableFinalAnswer;
    return BlocSelector<ConversationInputCubit, ConversationInputState, String?>(
      selector: (state) => state.pendingSuspendedRequest?.toolName,
      builder: (context, pendingToolName) => EventTile(
        key: ValueKey(event.id),
        event: event,
        sessionId: widget.sessionId,
        viewImageMediaLoader: widget.viewImageMediaLoader,
        userAttachmentMediaLoader: widget.userAttachmentMediaLoader,
        waitingIndicator: event.status == EventStatus.running && pendingToolName == event.toolName
            ? (event.toolName == 'system_ask_user' ? ToolWaitingIndicator.question : ToolWaitingIndicator.permission)
            : ToolWaitingIndicator.none,
        isExpanded: _isEventExpanded(event),
        onToggleExpanded: (expanded) {
          _explicitlyInteractedEventIds.add(event.id);
          if (expanded) {
            _expandedEventIds.add(event.id);
          } else {
            _expandedEventIds.remove(event.id);
          }
        },
        onCancelPendingSteer: (requestId) =>
            context.read<ConversationInputCubit>().cancelPendingSteer(requestId: requestId),
        isCancellingPendingSteer:
            event.requestId != null && widget.pendingSteerCancellationRequestIds.contains(event.requestId),
        canReplay: canReplay,
        isEditing: _editingEventId == event.id,
        isReplayPending: _replayPendingEventId == event.id,
        editController: _editingEventId == event.id ? _editController : null,
        editAttachments: _editingEventId == event.id ? _editAttachments : const [],
        editAttachmentError: _editingEventId == event.id ? _editAttachmentError : null,
        onAddEditAttachment: _editingEventId == event.id ? _addInlineEditAttachments : null,
        onRemoveEditAttachment: _editingEventId == event.id ? _removeInlineEditAttachment : null,
        onRetryEditAttachment: _editingEventId == event.id ? _retryInlineEditAttachment : null,
        onDismissEditAttachmentError: _editingEventId == event.id ? _dismissInlineEditAttachmentError : null,
        onBeginEdit: canReplay ? () => _beginInlineEdit(event) : null,
        onCancelEdit: _cancelInlineEdit,
        onSubmitEdit: canReplay
            ? () async {
                final text = _editController?.exportPlainText().trim() ?? '';
                if (text.isEmpty && _editAttachments.isEmpty) return;
                if (_editAttachments.any(
                  (attachment) => attachment.status == InlineEditAttachmentStatus.failed,
                )) {
                  setState(() {
                    _editAttachmentError = _attachmentL10n.attachmentErrorResolveFailedBeforeSend;
                  });
                  return;
                }
                await _replayTurn(
                  event,
                  action: TurnReplayAction.edit,
                  message: text,
                );
              }
            : null,
        onRetry: canReplay ? () => _replayTurn(event, action: TurnReplayAction.retry) : null,
        canFork: canFork,
        isForkPending: _forkPendingEventId == event.id,
        onFork: canFork ? () => _forkSession(event) : null,
      ),
    );
  }
}

class _AgentEventEntrance extends StatefulWidget {
  const _AgentEventEntrance({super.key, required this.animate, required this.child});

  final bool animate;
  final Widget child;

  @override
  State<_AgentEventEntrance> createState() => _AgentEventEntranceState();
}

class _AgentEventEntranceState extends State<_AgentEventEntrance> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _progress;
  late bool _isComplete;

  @override
  void initState() {
    super.initState();
    _isComplete = !widget.animate;
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      value: widget.animate ? 0 : 1,
    )..addStatusListener(_handleAnimationStatus);
    _progress = CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic);
    if (widget.animate) {
      unawaited(_controller.forward());
    }
  }

  void _handleAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted && !_isComplete) {
      setState(() => _isComplete = true);
    }
  }

  @override
  void didUpdateWidget(covariant _AgentEventEntrance oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animate && !oldWidget.animate) {
      _isComplete = false;
      _controller.value = 0;
      unawaited(_controller.forward());
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_handleAnimationStatus);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isComplete) return widget.child;

    return FadeTransition(
      opacity: _progress,
      child: SlideTransition(
        position: Tween<Offset>(begin: const Offset(0, 0.04), end: Offset.zero).animate(_progress),
        child: widget.child,
      ),
    );
  }
}
