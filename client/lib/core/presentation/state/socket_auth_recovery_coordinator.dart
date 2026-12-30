import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:sanad_client/features/auth/domain/auth_refresh_result.dart';
import 'package:sanad_client/features/auth/infrastructure/auth_service.dart';
import 'package:sanad_client/infrastructure/socket/sanad_socket_service.dart';

enum SessionRecoveryState { idle, reconnecting, refreshing, stale }

/// Owns the Client's answer to a rejected socket handshake.
///
/// The Gateway reports both "the access token expired" and "the refresh family
/// was revoked" as `auth_error`, so a rejected handshake is never terminal by
/// itself. The typed `/auth/refresh` outcome decides: a trusted `401` there, or
/// the Gateway's explicit `auth_revoked`, is the only evidence that ends the
/// session. Everything else stays recoverable and keeps cached state.
///
/// Recovery is idempotent by construction rather than by coordinating
/// ownership: [AuthService.refreshAccessToken] shares one in-flight refresh,
/// and [SanadSocketService.reconnect] owns one connection attempt at a time.
class SocketAuthRecoveryCoordinator {
  static const resumeDebounce = Duration(milliseconds: 500);
  static const authFailureCooldown = Duration(seconds: 2);

  /// A mobile/web return from at least this much real background runs the
  /// connection's existing re-sync once when its socket is still reused.
  static const backgroundResumeThreshold = Duration(seconds: 30);

  /// Recoverable rejections tolerated before the Client stops retrying and
  /// keeps the cached surface until the next lifecycle signal. This bound never
  /// ends the session; a revoked family is still reported by the refresh
  /// credential as a trusted `401`.
  static const maxRecoverableRejections = 2;

  final AuthService authService;
  final SanadSocketService socketService;

  /// Runs the conversation registry's existing list + open-tail re-sync once
  /// for the shown device when [socketService.reconnect] reuses a live
  /// connection. It never treats an unanswered list as a dead transport.
  final Future<void> Function()? resynchronizeOnReusedConnection;

  final DateTime Function() _now;
  final _stateController = StreamController<SessionRecoveryState>.broadcast();
  Stream<SessionRecoveryState> get states => _stateController.stream;

  StreamSubscription<Map<String, dynamic>>? _authFailureSubscription;
  StreamSubscription<SocketLifecycleState>? _lifecycleSubscription;
  Future<void>? _recoveryFuture;
  Timer? _resumeDebounceTimer;
  DateTime? _backgroundedAt;
  DateTime? _lastAuthRecoveryAt;
  int _recoverableRejections = 0;
  bool _terminating = false;
  bool _disposed = false;

  SocketAuthRecoveryCoordinator({
    required this.authService,
    required this.socketService,
    this.resynchronizeOnReusedConnection,
    this.recoveryCooldown = authFailureCooldown,
    this.recoverableRejectionLimit = maxRecoverableRejections,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// Minimum spacing between recoverable recovery attempts.
  final Duration recoveryCooldown;

  /// Upper bound on recoverable rejections before retrying pauses.
  final int recoverableRejectionLimit;

  void start() {
    _authFailureSubscription ??= socketService.onAuthFailure.listen(
      _onAuthFailure,
    );
    _lifecycleSubscription ??= socketService.lifecycleStateStream.listen((
      state,
    ) {
      if (state == SocketLifecycleState.ready) {
        _lastAuthRecoveryAt = null;
        _recoverableRejections = 0;
        _terminating = false;
        _emit(SessionRecoveryState.idle);
      }
    });
  }

  /// Tracks real mobile/web background intervals and reports the elapsed
  /// absence on return. Desktop hidden returns report nothing; its local
  /// connection does not die while the window is hidden.
  void onLifecycleState(
    AppLifecycleState state, {
    required bool isMobile,
    required bool isWeb,
  }) {
    if (state == AppLifecycleState.resumed) {
      final backgroundedAt = _backgroundedAt;
      _backgroundedAt = null;
      if (backgroundedAt == null || (!isMobile && !isWeb)) return;
      onAppResumed(backgroundedFor: _now().difference(backgroundedAt));
      return;
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      _backgroundedAt ??= _now();
    }
  }

  /// Called when the app becomes active. Re-authenticating the socket also
  /// triggers the existing authoritative device/session/history hydration
  /// listeners after `auth_success`.
  void onAppResumed({Duration backgroundedFor = Duration.zero}) {
    if (_disposed || _terminating || !authService.isAuthenticated) return;
    _lastAuthRecoveryAt = null;
    _resumeDebounceTimer?.cancel();
    _resumeDebounceTimer = Timer(resumeDebounce, () {
      unawaited(reconnectForResume(backgroundedFor: backgroundedFor).catchError((_) {}));
    });
  }

  /// Renews an expiring access credential before connecting, then reconnects.
  ///
  /// A resume that starts with a credential the Gateway will reject is a
  /// guaranteed failed handshake, so the renewal is proactive; a credential
  /// that is still fresh is left alone and its refresh token is not rotated.
  Future<void> reconnectForResume({Duration backgroundedFor = Duration.zero}) async {
    if (_disposed || _terminating || !authService.isAuthenticated) return;
    _emit(SessionRecoveryState.reconnecting);
    final refresh = await authService.ensureFreshAccessToken();
    if (_disposed || _terminating) return;
    if (refresh?.isTerminal == true) {
      await _terminateSession();
      return;
    }
    if (refresh?.isSuccess == true) {
      socketService.setAccessToken(refresh!.accessToken);
    }
    bool reused;
    try {
      reused = await socketService.reconnect();
    } catch (_) {
      // Keep cached state and credentials. Socket.IO/native reachability will
      // provide a later retry signal when connectivity returns.
      _emit(SessionRecoveryState.stale);
      return;
    }
    if (!reused || backgroundedFor < backgroundResumeThreshold) return;
    final resynchronize = resynchronizeOnReusedConnection;
    if (resynchronize == null) return;
    try {
      await resynchronize();
    } catch (_) {
      _emit(SessionRecoveryState.stale);
    }
  }

  Future<void> recover() {
    final existing = _recoveryFuture;
    if (existing != null) return existing;

    final operation = _recoverOnce();
    _recoveryFuture = operation;
    return operation.whenComplete(() {
      if (identical(_recoveryFuture, operation)) {
        _recoveryFuture = null;
      }
    });
  }

  Future<void> _recoverOnce() async {
    if (_disposed || _terminating || !authService.isAuthenticated) return;
    _emit(SessionRecoveryState.refreshing);
    final result = await authService.refreshAccessToken();
    if (_disposed || _terminating) return;

    switch (result.outcome) {
      case AuthRefreshOutcome.success:
        socketService.setAccessToken(result.accessToken);
        if (socketService.isConnected) return;
        _emit(SessionRecoveryState.reconnecting);
        try {
          await socketService.reconnect();
        } catch (_) {
          _emit(SessionRecoveryState.stale);
        }
        return;
      case AuthRefreshOutcome.terminalRejected:
        await _terminateSession();
        return;
      case AuthRefreshOutcome.transientUnavailable:
        _emit(SessionRecoveryState.stale);
        return;
    }
  }

  void _onAuthFailure(Map<String, dynamic> failure) {
    if (_disposed) return;

    // The Gateway's explicit revocation is the only terminal socket signal.
    if (failure['terminal'] == true) {
      unawaited(_terminateSession().catchError((_) {}));
      return;
    }

    // A handshake built from a credential that has already been replaced says
    // nothing about the session; the replacement connection decides.
    if (failure['stale'] == true) return;

    // A newer attempt already authenticated; this rejection is from a
    // superseded handshake that has not been torn down yet.
    if (socketService.isConnected) return;

    if (_recoverableRejections >= recoverableRejectionLimit) {
      _emit(SessionRecoveryState.stale);
      return;
    }

    final now = DateTime.now();
    final previous = _lastAuthRecoveryAt;
    if (previous != null && now.difference(previous) < recoveryCooldown) {
      return;
    }
    _lastAuthRecoveryAt = now;
    _recoverableRejections += 1;
    unawaited(recover().catchError((_) {}));
  }

  Future<void> _terminateSession() async {
    if (_disposed || _terminating) return;
    _terminating = true;
    socketService.disconnect();
    socketService.setAccessToken(null);
    await authService.logout();
    _emit(SessionRecoveryState.idle);
  }

  void _emit(SessionRecoveryState state) {
    if (!_disposed && !_stateController.isClosed) {
      _stateController.add(state);
    }
  }

  void dispose() {
    _disposed = true;
    _resumeDebounceTimer?.cancel();
    unawaited(_authFailureSubscription?.cancel());
    unawaited(_lifecycleSubscription?.cancel());
    unawaited(_stateController.close());
  }
}
