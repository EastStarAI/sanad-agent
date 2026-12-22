import 'dart:io';
import 'package:flutter/foundation.dart';

import 'package:sanad_public_service_endpoints/public_service_endpoints.dart';

enum AppEnvironment { local, dev, prod, stg }

class AppConfig {
  static const String _rawEnv = String.fromEnvironment(
    'ENVIRONMENT',
    defaultValue: 'prod',
  );

  static AppEnvironment get env {
    switch (_rawEnv) {
      case 'prod':
        return AppEnvironment.prod;
      case 'stg':
        return AppEnvironment.stg;
      case 'local':
        return AppEnvironment.local;
      default:
        return AppEnvironment.dev;
    }
  }

  static bool get isDev => env == AppEnvironment.dev;
  static bool get isProd => env == AppEnvironment.prod;

  /// Returns `true` if the client was run from the source code via flutter tools/IDE
  /// (e.g. `fvm flutter run`), and `false` if it is running as a built/packaged standalone app.
  static bool get isSourceRun {
    if (kDebugMode) return true;

    // Traverse directory tree to look for the repository signature (source code check)
    try {
      final exeFile = File(Platform.resolvedExecutable);
      var dir = exeFile.parent;
      for (var i = 0; i < 12; i++) {
        final agentSource = File(
          '${dir.path}${Platform.pathSeparator}agent${Platform.pathSeparator}bin${Platform.pathSeparator}sanad_agent.dart',
        );
        if (agentSource.existsSync()) {
          return true;
        }

        final nestedAgentSource = File(
          '${dir.path}${Platform.pathSeparator}sanad-agent${Platform.pathSeparator}agent${Platform.pathSeparator}bin${Platform.pathSeparator}sanad_agent.dart',
        );
        if (nestedAgentSource.existsSync()) {
          return true;
        }

        if (dir.path == dir.parent.path) break;
        dir = dir.parent;
      }
    } catch (_) {}
    return false;
  }

  static const String _backendUrlOverride = String.fromEnvironment(
    'BACKEND_URL',
  );
  static String get backendUrl =>
      _backendUrlOverride.trim().isNotEmpty ? _backendUrlOverride : PublicServiceEndpoints.backendFor(_rawEnv);

  /// Plan 23: ``sanad-portal`` is the only public auth surface for the
  /// open-source clients. The client must use ``portalUrl`` for all
  /// authentication (start / status / refresh / logout / cancel). It must not
  /// call ``backendUrl /api/auth/*`` for authentication; ``backendUrl`` is
  /// only used for REST / Socket.IO after the access token is obtained.
  static const String _portalUrlOverride = String.fromEnvironment('PORTAL_URL');
  static String get portalUrl =>
      _portalUrlOverride.trim().isNotEmpty ? _portalUrlOverride : PublicServiceEndpoints.portalFor(_rawEnv);
  static const String localGatewayUrl = String.fromEnvironment(
    'LOCAL_GATEWAY_URL',
    defaultValue: 'http://127.0.0.1:58085',
  );
  static const String stableAppcastUrl = String.fromEnvironment(
    'SANAD_APPCAST_URL',
    defaultValue: 'https://updates.sanad.eaststarai.com/appcast.xml',
  );
  static const String releaseManifestUrl = String.fromEnvironment(
    'SANAD_RELEASE_MANIFEST_URL',
    defaultValue: 'https://github.com/EastStarAI/sanad-agent/releases/latest/download/release-manifest.json',
  );

  /// The project's own published copy of the same manifest.
  ///
  /// Used only when the primary release host's certificate chain cannot be
  /// verified on this computer: `dart:io` on Windows and Linux does not complete
  /// a chain whose issuer is missing locally, so a release edge that omits an
  /// intermediate refuses here while ordinary browsers still succeed. The bytes
  /// are identical to the tagged manifest, and every version, size, SHA-256, and
  /// platform-trust requirement still applies. An empty value disables it.
  static const String releaseManifestFallbackUrl = String.fromEnvironment(
    'SANAD_RELEASE_MANIFEST_FALLBACK_URL',
    defaultValue: 'https://updates.sanad.eaststarai.com/release-manifest.json',
  );
  static const String releaseArtifactMirrorUrl = String.fromEnvironment(
    'SANAD_RELEASE_ARTIFACT_MIRROR_URL',
  );
  static const bool enableCloudGateway = bool.fromEnvironment(
    'ENABLE_CLOUD_GATEWAY',
    defaultValue: true,
  );

  /// The VAPID public key a browser push subscription is bound to.
  ///
  /// Public by design: it only proves that a subscription was created for this
  /// application. The private key stays on the hosted relay and never enters a
  /// Client build. An empty value means this build does not offer web push, and
  /// Settings states that instead of offering a permission that cannot work.
  static const String webPushVapidPublicKey = String.fromEnvironment(
    'SANAD_WEB_PUSH_VAPID_PUBLIC_KEY',
  );

  static const String sanadHome = String.fromEnvironment('SANAD_HOME');
  static const String sanadServiceInstance = String.fromEnvironment(
    'SANAD_SERVICE_INSTANCE',
  );
  static const String sharedPreferencesPrefix = String.fromEnvironment(
    'SANAD_SHARED_PREFERENCES_PREFIX',
  );
  static const String sanadDevWorktreeName = String.fromEnvironment(
    'SANAD_DEV_WORKTREE_NAME',
  );
  static const String sanadDevWorktreeBranch = String.fromEnvironment(
    'SANAD_DEV_WORKTREE_BRANCH',
  );

  /// Upper bound, in mebibytes, of the process-wide in-memory conversation
  /// media byte cache shared by thumbnails, galleries, the lightbox, and
  /// image download. Keys always carry the transport and device identity.
  static const int conversationMediaCacheMegabytes = int.fromEnvironment(
    'SANAD_CONVERSATION_MEDIA_CACHE_MB',
    defaultValue: 64,
  );
}
