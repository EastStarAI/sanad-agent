import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:sanad_client/features/notifications/application/notification_action_router.dart';
import 'package:sanad_client/features/notifications/application/notification_policy_constants.dart';
import 'package:sanad_client/features/notifications/application/notification_seen_owner.dart';
import 'package:sanad_client/features/notifications/domain/models/delivered_push_ask.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_action.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_collapse_key.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_copy.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';
import 'package:sanad_client/features/notifications/domain/models/mobile_notification_catalog.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_payload.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_permission_status.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_platform_adapter.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_preferences.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_presence.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_visibility_query.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_urgency.dart';
import 'package:sanad_client/features/notifications/domain/services/notification_ask_registry.dart';
import 'package:sanad_client/features/notifications/domain/services/notification_display_policy.dart';
import 'package:sanad_client/features/notifications/domain/services/notification_quiet_window.dart';
import 'package:sanad_client/infrastructure/socket/event_deduplicator.dart';

/// What the Client did with a platform interaction that arrived before it had
/// any in-memory state — that is, the interaction whose launch started this
/// process.
///
/// A cold start has no replayed ask and no mounted conversation surface, so the
/// payload alone is the only input an answer could be built from. That is exactly
/// a decision the Agent did not make, so the Client records the interaction and
/// acts on nothing.
enum NotificationColdStartOutcome {
  /// No notification interaction started this process.
  none,

  /// An interaction arrived, was understood, and was deliberately not acted on.
  dropped,

  /// An interaction arrived with a payload this build cannot read.
  unreadable,
}

/// The one local path from an Agent notification event to an OS notification.
///
/// Both transports feed the same instance: the local socket and the cloud
/// socket are two copies of one event stream, and nothing here selects between
/// them. The service decides, and every input of that decision is injected, so
/// the matrix is testable without a socket, a window, or an operating system.
class NotificationService {
  NotificationService({
    required NotificationPlatformAdapter adapter,
    required List<Stream<Map<String, dynamic>>> eventStreams,
    required NotificationCopyResolver copyResolver,
    required NotificationPreferences Function() readPreferences,
    required NotificationPermissionStatus Function() readPermission,
    required NotificationPresence Function() readPresence,
    required NotificationActionRouter actionRouter,
    String? clientInstanceId,
    Map<NotificationActionIntent, String> Function()? readApprovalActionLabels,
    Map<NotificationKind, String> Function()? readKindLabels,
    NotificationAskRegistry? askRegistry,
    NotificationSeenOwner? seenOwner,
    NotificationQuietWindow? quietWindow,
    EventDeduplicator? deduplicator,
    Future<List<DeliveredPushAsk>> Function()? readDeliveredAsks,
    Duration deliveredReadTimeout = const Duration(milliseconds: 400),
    Future<void> Function(
      String sessionId, {
      String? kind,
      String? eventId,
      String? requestId,
      String? deviceId,
      bool allowWholeSession,
    })? onWithdrawAsk,
    Set<String> initialSeenEventIds = const <String>{},
    void Function(Set<String> ids)? onSeenEventIdsChanged,
    void Function()? onOtherDeviceUsed,
    void Function(NotificationVisibilityQuery query, bool seen)? onVisibilityCheck,
    DateTime Function()? clock,
  }) : _adapter = adapter,
       _clientInstanceId = clientInstanceId,
       _onOtherDeviceUsed = onOtherDeviceUsed,
       _onVisibilityCheck = onVisibilityCheck,
       _eventStreams = eventStreams,
       _copyResolver = copyResolver,
       _readPreferences = readPreferences,
       _readPermission = readPermission,
       _readPresence = readPresence,
       _actionRouter = actionRouter,
       _readApprovalActionLabels = readApprovalActionLabels ?? _noApprovalLabels,
       _readKindLabels = readKindLabels ?? _noKindLabels,
       _askRegistry = askRegistry ?? NotificationAskRegistry(),
       _seenOwner = seenOwner,
       _quietWindow = quietWindow ?? NotificationQuietWindow(),
       _deduplicator = deduplicator ?? EventDeduplicator(maxEntries: 512),
       _readDeliveredAsks = readDeliveredAsks,
       _deliveredReadTimeout = deliveredReadTimeout,
       _onWithdrawAsk = onWithdrawAsk,
       _onSeenEventIdsChanged = onSeenEventIdsChanged,
       _clock = clock ?? DateTime.now {
    for (final id in initialSeenEventIds) {
      if (id.isNotEmpty) _seenEventIds.add(id);
    }
    _trimSeenEventIds();
  }

  static Map<NotificationActionIntent, String> _noApprovalLabels() => const <NotificationActionIntent, String>{};

  static Map<NotificationKind, String> _noKindLabels() => const <NotificationKind, String>{};

  final NotificationPlatformAdapter _adapter;

  /// This Client's authenticated instance identity, or `null` when the build
  /// has none. It is what an origin-first instruction is matched against.
  final String? _clientInstanceId;
  final List<Stream<Map<String, dynamic>>> _eventStreams;
  final NotificationCopyResolver _copyResolver;
  final NotificationPreferences Function() _readPreferences;
  final NotificationPermissionStatus Function() _readPermission;
  final NotificationPresence Function() _readPresence;
  final NotificationActionRouter _actionRouter;
  final Map<NotificationActionIntent, String> Function() _readApprovalActionLabels;
  final Map<NotificationKind, String> Function() _readKindLabels;
  final NotificationAskRegistry _askRegistry;
  final NotificationSeenOwner? _seenOwner;
  final NotificationQuietWindow _quietWindow;

  /// Dedupe is by canonical `event_id` alone.
  ///
  /// The transport-shared [EventDeduplicator] keys on `event_id` plus a payload
  /// fingerprint, so it cannot prove that two route copies are one
  /// notification; this instance is called without a payload, which reduces the
  /// key to the event id and makes both routes collapse to one sighting.
  final EventDeduplicator _deduplicator;
  final Future<List<DeliveredPushAsk>> Function()? _readDeliveredAsks;
  final Duration _deliveredReadTimeout;
  final Future<void> Function(
    String sessionId, {
    String? kind,
    String? eventId,
    String? requestId,
    String? deviceId,
    bool allowWholeSession,
  })? _onWithdrawAsk;
  final void Function(Set<String> ids)? _onSeenEventIdsChanged;
  final void Function()? _onOtherDeviceUsed;
  final void Function(NotificationVisibilityQuery query, bool seen)? _onVisibilityCheck;

  static const int _maxSeenEventIds = 128;

  final DateTime Function() _clock;
  final List<StreamSubscription<Map<String, dynamic>>> _subscriptions = [];
  final Set<String> _presented = <String>{};
  final Map<String, String> _presentedEventIds = <String, String>{};
  final Map<String, String> _presentedRequestIds = <String, String>{};
  final Map<String, String> _presentedDeviceIds = <String, String>{};
  final Map<String, String> _presentedTags = <String, String>{};
  final Map<String, ({int token, String eventId, String? requestId, String? deviceId})> _activeDisplays =
      <String, ({int token, String eventId, String? requestId, String? deviceId})>{};
  final LinkedHashSet<String> _seenEventIds = LinkedHashSet<String>();
  int _displaySeq = 0;

  /// The identity `session_id` of the user's test notification.
  ///
  /// It is a fixed value so repeated test presses replace one banner instead of
  /// stacking: the collapse key is derived from this session plus the kind.
  static const String testSessionId = 'notification-test';

  /// How long a test notification stays meaningful.
  static const Duration testLifetime = Duration(minutes: 1);

  /// The kind the test notification borrows, so its result describes a real
  /// delivery instead of a second decision.
  ///
  /// A probe needs a kind to run the real pipeline: the global switch, the
  /// per-kind switch, the ceiling, the collapse identity, and the platform all
  /// key on one. It therefore inherits that kind's loudness, which is why
  /// Settings names the kind it uses rather than letting a quietened row look
  /// like a broken test.
  static const NotificationKind testNotificationKind = NotificationKind.completed;

  int _testSequence = 0;

  bool _started = false;
  bool _disposed = false;
  NotificationColdStartOutcome _coldStartOutcome = NotificationColdStartOutcome.none;

  static final Logger _logger = Logger('notifications');

  /// Whether the current platform can raise an OS notification at all.
  bool get isSupported => _adapter.isSupported;

  int get presentedCount => _presented.length;

  /// The outcome of the interaction that started this process, for diagnostics
  /// and tests. It is never a decision: [NotificationColdStartOutcome.dropped]
  /// and [NotificationColdStartOutcome.unreadable] both mean nothing was sent
  /// and no Client state changed.
  NotificationColdStartOutcome get coldStartOutcome => _coldStartOutcome;

  /// Prepares the platform channel and starts consuming both transports.
  ///
  /// [onPlatformReady] runs after the adapter has initialized and before any
  /// event is consumed. The composition uses it for the two things that must
  /// happen exactly there: releasing the first permission read (a platform only
  /// builds the objects that answer one inside `initialize`) and publishing that
  /// read, so no arriving event can be decided against a permission nobody has
  /// read yet. A failure in it is logged and never stops the pipeline.
  Future<void> start({Future<void> Function()? onPlatformReady}) async {
    if (_started || _disposed) return;
    _started = true;
    try {
      await _adapter.initialize(
        onResponse: (response) => unawaited(_onPlatformResponse(response)),
        approvalActionLabels: _readApprovalActionLabels(),
        kindLabels: _readKindLabels(),
      );
    } catch (error, stack) {
      _logger.warning('notification platform initialization failed', error, stack);
    }
    try {
      await onPlatformReady?.call();
    } catch (error, stack) {
      _logger.warning('notification permission could not be published', error, stack);
    }
    for (final stream in _eventStreams) {
      _subscriptions.add(
        stream.listen(
          (event) => unawaited(handleEvent(event)),
          onError: (Object error) => _logger.warning('notification event stream error', error),
        ),
      );
    }
    _coldStartOutcome = await _adoptColdStartInteraction();
    _logger.info(
      'notification service started '
      '(supported=${_adapter.isSupported} permission=${_readPermission().name} '
      'coldStart=${_coldStartOutcome.name})',
    );
  }

  /// Records the interaction that launched this process and acts on nothing.
  ///
  /// A launch interaction reaches a Client with no replayed ask state and no
  /// routed conversation surface, so answering it would build a
  /// `tool_permission_response` from the notification payload alone, and opening
  /// it would navigate with no resolved destination. The Client therefore fails
  /// closed: nothing is sent, no state is mutated, and the pending ask (when the
  /// Agent still holds one) arrives through the ordinary reconnect replay, where
  /// the user answers it in the app with full context.
  Future<NotificationColdStartOutcome> _adoptColdStartInteraction() async {
    final NotificationPlatformResponse? launch;
    try {
      launch = await _adapter.readLaunchResponse();
    } catch (error, stack) {
      _logger.warning('could not read a cold-start notification interaction', error, stack);
      return NotificationColdStartOutcome.none;
    }
    if (launch == null) return NotificationColdStartOutcome.none;
    final payload = _decode(launch.payload);
    if (payload == null) {
      _logger.warning('dropped a cold-start notification interaction with an unreadable payload');
      return NotificationColdStartOutcome.unreadable;
    }
    _logger.info(
      'dropped a cold-start notification interaction '
      '(kind=${payload.kind.wire} intent=${_actionIdOf(launch, payload) ?? 'open'})',
    );
    return NotificationColdStartOutcome.dropped;
  }

  /// Arms the quiet window. Called on every local or cloud connect, because a
  /// reconnect replays parked state that must reach the app without becoming a
  /// new interruption.
  void onTransportConnected() {
    if (_disposed || !_adapter.isSupported) return;
    _quietWindow.arm();
    _logger.fine('notification quiet window armed for ${_quietWindow.duration.inSeconds}s');
  }

  /// Applies one canonical envelope.
  ///
  /// Returns the display decision, or `null` when the event is not a
  /// notification this Client understands. A decision whose presentation the
  /// platform refused is returned as
  /// [NotificationDisplayOutcome.presentationFailed], so the Agent's own event
  /// path and the user's probe both report what actually happened.
  Future<NotificationDisplayDecision?> handleEvent(Map<String, dynamic> event) async {
    if (_disposed) return null;

    final eventName = event['event']?.toString();
    final eventPayload = event['payload'];
    final payloadMap = eventPayload is Map ? eventPayload : const <Object?, Object?>{};
    final resolvedEventType = (eventName == null || eventName.trim().isEmpty)
        ? payloadMap['type']?.toString().trim()
        : eventName.trim();
    if (resolvedEventType == NotificationPolicyWire.lastUsed) {
      final usedBy = payloadMap['client_instance_id']?.toString().trim().toLowerCase();
      final mine = _clientInstanceId?.trim().toLowerCase();
      if (usedBy != null && usedBy.isNotEmpty && usedBy != mine) {
        _onOtherDeviceUsed?.call();
      }
      return null;
    }
    if (resolvedEventType == NotificationVisibilityQuery.eventName) {
      final query = NotificationVisibilityQuery.fromEvent(
        NotificationVisibilityQuery.eventName,
        payloadMap,
      );
      if (query != null) {
        final seen = _seenOwner?.seesItem(
              sessionId: query.sessionId,
              kind: query.kind,
              requestId: query.requestId,
              eventId: query.eventId,
            ) ??
            false;
        if (seen && query.kind.isAsk) {
          _seenOwner?.registerQueryItem(
            sessionId: query.sessionId,
            kind: query.kind,
            requestId: query.requestId,
            eventId: query.eventId,
          );
        }
        _onVisibilityCheck?.call(query, seen);
      }
      return null;
    }
    final isTerminalEvent = NotificationAskRegistry.terminalSessionEvents.contains(resolvedEventType);
    final keptRequestIds = _keptRequestIds(payloadMap);
    // A terminal event that keeps background-owned cards does not end this
    // session's asks: only a kept ask's own resolution may withdraw it.
    final isTerminalSession = isTerminalEvent && keptRequestIds.isEmpty;
    final isResolvedEvent = resolvedEventType == NotificationAskRegistry.resolvedEvent;
    final terminalSessionId = event['session_id']?.toString().trim() ?? payloadMap['session_id']?.toString().trim();
    final terminalDeviceId = event['device_id']?.toString().trim() ?? payloadMap['device_id']?.toString().trim();
    final keptPendingRequestId = isTerminalEvent && keptRequestIds.isNotEmpty && terminalSessionId != null
        ? _askRegistry.pendingFor(terminalSessionId, deviceId: terminalDeviceId)?.requestId
        : null;
    final resolvedSessionId = _askRegistry.observe(event);
    if (resolvedSessionId != null ||
        (_onWithdrawAsk != null && (isResolvedEvent || isTerminalSession))) {
      final sessionId = resolvedSessionId ??
          event['session_id']?.toString().trim() ??
          payloadMap['session_id']?.toString().trim();
      if (sessionId != null && sessionId.isNotEmpty) {
        final requestId = (event['request_id'] ?? payloadMap['request_id'] ?? payloadMap['id'])?.toString().trim();
        final deviceId = (event['device_id'] ?? payloadMap['device_id'])?.toString().trim();
        final effectiveRequestId = isTerminalEvent && keptRequestIds.isNotEmpty
            ? keptPendingRequestId
            : requestId;
        await _withdrawAsk(
          sessionId,
          requestId: (effectiveRequestId?.isEmpty ?? true) ? null : effectiveRequestId,
          deviceId: (deviceId?.isEmpty ?? true) ? null : deviceId,
          allowWholeSession: isTerminalSession,
        );
      }
    }

    if (eventName == NotificationPayload.withdrawEventName) {
      final sessionId = _withdrawSessionId(event);
      if (sessionId != null) {
        final block = payloadMap['notification'] is Map ? payloadMap['notification'] as Map : const <Object?, Object?>{};
        final kind = block['kind']?.toString().trim();
        final requestId = (block['request_id'] ?? event['request_id'] ?? payloadMap['request_id'])?.toString().trim();
        final deviceId = (event['device_id'] ?? block['device_id'])?.toString().trim();
        final withdrawEventId = _withdrawEventId(event);
        final reason = block['reason']?.toString().trim();
        final parsedKind = NotificationKind.fromWire(kind);
        final temporarySeenWithdrawal =
            reason == 'seen' && (parsedKind?.isAsk ?? false);
        if (!temporarySeenWithdrawal) {
          _seenOwner?.removeItem(
            sessionId: sessionId,
            requestId: (requestId?.isEmpty ?? true) ? null : requestId,
            eventId: withdrawEventId,
            kind: (kind?.isEmpty ?? true) ? null : kind,
          );
        }
        if (temporarySeenWithdrawal) {
          // A seen ask is only temporarily withdrawn: the Agent resumes the
          // same identity when the user leaves, so it must be able to show
          // again on this Client instead of being retired as finished.
          _forgetSeenEventId(withdrawEventId);
        } else {
          // An answered ask is finished on this device whether or not it was shown:
          // a late copy (a reconnect replay or a delayed push) must not ring after
          // the answer. The record a presentation claims owns this too, so a newer
          // ask keeps its own identity.
          _retireIdentity(
            withdrawEventId,
            kind: parsedKind,
          );
        }
        await _withdrawAsk(
          sessionId,
          kind: (kind?.isEmpty ?? true) ? null : kind,
          eventId: withdrawEventId,
          requestId: (requestId?.isEmpty ?? true) ? null : requestId,
          deviceId: (deviceId?.isEmpty ?? true) ? null : deviceId,
          asksOnly: false,
          keepSeenOwner: temporarySeenWithdrawal,
        );
      }
      return null;
    }

    final payload = NotificationPayload.fromEvent(event);
    if (payload == null) return null;
    _seenOwner?.registerItem(payload);

    // Another device's step is dropped before dedupe: the ask identity is shared
    // by every step, so claiming it here would make the 90-second escalation of
    // the same ask look like a duplicate and silence the devices it exists for.
    if (!payload.isAddressedTo(_clientInstanceId)) {
      _logger.fine('notification not raised: addressed to another device');
      return NotificationDisplayDecision(
        NotificationDisplayOutcome.suppressedOtherTarget,
        kind: payload.kind,
        sessionId: payload.sessionId,
      );
    }

    // A restart keeps what was already shown; the in-process record is claimed
    // only below, once this step is really going to be presented.
    final alreadyShown = payload.eventId.isNotEmpty &&
        _seenEventIds.contains(payload.eventId);
    final decision = NotificationDisplayPolicy.decide(
      payload: payload,
      alreadyProcessed: alreadyShown,
      preferences: _readPreferences(),
      permission: _readPermission(),
      // The origin step can be redelivered by a reconnect, so it keeps the
      // replay window. The escalation and the immediate fan-out are sent once,
      // in real time, and would be lost forever if the window swallowed them.
      quietWindowOpen: _quietWindow.isOpen && !(payload.step?.isOneShot ?? false),
      presence: _readPresence(),
      now: _clock(),
      platformSupported: _adapter.isSupported,
      seenByUser: _seenOwner?.sees(payload),
    );

    if (!decision.shouldDisplay) {
      _logger.fine('notification not raised: ${decision.reason}');
      return decision;
    }

    // The one owner of "already shown": an identity is consumed only by a step
    // that is about to be presented, so every suppression above (on screen,
    // another target, the replay window, permission, a preference) leaves the
    // later escalation of the same ask free to display. Two route copies of the
    // same step still collapse to one presentation.
    if (!_deduplicator.shouldProcess(payload.eventId, transport: 'notification')) {
      _logger.fine('notification not raised: already shown');
      return NotificationDisplayDecision(
        NotificationDisplayOutcome.dropDuplicate,
        kind: payload.kind,
        sessionId: payload.sessionId,
      );
    }

    // Invalidate any older in-flight ask for this collapse key before awaiting.
    final claimToken = ++_displaySeq;
    _activeDisplays[payload.collapseKey] = (
      token: claimToken,
      eventId: payload.eventId,
      requestId: payload.requestId,
      deviceId: payload.deviceId,
    );
    try {
      if (_readDeliveredAsks != null && payload.kind.isAsk) {
        final alreadyInTray = await _hasMatchingDeliveredAsk(payload);
        if (_disposed || _activeDisplays[payload.collapseKey]?.token != claimToken) {
          return null;
        }
        if (alreadyInTray) {
          _recordPresented(payload, tag: _tagFor(payload));
          return NotificationDisplayDecision(
            NotificationDisplayOutcome.dropDuplicate,
            kind: payload.kind,
            sessionId: payload.sessionId,
          );
        }
      }
      final shown = await _display(payload, rawEvent: event, claimToken: claimToken);
      return shown ? decision : _presentationFailure(decision);
    } finally {
      if (_activeDisplays[payload.collapseKey]?.token == claimToken) {
        _activeDisplays.remove(payload.collapseKey);
      }
    }
  }

  /// Retires the exact notification identity a withdrawal names.
  ///
  /// The same record a presentation claims owns the answer, so a late dispatch
  /// copy is a duplicate and a newer notification (a different identity) stays
  /// eligible. Every kind is written to the durable list, so a restart cannot
  /// make a finished notification ring again.
  void _retireIdentity(String? eventId, {NotificationKind? kind}) {
    if (eventId == null || eventId.isEmpty) return;
    _deduplicator.shouldProcess(eventId, transport: 'notification');
    _rememberSeenEventId(eventId);
  }

  /// Clears durable event-id dedupe on logout or account switch.
  void clearSeenEventIds() {
    _seenEventIds.clear();
    _seenOwner?.clear();
    _onSeenEventIdsChanged?.call(Set<String>.unmodifiable(_seenEventIds));
  }

  void _forgetSeenEventId(String? eventId) {
    if (eventId == null || eventId.isEmpty) return;
    _deduplicator.forget(eventId);
    if (_seenEventIds.remove(eventId)) {
      _onSeenEventIdsChanged?.call(Set<String>.unmodifiable(_seenEventIds));
    }
  }

  void _rememberSeenEventId(String eventId) {
    _seenEventIds.remove(eventId);
    _seenEventIds.add(eventId);
    _trimSeenEventIds();
    _onSeenEventIdsChanged?.call(Set<String>.unmodifiable(_seenEventIds));
  }

  void _trimSeenEventIds() {
    while (_seenEventIds.length > _maxSeenEventIds) {
      _seenEventIds.remove(_seenEventIds.first);
    }
  }

  /// The relay's tray tag for kinds it tags. A finished-work result
  /// without a request id has no exact tag to share — the shared prefix
  /// would collide distinct results — so it keeps the plugin identity.
  String? _tagFor(NotificationPayload payload) {
    if (!payload.kind.usesRelayTrayTag) return null;
    final requestId = payload.requestId ?? '';
    if (payload.kind.isResult && requestId.trim().isEmpty) return null;
    return DeliveredPushAsk.tagFor(
      sessionId: payload.sessionId,
      kind: payload.kind.wire,
      requestId: requestId,
    );
  }

  void _recordPresented(
    NotificationPayload payload, {
    String? tag,
    bool recordDurable = true,
  }) {
    _presented.add(payload.collapseKey);
    if (tag != null) _presentedTags[payload.collapseKey] = tag;
    if (payload.eventId.isNotEmpty) {
      _presentedEventIds[payload.collapseKey] = payload.eventId;
      if (recordDurable) {
        _rememberSeenEventId(payload.eventId);
      }
    }
    if (payload.requestId != null && payload.requestId!.isNotEmpty) {
      _presentedRequestIds[payload.collapseKey] = payload.requestId!;
    }
    if (payload.deviceId != null && payload.deviceId!.isNotEmpty) {
      _presentedDeviceIds[payload.collapseKey] = payload.deviceId!;
    }
  }

  /// Bounded tray read-back before local ask show. Any read error or timeout
  /// returns `false` so the ask is shown rather than dropped.
  Future<bool> _hasMatchingDeliveredAsk(NotificationPayload payload) async {
    final reader = _readDeliveredAsks;
    if (reader == null) return false;
    try {
      final delivered = await reader().timeout(_deliveredReadTimeout);
      return delivered.any(
        (entry) => entry.matches(
          sessionId: payload.sessionId,
          kind: payload.kind.wire,
          eventId: payload.eventId,
          requestId: payload.requestId ?? '',
          deviceId: payload.deviceId ?? '',
        ),
      );
    } catch (error) {
      _logger.fine('delivered ask read-back failed; showing anyway: $error');
      return false;
    }
  }

  /// Reports a decision whose presentation the platform refused.
  ///
  /// The policy answer and the delivery answer are different facts: the user's
  /// settings allowed a notification and the adapter call still failed, so the
  /// caller is told the presentation failed instead of being handed `display`
  /// for a notification nobody saw.
  NotificationDisplayDecision _presentationFailure(
    NotificationDisplayDecision decided,
  ) => NotificationDisplayDecision(
    NotificationDisplayOutcome.presentationFailed,
    kind: decided.kind,
    sessionId: decided.sessionId,
  );

  /// Presents [payload], returning whether the platform accepted the call.
  ///
  /// A failure is logged and reported instead of thrown: one notification that
  /// could not be raised must not reach the transport or the ask it describes.
  Future<bool> _display(
    NotificationPayload payload, {
    Map<String, dynamic>? rawEvent,
    int? claimToken,
    bool recordDurable = true,
  }) async {
    bool isStillOwner() =>
        !_disposed && (claimToken == null || _activeDisplays[payload.collapseKey]?.token == claimToken);

    final copy = _copyResolver(payload.kind);
    final actions = <NotificationPresentationAction>[];
    if (_adapter.supportsApprovalActions) {
      for (final action in payload.actions) {
        final label = copy.labelFor(action);
        if (label == null) continue;
        actions.add(NotificationPresentationAction(id: action.id, label: label));
      }
    }
    // The device's own ceiling is applied here, not by the Agent: a preference
    // belongs to this device, and every route — local socket, cloud socket, or
    // a future push — converges on this one presentation call.
    // The Android tray identity is the ask's own tag. Posting it here is what
    // lets a withdrawal find a locally presented ask by ask identity instead of
    // the shared session-and-kind prefix.
    final tag = _tagFor(payload);
    final useNativeAsk = payload.kind.isAsk &&
        rawEvent != null &&
        (payload.relayCollapseKey != null || tag != null) &&
        _adapter is NativeAskCopyPresenter;
    // A tagged finished-work result posts through the same native copy
    // path as an ask so it replaces the relay's entry instead of stacking
    // beside it. It carries no actions; on iOS it shares the relay collapse
    // key as its identifier, exactly like an ask.
    final useNativeResult = payload.kind.isResult &&
        tag != null &&
        rawEvent != null &&
        _adapter is NativeAskCopyPresenter;
    final useNativeCopy = useNativeAsk || useNativeResult;
    final request = NotificationPresentationRequest(
      id: payload.notificationId,
      title: payload.title.isNotEmpty ? payload.title : copy.title,
      body: payload.body.isNotEmpty ? payload.body : copy.body,
      urgency: _readPreferences().urgencyFor(payload.kind, payload.urgency),
      payload: jsonEncode(payload.toPresentationPayload()),
      actions: actions,
      // Resolved per presentation, not at initialization: a language change
      // inside a running session must reach the OS button too.
      openActionLabel: _openActionLabel(),
      offersApprovalActions: payload.kind.supportsApprovalActions,
      threadId: payload.sessionId,
      androidChannelId: MobileNotificationCatalog.channelIdFor(payload),
      iosCategoryId: MobileNotificationCatalog.categoryIdFor(payload),
      tag: tag,
      iosIdentifier: useNativeCopy ? payload.relayCollapseKey : null,
      nativeEnvelope: useNativeCopy ? jsonEncode(rawEvent) : null,
    );
    try {
      if (useNativeCopy) {
        final outcome = await (_adapter as NativeAskCopyPresenter).presentAskCopy(request);
        if (!isStillOwner()) return false;
        if (outcome == NotificationAskCopyOutcome.posted) {
          _recordPresented(
            payload,
            tag: tag,
            recordDurable: recordDurable,
          );
          _logger.info('raised ${payload.kind.wire} notification');
          return true;
        }
        if (outcome == NotificationAskCopyOutcome.cancelled ||
            outcome == NotificationAskCopyOutcome.superseded) {
          return false;
        }
        // Only fall back to the plugin when still the owner after a failed native post.
      }
      if (!isStillOwner()) return false;
      await _adapter.show(request);
      if (isStillOwner()) {
        _recordPresented(
          payload,
          tag: tag,
          recordDurable: recordDurable,
        );
      }
      _logger.info('raised ${payload.kind.wire} notification');
      return true;
    } catch (error, stack) {
      _logger.warning('could not raise ${payload.kind.wire} notification', error, stack);
      return false;
    }
  }

  /// The localized label for this notification's open action.
  ///
  /// The copy is resolved from the current locale on every presentation, which
  /// is what lets a language change reach the OS button without a restart. An
  /// empty or absent label leaves the platform's registered copy in place,
  /// because a blank button would be worse than a stale one.
  String? _openActionLabel() {
    final label = _readApprovalActionLabels()[NotificationActionIntent.open]?.trim();
    return label == null || label.isEmpty ? null : label;
  }

  /// Raises one user-initiated test notification through the real pipeline.
  ///
  /// The probe is the only event this feature fabricates, and it exists because
  /// a user cannot otherwise tell a working setup from a silent one. It is
  /// built as an ordinary envelope so the same parser, the same collapse
  /// identity, the same display policy, and the same platform adapter run; the
  /// copy it carries names it as a test so it can never be read as an Agent
  /// decision.
  ///
  /// What it does not reproduce is what makes an arrival an interruption: it is
  /// not deduplicated against the transports, it ignores the post-connect quiet
  /// window, and it ignores window presence, because the user asked for it right
  /// now. Everything a user setting controls — the global switch, the kind, the
  /// urgency ceiling, and the OS permission — is applied exactly as usual, which
  /// is what makes the result a real answer instead of a decorative one.
  ///
  /// The result is the policy decision, or
  /// [NotificationDisplayOutcome.presentationFailed] when the platform refused
  /// the call. A failed presentation is never reported as a notification that
  /// was shown, because that is the one claim this probe exists to refuse.
  Future<NotificationDisplayDecision?> raiseTestNotification({
    required String title,
    required String body,
    DateTime? now,
  }) async {
    if (_disposed) return null;
    final at = now ?? _clock();
    final payload = NotificationPayload.fromEvent(
      _testEnvelope(title: title, body: body, at: at),
    );
    if (payload == null) return null;
    final decision = NotificationDisplayPolicy.decide(
      payload: payload,
      alreadyProcessed: false,
      preferences: _readPreferences(),
      permission: _readPermission(),
      quietWindowOpen: false,
      presence: NotificationPresence.none,
      now: at,
      platformSupported: _adapter.isSupported,
    );
    if (decision.shouldDisplay) {
      return await _display(payload, recordDurable: false)
          ? decision
          : _presentationFailure(decision);
    }
    _logger.fine('test notification not raised: ${decision.reason}');
    return decision;
  }

  /// One canonical envelope for the test probe.
  ///
  /// The urgency is the product default so the platform shows what a real alert
  /// looks like; the user's ceiling then lowers it in [_display] like any other
  /// notification.
  Map<String, dynamic> _testEnvelope({
    required String title,
    required String body,
    required DateTime at,
  }) {
    _testSequence += 1;
    return <String, dynamic>{
      'event': 'notification.dispatch',
      'event_id': 'test-${at.microsecondsSinceEpoch}-$_testSequence',
      'payload': <String, dynamic>{
        'kind': testNotificationKind.wire,
        'urgency': NotificationUrgency.defaultUrgency.wire,
        'title': title,
        'body': body,
        'deep_link': <String, String>{'session_id': testSessionId},
        'collapse_key': NotificationCollapseKey.forAsk(
          sessionId: testSessionId,
          kind: testNotificationKind,
        ),
        'expires_at': at.toUtc().add(testLifetime).toIso8601String(),
      },
    };
  }

  static String? _withdrawSessionId(Map<String, dynamic> event) {
    final direct = event['session_id']?.toString().trim();
    if (direct != null && direct.isNotEmpty) return direct;
    final payload = event['payload'];
    if (payload is Map) {
      final nestedSession = payload['session_id']?.toString().trim();
      if (nestedSession != null && nestedSession.isNotEmpty) return nestedSession;
      final block = payload['notification'];
      if (block is Map && block['deep_link'] is Map) {
        final deep = (block['deep_link'] as Map)['session_id']?.toString().trim();
        if (deep != null && deep.isNotEmpty) return deep;
      }
    }
    return null;
  }

  /// The ask identity carried by a withdrawal's notification block.
  ///
  /// Matches the block `event_id` a dispatch carries (the Agent's derived
  /// ask id), never the per-instruction envelope id. An older withdrawal that
  /// carries no block id leaves it null so cancellation falls back to the
  /// session prefix.
  static String? _withdrawEventId(Map<String, dynamic> event) {
    final payload = event['payload'];
    if (payload is! Map) return null;
    final block = payload['notification'];
    if (block is! Map) return null;
    final id = block['event_id']?.toString().trim();
    return id == null || id.isEmpty ? null : id;
  }

  static Set<String> _keptRequestIds(Map<Object?, Object?> payload) {
    final raw = payload['kept_request_ids'];
    if (raw is! List) return const <String>{};
    return <String>{
      for (final id in raw)
        if (id != null && id.toString().trim().isNotEmpty) id.toString().trim(),
    };
  }

  /// Withdraws ask notifications of [sessionId] once the ask is resolved.
  ///
  /// An ask is notified as either kind (a permission request or a user
  /// question), and each kind has its own collapse identity, so the session
  /// prefix withdraws whichever one was shown. When the withdrawal names an
  /// ask identity, only the presented notification with that identity is
  /// cancelled, so a stale withdrawal cannot close a newer ask of the same
  /// session. A platform without package identity (unpackaged Windows) cannot
  /// cancel a presented toast; the call is still made so a packaged build
  /// withdraws it, and the stale interaction is rejected separately.
  Future<void> _withdrawAsk(
    String sessionId, {
    String? kind,
    String? eventId,
    String? requestId,
    String? deviceId,
    bool allowWholeSession = false,
    bool asksOnly = true,
    bool keepSeenOwner = false,
  }) async {
    if (!keepSeenOwner) {
      _seenOwner?.removeAskItem(
        sessionId: sessionId,
        requestId: requestId,
        eventId: eventId,
        kind: kind,
      );
    }
    final prefix = 'ask\u0000$sessionId\u0000';
    bool matchesKey(String key, String? storedEventId, String? storedRequestId, String? storedDeviceId) {
      if (!key.startsWith(prefix)) return false;
      final keyKind = NotificationKind.fromWire(key.substring(prefix.length));
      if (keyKind == null) return false;
      if (asksOnly && keyKind.isResult) return false;
      if (kind != null && keyKind.wire != kind) return false;
      if (deviceId != null && storedDeviceId != null && storedDeviceId.isNotEmpty && storedDeviceId != deviceId) {
        return false;
      }
      if (eventId != null) return storedEventId == eventId;
      if (requestId != null) return storedRequestId != null && storedRequestId == requestId;
      return allowWholeSession;
    }

    // Invalidate matching in-flight claims before awaiting so a late native failure cannot fall back.
    final invalidated = _activeDisplays.entries
        .where((entry) => matchesKey(entry.key, entry.value.eventId, entry.value.requestId, entry.value.deviceId))
        .map((entry) => entry.key)
        .toList();
    for (final key in invalidated) {
      _activeDisplays.remove(key);
    }

    final keys = _presented
        .where((key) => matchesKey(key, _presentedEventIds[key], _presentedRequestIds[key], _presentedDeviceIds[key]))
        .toList();
    for (final key in keys) {
      _presented.remove(key);
      _presentedEventIds.remove(key);
      _presentedRequestIds.remove(key);
      _presentedDeviceIds.remove(key);
      final tag = _presentedTags.remove(key);
      try {
        await _adapter.cancel(NotificationCollapseKey.notificationId(key), tag: tag);
        _logger.fine('withdrew resolved ask notification');
      } catch (error) {
        _logger.fine('could not withdraw resolved ask notification: $error');
      }
    }
    if (_onWithdrawAsk != null) {
      try {
        await _onWithdrawAsk(
          sessionId,
          kind: kind,
          eventId: eventId,
          requestId: requestId,
          deviceId: deviceId,
          allowWholeSession: allowWholeSession,
        );
      } catch (error) {
        _logger.fine('could not withdraw delivered ask notification: $error');
      }
    }
  }

  Future<void> _onPlatformResponse(NotificationPlatformResponse response) async {
    final decoded = _decode(response.payload);
    if (decoded == null) {
      _logger.warning('dropped a notification interaction with an unreadable payload');
      return;
    }
    final outcome = await _actionRouter.handle(decoded, _actionIdOf(response, decoded));
    _logger.info('notification interaction handled: ${outcome.name}');
  }

  /// Recovers the action identity from the platform response.
  ///
  /// Some platforms report the payload itself in the action field, and some
  /// report the pressed button in a data entry instead. Anything unrecognized
  /// resolves to `null`, which the router treats as a plain open, so an
  /// unreadable action can never become a decision.
  String? _actionIdOf(NotificationPlatformResponse response, NotificationPayload payload) {
    final actionId = response.actionId;
    if (actionId != null && NotificationAction.intentForWireId(actionId) != null) {
      return actionId;
    }
    final offered = <String>{for (final action in payload.actions) action.id};
    for (final value in response.data.values) {
      if (offered.contains(value)) return value;
    }
    return null;
  }

  NotificationPayload? _decode(String raw) {
    if (raw.isEmpty) return null;
    try {
      return NotificationPayload.fromPresentationPayload(jsonDecode(raw));
    } on FormatException {
      return null;
    }
  }

  /// Forgets every rendered notification and stops consuming events.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    _presented.clear();
    _presentedEventIds.clear();
    _presentedRequestIds.clear();
    _presentedDeviceIds.clear();
    _presentedTags.clear();
    _activeDisplays.clear();
    _askRegistry.clear();
    _quietWindow.clear();
  }
}
