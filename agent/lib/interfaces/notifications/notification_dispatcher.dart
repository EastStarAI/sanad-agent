/// Plan 174 — the Agent's notification dispatcher.
///
/// One owner decides, per ask: which step dispatches now, whether an escalation
/// timer is armed, when it fires, and when the notification is withdrawn.
///
/// Guarantees this class exists to keep:
/// - one timer per ask, keyed by `session_id + request_id`;
/// - no dispatch after resolution, even if a late creation arrives;
/// - no escalation after a withdrawal;
/// - a withdrawn notification is withdrawn everywhere it went;
/// - a sink failure never reaches the permission flow that raised the ask.
library;

import 'dart:async';

import 'package:logging/logging.dart';
import 'package:meta/meta.dart';

import '../models/delivery/models.dart';
import '../platforms/sanad_gateway/protocol/canonical_events.dart';
import 'client_instance_profiles.dart';
import 'notification_ask.dart';
import 'notification_copy.dart';
import 'notification_kind.dart';
import '../platforms/sanad_gateway/delivery_presence_controller.dart';
import 'notification_payload.dart';
import 'notification_policy.dart';
import 'notification_policy_constants.dart';
import 'notification_presence.dart';

/// One canonical instruction the transport must publish.
final class NotificationInstructionMessage {
  const NotificationInstructionMessage({
    required this.eventType,
    required this.sessionId,
    required this.payload,
  });

  /// Canonical event type: dispatch or withdrawal.
  final String eventType;
  final String sessionId;
  final Map<String, dynamic> payload;
}

/// Publishes one instruction through the Agent's canonical delivery path.
typedef NotificationInstructionSink =
    void Function(NotificationInstructionMessage instruction);

/// A cancellable delay, so a test can own time instead of waiting for it.
abstract interface class NotificationTimer {
  void cancel();
}

/// Creates the escalation timer.
typedef NotificationTimerFactory =
    NotificationTimer Function(Duration delay, void Function() onFire);

/// The production timer.
class SystemNotificationTimer implements NotificationTimer {
  SystemNotificationTimer(Duration delay, void Function() onFire)
    : _timer = Timer(delay, onFire);

  final Timer _timer;

  @override
  void cancel() {
    if (_timer.isActive) _timer.cancel();
  }
}

class NotificationDispatcher {
  NotificationDispatcher({
    required NotificationInstructionSink sink,
    required NotificationTargetPresence presence,
    required ClientInstanceProfiles profiles,
    NotificationPayloadComposer composer = const NotificationPayloadComposer(),
    NotificationTimerFactory timerFactory = SystemNotificationTimer.new,
    DateTime Function() now = DateTime.now,
    String? Function(String sessionId)? sessionTitle,
    bool Function(String sessionId)? titlePending,
    bool Function(String sessionId)? notificationsEnabled,
    bool Function(String sessionId, String requestId)? isRequestOpen,
    Stream<void>? presenceChanges,
    this.escalationDelay = NotificationPolicyConstants.escalationStep,
    this.titleWaitDelay = NotificationPolicyConstants.titleWait,
    this.visibilityWaitDelay = NotificationPolicyConstants.visibilityWait,
    this.retiredAskCapacity = 256,
  }) : _sink = sink,
       _presence = presence,
       _policy = NotificationDispatchPolicy(presence),
       _profiles = profiles,
       _composer = composer,
       _timerFactory = timerFactory,
       _now = now,
       _sessionTitle = sessionTitle,
       _titlePending = titlePending ?? _neverPending,
       _notificationsEnabled = notificationsEnabled ?? _alwaysEnabled,
       _isRequestOpen = isRequestOpen ?? _neverOpen {
    _presenceSubscription = presenceChanges?.listen((_) => onPresenceChanged());
  }

  /// The escalation window. An unresolved ask nobody acted on reaches every
  /// push-capable device of the account after this delay.
  static const defaultEscalationDelay = NotificationPolicyConstants.escalationStep;

  static final Logger _logger = Logger('NotificationDispatcher');

  final NotificationInstructionSink _sink;
  final NotificationTargetPresence _presence;
  final NotificationDispatchPolicy _policy;
  final ClientInstanceProfiles _profiles;
  final NotificationPayloadComposer _composer;
  final NotificationTimerFactory _timerFactory;
  final DateTime Function() _now;
  final String? Function(String sessionId)? _sessionTitle;
  final bool Function(String sessionId) _titlePending;
  final bool Function(String sessionId) _notificationsEnabled;
  final bool Function(String sessionId, String requestId) _isRequestOpen;
  StreamSubscription<void>? _presenceSubscription;

  static bool _alwaysEnabled(String sessionId) => true;

  static bool _neverOpen(String sessionId, String requestId) => false;

  static bool _neverPending(String sessionId) => false;

  final Duration escalationDelay;
  final Duration titleWaitDelay;
  final Duration visibilityWaitDelay;

  /// Monotonic id of the silent visibility question.
  int _visibilitySequence = 0;

  /// The device on which the user last used Sanad, normalized, when reported.
  String? _lastUsedDeviceId;

  @visibleForTesting
  String? get lastUsedDeviceId => _lastUsedDeviceId;

  /// How many resolved asks are remembered so a late creation cannot re-notify.
  final int retiredAskCapacity;

  final Map<String, _PendingAsk> _pending = {};
  final Map<String, String> _retired = {};

  /// How many asks are currently tracked.
  @visibleForTesting
  int get pendingCount => _pending.length;

  /// Whether the escalation timer of [sessionId]/[requestId] is armed.
  @visibleForTesting
  bool isEscalationArmed({
    required String sessionId,
    required String requestId,
  }) {
    final pending = _pending[_key(sessionId, requestId)];
    return pending?.timer != null;
  }

  /// Registers one ask and dispatches its first step.
  ///
  /// Duplicate creation for the same ask is a no-op, and an ask whose key is
  /// already resolved is ignored: no notification follows a resolution.
  void onAskCreated({required NotificationAsk ask, OriginContext? origin}) =>
      _register(ask: ask, origin: origin, isAsk: true);

  /// Registers one finished-work notification and dispatches its first step.
  ///
  /// Result notifications share the exact delivery path of asks — first device
  /// first, one 90-second escalation timer, and withdrawal — but they are never
  /// withdrawn by a session reaching its terminal turn state. They end when
  /// seen, or through the legacy conversation-open marker, a conversation mute,
  /// deletion, or daemon disposal.
  void onResultCreated({
    required NotificationAsk result,
    OriginContext? origin,
  }) => _register(ask: result, origin: origin, isAsk: false);

  /// Whether [clientInstanceId] is known to speak the notification policy
  /// reports. Used to keep legacy conversation-open withdrawals for older
  /// peers only.
  bool supportsNotificationPolicy(String? clientInstanceId) =>
      _profiles.supportsNotificationPolicy(clientInstanceId);

  /// Whether [clientInstanceId] is a peer known to be an older Client; an
  /// unknown or modern peer never takes the legacy withdrawal path.
  bool isKnownLegacyClient(String? clientInstanceId) {
    final profile = _profiles.profileFor(clientInstanceId);
    return profile != null && !profile.notificationPolicy;
  }

  /// The device platform of [clientInstanceId], remembered from its hello or
  /// authenticated report origin; unknown when never learned.
  ClientDevicePlatform platformFor(String? clientInstanceId) =>
      _profiles.platformFor(clientInstanceId);

  /// Remembers the platform facts of a device that just sent a policy report.
  ///
  /// A report proves the device speaks the policy reports, and the payload's
  /// authenticated origin facts are the only trusted source of its platform.
  /// Returns false for a malformed id, an absent fact, or an unknown instance.
  bool rememberDevicePlatform(
    String? clientInstanceId, {
    Object? clientKind,
    Object? platformFamily,
  }) {
    final parsed = ClientDevicePlatform.tryResolve(
      clientKind: clientKind,
      platformFamily: platformFamily,
    );
    if (parsed == null) return false;
    final normalized = clientInstanceId?.trim().toLowerCase() ?? '';
    if (!isValidClientInstanceId(normalized)) return false;
    _profiles.markNotificationPolicyCapable(normalized);
    return _profiles.rememberPlatform(
      normalized,
      clientKind: clientKind,
      platformFamily: platformFamily,
    );
  }

  /// Applies one Client's silent answer to the pre-alert visibility question.
  ///
  /// The first `seen: true` stops the alert before anything is dispatched.
  /// Otherwise the wait ends as soon as every asked Client answered, or at
  /// [visibilityWaitDelay], whichever comes first.
  void onVisibilityAnswer({
    required String queryId,
    String? clientInstanceId,
    required bool seen,
  }) {
    if (queryId.trim().isEmpty) return;
    final normalized = clientInstanceId?.trim().toLowerCase() ?? '';
    if (!isValidClientInstanceId(normalized)) return;
    for (final key in _pending.keys.toList(growable: false)) {
      final pending = _pending[key];
      if (pending == null ||
          pending.visibilitySettled ||
          pending.visibilityQueryId != queryId) {
        continue;
      }
      if (!pending.awaitingVisibility.remove(normalized)) continue;
      _profiles.markNotificationPolicyCapable(normalized);
      if (seen) {
        _stopForSeenBeforeFirstAlert(pending, key, normalized);
        continue;
      }
      if (pending.awaitingVisibility.isEmpty) {
        _settleVisibility(pending, key);
      }
    }
  }

  /// Records that [clientInstanceId] used Sanad (sent, opened, or returned
  /// after being away). An [announceOnly] report from a reconnecting Client
  /// only refreshes its policy capability profile and is not use. Returns
  /// false when the identity is malformed.
  bool onDeviceUsed(String? clientInstanceId, {bool announceOnly = false}) {
    final normalized = clientInstanceId?.trim().toLowerCase() ?? '';
    if (!isValidClientInstanceId(normalized)) return false;
    _profiles.markNotificationPolicyCapable(normalized);
    if (announceOnly) return true;
    _lastUsedDeviceId = normalized;
    _publish(
      NotificationInstructionMessage(
        eventType: CanonicalEventTypes.notificationLastUsed,
        sessionId: '',
        payload: {
          'protocol': NotificationWire.protocol,
          'version': NotificationWire.version,
          'client_instance_id': normalized,
        },
      ),
    );
    return true;
  }

  /// Applies one Client report for one item: `seen: true` marks it seen, and
  /// `seen: false` means the user left it. Reports are per item, never raw
  /// activity. A result ends at seen; a seen ask holds until it is no longer
  /// seen, answered, cancelled, or expired.
  void onItemSeen({
    required String sessionId,
    required String requestId,
    required bool seen,
    String? clientInstanceId,
  }) {
    final key = _key(sessionId, requestId);
    final pending = _pending[key];
    if (pending == null) return;
    final normalized = clientInstanceId?.trim().toLowerCase() ?? '';
    if (isValidClientInstanceId(normalized)) {
      _profiles.markNotificationPolicyCapable(normalized);
    }
    if (seen) {
      pending.seen = true;
      if (isValidClientInstanceId(normalized)) {
        pending.seenBy.add(normalized);
      }
      if (!pending.isAsk) {
        _pending.remove(key);
        _retire(key);
        _cancelTimers(pending);
        _publishWithdraw(pending, NotificationWithdrawReason.seen);
        return;
      }
      _cancelTimers(pending);
      if (!pending.withdrawnForSeen) {
        pending.withdrawnForSeen = true;
        _publishWithdraw(pending, NotificationWithdrawReason.seen);
      }
      return;
    }
    if (!pending.isAsk || !pending.seen) return;
    if (isValidClientInstanceId(normalized)) {
      pending.seenBy.remove(normalized);
    }
    if (pending.seenBy.isEmpty) {
      _resumeHeldAsk(pending, key);
    }
  }

  /// Re-evaluates every pending item when delivery presence changed: a first
  /// device that detached before its first step fans out immediately, a first
  /// device that detached after its first step publishes nothing and keeps the
  /// armed step, and a seen-device disconnect means the user left, so the
  /// normal ask path starts again.
  void onPresenceChanged() {
    for (final key in _pending.keys.toList(growable: false)) {
      final pending = _pending[key];
      if (pending == null) continue;
      if (!pending.visibilitySettled) {
        pending.awaitingVisibility.removeWhere(
          (instanceId) => !_presence.isInstanceAttached(instanceId),
        );
        if (pending.awaitingVisibility.isEmpty) {
          _settleVisibility(pending, key);
          if (pending.firstStepSent || pending.seen) continue;
        }
      }
      if (pending.seen) {
        pending.seenBy.removeWhere(
          (instanceId) => !_presence.isInstanceAttached(instanceId),
        );
        if (pending.seenBy.isEmpty) {
          _resumeHeldAsk(pending, key);
        }
        continue;
      }
      final first = pending.firstDeviceId;
      if (first == null || _presence.isInstanceAttached(first)) continue;
      if (!pending.firstStepSent) {
        pending.firstDeviceId = null;
        pending.plan = _policy.planForLastUsed(null);
        continue;
      }
      // The first device was already alerted for this item: losing its
      // connection neither alerts anyone early nor re-alerts it. The armed
      // 90-second step still names the other known devices once.
      pending.firstDeviceId = null;
    }
  }

  /// Wakes a title wait as soon as the conversation title is finalized.
  void onSessionTitleUpdated(String sessionId) {
    for (final key in _pending.keys.toList(growable: false)) {
      final pending = _pending[key];
      if (pending == null ||
          pending.ask.sessionId != sessionId ||
          pending.titleTimer == null) {
        continue;
      }
      pending.titleTimer?.cancel();
      pending.titleTimer = null;
      pending.titleReady = true;
      if (pending.seen) continue;
      _updateTitle(pending);
      _dispatchIfReady(pending, key);
    }
  }

  void _dispatchIfReady(_PendingAsk pending, String key) {
    if (!_pending.containsKey(key)) return;
    if (pending.seen || pending.firstStepSent) return;
    if (!pending.titleReady || !pending.visibilitySettled) return;
    _dispatchFirst(pending, key, _planFor(pending.origin));
  }

  void _settleVisibility(_PendingAsk pending, String key) {
    if (pending.visibilitySettled) return;
    pending.visibilitySettled = true;
    pending.visibilityTimer?.cancel();
    pending.visibilityTimer = null;
    pending.awaitingVisibility.clear();
    if (pending.seen) return;
    _dispatchIfReady(pending, key);
  }

  void _stopForSeenBeforeFirstAlert(
    _PendingAsk pending,
    String key,
    String? clientInstanceId,
  ) {
    pending.seen = true;
    pending.seenBy.clear();
    if (clientInstanceId != null && isValidClientInstanceId(clientInstanceId)) {
      pending.seenBy.add(clientInstanceId);
    }
    pending.withdrawnForSeen = true;
    _cancelTimers(pending);
    pending.visibilitySettled = true;
    pending.awaitingVisibility.clear();
    if (!pending.isAsk) {
      _pending.remove(key);
      _retire(key);
    }
  }

  Set<String> _connectedPolicyClients() => {
    for (final instanceId in _profiles.policyCapableInstanceIds)
      if (_presence.isInstanceAttached(instanceId)) instanceId,
  };

  void _register({
    required NotificationAsk ask,
    required OriginContext? origin,
    required bool isAsk,
  }) {
    if (!ask.kind.isAgentOwned) {
      _logger.warning(
        'Ignoring a notification ask for a non-Agent kind: ${ask.kind}',
      );
      return;
    }
    final key = _key(ask.sessionId, ask.requestId);
    if (_retired.containsKey(key) || _pending.containsKey(key)) return;

    try {
      // Inside the try: a failing metadata read must never reach the ask flow.
      if (!_notificationsEnabled(ask.sessionId)) {
        // Off is silent on every path: no dispatch and no escalation timer.
        // The key is retired so a late duplicate cannot notify after the
        // switch is turned back on.
        _retire(key);
        return;
      }
      final titledAsk = ask.sessionTitle == null
          ? ask.withSessionTitle(_sessionTitle?.call(ask.sessionId))
          : ask;
      final resolvedOrigin = _originFor(origin);
      final locale = _profiles.localeFor(resolvedOrigin?.clientInstanceId);
      final pending = _PendingAsk(
        ask: titledAsk,
        locale: locale,
        accountWide: false,
        isAsk: isAsk,
        origin: resolvedOrigin,
      );
      _pending[key] = pending;
      pending.titleReady = !_titlePending(ask.sessionId);
      if (!pending.titleReady) {
        pending.titleTimer = _timerFactory(titleWaitDelay, () {
          pending.titleTimer = null;
          if (pending.seen || !_pending.containsKey(key)) return;
          _updateTitle(pending);
          pending.titleReady = true;
          _dispatchIfReady(pending, key);
        });
      }
      final peers = _connectedPolicyClients();
      if (peers.isNotEmpty) {
        final queryId = 'visibility-${++_visibilitySequence}';
        pending.visibilityQueryId = queryId;
        pending.awaitingVisibility = peers;
        pending.visibilitySettled = false;
        _publish(
          NotificationInstructionMessage(
            eventType: CanonicalEventTypes.notificationVisibilityCheck,
            sessionId: ask.sessionId,
            payload: _composer.composeVisibilityCheck(
              ask: titledAsk,
              queryId: queryId,
              sentAt: _now(),
            ),
          ),
        );
        if (!pending.visibilitySettled &&
            _pending.containsKey(key) &&
            !pending.seen) {
          pending.visibilityTimer = _timerFactory(
            visibilityWaitDelay,
            () {
              pending.visibilityTimer = null;
              if (!_pending.containsKey(key) || pending.seen) return;
              _settleVisibility(pending, key);
            },
          );
        }
      } else {
        pending.visibilitySettled = true;
      }
      _dispatchIfReady(pending, key);
    } on Object catch (error) {
      // A notification never fails the ask it describes.
      _pending.remove(key);
      _logger.warning('Notification dispatch failed: ${error.runtimeType}');
    }
  }

  /// Cancels the timer and withdraws the notification after a resolution.
  ///
  /// When the ask is unknown (for example after an Agent restart), a withdrawal
  /// is still published using the deterministic id from
  /// [NotificationAsk.eventIdFor] unless the key was already retired here.
  void onAskResolved({
    required String sessionId,
    required String requestId,
    required String reason,
    NotificationKind kind = NotificationKind.permissionRequest,
  }) {
    final key = _key(sessionId, requestId);
    final alreadyRetired = _retired.containsKey(key);
    final pending = _pending.remove(key);
    _retire(key);
    if (pending == null) {
      if (alreadyRetired) return;
      _publishWithdraw(
        _PendingAsk(
          ask: NotificationAsk(
            sessionId: sessionId,
            requestId: requestId,
            eventId: NotificationAsk.eventIdFor(sessionId, requestId),
            kind: kind,
            excerpt: '',
          ),
          locale: NotificationLocale.fallback,
          accountWide: true,
        ),
        reason,
      );
      return;
    }
    _cancelTimers(pending);
    if (pending.withdrawnForSeen) return;
    _publishWithdraw(pending, reason);
  }

  /// Withdraws the asks of a session that reached a terminal turn state,
  /// keeping any ask whose request is still open.
  ///
  /// A question, permission, or secret moved to the background outlives the
  /// turn that started it, so the turn end and Stop of that turn cannot end its
  /// notification. The request's own checkpoint decides: once it is answered,
  /// cancelled, timed out, or deleted, the ask withdraws exactly once here.
  /// A failed lookup of that checkpoint logs once and keeps the ask, so a
  /// database error never breaks the snapshot listener that called this.
  ///
  /// [unresolvedAsks] are durable asks of the session that this process no
  /// longer remembers. They follow the same rule: an open request among them
  /// is kept, so a request that moved to the background is not withdrawn.
  void onSessionTerminal(
    String sessionId, {
    Iterable<NotificationAsk> unresolvedAsks = const [],
  }) => _withdrawSession(
    sessionId,
    NotificationWithdrawReason.sessionTerminal,
    unresolvedAsks: unresolvedAsks,
    keepOpenRequests: true,
    asksOnly: true,
  );

  /// Withdraws the result notifications of a conversation the user opened.
  ///
  /// Opening the conversation cancels every escalation timer for its result
  /// notifications and withdraws the banner everywhere it was dispatched. The
  /// withdrawal is account-scoped, so another device drops it too.
  void onConversationOpened(String sessionId) => _withdrawSession(
    sessionId,
    NotificationWithdrawReason.conversationOpened,
    resultsOnly: true,
  );

  /// Withdraws what a conversation already showed when its switch turns off.
  ///
  /// [unresolvedAsks] are the asks durable storage still records as awaiting an
  /// answer. A restart empties the in-memory map, so without them a
  /// notification shown before the restart would outlive the switch.
  /// Turning it back on never resends: the withdrawn keys stay retired.
  void onNotificationsDisabled(
    String sessionId, {
    Iterable<NotificationAsk> unresolvedAsks = const [],
  }) => _withdrawSession(
    sessionId,
    NotificationWithdrawReason.notificationsDisabled,
    unresolvedAsks: unresolvedAsks,
  );

  void _withdrawSession(
    String sessionId,
    String reason, {
    Iterable<NotificationAsk> unresolvedAsks = const [],
    bool keepOpenRequests = false,
    bool asksOnly = false,
    bool resultsOnly = false,
  }) {
    final keys = [
      for (final entry in _pending.entries)
        if (entry.value.ask.sessionId == sessionId &&
            !(asksOnly && !entry.value.isAsk) &&
            !(resultsOnly && entry.value.isAsk) &&
            !(keepOpenRequests &&
                _isRequestOpenSafely(
                  sessionId,
                  entry.value.ask.requestId,
                )))
          entry.key,
    ];
    for (final key in keys) {
      final pending = _pending.remove(key)!;
      _retire(key);
      _cancelTimers(pending);
      _publishWithdraw(pending, reason);
    }
    for (final ask in unresolvedAsks) {
      if (resultsOnly || (asksOnly && !ask.kind.isAsk)) continue;
      final key = _key(ask.sessionId, ask.requestId);
      if (_retired.containsKey(key)) continue;
      // A request that moved to the background is still open and answerable
      // from its card, so a withdrawal that keeps open requests keeps it here
      // too, exactly as it keeps the live entry above.
      if (keepOpenRequests &&
          _isRequestOpenSafely(ask.sessionId, ask.requestId)) {
        continue;
      }
      _retire(key);
      _publishWithdraw(
        _PendingAsk(
          ask: ask,
          locale: NotificationLocale.fallback,
          accountWide: true,
        ),
        reason,
      );
    }
  }

  /// Whether the request is still open; a lookup failure keeps its
  /// notification instead of breaking the snapshot listener that asked.
  bool _isRequestOpenSafely(String sessionId, String requestId) {
    try {
      return _isRequestOpen(sessionId, requestId);
    } on Object catch (error) {
      _logger.warning(
        'Keeping ask of session $sessionId: open-request lookup failed '
        '(${error.runtimeType})',
      );
      return true;
    }
  }

  /// Cancels every timer and withdraws everything still tracked.
  Future<void> dispose() async {
    await _presenceSubscription?.cancel();
    _presenceSubscription = null;
    final pending = _pending.values.toList(growable: false);
    _pending.clear();
    for (final entry in pending) {
      _cancelTimers(entry);
      if (entry.withdrawnForSeen) continue;
      _publishWithdraw(entry, NotificationWithdrawReason.disposed);
    }
  }

  void _cancelTimers(_PendingAsk pending) {
    pending.timer?.cancel();
    pending.timer = null;
    pending.titleTimer?.cancel();
    pending.titleTimer = null;
    pending.visibilityTimer?.cancel();
    pending.visibilityTimer = null;
  }

  void _updateTitle(_PendingAsk pending) {
    final fresh = _sessionTitle?.call(pending.ask.sessionId);
    if (fresh != null && fresh.trim().isNotEmpty) {
      pending.ask = pending.ask.withSessionTitle(fresh);
    }
  }

  void _resumeHeldAsk(_PendingAsk pending, String key) {
    pending.seen = false;
    pending.seenBy.clear();
    pending.withdrawnForSeen = false;
    pending.accountWide = false;
    pending.firstStepSent = false;
    pending.firstDeviceId = null;
    pending.titleReady = true;
    pending.visibilitySettled = true;
    pending.visibilityQueryId = null;
    pending.awaitingVisibility.clear();
    _cancelTimers(pending);
    _updateTitle(pending);
    final plan = _planFor(pending.origin);
    pending.plan = plan;
    _dispatchFirst(pending, key, plan);
  }

  NotificationDeliveryPlan _planFor(NotificationOrigin? origin) {
    final lastUsed = _lastUsedDeviceId;
    if (lastUsed != null) return _policy.planForLastUsed(lastUsed);
    final originId = origin?.clientInstanceId;
    final profile = _profiles.profileFor(originId);
    if (profile != null && !profile.notificationPolicy) {
      // Only an origin known to be an older Client keeps origin-first
      // delivery. A modern Client that has not reported last-used yet (for
      // example a cloud Client right after an Agent restart) and an unknown
      // origin both fan out immediately so no device is left unalerted.
      return _policy.plan(origin);
    }
    return _policy.planWithoutLastUsed();
  }

  void _dispatchFirst(
    _PendingAsk pending,
    String key,
    NotificationDeliveryPlan plan,
  ) {
    if (pending.seen) return;
    pending.firstStepSent = true;
    pending.plan = plan;
    final firstId = plan.target.clientInstanceId;
    pending.firstDevicePlatform = firstId == null
        ? null
        : platformFor(firstId);
    if (pending.ask.kind.requiresExplicitDeviceOptIn) {
      _dispatchExplicitOptInOrFirst(pending, key, plan);
      return;
    }
    pending.accountWide = !plan.armEscalation;
    pending.firstDeviceId = plan.target.clientInstanceId;
    _publishDispatch(pending, plan.step, plan.target);
    if (!plan.armEscalation) return;
    pending.timer = _timerFactory(escalationDelay, () => _escalate(key));
  }

  void _dispatchExplicitOptInOrFirst(
    _PendingAsk pending,
    String key,
    NotificationDeliveryPlan plan,
  ) {
    final firstId = plan.target.clientInstanceId;
    final canUseFirst =
        plan.step == NotificationDispatchStep.origin &&
        firstId != null &&
        _profiles.explicitlyOptedIn(firstId, pending.ask.kind);
    if (!canUseFirst) {
      pending.accountWide = true;
      pending.firstDeviceId = null;
      _publishExplicitOptIn(pending, NotificationDispatchStep.immediate);
      return;
    }
    pending.accountWide = false;
    pending.firstDeviceId = firstId;
    _publishDispatch(
      pending,
      NotificationDispatchStep.origin,
      NotificationTarget.clientInstance(firstId),
    );
    pending.timer = _timerFactory(escalationDelay, () => _escalate(key));
  }

  /// Rebuilds the policy origin from the delivery envelope the run captured.
  ///
  /// The captured origin of a turn is the only place that knows which Client
  /// instance raised it; a missing, external, or non-notifiable origin is a
  /// supported state, not an error.
  NotificationOrigin? _originFor(OriginContext? origin) {
    if (origin == null) return null;
    return NotificationOrigin(
      platformFamily: origin.platformFamily,
      clientInstanceId: origin.clientInstanceId,
      canNotify: _profiles.canNotify(origin.clientInstanceId),
    );
  }

  void _publishExplicitOptIn(
    _PendingAsk pending,
    NotificationDispatchStep step,
  ) {
    for (final instanceId in _profiles.explicitlyOptedInInstances(
      pending.ask.kind,
    )) {
      if (pending.alertedDevices.contains(instanceId)) continue;
      _publishDispatch(
        pending,
        step,
        NotificationTarget.clientInstance(instanceId),
        locale: _profiles.localeFor(instanceId),
      );
    }
  }

  void _escalate(String key) {
    final pending = _pending[key];
    if (pending == null) return;
    pending.timer = null;
    if (pending.seen || pending.accountWide) return;
    pending.accountWide = true;
    _updateTitle(pending);
    if (pending.ask.kind.requiresExplicitDeviceOptIn) {
      _publishExplicitOptIn(pending, NotificationDispatchStep.escalation);
      return;
    }
    // The relay knows only the account and a named instance. A desktop first
    // device gets no system push and a running Client drops an event id it
    // already showed, so the account-wide step cannot ring it twice and stays
    // the only step that reaches a phone the in-memory registry never met. A
    // phone or web first device can get a system push, so the step names each
    // other known device by its own client_instance and never rings it again.
    final others = [
      for (final instanceId in _profiles.registeredInstanceIds)
        if (!pending.alertedDevices.contains(instanceId)) instanceId,
    ];
    final firstPlatform =
        pending.firstDevicePlatform ?? ClientDevicePlatform.unknown;
    final accountWide =
        firstPlatform == ClientDevicePlatform.desktop ||
        (firstPlatform == ClientDevicePlatform.unknown && others.isEmpty);
    if (accountWide) {
      _publishDispatch(
        pending,
        NotificationDispatchStep.escalation,
        NotificationTarget.account,
      );
      return;
    }
    for (final instanceId in others) {
      _publishDispatch(
        pending,
        NotificationDispatchStep.escalation,
        NotificationTarget.clientInstance(instanceId),
        locale: _profiles.localeFor(instanceId),
      );
    }
  }

  void _publishDispatch(
    _PendingAsk pending,
    NotificationDispatchStep step,
    NotificationTarget target, {
    NotificationLocale? locale,
  }) {
    final targetInstanceId = target.clientInstanceId;
    // A detached peer's settings may have changed since its last hello.
    // Escalate at the Agent's urgency and let the recipient apply its choice.
    // The explicit opt-in path has already checked eligibility separately.
    final preferenceTargetId =
        step == NotificationDispatchStep.escalation &&
            targetInstanceId != null &&
            !_presence.isInstanceAttached(targetInstanceId)
        ? null
        : targetInstanceId;
    if (preferenceTargetId != null &&
        !_profiles.allows(preferenceTargetId, pending.ask.kind)) {
      _logger.fine(
        'Notification step for ${pending.ask.kind.value} skipped by the '
        'target device preference',
      );
      return;
    }
    final dispatchedAt = _now();
    final payload = _composer.composeDispatch(
      ask: pending.ask,
      locale: locale ?? pending.locale,
      target: target,
      step: step,
      dispatchedAt: dispatchedAt,
      urgencyCeiling: preferenceTargetId == null
          ? null
          : _profiles.urgencyFor(
              preferenceTargetId,
              pending.ask.kind,
              pending.ask.effectiveUrgency,
            ),
    );
    _publish(
      NotificationInstructionMessage(
        eventType: CanonicalEventTypes.notificationDispatch,
        sessionId: pending.ask.sessionId,
        payload: payload,
      ),
    );
    if (targetInstanceId != null) pending.alertedDevices.add(targetInstanceId);
  }

  void _publishWithdraw(_PendingAsk pending, String reason) {
    final payload = _composer.composeWithdraw(
      ask: pending.ask,
      reason: reason,
      withdrawnAt: _now(),
    );
    _publish(
      NotificationInstructionMessage(
        eventType: CanonicalEventTypes.notificationWithdraw,
        sessionId: pending.ask.sessionId,
        payload: payload,
      ),
    );
  }

  void _publish(NotificationInstructionMessage instruction) {
    try {
      _sink(instruction);
    } on Object catch (error) {
      _logger.warning(
        'Notification sink rejected ${instruction.eventType}: '
        '${error.runtimeType}',
      );
    }
  }

  void _retire(String key) {
    _retired.remove(key);
    _retired[key] = key;
    while (_retired.length > retiredAskCapacity) {
      _retired.remove(_retired.keys.first);
    }
  }

  static String _key(String sessionId, String requestId) =>
      '$sessionId\u0000$requestId';
}

final class _PendingAsk {
  _PendingAsk({
    required this.ask,
    required this.locale,
    required this.accountWide,
    this.isAsk = true,
    this.origin,
  });

  NotificationAsk ask;
  final NotificationLocale locale;
  final bool isAsk;
  final NotificationOrigin? origin;

  /// Whether the ask has already reached the whole account, so the timer must
  /// never dispatch a second time.
  bool accountWide;

  bool seen = false;
  final Set<String> seenBy = <String>{};

  /// The devices already alerted for this item; none is alerted again by a
  /// lost connection or by the 90-second step.
  final Set<String> alertedDevices = <String>{};
  bool withdrawnForSeen = false;
  bool firstStepSent = false;
  String? firstDeviceId;

  /// The platform of the first alerted device, when one was named.
  ClientDevicePlatform? firstDevicePlatform;
  NotificationDeliveryPlan? plan;

  NotificationTimer? timer;
  NotificationTimer? titleTimer;
  bool titleReady = true;
  bool visibilitySettled = true;
  String? visibilityQueryId;
  Set<String> awaitingVisibility = {};
  NotificationTimer? visibilityTimer;
}
