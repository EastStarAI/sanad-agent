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
import 'notification_payload.dart';
import 'notification_policy.dart';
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
    bool Function(String sessionId)? notificationsEnabled,
    bool Function(String sessionId, String requestId)? isRequestOpen,
    this.escalationDelay = defaultEscalationDelay,
    this.retiredAskCapacity = 256,
  }) : _sink = sink,
       _policy = NotificationDispatchPolicy(presence),
       _profiles = profiles,
       _composer = composer,
       _timerFactory = timerFactory,
       _now = now,
       _sessionTitle = sessionTitle,
       _notificationsEnabled = notificationsEnabled ?? _alwaysEnabled,
       _isRequestOpen = isRequestOpen ?? _neverOpen;

  /// The escalation window. An unresolved ask nobody acted on reaches every
  /// push-capable device of the account after this delay.
  static const defaultEscalationDelay = Duration(seconds: 90);

  static final Logger _logger = Logger('NotificationDispatcher');

  final NotificationInstructionSink _sink;
  final NotificationDispatchPolicy _policy;
  final ClientInstanceProfiles _profiles;
  final NotificationPayloadComposer _composer;
  final NotificationTimerFactory _timerFactory;
  final DateTime Function() _now;
  final String? Function(String sessionId)? _sessionTitle;
  final bool Function(String sessionId) _notificationsEnabled;
  final bool Function(String sessionId, String requestId) _isRequestOpen;

  static bool _alwaysEnabled(String sessionId) => true;

  static bool _neverOpen(String sessionId, String requestId) => false;

  final Duration escalationDelay;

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
  /// Result notifications share the exact delivery path of asks — origin first,
  /// one 90-second escalation timer, and withdrawal — but they are never
  /// withdrawn by a session reaching its terminal turn state. They withdraw
  /// when the conversation is opened, muted, deleted, or the daemon disposes.
  void onResultCreated({
    required NotificationAsk result,
    OriginContext? origin,
  }) => _register(ask: result, origin: origin, isAsk: false);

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
      final plan = _policy.plan(resolvedOrigin);
      final locale = _profiles.localeFor(resolvedOrigin?.clientInstanceId);
      final pending = _PendingAsk(
        ask: titledAsk,
        locale: locale,
        accountWide: !plan.armEscalation,
        isAsk: isAsk,
      );
      _pending[key] = pending;
      if (pending.ask.kind.requiresExplicitDeviceOptIn) {
        _dispatchExplicitOptInOrOrigin(
          pending,
          key,
          resolvedOrigin,
          plan,
        );
        return;
      }
      _publishDispatch(pending, plan.step, plan.target);
      if (!plan.armEscalation) return;
      pending.timer = _timerFactory(escalationDelay, () => _escalate(key));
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
    pending.timer?.cancel();
    pending.timer = null;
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
      pending.timer?.cancel();
      pending.timer = null;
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
    final pending = _pending.values.toList(growable: false);
    _pending.clear();
    for (final entry in pending) {
      entry.timer?.cancel();
      entry.timer = null;
      _publishWithdraw(entry, NotificationWithdrawReason.disposed);
    }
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

  /// Dispatches a default-off kind without ever using an account-wide step.
  ///
  /// A reachable origin that explicitly opted in gets the origin step and the
  /// normal timer; otherwise the first step is an immediate dispatch to every
  /// explicitly opted-in registered instance. The timer's escalation repeats
  /// that same explicit recipient set.
  void _dispatchExplicitOptInOrOrigin(
    _PendingAsk pending,
    String key,
    NotificationOrigin? origin,
    NotificationDeliveryPlan plan,
  ) {
    final originId = origin?.clientInstanceId;
    final canUseOrigin =
        plan.step == NotificationDispatchStep.origin &&
        originId != null &&
        _profiles.explicitlyOptedIn(originId, pending.ask.kind);
    if (!canUseOrigin) {
      pending.accountWide = true;
      _publishExplicitOptIn(pending, NotificationDispatchStep.immediate);
      return;
    }
    pending.accountWide = false;
    _publishDispatch(
      pending,
      NotificationDispatchStep.origin,
      NotificationTarget.clientInstance(originId),
    );
    pending.timer = _timerFactory(escalationDelay, () => _escalate(key));
  }

  void _publishExplicitOptIn(
    _PendingAsk pending,
    NotificationDispatchStep step,
  ) {
    for (final instanceId in _profiles.explicitlyOptedInInstances(
      pending.ask.kind,
    )) {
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
    if (pending.accountWide) return;
    pending.accountWide = true;
    if (pending.ask.kind.requiresExplicitDeviceOptIn) {
      _publishExplicitOptIn(pending, NotificationDispatchStep.escalation);
      return;
    }
    _publishDispatch(
      pending,
      NotificationDispatchStep.escalation,
      NotificationTarget.account,
    );
  }

  void _publishDispatch(
    _PendingAsk pending,
    NotificationDispatchStep step,
    NotificationTarget target, {
    NotificationLocale? locale,
  }) {
    final targetInstanceId = target.clientInstanceId;
    // A named target carries its own declaration, so a device that turned this
    // kind off is not sent a notification at all. An account-wide step names no
    // device: the Agent cannot filter it per device without inventing a fan-out
    // list the relay would have to interpret, so each recipient applies its own
    // stored choice there.
    if (targetInstanceId != null &&
        !_profiles.allows(targetInstanceId, pending.ask.kind)) {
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
      urgencyCeiling: targetInstanceId == null
          ? null
          : _profiles.urgencyFor(
              targetInstanceId,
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
  });

  final NotificationAsk ask;
  final NotificationLocale locale;
  final bool isAsk;

  /// Whether the ask has already reached the whole account, so the timer must
  /// never dispatch a second time.
  bool accountWide;

  NotificationTimer? timer;
}
