import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:logging/logging.dart';
import 'package:sanad_client/app.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/core/navigation/navigation_history_controller.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_cubit.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_state.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/suspended_request_response.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/gateway_connection_cubit.dart';
import 'package:sanad_client/features/notifications/application/notification_action_router.dart';
import 'package:sanad_client/features/notifications/application/notification_platform_readiness.dart';
import 'package:sanad_client/features/notifications/application/notification_presence_store.dart';
import 'package:sanad_client/features/notifications/application/notification_service.dart';
import 'package:sanad_client/features/notifications/application/notification_session_opener.dart';
import 'package:sanad_client/features/notifications/application/mobile_push_service.dart';
import 'package:sanad_client/features/notifications/application/mobile_push_token_registrar.dart';
import 'package:sanad_client/features/notifications/application/web_push_subscription_service.dart';
import 'package:sanad_client/features/notifications/data/mobile_push_pending_revocation_store.dart';
import 'package:sanad_client/features/notifications/domain/models/delivered_push_ask.dart';
import 'package:sanad_client/features/notifications/domain/models/mobile_push_transport.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_action.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_copy.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_payload.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_platform_adapter.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_presence.dart';
import 'package:sanad_client/features/notifications/domain/models/web_push_subscription.dart';
import 'package:sanad_client/features/notifications/domain/services/mobile_foreground_policy.dart';
import 'package:sanad_client/features/notifications/domain/services/notification_ask_registry.dart';
import 'package:sanad_client/features/notifications/domain/services/notification_display_policy.dart';
import 'package:sanad_client/features/notifications/domain/services/web_push_client.dart';
import 'package:sanad_client/features/notifications/infrastructure/mobile_push_token_relay.dart';
import 'package:sanad_client/features/notifications/presentation/bloc/notification_settings_cubit.dart';
import 'package:sanad_client/features/notifications/presentation/notification_copy_source.dart';
import 'package:sanad_client/features/notifications/presentation/notification_window_presence_reporter.dart';
import 'package:sanad_client/infrastructure/platform/desktop_lifecycle_manager.dart';
import 'package:sanad_client/infrastructure/socket/sanad_socket_service.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Mounts the notification pipeline for the running app.
///
/// This widget is composition only: it supplies the pipeline's dependencies
/// from the providers, the dependency registry, and the platform lifecycle, and
/// it holds nothing that a test would want to fake. The decision, collapse,
/// dedupe, quiet-window, and action rules live in the domain and application
/// layers, which is why this file has no rules of its own.
///
/// It sits above the router, so it composes [NotificationWindowPresenceReporter]
/// — the one projector of the desktop window's deterministic hide/show record —
/// and navigates through the application navigator key rather than a router
/// context.
///
/// Web push is a wake-up, never a second decision: a browser notification the
/// worker raised while no tab was visible becomes a page event only through the
/// interaction channel, and a wake-up that a visible tab receives is fed into
/// the same `NotificationService` the socket feeds, where the canonical
/// `event_id` collapses the two copies into one notification.
class NotificationBridge extends StatefulWidget {
  const NotificationBridge({super.key, required this.child});

  final Widget child;

  @override
  State<NotificationBridge> createState() => _NotificationBridgeState();
}

class _NotificationBridgeState extends State<NotificationBridge> with WidgetsBindingObserver {
  static final Logger _logger = Logger('notifications.bridge');

  static const String _seenEventIdsKey = 'notifications_seen_event_ids';
  static const String _legacySeenAskEventIdsKey =
      'notifications_seen_ask_event_ids';

  late final NotificationPresenceStore _presence;
  late final NotificationPlatformAdapter _adapter;
  late final NotificationAskRegistry _askRegistry;
  late final NotificationSessionOpener _opener;
  late final NotificationActionRouter _actionRouter;
  late final ConversationCacheRepository _cache;
  late final ConversationRepository _conversations;

  /// The pipeline this bridge owns. Window visibility is projected separately by
  /// [NotificationWindowPresenceReporter], and the lifecycle observer here only
  /// refreshes the OS permission on resume.
  NotificationService? _service;
  WebPushSubscriptionService? _webPush;
  MobilePushTransport? _mobileTransport;
  MobilePushTokenRegistrar? _pushRegistrar;
  MobilePushService? _mobilePushService;
  final List<StreamSubscription<SocketLifecycleState>> _lifecycleSubscriptions = [];
  final List<StreamSubscription<Object?>> _pushSubscriptions = [];
  StreamSubscription<NotificationPresence>? _presenceSubscription;
  StreamSubscription<WebPushInteraction>? _interactionSubscription;
  StreamSubscription<WebPushSubscription>? _rotationSubscription;
  StreamSubscription<AuthState>? _authSubscription;
  StreamSubscription<DeviceState>? _pendingOpenDeviceSubscription;
  StreamSubscription<DeviceState>? _attentionDeviceSubscription;
  String? _lastVisibleSessionId;
  bool _windowWasVisible = false;
  NotificationPresence _lastPresence = NotificationPresence.none;
  StreamSubscription<Map<String, SessionAttentionState>>? _attentionSubscription;
  String? _attentionAgentId;
  String _attentionPendingFingerprint = '';

  String? _lastAccessToken;
  String? _lastAuthUserId;
  int _authGeneration = 0;
  bool _authenticated = false;
  _PendingOpen? _pendingOpen;
  int _pendingOpenAttempts = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _presence = context.read<NotificationPresenceStore>();
    _adapter = getIt<NotificationPlatformAdapter>();
    _webPush = getIt<WebPushSubscriptionService>();
    _cache = getIt<ConversationCacheRepository>();
    _conversations = getIt<ConversationRepository>();
    _askRegistry = NotificationAskRegistry();

    _opener = NotificationSessionOpener(
      readDevices: _readDevices,
      sessionsForDevice: _cache.sessionsForDevice,
      activeDeviceId: () => _cache.activeDeviceId,
      openDestination: _openDestination,
      showWindow: _showWindow,
    );
    _actionRouter = NotificationActionRouter(
      readPendingAsk: _askRegistry.pendingFor,
      askRegistry: _askRegistry,
      waitTimeout: AppPlatform.isMobile ? MobilePushService.askWaitTimeout : Duration.zero,
      openSession: _opener.open,
      openVerifiedSession: AppPlatform.isMobile ? _openVerifiedMobileSession : null,
      respondToAsk: _respondToAsk,
      prepareAskSession: AppPlatform.isMobile ? _readAskSession : null,
    );

    _listenToWebPush();
    _listenToAuth();
    _consumePendingWebOpen();

    if (!_adapter.isSupported) {
      _logger.info('notifications are not available on ${AppPlatform.name}');
      return;
    }

    final settings = context.read<NotificationSettingsCubit>();
    final mobileTransport = getIt.isRegistered<MobilePushTransport>() ? getIt<MobilePushTransport>() : null;
    final isMobilePush = mobileTransport != null && mobileTransport.isSupported;
    // The durable ask history belongs to every platform: a desktop restarted
    // inside the escalation window must stay as silent as a phone.
    final prefs = getIt.isRegistered<SharedPreferences>() ? getIt<SharedPreferences>() : null;
    final storedSeenEventIds =
        prefs?.getStringList(_seenEventIdsKey) ??
        prefs?.getStringList(_legacySeenAskEventIdsKey) ??
        const <String>[];
    if (prefs != null &&
        prefs.getStringList(_seenEventIdsKey) == null &&
        storedSeenEventIds.isNotEmpty) {
      unawaited(
        prefs.setStringList(
          _seenEventIdsKey,
          List<String>.from(storedSeenEventIds),
        ),
      );
    }
    _service = NotificationService(
      adapter: _adapter,
      // The Agent addresses the origin step to one instance; without this the
      // Client cannot tell its own step from another device's.
      clientInstanceId: getIt.isRegistered<String>(instanceName: 'clientInstanceId')
          ? getIt<String>(instanceName: 'clientInstanceId')
          : null,
      // A browser push wake-up is one more copy of the same canonical event, so
      // it joins the socket streams instead of owning a second display path.
      eventStreams: <Stream<Map<String, dynamic>>>[
        ...getIt<DeviceConnectionCoordinator>().eventStreams,
        if (_webPush != null) _webPush!.pushEnvelopes,
      ],
      copyResolver: _resolveCopy,
      readPreferences: () => settings.state.preferences,
      readPermission: () => settings.state.permission,
      readPresence: () => _presence.presence,
      readApprovalActionLabels: _resolveApprovalLabels,
      readKindLabels: _resolveKindLabels,
      askRegistry: _askRegistry,
      actionRouter: _actionRouter,
      readDeliveredAsks: isMobilePush ? mobileTransport.deliveredAsks : null,
      onWithdrawAsk: isMobilePush ? _withdrawMobileAsk : null,
      initialSeenEventIds: storedSeenEventIds.toSet(),
      onSeenEventIdsChanged: prefs == null
          ? null
          : (ids) => unawaited(prefs.setStringList(_seenEventIdsKey, ids.toList(growable: false))),
    );
    // Settings owns the button; the pipeline owns the action. Attaching the
    // probe here keeps one path to the platform and lets the test result honour
    // the same permission and preference gates a real alert would.
    settings.attachTestSender(
      _sendTestNotification,
      kind: NotificationService.testNotificationKind,
    );
    _listenToTransportLifecycle();
    unawaited(_startPushAfterPipeline(settings));
  }

  /// Starts the push wake-up path once the display pipeline can answer.
  ///
  /// Push has no ordering of its own: a push arrival is handed straight to
  /// [NotificationService.handleEvent], outside the socket subscriptions the
  /// pipeline start drains. Starting it only after that start returns is what
  /// keeps a push that lands during boot from being decided against a permission
  /// nobody has read yet.
  Future<void> _startPushAfterPipeline(NotificationSettingsCubit settings) async {
    try {
      await _startPipeline(settings);
    } catch (error, stack) {
      // Push still starts: a display path that exists is better than one that
      // silently never mounts, and the failure is already logged by the caller
      // that observed it.
      _logger.warning('notification pipeline start failed before push', error, stack);
    }
    if (!mounted) return;
    _startMobilePush();
    unawaited(_promptMobilePermissionIfEligible(settings));
  }

  /// Starts the pipeline and publishes the permission it is allowed to read.
  ///
  /// A platform builds the objects that answer a permission read inside
  /// `initialize`, so the read is released only once that call has returned, and
  /// it is published before any event is consumed. Before this ordering the
  /// first read threw against an object that did not exist yet, was reported as
  /// `unavailable`, and the display policy dropped Agent-raised notifications
  /// until something else refreshed it — the Settings page being the very
  /// surface that cleared it.
  Future<void> _startPipeline(NotificationSettingsCubit settings) async {
    await _service!.start(
      onPlatformReady: () async {
        // A container without the readiness signal has a cubit with no gate to
        // release, so the release is skipped instead of thrown.
        if (getIt.isRegistered<NotificationPlatformReadiness>()) {
          getIt<NotificationPlatformReadiness>().complete();
        }
        await settings.load();
      },
    );
  }

  /// Mounts the push wake-up path on a platform that has a provider.
  ///
  /// Everything it needs already exists: the display pipeline, the action
  /// router, and the ask registry. Push therefore adds a wake-up and a token, and
  /// nothing that could fork the rules the desktop path already proves.
  void _startMobilePush() {
    final transport = getIt<MobilePushTransport>();
    _mobileTransport = transport;
    _presenceSubscription = _presence.changes.listen(_publishVisibleSession);
    if (!transport.isSupported) return;

    final registrar = MobilePushTokenRegistrar(
      transport: transport,
      relay: getIt<MobilePushTokenRelay>(),
      pendingRevocations: getIt<MobilePushPendingRevocationStore>(),
    )..start();
    _pushRegistrar = registrar;
    _mobilePushService = MobilePushService(
      transport: transport,
      notifications: _service!,
      actionRouter: _actionRouter,
      readPresence: () => _presence.presence,
      isAppInForeground: () => _presence.presence.windowVisible,
      isAuthenticated: () => mounted && context.read<AuthCubit>().state is AuthAuthenticated,
      isAuthPending: _isAuthPending,
      readSessionKey: _readSessionKey,
      openPushSession: _openPushSession,
      awaitReady: _awaitAuthoritativeState,
      isAskResolvedByReplay: (ask) => _askRegistry.isProvenResolved(
        sessionId: ask.sessionId,
        deviceId: ask.deviceId,
        requestId: ask.requestId,
      ),
      resolveDeliveredAsk: _resolveDeliveredAsk,
    );
    unawaited(_startAndReconcileMobilePush());
    _listenToPendingState();
    _listenToAccountSession();
    _publishVisibleSession(_presence.presence);
  }

  /// Re-runs the delivered-ask pass when the loaded pending state changes.
  ///
  /// A session is first known from the session list alone, with no pending
  /// snapshot. The pass keeps its notification then, and this listener is what
  /// applies the snapshot once history or a reconnect resync delivers it.
  void _listenToPendingState() {
    final deviceCubit = context.read<DeviceCubit>();
    _followAttentionDevice(deviceCubit.state);
    _attentionDeviceSubscription = deviceCubit.stream.listen(_followAttentionDevice);
  }

  void _followAttentionDevice(DeviceState state) {
    final agent = switch (state) {
      DeviceActive(:final activeAgent) => activeAgent,
      _ => null,
    };
    if (agent?.id == _attentionAgentId) return;
    _attentionAgentId = agent?.id;
    _attentionPendingFingerprint = '';
    unawaited(_attentionSubscription?.cancel());
    _attentionSubscription = agent == null
        ? null
        : _conversations.watchAttentionStates(agent).listen(_onAttentionChanged);
  }

  /// Reruns only when the data the withdrawal decision reads has changed, so
  /// ordinary turn progress does not relist the tray on every revision.
  void _onAttentionChanged(Map<String, SessionAttentionState> attention) {
    final fingerprint = <String>[
      for (final entry in attention.entries)
        '${entry.key}:${entry.value.pendingStateKnown ? 1 : 0}:'
            '${entry.value.executionSnapshot.state.name}:'
            '${entry.value.pendingSuspendedRequests.map((request) => request.requestId).join(',')}',
    ]..sort();
    final joined = fingerprint.join('|');
    if (joined == _attentionPendingFingerprint) return;
    _attentionPendingFingerprint = joined;
    unawaited(_mobilePushService?.reconcileDeliveredAsks());
  }

  /// Projects what the loaded conversation state knows about one delivered
  /// notification against the notification's own device.
  DeliveredAskState _resolveDeliveredAsk(DeliveredPushAsk delivered) {
    if (!mounted) return DeliveredAskState.unknown;
    final device = _deliveredAskDevice(delivered.deviceId);
    if (device == null) return DeliveredAskState.unknown;
    final connected = getIt<DeviceConnectionCoordinator>().isTransportReadyForAgent(device);
    final attention = _conversations.currentAttentionStates(device)[delivered.sessionId];
    final executionState = attention?.executionSnapshot.state;
    return MobilePushService.askState(
      delivered: delivered,
      deviceConnected: connected,
      sessionKnown: attention != null,
      pendingStateKnown: attention?.pendingStateKnown ?? false,
      awaitingAsk: executionState == SessionExecutionState.waiting || executionState == SessionExecutionState.blocked,
      pendingRequestIds: <String>[
        for (final request in attention?.pendingSuspendedRequests ?? const <DeviceSuspendedRequest>[])
          request.requestId,
      ],
    );
  }

  DeviceConfig? _deliveredAskDevice(String deviceId) {
    if (deviceId.isEmpty) return null;
    final matches = <DeviceConfig>[
      for (final device in _readDevices())
        if (device.canonicalDeviceKey == deviceId) device,
    ];
    return matches.length == 1 ? matches.single : null;
  }

  Future<void> _startAndReconcileMobilePush() async {
    final pushService = _mobilePushService;
    if (pushService == null) return;
    await pushService.start();
    if (!mounted) return;
    await pushService.reconcileDeliveredAsks();
  }

  Future<void> _withdrawMobileAsk(
    String sessionId, {
    String? kind,
    String? eventId,
    String? requestId,
    String? deviceId,
    bool allowWholeSession = false,
  }) async {
    if (AppPlatform.isIOS && _adapter is NativeAskCopyPresenter) {
      await (_adapter as NativeAskCopyPresenter).removeAskCopies(
        NotificationAskCopyIdentity(
          sessionId: sessionId,
          kind: kind ?? '',
          eventId: eventId ?? '',
          requestId: requestId ?? '',
          deviceId: deviceId ?? '',
          allowWholeSession: allowWholeSession,
        ),
      );
      return;
    }
    await _mobilePushService?.removeMatchingDeliveredAsks(
      sessionId: sessionId,
      kind: kind,
      eventId: eventId,
      requestId: requestId,
      deviceId: deviceId,
      allowWholeSession: allowWholeSession,
    );
  }

  /// Registers the device token while an account session exists, and withdraws
  /// it as soon as that session ends.
  ///
  /// Two events end the session and both must revoke: an explicit logout (which
  /// account deletion also performs), and a terminal `auth_revoked` from the
  /// Gateway.
  ///
  /// The account lifecycle listener is an ancestor of this widget, so it tears
  /// the cloud socket down before this listener runs and the revocation always
  /// meets a disconnected socket. The registrar therefore records the withdrawal
  /// before it tries to send it and delivers it on the next authenticated
  /// connection, so the outcome here does not depend on who reacted first.
  void _listenToAccountSession() {
    final auth = context.read<AuthCubit>();
    final coordinator = getIt<DeviceConnectionCoordinator>();
    if (auth.state is AuthAuthenticated) unawaited(_pushRegistrar!.onAuthenticated());
    _pushSubscriptions.add(
      auth.stream.listen((state) {
        switch (state) {
          case AuthAuthenticated():
            unawaited(_pushRegistrar!.onAuthenticated());
          case AuthUnauthenticated():
            unawaited(
              _pushRegistrar!.revoke(
                reason: MobilePushRevocationReason.logout,
                deviceId: coordinator.currentDeviceId,
              ),
            );
          default:
            break;
        }
      }),
    );
    _pushSubscriptions.add(
      coordinator.cloudSocketService.onAuthFailure.listen((payload) {
        if (payload['terminal'] != true) return;
        unawaited(
          _pushRegistrar!.revoke(
            reason: MobilePushRevocationReason.sessionRevoked,
            deviceId: coordinator.currentDeviceId,
          ),
        );
      }),
    );
  }

  /// Mirrors the exact session on screen to the native foreground hook.
  void _publishVisibleSession(NotificationPresence presence) {
    unawaited(_notifyConversationOpenedFallback(presence));
    final transport = _mobileTransport;
    if (transport == null || !transport.isSupported) return;
    final sessionId = MobileForegroundPolicy.visibleSessionForNative(
      presence,
      appInForeground: presence.windowVisible,
    );
    unawaited(transport.reportVisibleSession(sessionId));
  }

  /// Handles a focus/restore with no history read, and leaving a
  /// conversation inside the app (card 727 (b)).
  ///
  /// Explicit navigation marks its normal history read, so the focus path
  /// only runs when the same conversation becomes visible again and this
  /// Client already holds a pending result for it. The leaving path runs
  /// when the visible session changes (another conversation, or no
  /// conversation surface) while the window stays visible: the reply that
  /// arrived while it was open in front was seen, so the smallest history
  /// read cancels its escalation everywhere. Losing window visibility is
  /// not leaving — background, tray and screen lock send nothing.
  /// Without a pending result both paths send nothing; neither opens a
  /// connection for the marker.
  Future<void> _notifyConversationOpenedFallback(
    NotificationPresence presence,
  ) async {
    final previous = _lastPresence;
    _lastPresence = presence;
    final visible = presence.windowVisible ? presence.sessionId : null;
    final showsSession = visible != null && visible.isNotEmpty;
    final sameSession = showsSession && visible == _lastVisibleSessionId;
    final becameVisible = showsSession && !_windowWasVisible;
    if (showsSession) {
      _lastVisibleSessionId = visible;
      _windowWasVisible = true;
    } else {
      _windowWasVisible = false;
    }
    final left = seenReplyLeftSession(previous: previous, current: presence);
    final toReport = left ?? (sameSession && becameVisible ? visible : null);
    if (toReport == null) return;
    final service = _service;
    if (service == null || !service.hasPendingResult(toReport)) return;
    final agent = _agentForSession(toReport);
    if (agent == null) return;
    if (!getIt<DeviceConnectionCoordinator>().isTransportReadyForAgent(agent)) {
      return;
    }
    if (!mounted) return;
    // The became-visible path only reports a conversation still in front
    // when the read is actually sent; a leaving report has already left.
    if (left == null &&
        (!_presence.presence.windowVisible ||
            _presence.presence.sessionId != toReport)) {
      return;
    }
    try {
      await _conversations.reportConversationOpened(agent, toReport);
      service.clearPendingResult(toReport);
    } catch (error) {
      _logger.fine('could not report opened conversation: $error');
    }
  }

  DeviceConfig? _agentForSession(String sessionId) {
    final devices = _readDevices();
    final activeId = _cache.activeDeviceId;
    for (final device in devices) {
      if (device.id == activeId) return device;
    }
    for (final device in devices) {
      if (_cache.sessionsForDevice(device.id).any((s) => s.id == sessionId)) {
        return device;
      }
    }
    return null;
  }

  bool _isAuthPending() {
    if (!mounted) return false;
    final state = context.read<AuthCubit>().state;
    return state is AuthInitial || state is AuthLoading;
  }

  String? _readSessionKey() {
    if (!mounted) return null;
    final state = context.read<AuthCubit>().state;
    if (state is! AuthAuthenticated) return null;
    return '${state.userId}:$_authGeneration';
  }

  Future<bool> _openVerifiedMobileSession(NotificationPayload payload) async {
    final inventory = await _awaitAuthoritativeState();
    if (!mounted) return false;
    final readyAccountKey = _readSessionKey();
    return _openPushSession(
      payload,
      inventory,
      () =>
          mounted &&
          _authenticated &&
          _readSessionKey() == readyAccountKey &&
          !payload.isExpiredAt(DateTime.now()),
    );
  }

  /// Reads the session a waiting mobile decision names once its Agent is ready.
  ///
  /// The query leaves the shared conversation store untouched, so an ask in
  /// another session never activates or replaces the open conversation. Its
  /// `session_history` reply feeds the ask registry and wakes the waiting router.
  Future<void> _readAskSession(NotificationPayload payload) async {
    final inventory = await _awaitAuthoritativeState();
    if (!mounted || inventory == null) return;
    final requestId = payload.requestId;
    if (requestId == null ||
        _askRegistry.findPending(
              sessionId: payload.sessionId,
              requestId: requestId,
              deviceId: payload.deviceId,
            ) !=
            null) {
      return;
    }
    final agent = _notificationAgent(
      inventory.isEmpty ? _readDevices() : inventory,
      payload,
    );
    if (agent == null) return;
    try {
      await _conversations.querySessionHistory(agent, payload.sessionId);
    } catch (error) {
      _logger.fine('could not read the ask session for a notification decision: $error');
    }
  }

  DeviceConfig? _notificationAgent(
    List<DeviceConfig> devices,
    NotificationPayload payload,
  ) {
    for (final raw in <String?>[payload.deviceId, payload.hardwareId]) {
      final id = raw?.trim() ?? '';
      if (id.isEmpty) continue;
      final matches = <DeviceConfig>[
        for (final device in devices)
          if (device.representsDeviceId(id)) device,
      ];
      if (matches.length == 1) return matches.single;
    }
    return null;
  }

  Future<bool> _openPushSession(
    NotificationPayload payload,
    List<DeviceConfig>? inventory,
    bool Function() isStillValid,
  ) {
    return MobilePushService.openVerifiedPushSession(
      payload: payload,
      // The bootstrap snapshot is the account's current inventory; when it
      // could not be read, an empty list keeps a cached device from winning.
      readDevices: () => inventory ?? const <DeviceConfig>[],
      sessionsForDevice: _cache.sessionsForDevice,
      refreshSessions: (device) async {
        final result = await _conversations.refreshSessions(device);
        return result.sessions;
      },
      isStillValid: isStillValid,
      openDestination: _openDestination,
    );
  }

  /// Waits on the shared auth, device, and cloud snapshot bootstrap sequence
  /// owned by [GatewayConnectionCubit], and returns its fresh inventory.
  Future<List<DeviceConfig>?> _awaitAuthoritativeState() async {
    if (!mounted) return null;
    return context.read<GatewayConnectionCubit>().waitForAuthenticatedBootstrap();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    // Window visibility is not derived here: [NotificationWindowPresenceReporter]
    // reads the deterministic hide/show record of [DesktopLifecycleManager],
    // because a desktop platform may never emit a transition for a tray hide.
    if (state == AppLifecycleState.resumed) {
      // An OS revocation must reach the display pipeline and Settings without an
      // app restart.
      unawaited(_onAppResumed(context.read<NotificationSettingsCubit>()));
    }
  }

  Future<void> _onAppResumed(NotificationSettingsCubit settings) async {
    // A snapshot loaded before the suspension may predate an ask answered
    // meanwhile; only a fresh snapshot after resume may remove a notification.
    if (_mobilePushService != null) {
      for (final device in _readDevices()) {
        _conversations.invalidatePendingSnapshots(device);
      }
    }
    await settings.refreshPermission();
    if (!mounted) return;
    await _promptMobilePermissionIfEligible(settings, isForeground: true);
    // Remove only asks proven resolved by replay or by a fresh snapshot.
    await _mobilePushService?.reconcileDeliveredAsks();
  }

  Future<void> _promptMobilePermissionIfEligible(
    NotificationSettingsCubit settings, {
    bool? isForeground,
  }) async {
    try {
      await settings.ensureMobilePermissionPrompted(
        isAuthenticated: _authenticated,
        isForeground: isForeground ?? _presence.presence.windowVisible,
      );
    } catch (error, stack) {
      // Asking must never disturb start, sign-in, or resume.
      _logger.warning('automatic notification permission prompt failed', error, stack);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final subscription in _lifecycleSubscriptions) {
      unawaited(subscription.cancel());
    }
    _lifecycleSubscriptions.clear();
    for (final subscription in _pushSubscriptions) {
      unawaited(subscription.cancel());
    }
    _pushSubscriptions.clear();
    unawaited(_presenceSubscription?.cancel());
    _presenceSubscription = null;
    unawaited(_interactionSubscription?.cancel());
    unawaited(_rotationSubscription?.cancel());
    unawaited(_authSubscription?.cancel());
    unawaited(_pendingOpenDeviceSubscription?.cancel());
    unawaited(_attentionDeviceSubscription?.cancel());
    unawaited(_attentionSubscription?.cancel());
    unawaited(_mobilePushService?.dispose());
    unawaited(_pushRegistrar?.dispose());
    _presence.reset();
    unawaited(_service?.dispose());
    super.dispose();
  }

  void _listenToTransportLifecycle() {
    final coordinator = getIt<DeviceConnectionCoordinator>();
    for (final socket in <SanadSocketService>[
      coordinator.localSocketService,
      coordinator.cloudSocketService,
    ]) {
      _lifecycleSubscriptions.add(
        socket.lifecycleStateStream.listen((state) {
          if (state != SocketLifecycleState.ready) return;
          // Every connect re-delivers parked state; the quiet window keeps that
          // replay from becoming a new OS interruption.
          _service?.onTransportConnected();
        }),
      );
    }
  }

  /// Wires the browser interaction channel into the existing router.
  ///
  /// A click is a plain open; an action the browser reports is routed exactly
  /// like a desktop notification action, including its fail-closed checks.
  void _listenToWebPush() {
    final service = _webPush;
    if (service == null) return;
    _interactionSubscription = service.interactions.listen((interaction) {
      unawaited(_handleWebInteraction(interaction));
    });
    _rotationSubscription = service.rotations.listen((subscription) {
      unawaited(service.onSubscriptionRotated(subscription));
    });
  }

  Future<void> _handleWebInteraction(WebPushInteraction interaction) async {
    final payload = _decodeInteraction(interaction);
    if (payload == null) {
      _logger.warning('dropped a browser notification interaction with an unreadable payload');
      return;
    }
    final outcome = await _actionRouter.handle(payload, interaction.actionId);
    _logger.info('browser notification interaction handled: ${outcome.name}');
  }

  NotificationPayload? _decodeInteraction(WebPushInteraction interaction) {
    final envelope = interaction.envelope;
    if (envelope != null) {
      final parsed = NotificationPayload.fromEvent(envelope);
      if (parsed != null) return parsed;
    }
    final presented = interaction.presented;
    if (presented != null) return NotificationPayload.fromPresentationPayload(presented);
    return null;
  }

  /// Revokes the browser subscription on logout with the token captured while
  /// the session was still valid, because the Client clears credentials before
  /// the logout becomes observable here.
  void _listenToAuth() {
    final auth = context.read<AuthCubit>();
    _observeAuth(auth.state);
    _authSubscription = auth.stream.listen(_observeAuth);
  }

  void _observeAuth(AuthState state) {
    if (state is AuthAuthenticated) {
      if (!_authenticated || _lastAuthUserId != state.userId) {
        if (_lastAuthUserId != null && _lastAuthUserId != state.userId) {
          _askRegistry.clear();
          _service?.clearSeenEventIds();
        }
        _authGeneration++;
      }
      _lastAuthUserId = state.userId;
      _lastAccessToken = state.accessToken;
      if (_authenticated) return;
      _authenticated = true;
      unawaited(_webPush?.synchronize());
      if (_adapter.isSupported) {
        unawaited(_promptMobilePermissionIfEligible(context.read<NotificationSettingsCubit>()));
      }
      return;
    }
    if (!_authenticated) return;
    _authenticated = false;
    _authGeneration++;
    _lastAuthUserId = null;
    _askRegistry.clear();
    _service?.clearSeenEventIds();
    final accessToken = _lastAccessToken;
    _lastAccessToken = null;
    unawaited(_webPush?.revokeForLogout(accessToken: accessToken));
  }

  /// Consumes the session a notification click opened the app with.
  ///
  /// The first attempt runs before the device inventory may have arrived; one
  /// bounded retry follows the device state, and a click that still cannot be
  /// resolved is dropped rather than opening a different session.
  void _consumePendingWebOpen() {
    final target = _webPush?.takePendingOpen();
    final sessionId = target?['session_id'];
    if (sessionId == null || sessionId.isEmpty) return;
    _pendingOpen = _PendingOpen(sessionId: sessionId, requestId: target?['request_id']);
    unawaited(_openPendingWebTarget());
    _pendingOpenDeviceSubscription = context.read<DeviceCubit>().stream.listen((state) {
      if (_pendingOpen == null) return;
      if (state is! DeviceActive && state is! DeviceNoActive) return;
      unawaited(_openPendingWebTarget());
    });
  }

  Future<void> _openPendingWebTarget() async {
    final pending = _pendingOpen;
    if (pending == null) return;
    if (_pendingOpenAttempts >= 2) {
      _logger.info('dropped a notification click that could not resolve a device');
      _pendingOpen = null;
      await _pendingOpenDeviceSubscription?.cancel();
      _pendingOpenDeviceSubscription = null;
      return;
    }
    _pendingOpenAttempts++;
    final opened = await _opener.openSession(
      sessionId: pending.sessionId,
      requestId: pending.requestId,
    );
    if (!opened) return;
    _pendingOpen = null;
    await _pendingOpenDeviceSubscription?.cancel();
    _pendingOpenDeviceSubscription = null;
  }

  List<DeviceConfig> _readDevices() {
    // A late event may reach the pipeline while the tree tears down; resolving a
    // device then must not throw.
    if (!mounted) return const <DeviceConfig>[];
    final state = context.read<DeviceCubit>().state;
    return switch (state) {
      DeviceActive() => state.agents,
      DeviceNoActive() => state.agents,
      _ => const <DeviceConfig>[],
    };
  }

  NotificationCopySource get _copy {
    final locale = mounted ? context.read<LocaleCubit>().state : const Locale('en');
    return NotificationCopySource(lookupAppLocalizations(locale));
  }

  /// Runs the user's test notification through the mounted pipeline.
  Future<NotificationDisplayOutcome?> _sendTestNotification() async {
    final service = _service;
    if (service == null) return null;
    final copy = _copy.testNotificationCopy;
    final decision = await service.raiseTestNotification(
      title: copy.title,
      body: copy.body,
    );
    return decision?.outcome;
  }

  NotificationCopy _resolveCopy(NotificationKind kind) => _copy.copyFor(kind);

  Map<NotificationActionIntent, String> _resolveApprovalLabels() => _copy.approvalActionLabels;

  Map<NotificationKind, String> _resolveKindLabels() => _copy.kindLabels;

  Future<void> _showWindow() async {
    if (!AppPlatform.isDesktop) return;
    try {
      await getIt<DesktopLifecycleManager>().showWindow();
    } catch (error, stack) {
      _logger.warning('could not restore the window for a notification', error, stack);
    }
  }

  Future<bool> _openDestination(ConversationDestination destination) async {
    final context =
        appNavigatorKey.currentContext ??
        appNavigatorKey.currentState?.context ??
        appNavigatorKey.currentState?.overlay?.context;
    if (context == null) {
      _logger.warning('could not open a notification destination: no router context');
      return false;
    }
    // The requested destination is owned until a route is presented: an
    // automatic start route that lands afterwards must yield to it.
    _history?.requestDestination(destination);
    GoRouter.of(context).go(destination.routePath);
    return true;
  }

  /// The typed navigation owner, when this build registers it.
  ConversationHistoryController? get _history => getIt.isRegistered<ConversationHistoryController>()
      ? getIt<ConversationHistoryController>()
      : null;

  Future<bool> _respondToAsk(
    DeviceSuspendedRequest request,
    NotificationActionIntent intent,
    NotificationPayload payload,
  ) async {
    final match = _askRegistry.findPending(
      sessionId: request.sessionId,
      requestId: request.requestId,
      deviceId: payload.deviceId,
    );
    if (match == null) {
      _logger.info('could not answer a notification approval: the ask is no longer pending');
      return false;
    }
    final scope = match.deviceId.trim();
    final DeviceConfig? agent;
    if (scope.isNotEmpty) {
      final matches = <DeviceConfig>[
        for (final device in _readDevices())
          if (device.representsDeviceId(scope)) device,
      ];
      agent = matches.length == 1 ? matches.single : null;
    } else {
      agent = _opener.resolveAgent(
        sessionId: request.sessionId,
        deviceId: payload.deviceId,
        hardwareId: payload.hardwareId,
      );
    }
    if (agent == null) {
      _logger.warning('could not resolve the device for a notification approval');
      return false;
    }
    final allow = intent != NotificationActionIntent.deny;
    await _conversations.respondToSuspendedRequest(
      agent,
      request,
      SuspendedRequestResponse(
        allow: allow,
        scope: allow ? (intent == NotificationActionIntent.allowSession ? 'session' : 'once') : request.scope,
      ),
    );
    return true;
  }

  @override
  Widget build(BuildContext context) => NotificationWindowPresenceReporter(
    lifecycleManager: AppPlatform.isDesktop ? getIt<DesktopLifecycleManager>() : null,
    child: widget.child,
  );
}

/// The session [current] proves the user left inside the app, if any.
///
/// Leaving is a visible session replaced by another session — or by no
/// conversation surface — while the window stays visible. Losing window
/// visibility (background, tray, screen lock) never counts: the user did
/// not act in the app, so a pending escalation must still reach them.
String? seenReplyLeftSession({
  required NotificationPresence previous,
  required NotificationPresence current,
}) {
  final left = previous.windowVisible ? previous.sessionId : null;
  if (left == null || left.isEmpty || !current.windowVisible) return null;
  return current.sessionId == left ? null : left;
}

class _PendingOpen {
  const _PendingOpen({required this.sessionId, this.requestId});

  final String sessionId;
  final String? requestId;
}
