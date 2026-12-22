import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'package:dio/dio.dart';
import 'package:sanad_auth_lock/sanad_auth_lock.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/core/config/app_config.dart';
import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart';

import 'package:sanad_client/infrastructure/local_tools/sanad_settings_store.dart';
import 'package:sanad_client/infrastructure/web_auth_popup_service_stub.dart'
    if (dart.library.html) 'package:sanad_client/infrastructure/web_auth_popup_service.dart';
import 'package:sanad_client/features/auth/domain/auth_refresh_result.dart';
import 'package:sanad_client/features/auth/domain/client_instance_identity.dart';
import 'package:sanad_client/features/auth/infrastructure/portal_auth_client.dart';
import 'package:sanad_client/features/auth/infrastructure/auth_session_store.dart';
import 'package:sanad_client/features/auth/infrastructure/colocated_auth_coupling_client.dart';
import 'package:sanad_client/features/auth/domain/user_display_name.dart';
import 'package:sanad_client/features/auth/infrastructure/auth_callback_binding.dart';
import 'package:url_launcher/url_launcher.dart';

class AuthLoginChallenge {
  /// Short code the user types into the portal (CLI/headless fallback only).
  /// Empty on desktop/web/mobile where the portal can bind the browser session
  /// directly to the auth session.
  final String userCode;
  final String authUrl;
  final int expiresIn;

  const AuthLoginChallenge({
    required this.userCode,
    required this.authUrl,
    required this.expiresIn,
  });
}

/// Opens the Portal authorization page in the surface that owns the user's
/// real sign-in session.
///
/// Mobile deliberately leaves the app for the platform's external browser
/// (Safari on iOS, the default browser on Android) instead of an in-app
/// browser view / custom tab. The external browser is the only surface that
/// carries the user's existing provider sessions and saved passwords, so an
/// already signed-in user does not have to recreate a Google or Apple sign-in
/// from empty website data. This mirrors the documented system-browser
/// contract for mobile authorization.
Future<bool> _launchPortalAuthorization(Uri uri) async {
  if (kIsWeb) {
    return WebAuthPopupService.instance.openAuthPopup(uri.toString());
  }
  return launchUrl(uri, mode: LaunchMode.externalApplication);
}

class AuthService {
  static final _logger = Logger('AuthService');
  static const _authSessionKey = 'backend_auth_session_v1';
  static const _pendingAgentLogoutKey = 'agent_logout_pending';

  /// How long before expiry the access credential is renewed proactively, so a
  /// foreground resume hands the Gateway a credential it will accept instead of
  /// starting with a handshake that is guaranteed to be rejected.
  static const accessTokenRefreshLead = Duration(minutes: 1);
  int _loginAttempt = 0;
  AuthCallbackBinding? _activeLoginCallback;
  ColocatedEnrollmentRequest? _activeColocatedEnrollment;
  bool _isPolling = false;
  final Dio _dio;
  final SanadSettingsStore _settingsStore;
  final SharedPreferences? _prefs;
  final PortalAuthClient _portalAuth;
  final ColocatedAuthCouplingClient _colocatedCoupling;
  final Future<AuthCallbackBinding> Function() _callbackBindingFactory;
  final Future<bool> Function(Uri uri) _authorizationLauncher;
  final String? _clientInstanceId;
  final ClientDisplayMetadata? _clientMetadata;
  AuthSessionStore? _authSessionStore;

  /// Generation of the credential pair currently in memory. A refresh may only
  /// present a token whose generation is the newest persisted one.
  int _credentialGeneration = 0;
  final _accessTokenController = StreamController<String?>.broadcast();
  final _authenticationExchangeController = StreamController<void>.broadcast();
  final _loginChallengeController = StreamController<AuthLoginChallenge?>.broadcast();
  Future<AuthRefreshResult>? _refreshFuture;
  Future<void>? _logoutFuture;

  String? _backendAccessToken;
  String? _backendRefreshToken;
  String? _hardwareId;
  AuthLoginChallenge? _loginChallenge;
  String? username;
  String? displayName;
  String? email;
  String? userId;

  double userCredits = 0.0;
  double totalCredits = 0.0;

  bool get isAuthenticated => _backendAccessToken != null;
  bool get isPolling => _isPolling;
  String? get accessToken => _backendAccessToken;
  String? get hardwareId => _hardwareId;
  Stream<String?> get accessTokenStream => _accessTokenController.stream;
  Stream<void> get authenticationExchangeStream => _authenticationExchangeController.stream;
  AuthLoginChallenge? get loginChallenge => _loginChallenge;
  Stream<AuthLoginChallenge?> get loginChallengeStream => _loginChallengeController.stream;

  AuthService({
    Dio? dio,
    SanadSettingsStore? settingsStore,
    SharedPreferences? prefs,
    PortalAuthClient? portalAuth,
    ColocatedAuthCouplingClient? colocatedCoupling,
    Future<AuthCallbackBinding> Function()? callbackBindingFactory,
    Future<bool> Function(Uri uri)? authorizationLauncher,
    String? clientInstanceId,
    ClientDisplayMetadata? clientMetadata,
    AuthSessionStore? authSessionStore,
  }) : _dio =
           dio ??
           (Dio()
             ..options.connectTimeout = const Duration(seconds: 15)
             ..options.receiveTimeout = const Duration(seconds: 15)),
       _settingsStore = settingsStore ?? const SanadSettingsStore(),
       _prefs = prefs,
       _portalAuth = portalAuth ?? PortalAuthClient(),
       _colocatedCoupling = colocatedCoupling ?? ColocatedAuthCouplingClient(),
       _callbackBindingFactory = callbackBindingFactory ?? createAuthCallbackBinding,
       _authorizationLauncher = authorizationLauncher ?? _launchPortalAuthorization,
       _clientInstanceId = clientInstanceId,
       _clientMetadata = clientMetadata,
       _authSessionStore = authSessionStore {
    _setupInterceptors();
  }

  Future<SharedPreferences> _getPrefs() async {
    return _prefs ?? SharedPreferences.getInstance();
  }

  Future<AuthSessionStore> _getAuthSessionStore(SharedPreferences prefs) async {
    return _authSessionStore ??= AuthSessionStore.forPlatform(prefs: prefs);
  }

  /// Reads the credential pair from the durable store first, then from the
  /// legacy session blob and mirror keys, migrating a legacy pair once so the
  /// next refresh rotates from a durable credential.
  Future<(String?, String?)> _readStoredAuthSession(SharedPreferences prefs) async {
    final store = await _getAuthSessionStore(prefs);
    final durable = await store.read();
    if (durable != null) {
      _credentialGeneration = durable.generation;
      return (durable.accessToken, durable.refreshToken);
    }

    final (legacyAccess, legacyRefresh) = _readLegacyAuthSession(prefs);
    if (legacyAccess != null && legacyAccess.isNotEmpty) {
      final migrated = await store.write(
        accessToken: legacyAccess,
        refreshToken: legacyRefresh,
      );
      _credentialGeneration = migrated.generation;
    }
    return (legacyAccess, legacyRefresh);
  }

  (String?, String?) _readLegacyAuthSession(SharedPreferences prefs) {
    final encoded = prefs.getString(_authSessionKey);
    if (encoded != null) {
      try {
        final decoded = jsonDecode(encoded);
        if (decoded is Map) {
          final accessToken = decoded['access_token']?.toString();
          final refreshToken = decoded['refresh_token']?.toString();
          if (accessToken?.isNotEmpty == true || refreshToken?.isNotEmpty == true) {
            return (accessToken, refreshToken);
          }
        }
      } on FormatException {
        _logger.warning('Ignoring malformed persisted auth session.');
      }
    }
    return (
      prefs.getString('backend_access_token'),
      prefs.getString('backend_refresh_token'),
    );
  }

  Future<void> _persistAuthPair(
    SharedPreferences prefs, {
    required String accessToken,
    required String? refreshToken,
  }) async {
    // Durable first: the rotated pair must survive a process death before any
    // caller can start another refresh with the previous token.
    final store = await _getAuthSessionStore(prefs);
    final persisted = await store.write(
      accessToken: accessToken,
      refreshToken: refreshToken,
    );
    _credentialGeneration = persisted.generation;
    await prefs.setString(
      _authSessionKey,
      jsonEncode({'access_token': accessToken, 'refresh_token': refreshToken}),
    );
    try {
      await prefs.setString('backend_access_token', accessToken);
      if (refreshToken == null || refreshToken.isEmpty) {
        await prefs.remove('backend_refresh_token');
      } else {
        await prefs.setString('backend_refresh_token', refreshToken);
      }
    } catch (error) {
      _logger.warning(
        'Failed to update legacy auth mirrors: ${error.runtimeType}',
      );
    }
  }

  void _setupInterceptors() {
    _dio.interceptors.add(
      InterceptorsWrapper(
        onError: (DioException error, ErrorInterceptorHandler handler) async {
          if (error.response?.statusCode == 401) {
            if (_backendRefreshToken == null || _backendRefreshToken!.isEmpty) {
              await logout();
              return handler.next(error);
            }
            final alreadyRetried = error.requestOptions.extra['auth_refresh_retried'] == true;
            if (alreadyRetried) {
              await logout();
              return handler.next(error);
            }

            _logger.info('401 detected. Attempting to refresh token...');
            final refreshResult = await refreshAccessToken();
            if (refreshResult.isSuccess) {
              final opts = error.requestOptions;
              opts.headers['Authorization'] = 'Bearer ${refreshResult.accessToken}';
              opts.extra['auth_refresh_retried'] = true;
              try {
                final retriedResponse = await _dio.fetch(opts);
                return handler.resolve(retriedResponse);
              } catch (_) {
                return handler.next(error);
              }
            }
            if (refreshResult.isTerminal) {
              await logout();
            }
          }
          return handler.next(error);
        },
      ),
    );
  }

  Future<void> init({String? fallbackDeviceId}) async {
    final prefs = await _getPrefs();

    final storedSession = await _readStoredAuthSession(prefs);
    _backendAccessToken = storedSession.$1;
    _backendRefreshToken = storedSession.$2;

    if (AppPlatform.isDesktop) {
      try {
        await _settingsStore.withAuthFileLock(() async {
          final authDoc = await _settingsStore.readAuthDocument();
          final String? token = authDoc['access_token'];
          final String? refreshToken = authDoc['refresh_token'];
          final String? hardwareId = authDoc['hardware_id']?.toString();

          if (hardwareId != null && hardwareId.isNotEmpty) {
            _hardwareId = hardwareId;
            await prefs.setString('hardware_id', hardwareId);
          } else {
            _hardwareId = fallbackDeviceId;
          }

          // If authDoc has an external token (e.g. from CLI), adopt it
          if (token != null && token.isNotEmpty) {
            _backendAccessToken = token;
            _backendRefreshToken = refreshToken;
            await _persistAuthPair(
              prefs,
              accessToken: token,
              refreshToken: refreshToken,
            );
          }

          await _syncAuthToFileUnlocked();
        });
      } catch (e) {
        _logger.warning('Failed to load auth from file on desktop: $e');
      }
    } else {
      _hardwareId = prefs.getString('hardware_id') ?? fallbackDeviceId;
    }

    if (_backendAccessToken != null) {
      if (AppPlatform.isDesktop) {
        await _syncAuthToFile();
      }
      await fetchProfile();
      _emitAccessToken();
    }
  }

  /// Reconciles native desktop memory with the shared auth document.
  /// Incoming exchange notifications call this method; it never emits another
  /// exchange notification, preventing an event loop between client and daemon.
  Future<void> synchronizeDesktopAuthFile() async {
    if (!AppPlatform.isDesktop) return;
    final shouldFetchProfile = await _settingsStore.withAuthFileLock(
      _synchronizeDesktopAuthFileUnlocked,
    );
    if (shouldFetchProfile) {
      await fetchProfile();
      _emitAccessToken();
    }
  }

  Future<bool> _synchronizeDesktopAuthFileUnlocked() async {
    final authDoc = await _settingsStore.readAuthDocument();
    final nextHardwareId = authDoc['hardware_id']?.toString();
    if (nextHardwareId != null && nextHardwareId.isNotEmpty) {
      _hardwareId = nextHardwareId;
    }

    final isLogoutRequested = authDoc[_pendingAgentLogoutKey] == true;
    if (isLogoutRequested) {
      final prefs = await _getPrefs();
      _backendAccessToken = null;
      _backendRefreshToken = null;
      await prefs.remove(_authSessionKey);
      await prefs.remove('backend_access_token');
      await prefs.remove('backend_refresh_token');
      username = null;
      displayName = null;
      email = null;
      userId = null;
      userCredits = 0.0;
      totalCredits = 0.0;
      _emitAccessToken();
      return false;
    }

    final fileAccessToken = authDoc['access_token']?.toString();
    final fileRefreshToken = authDoc['refresh_token']?.toString();
    if (fileAccessToken != null && fileAccessToken.isNotEmpty && fileAccessToken != _backendAccessToken) {
      _backendAccessToken = fileAccessToken;
      _backendRefreshToken = fileRefreshToken;
      final prefs = await _getPrefs();
      await _persistAuthPair(
        prefs,
        accessToken: _backendAccessToken!,
        refreshToken: _backendRefreshToken,
      );
      return true;
    }
    return false;
  }

  Future<void> _syncAuthToFile() async {
    if (!AppPlatform.isDesktop) return;
    await _settingsStore.withAuthFileLock(_syncAuthToFileUnlocked);
  }

  Future<void> _syncAuthToFileUnlocked() async {
    if (!AppPlatform.isDesktop) return;
    try {
      final existing = await _settingsStore.readAuthDocument();
      final next = Map<String, dynamic>.from(existing)
        ..remove('access_token')
        ..remove('refresh_token')
        ..remove('device_token')
        ..remove('pending_device_token');
      if (_hardwareId != null) next['hardware_id'] = _hardwareId;
      await _settingsStore.saveAuthDocument(next);
    } catch (e) {
      _logger.warning('Failed to sync auth to file: $e');
    }
  }

  Future<void> syncExternalSession(String accessToken) async {
    if (_backendAccessToken == accessToken && isAuthenticated) return;

    final prefs = await _getPrefs();
    _backendAccessToken = accessToken;
    _backendRefreshToken = (await _readStoredAuthSession(prefs)).$2;
    await fetchProfile();
    _emitAccessToken();
  }

  Future<void> cancelLogin() async {
    _loginAttempt += 1;
    final callback = _activeLoginCallback;
    _activeLoginCallback = null;
    _setLoginChallenge(null);
    await callback?.cancel();
    final enrollment = _activeColocatedEnrollment;
    _activeColocatedEnrollment = null;
    if (enrollment != null) {
      await _colocatedCoupling.cancel();
    } else {
      try {
        await _colocatedCoupling.cancel();
      } catch (_) {
        // An absent optional Local Agent has no enrollment to invalidate.
      }
    }
    _logger.info('Login flow cancelled by user.');
  }

  Future<void> login({void Function()? onCompleting}) async {
    final attempt = ++_loginAttempt;
    _isPolling = true;
    try {
      // Plan 23: a single unified portal-driven flow for all platforms. The
      // portal decides whether a user_code is needed (CLI/headless only).
      await _loginViaPortal(attempt: attempt, onCompleting: onCompleting);
    } on AuthLoginCancelledException {
      return;
    } catch (e) {
      _logger.severe('Login failed: $e');
      if (kIsWeb) {
        WebAuthPopupService.instance.closePopup();
      }
      rethrow;
    } finally {
      if (attempt == _loginAttempt) {
        _isPolling = false;
        _setLoginChallenge(null);
      }
      if (kIsWeb) {
        WebAuthPopupService.instance.dispose();
      } else if (!AppPlatform.isMobile) {
        try {
          await closeInAppWebView();
        } catch (e) {
          _logger.warning('Failed to close in-app webview: $e');
        }
      }
    }
  }

  Future<void> _loginViaPortal({
    required int attempt,
    void Function()? onCompleting,
  }) async {
    final callback = await _callbackBindingFactory();
    if (attempt != _loginAttempt) {
      await callback.dispose();
      throw const AuthLoginCancelledException();
    }
    _activeLoginCallback = callback;
    try {
      final enrollment = await _colocatedCoupling.start();
      _activeColocatedEnrollment = enrollment;
      _ensureActiveLoginAttempt(attempt);
      final random = Random.secure();
      final verifierBytes = List<int>.generate(64, (_) => random.nextInt(256));
      final verifier = base64Url.encode(verifierBytes).replaceAll('=', '');
      final challenge = base64Url.encode(sha256.convert(utf8.encode(verifier)).bytes).replaceAll('=', '');

      final transaction = await _portalAuth.createClientTransaction(
        clientId: callback.clientId,
        redirectUri: callback.redirectUri,
        codeChallenge: challenge,
        enrollmentRequestId: enrollment?.requestId,
        clientInstanceId: _clientInstanceId,
        metadata: _clientMetadata,
      );
      _setLoginChallenge(
        AuthLoginChallenge(
          userCode: '',
          authUrl: transaction.authorizationUrl,
          expiresIn: transaction.expiresIn,
        ),
      );

      final launched = await _authorizationLauncher(
        Uri.parse(transaction.authorizationUrl),
      );
      if (!launched) {
        throw StateError(
          kIsWeb ? 'Popup was blocked. Allow popups and try again.' : 'Could not open the system browser.',
        );
      }

      final result = await callback.waitForResult(
        Duration(seconds: transaction.expiresIn),
      );
      if (AppPlatform.isMobile) {
        try {
          await closeInAppWebView();
        } catch (_) {}
      }
      _ensureActiveLoginAttempt(attempt);
      if (result.state != transaction.transactionId) {
        throw StateError('Authentication callback state mismatch.');
      }
      final tokens = await _portalAuth.redeemAuthorizationCode(
        clientId: callback.clientId,
        redirectUri: callback.redirectUri,
        code: result.code,
        codeVerifier: verifier,
      );
      _ensureActiveLoginAttempt(attempt);

      Future<void> persistLogin() async {
        _backendAccessToken = tokens.accessToken;
        _backendRefreshToken = tokens.refreshToken;
        final prefs = await _getPrefs();
        await _persistAuthPair(
          prefs,
          accessToken: tokens.accessToken,
          refreshToken: tokens.refreshToken,
        );
        await _syncAuthToFileUnlocked();
      }

      if (AppPlatform.isDesktop) {
        await _settingsStore.withAuthFileLock(persistLogin);
      } else {
        await persistLogin();
      }
      if (enrollment != null) {
        onCompleting?.call();
        await _colocatedCoupling.waitForCompletion(enrollment);
        if (identical(_activeColocatedEnrollment, enrollment)) {
          _activeColocatedEnrollment = null;
        }
      }
      _emitAuthenticationExchange();
      await fetchProfile();
      _emitAccessToken();
      _setLoginChallenge(null);
    } catch (_) {
      final enrollment = _activeColocatedEnrollment;
      if (enrollment != null && attempt == _loginAttempt) {
        _activeColocatedEnrollment = null;
        await _colocatedCoupling.cancel();
      }
      rethrow;
    } finally {
      if (identical(_activeLoginCallback, callback)) {
        _activeLoginCallback = null;
      }
      await callback.dispose();
    }
  }

  void _ensureActiveLoginAttempt(int attempt) {
    if (attempt != _loginAttempt) {
      throw const AuthLoginCancelledException();
    }
  }

  void _setLoginChallenge(AuthLoginChallenge? challenge) {
    _loginChallenge = challenge;
    if (!_loginChallengeController.isClosed) {
      _loginChallengeController.add(challenge);
    }
  }

  Future<void> logout() async {
    final existing = _logoutFuture;
    if (existing != null) return existing;

    final operation = _performLogout();
    _logoutFuture = operation;
    try {
      await operation;
    } finally {
      if (identical(_logoutFuture, operation)) {
        _logoutFuture = null;
      }
    }
  }

  Future<void> _performLogout() async {
    var refreshToken = _backendRefreshToken;
    var accessToken = _backendAccessToken;

    if (AppPlatform.isDesktop) {
      try {
        await _settingsStore.withAuthFileLock(() async {
          final existing = await _settingsStore.readAuthDocument();
          accessToken = existing['access_token']?.toString() ?? accessToken;
          refreshToken = existing['refresh_token']?.toString() ?? refreshToken;
          final next = Map<String, dynamic>.from(existing)
            ..remove('access_token')
            ..remove('refresh_token')
            ..remove('device_token')
            ..remove('pairing_token')
            ..remove('pending_device_token')
            ..[_pendingAgentLogoutKey] = true;
          await _settingsStore.saveAuthDocument(next);
        });
        _emitAuthenticationExchange();
      } catch (error) {
        _logger.warning(
          'Desktop logout file cleanup failed: ${error.runtimeType}',
        );
      }
    }

    _backendAccessToken = null;
    _backendRefreshToken = null;
    userCredits = 0.0;
    username = null;
    displayName = null;
    email = null;
    userId = null;

    final prefs = await _getPrefs();
    final store = await _getAuthSessionStore(prefs);
    await store.clear();
    await prefs.remove(_authSessionKey);
    await prefs.remove('backend_access_token');
    await prefs.remove('backend_refresh_token');
    _emitAccessToken();

    if (AppPlatform.isDesktop) {
      unawaited(_colocatedCoupling.logoutAgent());
    }
    if (refreshToken != null || accessToken != null) {
      unawaited(
        _portalAuth.logout(
          accessToken: accessToken,
          refreshToken: refreshToken,
        ),
      );
    }
  }

  Future<AuthRefreshResult> refreshAccessToken() async {
    if (_refreshFuture != null) {
      return _refreshFuture!;
    }

    _refreshFuture = _refreshAccessTokenInternal();
    try {
      return await _refreshFuture!;
    } finally {
      _refreshFuture = null;
    }
  }

  Future<AuthRefreshResult> _refreshAccessTokenInternal({bool retried = false}) async {
    if (!AppPlatform.isDesktop) {
      return _refreshAccessTokenWithCurrentCredentials(retried: retried);
    }
    final accessBeforeLock = _backendAccessToken;
    final refreshBeforeLock = _backendRefreshToken;
    try {
      return await _settingsStore.withAuthFileLock(
        () => _refreshAccessTokenWithCurrentCredentials(
          accessBeforeLock: accessBeforeLock,
          refreshBeforeLock: refreshBeforeLock,
          retried: retried,
        ),
      );
    } on AuthFileLockTimeout {
      _logger.warning('Timed out waiting for another authentication mutation.');
      return const AuthRefreshResult.transientUnavailable();
    } catch (error) {
      _logger.warning(
        'Desktop authentication lock unavailable: ${error.runtimeType}',
      );
      return const AuthRefreshResult.transientUnavailable();
    }
  }

  Future<AuthRefreshResult> _refreshAccessTokenWithCurrentCredentials({
    String? accessBeforeLock,
    String? refreshBeforeLock,
    bool retried = false,
  }) async {
    if (AppPlatform.isDesktop) {
      try {
        final authDoc = await _settingsStore.readAuthDocument();
        final fileAccessToken = authDoc['access_token']?.toString();
        final fileRefreshToken = authDoc['refresh_token']?.toString();
        final filePairChanged =
            fileAccessToken != null && (fileAccessToken != accessBeforeLock || fileRefreshToken != refreshBeforeLock);
        if (filePairChanged) {
          _logger.info(
            'Detected updated access token in auth.json. Adopting it.',
          );
          _backendAccessToken = fileAccessToken;
          if (fileRefreshToken != null && fileRefreshToken.isNotEmpty) {
            _backendRefreshToken = fileRefreshToken;
          }
          final prefs = await _getPrefs();
          await _persistAuthPair(
            prefs,
            accessToken: _backendAccessToken!,
            refreshToken: _backendRefreshToken,
          );
          _emitAccessToken();
          return AuthRefreshResult.success(_backendAccessToken!);
        }
      } catch (error) {
        _logger.warning(
          'Failed to synchronize desktop auth before refresh: ${error.runtimeType}',
        );
      }
    }

    if (_backendRefreshToken == null || _backendRefreshToken!.isEmpty) {
      _logger.warning('No refresh credential is available.');
      return const AuthRefreshResult.terminalRejected();
    }

    final sentRefreshToken = _backendRefreshToken!;
    final sentGeneration = _credentialGeneration;

    try {
      _logger.info('Refreshing access token via portal...');
      final result = await _portalAuth.refresh(
        refreshToken: _backendRefreshToken!,
      );
      final nextRefreshToken = result.refreshToken?.isNotEmpty == true ? result.refreshToken! : _backendRefreshToken!;

      final prefs = await _getPrefs();
      await _persistAuthPair(
        prefs,
        accessToken: result.accessToken,
        refreshToken: nextRefreshToken,
      );
      _backendAccessToken = result.accessToken;
      _backendRefreshToken = nextRefreshToken;

      await _syncAuthToFileUnlocked();
      _emitAuthenticationExchange();
      _logger.info('Token refreshed successfully');
      _emitAccessToken();
      return AuthRefreshResult.success(result.accessToken);
    } on DioException catch (error) {
      if (error.response?.statusCode == 401) {
        _logger.info('Portal rejected the refresh credential.');
        if (!retried) {
          final adopted = await _adoptNewerPersistedCredential(sentRefreshToken, sentGeneration);
          if (adopted) {
            _logger.info('Adopted a newer persisted credential and retrying the refresh once.');
            return _refreshAccessTokenWithCurrentCredentials(retried: true);
          }
        }
        return const AuthRefreshResult.terminalRejected();
      }
      _logger.warning(
        'Portal refresh temporarily unavailable type=${error.type.name} status=${error.response?.statusCode}',
      );
      return const AuthRefreshResult.transientUnavailable();
    } catch (error) {
      _logger.warning(
        'Portal refresh temporarily unavailable type=${error.runtimeType}',
      );
      return const AuthRefreshResult.transientUnavailable();
    }
  }

  Future<bool> _adoptNewerPersistedCredential(String sentToken, int sentGeneration) async {
    try {
      final prefs = await _getPrefs();
      final store = await _getAuthSessionStore(prefs);
      final stored = await store.read();
      if (stored == null) return false;
      if (!stored.hasRefreshToken) return false;
      if (stored.refreshToken == sentToken) return false;
      if (stored.generation <= sentGeneration) return false;
      _backendAccessToken = stored.accessToken;
      _backendRefreshToken = stored.refreshToken;
      _credentialGeneration = stored.generation;
      return true;
    } catch (error) {
      _logger.warning('Could not re-read the persisted credential: ${error.runtimeType}');
      return false;
    }
  }

  /// Advisory expiry of the current access credential, decoded from the JWT
  /// payload.
  ///
  /// Scheduling only: nothing trusts these claims for authorization, and an
  /// unreadable or missing `exp` simply disables the proactive path. The Portal
  /// and Backend stay the only authorities on whether a credential is valid.
  DateTime? get accessTokenExpiresAt {
    final token = _backendAccessToken;
    if (token == null || token.isEmpty) return null;
    final parts = token.split('.');
    if (parts.length != 3) return null;
    try {
      final payload = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
      );
      if (payload is! Map) return null;
      final exp = payload['exp'];
      if (exp is! num) return null;
      return DateTime.fromMillisecondsSinceEpoch(
        exp.toInt() * 1000,
        isUtc: true,
      );
    } catch (_) {
      return null;
    }
  }

  /// Renews the access credential when it is at or near expiry, so a reconnect
  /// can start with a credential the Gateway will accept.
  ///
  /// Returns `null` when the current credential is still fresh or its expiry is
  /// unknown. Concurrent callers share the single in-flight refresh, so a
  /// resume and a rejected handshake can never rotate the family twice.
  Future<AuthRefreshResult?> ensureFreshAccessToken({
    Duration lead = accessTokenRefreshLead,
  }) async {
    if (!isAuthenticated) return null;
    final expiry = accessTokenExpiresAt;
    if (expiry == null) return null;
    if (DateTime.now().toUtc().add(lead).isBefore(expiry)) return null;
    return refreshAccessToken();
  }

  Future<void> fetchCredits() async {
    if (!isAuthenticated) return;
    try {
      final backendUrl = AppConfig.backendUrl;
      final response = await _dio.get(
        '$backendUrl/api/user/credits',
        options: Options(
          headers: {'Authorization': 'Bearer $_backendAccessToken'},
        ),
      );
      final data = response.data;

      if (data != null) {
        userCredits = (data['remaining_credits'] as num).toDouble();
        totalCredits = (data['total_credits'] as num).toDouble();
        _logger.info(
          'Credits updated. Remaining: $userCredits, Total: $totalCredits',
        );
      }
    } catch (e) {
      _logger.warning('Failed to fetch credits: $e');
    }
  }

  Future<void> fetchProfile() async {
    if (!isAuthenticated) return;
    try {
      final backendUrl = AppConfig.backendUrl;
      final response = await _dio.get(
        '$backendUrl/api/user/profile',
        options: Options(
          headers: {'Authorization': 'Bearer $_backendAccessToken'},
        ),
      );
      final data = response.data;

      final user = data['user'];
      if (user is Map) {
        final profileUsername = user['username']?.toString().trim() ?? '';
        if (profileUsername.isNotEmpty) {
          username = profileUsername;
          displayName = resolveUserDisplayName(
            username: profileUsername,
            displayName: user['display_name'],
          );
        }
        email = user['email']?.toString();
        userId = user['id']?.toString();
      }

      if (data['credits'] != null) {
        userCredits = (data['credits']['remaining_credits'] as num).toDouble();
        totalCredits = (data['credits']['total_credits'] as num).toDouble();
        _logger.info('Profile Loaded. Credits: $userCredits / $totalCredits');
      }
    } catch (error) {
      _logger.warning('Failed to fetch profile: ${error.runtimeType}');
    }
  }

  void _emitAccessToken() {
    if (!_accessTokenController.isClosed) {
      _accessTokenController.add(_backendAccessToken);
    }
  }

  void _emitAuthenticationExchange() {
    if (AppPlatform.isDesktop && !_authenticationExchangeController.isClosed) {
      _authenticationExchangeController.add(null);
    }
  }

  void dispose() {
    unawaited(_accessTokenController.close());
    unawaited(_authenticationExchangeController.close());
    unawaited(_loginChallengeController.close());
  }
}
