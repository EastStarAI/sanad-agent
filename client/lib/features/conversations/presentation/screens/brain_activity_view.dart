import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'dart:async';

import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_visual_state.dart';
import 'package:sanad_client/features/home/presentation/widgets/new_chat_view.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input_panel.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/pending_interactive_cards.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_tap_dismiss_region.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_activity_bar.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/agent_event_entrance.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/completion_paint_observer.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/user_message_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/tool_group_tile.dart';
import 'package:sanad_client/features/conversations/presentation/controllers/turn_replay_actions.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/turn_replay_result.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/controllers/inline_turn_edit_controller.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/l10n/app_localizations_en.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/utils/toast_utils.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_clock_scope.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_tail_follow.dart';
import 'package:sanad_client/features/conversations/presentation/utils/manual_scroll_anchor_tracker.dart';
import 'package:sanad_client/features/conversations/presentation/utils/pending_card_reveal_controller.dart';
import 'package:sanad_client/features/conversations/presentation/utils/timeline_history_anchors.dart';
import 'package:sanad_client/features/conversations/presentation/utils/timeline_scroll_metrics_tracker.dart';
import 'package:sanad_client/features/conversations/presentation/utils/timeline_visible_anchor.dart';
import 'package:sanad_client/features/conversations/presentation/utils/stream_reveal_timeline_controller.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_geometry.dart';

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
class BrainActivityView extends CompletionPaintTrackedWidget {
  static ValueChanged<String>? debugOnReplayError;

  final Stream<List<CanonicalEvent>>? messagesStream;
  final List<CanonicalEvent> initialMessages;
  final SendMessageCallback onSendMessage;
  final VoidCallback? onStop;
  @override
  final String? sessionId;
  @override
  final String? composerSessionId;
  final String? initialViewportAnchorEventId;
  final bool followLatestOnOpen;
  final ValueChanged<String>? onViewportAnchorChanged;
  final ConversationVisualState visualState;
  @override
  final bool activityEligible;
  @override
  final SessionExecutionSnapshot? executionSnapshot;
  final Set<String> pendingSteerCancellationRequestIds;
  final Set<String> pendingSteerSendNowInFlightMessageIds;
  final bool supportsPendingSteerSendNow;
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

  /// Brings a waiting card into view when the Background tasks tab asks for
  /// one; the card stays the tail item, so the request is a scroll plus a
  /// highlight, never a second copy of the card.
  final PendingCardRevealController? pendingCardReveal;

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
    this.pendingSteerSendNowInFlightMessageIds = const {},
    this.supportsPendingSteerSendNow = false,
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
    this.pendingCardReveal,
    this.attachmentCapability,
    this.viewImageMediaLoader,
    this.userAttachmentMediaLoader,
  });

  @override
  State<BrainActivityView> createState() => _BrainActivityViewState();
}

class _BrainActivityViewState extends State<BrainActivityView>
    with CompletionPaintObserver<BrainActivityView>, WidgetsBindingObserver {
  static const int _maxAutomaticHistoryFillPages = 3;
  static const int _maxHistoryRetryAttempts = 3;

  final ScrollController _scrollController = ScrollController(
    keepScrollOffset: false,
  );
  late final ConversationTailFollow _tailFollow = ConversationTailFollow(_scrollController);
  int get _scrollGeneration => _tailFollow.generation;
  set _scrollGeneration(int value) => _tailFollow.generation = value;
  final GlobalKey _conversationAnchorKey = GlobalKey();
  final GlobalKey _scrollViewportKey = GlobalKey();
  final GlobalKey _composerKey = GlobalKey();
  ValueKey<String> get _pendingCardsItemKey => ValueKey('pending-cards-tail:${widget.sessionId ?? ''}');
  final GlobalKey _pendingCardsKey = GlobalKey();
  bool _hasPendingCards = false;
  bool _syncedInitialPending = false;
  String? _revealedCardToolCallId;
  int _lastRevealRevision = 0;
  final Map<String, GlobalKey> _eventViewportKeys = {};
  double _composerHeight = ConversationTimelineGeometry.defaultComposerHeight;
  bool _hasMeasuredComposer = false;
  double _visibleContentTopInset = 0;
  double _visibleContentBottomInset = 0;
  final TimelineScrollMetricsTracker _scrollMetrics = TimelineScrollMetricsTracker();
  bool _awaitingLocalUserMessage = false;
  final ManualScrollAnchorTracker _manualAnchorTracker = ManualScrollAnchorTracker();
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

  late final InlineTurnEditController _inlineEditor;
  String? _replayPendingEventId;
  String? _forkPendingEventId;
  int _openAnchorIndex = 0;
  bool _openAtTail = false;
  bool _hasResolvedOpeningTailAlignment = true;
  double? _openingTailAnchorPixels;
  bool get _autoFollowEligible => _tailFollow.autoFollowEligible;
  set _autoFollowEligible(bool value) => _tailFollow.autoFollowEligible = value;
  bool get _isFollowingTail => _tailFollow.isFollowingTail;
  set _isFollowingTail(bool value) => _tailFollow.isFollowingTail = value;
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
    WidgetsBinding.instance.addObserver(this);
    _inlineEditor = InlineTurnEditController(
      l10n: () => AppLocalizations.of(context) ?? AppLocalizationsEn(),
      attachmentCapability: () => widget.attachmentCapability?.call(),
      isMounted: () => mounted,
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
    _messages = List.from(widget.initialMessages);
    _timelineItems = projectConversationTimeline(
      _messages,
      activityEligible: widget.activityEligible,
      includeActivityItem: false,
    );
    _prepareInitialSessionPosition();
    _isOpeningSession = _timelineItems.isEmpty;
    _subscribeToMessages();
    widget.pendingCardReveal?.addListener(_handlePendingCardReveal);
    _syncClockTimer();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _updateComposerHeight();
      _requestMissingSavedAnchor();
      _maybeAutoFillHistory();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reveal.updateReducedMotion(notify: false);
  }

  @override
  void didChangeAccessibilityFeatures() {
    super.didChangeAccessibilityFeatures();
    if (mounted) _reveal.updateReducedMotion(notify: true);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.pendingCardReveal?.removeListener(_handlePendingCardReveal);
    _clockTimer?.cancel();
    _clockNotifier.dispose();
    unawaited(_messagesSubscription?.cancel());
    _inlineEditor.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  List<DeviceSuspendedRequest> _pendingRequestsFor(ConversationInputState s) =>
      widget.sessionId == null ? const [] : s.effectivePendingSuspendedRequests.where((r) => r.sessionId == widget.sessionId).toList(growable: false);

  /// Scrolls the waiting cards into view and marks the requested one.
  void _handlePendingCardReveal() {
    final controller = widget.pendingCardReveal;
    if (controller == null || !mounted || controller.revision == _lastRevealRevision) return;
    _lastRevealRevision = controller.revision;
    final toolCallId = controller.toolCallId;
    if (toolCallId == null) return;
    setState(() => _revealedCardToolCallId = toolCallId);
    _reveal.scrollToBottom();
  }

  bool _pendingChanged(ConversationInputState p, ConversationInputState c) =>
      !listEquals(_pendingRequestsFor(p), _pendingRequestsFor(c));

  Widget _buildPendingCards() => NotificationListener<SizeChangedLayoutNotification>(
    onNotification: (_) {
      _reveal.scheduleFollowAfterFrame();
      return false;
    },
    child: SizeChangedLayoutNotifier(
      child: BlocBuilder<ConversationInputCubit, ConversationInputState>(
        buildWhen: _pendingChanged,
        builder: (context, state) => PendingInteractiveCards(
          key: _pendingCardsKey,
          requests: _pendingRequestsFor(state),
          highlightedToolCallId: _revealedCardToolCallId,
        ),
      ),
    ),
  );

  RenderBox? get _latestTailBox {
    final pending = _pendingCardsKey.currentContext?.findRenderObject() as RenderBox?;
    if (pending != null && pending.attached && pending.size.height > 0) return pending;
    return _timelineItems.isEmpty
        ? null
        : _eventViewportKeys[_timelineItems.last.id]?.currentContext?.findRenderObject() as RenderBox?;
  }

  void _syncInitialPendingCards() {
    if (_syncedInitialPending || widget.visualState.isNewConversation) return;
    _syncedInitialPending = true;
    if (_pendingRequestsFor(context.read<ConversationInputCubit>().state).isEmpty) return;
    _hasPendingCards = true;
    _prepareInitialSessionPosition();
  }

  late final StreamRevealTimelineController _reveal = StreamRevealTimelineController(
    scrollController: _scrollController,
    tailFollow: _tailFollow,
    isMounted: () => mounted,
    messages: () => _messages,
    activityEligible: () => widget.activityEligible,
    sessionId: () => widget.sessionId,
    composerSessionId: () => widget.composerSessionId,
    readReducedMotion: () =>
        MediaQuery.disableAnimationsOf(context) ||
        WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.reduceMotion,
    autoFollowEligible: () => _autoFollowEligible,
    isFollowingTail: () => _isFollowingTail,
    hasTimelineItems: () => _timelineItems.isNotEmpty || _hasPendingCards,
    canActivateTailFollow: () => !(_openAtTail && !_hasResolvedOpeningTailAlignment),
    viewportBox: () =>
        _scrollViewportKey.currentContext?.findRenderObject() as RenderBox?,
    latestEventBox: () => _latestTailBox,
    visibleContentBottomInset: () => _visibleContentBottomInset,
    onActivateAtBoundary: () {
      if (_reveal.usesContinuousAssistantFollow) {
        _reveal.advanceFollowFrame();
      } else if (_timelineItems.isNotEmpty) {
        _revealFollowedEvent(_timelineItems.last.id);
      }
    },
    onChanged: () {
      if (mounted) setState(() {});
    },
  );

  void _handleStopRequested() {
    _reveal.admitStop();
    widget.onStop?.call();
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
      _reveal.scrollToBottom();
    }
  }

  void _requestMissingSavedAnchor() {
    if (!mounted || _openAtTail || _hasPendingCards) return;
    final anchorEventId = widget.initialViewportAnchorEventId;
    if (anchorEventId == null || anchorEventId == _attemptedAnchorEventId) {
      return;
    }
    if (!TimelineHistoryAnchors.isRestorable(widget.sessionId, anchorEventId)) {
      _attemptedAnchorEventId = anchorEventId;
      final replacement = TimelineHistoryAnchors.nearestRestorable(
        widget.sessionId,
        _timelineItems,
        _openAnchorIndex,
      );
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
      _manualAnchorTracker.clear();
      _scrollGeneration++;
      _inlineEditor.cancel(notify: false);
      _attemptedAnchorEventId = null;
      _automaticOlderHistoryFillPages = 0;
      _automaticNewerHistoryFillPages = 0;
      _olderHistoryFailureCount = 0;
      _newerHistoryFailureCount = 0;
      _olderHistoryRequestPending = false;
      _newerHistoryRequestPending = false;
      _preferOlderAutoFill = true;
      _forkPendingEventId = null;
      _reveal.clearBypassedRuns();
      _syncedInitialPending = true;
      _hasPendingCards = !widget.visualState.isNewConversation &&
          _pendingRequestsFor(context.read<ConversationInputCubit>().state).isNotEmpty;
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
      if (!isOpeningSession && _timelineItems.isNotEmpty) {
        final projectedAnchor = _timelineItems.indexWhere(
          (item) => item.events.any(
            (event) => previousAnchorEventIds.contains(event.id),
          ),
        );
        if (projectedAnchor >= 0) _openAnchorIndex = projectedAnchor;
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
        // Sending keeps active follow when the view was already following, and
        // otherwise grants follow eligibility for subsequent streamed growth
        // until the user manually scrolls away.
        _autoFollowEligible = true;
        _isFollowingTail = wasFollowingTail;
      }
      // A refreshed snapshot can be shorter than the previous timeline, so the
      // anchor is normalized after every replacement, including an empty list.
      _openAnchorIndex = _timelineItems.isEmpty
          ? 0
          : _openAnchorIndex.clamp(0, _timelineItems.length - 1).toInt();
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
      } else if (wasFollowingTail) {
        _reveal.scheduleFollowAfterFrame();
      } else {
        _revealUserMessage(messages[newUserIndex].id);
      }
      return;
    }

    // In-place growth never performs an unconditional tail jump: while the view
    // follows the tail, every row that appears or grows moves through the same
    // bounded pixel follower as streamed text.
    if (!containsNewAgentEvent) {
      if (wasFollowingTail) {
        _reveal.scheduleFollowAfterFrame();
      } else if (_autoFollowEligible) {
        _reveal.activateTailFollowAtBoundary();
      } else {
        _scrollGeneration++;
      }
      return;
    }

    if (wasFollowingTail) {
      _reveal.scheduleFollowAfterFrame();
      return;
    }
    if (_autoFollowEligible) {
      _reveal.activateTailFollowAtBoundary();
    }
  }

  void _prepareInitialSessionPosition() {
    final opensAtForkMarker =
        _timelineItems.isNotEmpty &&
        _timelineItems.last.events.any(
          (event) => event.metadata?['informational_kind'] == 'session_fork',
        );
    _openAtTail = widget.followLatestOnOpen || opensAtForkMarker || _hasPendingCards;
    _openingTailAnchorPixels = null;
    _hasResolvedOpeningTailAlignment = true;
    _autoFollowEligible = false;
    _isFollowingTail = false;
    if (_timelineItems.isEmpty && !_hasPendingCards) {
      _openAnchorIndex = 0;
      return;
    }
    if (_openAtTail &&
        !_hasPendingCards &&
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
      _openAnchorIndex = _timelineItems.isEmpty ? 0 : _timelineItems.length - 1;
      return;
    }
    final savedAnchorEventId = widget.initialViewportAnchorEventId;
    if (savedAnchorEventId != null && !TimelineHistoryAnchors.isRestorable(widget.sessionId, savedAnchorEventId)) {
      final transientIndex = _timelineItems.indexWhere(
        (item) => item.containsEventId(savedAnchorEventId),
      );
      final replacementIndex = TimelineHistoryAnchors.nearestRestorableIndex(
        widget.sessionId,
        _timelineItems,
        transientIndex < 0 ? _timelineItems.length - 1 : transientIndex,
      );
      if (replacementIndex != null) {
        _openAnchorIndex = replacementIndex;
        return;
      }
    }
    final restoredIndex = savedAnchorEventId == null || !TimelineHistoryAnchors.isRestorable(widget.sessionId, savedAnchorEventId)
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
        (_timelineItems.isEmpty && !_hasPendingCards)) {
      return;
    }

    final viewport = _scrollViewportKey.currentContext?.findRenderObject() as RenderBox?;
    final latestBox = _latestTailBox;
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

    final firstBox = _timelineItems.isEmpty
        ? latestBox
        : _eventViewportKeys[_timelineItems.first.id]?.currentContext?.findRenderObject() as RenderBox?;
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

  bool _handleScrollNotification(Notification notification) {
    if (notification is ScrollMetricsNotification) {
      if (!AppPlatform.isMobile) return false;
      final shouldPin = notification.depth == 0 && _scrollMetrics.record(notification.metrics);
      if (shouldPin) _reveal.scrollToBottom();
      return false;
    }
    if (notification is! ScrollNotification) return false;
    if (notification.depth == 0) _scrollMetrics.record(notification.metrics);
    if (notification is UserScrollNotification &&
        notification.depth == 0 &&
        notification.direction != ScrollDirection.idle) {
      _scrollGeneration++;
      _manualAnchorTracker.beginUserScroll(
        sessionId: widget.sessionId,
        generation: _scrollGeneration,
      );
      _prefetchNearEdge(
        notification.metrics,
        towardOlder: notification.direction == ScrollDirection.forward,
      );
      _autoFollowEligible = false;
      _isFollowingTail = false;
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
    if (notification is ScrollEndNotification && notification.depth == 0) {
      final token = _manualAnchorTracker.consumeEnd(
        sessionId: widget.sessionId,
      );
      if (token == null) return false;
      final returnedToTail = _tailFollow.isWithinManualReturnTolerance();
      _autoFollowEligible = returnedToTail;
      _isFollowingTail = false;
      if (returnedToTail) {
        _reveal.activateTailFollowAtBoundary();
      }
      final callback = widget.onViewportAnchorChanged;
      if (token.sessionId != null && callback != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _persistTopVisibleEvent(token: token, callback: callback);
        });
      }
    }
    return false;
  }

  void _persistTopVisibleEvent({
    required ManualScrollAnchorToken token,
    required ValueChanged<String> callback,
  }) {
    if (!_manualAnchorTracker.canPersist(
      mounted: mounted,
      token: token,
      presentedSessionId: widget.sessionId,
      presentedGeneration: _scrollGeneration,
      presentedCallback: callback,
      currentCallback: widget.onViewportAnchorChanged,
    )) {
      return;
    }
    final viewport = _scrollViewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewport == null || !viewport.attached) return;

    final topEventId = topVisibleTimelineAnchorEventId(
      viewport: viewport,
      topInset: _visibleContentTopInset,
      bottomInset: _visibleContentBottomInset,
      items: _timelineItems,
      eventViewportKeys: _eventViewportKeys,
      resolveAnchorEventId: (item) => TimelineHistoryAnchors.restorableFor(widget.sessionId, item),
    );
    _eventViewportKeys.removeWhere((_, key) => key.currentContext == null);
    if (topEventId != null) callback(topEventId);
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
        _tailFollow.jumpIfDifferent(position.maxScrollExtent);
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
      _tailFollow.revealEvent(
        eventTop: eventTop,
        eventBottom: eventBottom,
        visibleTop: visibleTop,
        visibleBottom: visibleBottom,
        probedForLayout: probedForLayout,
      );
    });
  }

  void _setReplayPending(CanonicalEvent event, bool pending) {
    if (!mounted) return;
    setState(() => _replayPendingEventId = pending ? event.id : null);
  }

  void _reportReplayError(String error) {
    BrainActivityView.debugOnReplayError?.call(error);
    if (mounted) ToastUtils.showError(context, error);
  }

  Future<void> _replayTurn(
    CanonicalEvent event, {
    required TurnReplayAction action,
    String? message,
  }) async {
    if (event.requestId == null || !event.isReplayableRootTurn || _replayPendingEventId != null) {
      return;
    }
    final messagesCubit = context.read<SessionMessagesCubit>();
    await TurnReplayActions.run(
      context: context,
      messagesCubit: messagesCubit,
      event: event,
      request: TurnReplayRequest.forRootEvent(
        event,
        action: action,
        message: message,
        attachmentEdits: action == TurnReplayAction.edit ? _inlineEditor.serializeAttachments() : null,
      ),
      onPendingChanged: (pending) => _setReplayPending(event, pending),
      isMounted: () => mounted,
      onAccepted: () => _inlineEditor.cancel(notify: false),
      onError: _reportReplayError,
    );
  }

  Future<void> _handleFailedTurnAction(
    CanonicalEvent event, {
    required bool changeRoute,
  }) async {
    if (_replayPendingEventId != null || event.requestId == null) return;
    if (!changeRoute && event.repliesToMessageId == null) return;
    final messagesCubit = context.read<SessionMessagesCubit>();
    await TurnReplayActions.runFailedTurnAction(
      context: context,
      messagesCubit: messagesCubit,
      event: event,
      expectedHistoryRevision: messagesCubit.sessionCubit.state.selectedSession?.historyRevision,
      changeRoute: changeRoute,
      onPendingChanged: (pending) => _setReplayPending(event, pending),
      isMounted: () => mounted,
      onError: _reportReplayError,
    );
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

  void _handleSendMessage(
    String message, {
    MessageDeliveryIntent intent = MessageDeliveryIntent.auto,
    SendLatencyStamp? sendStamp,
  }) {
    _awaitingLocalUserMessage = true;
    widget.onSendMessage(message, intent: intent, sendStamp: sendStamp);
  }

  // ── Build ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final topPadding = ConversationTimelineGeometry.topContentInset(MediaQuery.paddingOf(context).top);
    final bottomPadding = ConversationTimelineGeometry.bottomContentInset(_composerHeight);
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
            constraints: const BoxConstraints(maxWidth: ConversationTimelineGeometry.maxContentWidth),
            child: NewChatView(
              onSendMessage: _handleSendMessage,
              onStop: widget.onStop,
            ),
          ),
        ),
      );
    }

    _syncInitialPendingCards();
    return ConversationClockScope(
      clock: _clockNotifier,
      child: Container(
        color: Colors.transparent,
        padding: ConversationTimelineGeometry.outerPadding,
        child: BlocListener<ConversationInputCubit, ConversationInputState>(
          listenWhen: _pendingChanged,
          listener: (context, state) {
            final hasPending = _pendingRequestsFor(state).isNotEmpty;
            if (_hasPendingCards != hasPending) setState(() => _hasPendingCards = hasPending);
            _reveal.scheduleFollowAfterFrame();
          },
          child: Stack(
            children: [
              Positioned.fill(
                child: !_hasMeasuredComposer || (_timelineItems.isEmpty && !_hasPendingCards)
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
                                final anchorIndex = _timelineItems.isEmpty
                                    ? 0
                                    : _openAnchorIndex.clamp(0, _timelineItems.length - 1).toInt();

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
                                            padding: ConversationTimelineGeometry.sliverPadding(
                                              top: topPadding,
                                              bottom: 0,
                                            ),
                                            sliver: SliverList.builder(
                                              itemCount: anchorIndex,
                                              itemBuilder: (context, index) {
                                                final itemIndex = anchorIndex - index - 1;
                                                final item = _timelineItems[itemIndex];
                                                return Center(
                                                  child: ConstrainedBox(
                                                    constraints: const BoxConstraints(
                                                      maxWidth: ConversationTimelineGeometry.maxContentWidth,
                                                    ),
                                                    child: _buildViewportTrackedItem(item),
                                                  ),
                                                );
                                              },
                                            ),
                                          ),
                                          SliverPadding(
                                            key: _conversationAnchorKey,
                                            padding: ConversationTimelineGeometry.sliverPadding(
                                              top: ConversationTimelineGeometry.anchorSliverTopGap,
                                              bottom: bottomPadding,
                                            ),
                                            sliver: SliverList.builder(
                                              itemCount: _timelineItems.length - anchorIndex + (_hasPendingCards ? 1 : 0),
                                              findChildIndexCallback: (key) => key == _pendingCardsItemKey && _hasPendingCards
                                                  ? _timelineItems.length - anchorIndex
                                                  : null,
                                              itemBuilder: (context, index) {
                                                final itemIndex = anchorIndex + index;
                                                final isPending = itemIndex == _timelineItems.length;
                                                return Center(
                                                  key: isPending ? _pendingCardsItemKey : null,
                                                  child: ConstrainedBox(
                                                    constraints: const BoxConstraints(
                                                      maxWidth: ConversationTimelineGeometry.maxContentWidth,
                                                    ),
                                                    child: isPending
                                                        ? _buildPendingCards()
                                                        : _buildViewportTrackedItem(_timelineItems[itemIndex]),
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
                            maxWidth: ConversationTimelineGeometry.maxContentWidth,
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
                                onStop: widget.onStop == null ? null : _handleStopRequested,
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
      child: AgentEventEntrance(
        key: ValueKey('agent-event-entrance:${item.id}'),
        animate: animateEntrance,
        child: item.isToolGroup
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
    final failedLatestRoot =
        event.isFailedTurn &&
        failedTurnRootIsLatest(
          _messages,
          event,
          hasNewerHistory: widget.hasNewerHistory,
        );
    final canReplay = !widget.hasNewerHistory && event.isReplayableRootTurn;
    final canFork = event.isForkableFinalAnswer;
    return BlocSelector<ConversationInputCubit, ConversationInputState, ToolWaitingIndicator>(
      selector: (state) {
        if (event.status != EventStatus.running ||
            !state.effectivePendingSuspendedRequests.any((r) => r.sessionId == widget.sessionId && r.toolName == event.toolName)) {
          return ToolWaitingIndicator.none;
        }
        return event.toolName == 'system_ask_user' ? ToolWaitingIndicator.question : ToolWaitingIndicator.permission;
      },
      builder: (context, waitingIndicator) => EventTile(
        key: ValueKey(event.id),
        event: event,
        streamRevealBypassed: _reveal.isAssistantStreamBypassed(event),
        onStreamedRevealLayout: _reveal.handleStreamedRevealLayout,
        sessionId: widget.sessionId,
        viewImageMediaLoader: widget.viewImageMediaLoader,
        userAttachmentMediaLoader: widget.userAttachmentMediaLoader,
        waitingIndicator: waitingIndicator,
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
        onSendPendingSteerNow: (messageId) =>
            context.read<ConversationInputCubit>().sendPendingSteerNow(messageId: messageId),
        isSendNowInFlight:
            event.messageId != null && widget.pendingSteerSendNowInFlightMessageIds.contains(event.messageId),
        supportsPendingSteerSendNow: widget.supportsPendingSteerSendNow,
        canReplay: canReplay,
        isEditing: _inlineEditor.isEditing(event.id),
        isReplayPending: _replayPendingEventId == event.id,
        editController: _inlineEditor.controllerFor(event.id),
        editAttachments: _inlineEditor.attachmentsFor(event.id),
        editAttachmentError: _inlineEditor.attachmentErrorFor(event.id),
        onAddEditAttachment: _inlineEditor.isEditing(event.id)
            ? () => _inlineEditor.addAttachments(pickFiles: widget.pickEditAttachmentFiles)
            : null,
        onRemoveEditAttachment: _inlineEditor.isEditing(event.id) ? _inlineEditor.removeAttachment : null,
        onRetryEditAttachment: _inlineEditor.isEditing(event.id) ? _inlineEditor.retryAttachment : null,
        onDismissEditAttachmentError: _inlineEditor.isEditing(event.id) ? _inlineEditor.dismissAttachmentError : null,
        onBeginEdit: canReplay ? () => _inlineEditor.begin(event) : null,
        onCancelEdit: _inlineEditor.cancel,
        onSubmitEdit: canReplay
            ? () => _inlineEditor.submitEdit(
                event,
                replay: (target, text) => _replayTurn(
                  target,
                  action: TurnReplayAction.edit,
                  message: text,
                ),
              )
            : null,
        onRetry: event.isFailedTurn
            ? (failedLatestRoot
                  ? () => _handleFailedTurnAction(event, changeRoute: false)
                  : null)
            : (canReplay ? () => _replayTurn(event, action: TurnReplayAction.retry) : null),
        isLatestActiveRoot: failedLatestRoot,
        onChangeModelProvider: failedLatestRoot && event.failedTurnActions.contains('change_provider')
            ? () => _handleFailedTurnAction(event, changeRoute: true)
            : null,
        canFork: canFork,
        isForkPending: _forkPendingEventId == event.id,
        onFork: canFork ? () => _forkSession(event) : null,
      ),
    );
  }
}
