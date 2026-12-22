import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_oauth_service.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_secret_store.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:test/test.dart';

/// Task 546 — the credential a connector stores at sign-in is the one the
/// daemon renews with, and the renewed pair replaces what it stored.
///
/// Asking the authorization server for an offline grant is only worth anything
/// if the refresh token that comes back is kept and then used, so this covers
/// the storage bridge the runtime manager composes: resolve the stored token,
/// refresh with it, write back what the provider returned, and serve the
/// renewed access token on the next connection.
void main() {
  late Directory tempDir;
  late McpSecretStore secrets;
  late SanadSettingsStore settings;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mcp-refresh');
    secrets = McpSecretStore(homeDirectoryPath: tempDir.path);
    settings = SanadSettingsStore(homeDirectoryPath: tempDir.path);
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  test(
    'refresh uses the stored refresh token and stores the rotated one',
    () async {
      // What a completed authorization leaves behind: an access token, a
      // refresh token, and the non-secret metadata beside them.
      final stored = McpServerConfig(
        name: 'googledrive',
        serverUrl: 'https://drivemcp.googleapis.com/mcp/v1',
        authType: McpAuthType.oauth,
        oauthClientId: 'client-1.apps.googleusercontent.com',
        // A saved, user-typed token URL keeps working over plain HTTP
        // (decision card 258).
        oauthTokenUrl: 'http://oauth2.googleapis.com/token',
        oauthAccessTokenRef: await secrets.put('first-access'),
        oauthRefreshTokenRef: await secrets.put('stored-refresh'),
        tokenExpiry: DateTime.now().subtract(const Duration(minutes: 1)),
      );

      late Map<String, String> body;
      final service = McpOAuthService(
        client: MockClient((request) async {
          body = Uri.splitQueryString(request.body);
          return http.Response(
            jsonEncode({
              'access_token': 'second-access',
              'refresh_token': 'rotated-refresh',
              'expires_in': 3600,
            }),
            200,
          );
        }),
      );
      addTearDown(service.dispose);

      // The three steps the runtime manager takes once the recorded expiry has
      // passed, in the same order and against the same owners.
      final refreshToken = settings.resolveOAuthRefreshToken(stored);
      expect(refreshToken, 'stored-refresh');
      final grant = await service.refresh(
        config: stored,
        refreshToken: refreshToken!,
      );
      final renewed = await settings.applySecretMutations(
        stored,
        {
          'oauth': {
            'access_token': grant.accessToken,
            if (grant.refreshToken != null) 'refresh_token': grant.refreshToken!,
          },
        },
        // Rotation keeps the references it has, exactly as the runtime manager
        // does; no cleanup runs on this path.
        reuseRefs: true,
      );

      expect(body['grant_type'], 'refresh_token');
      expect(body['refresh_token'], 'stored-refresh');
      expect(body['client_id'], 'client-1.apps.googleusercontent.com');
      expect(renewed.oauthAccessTokenRef, stored.oauthAccessTokenRef);
      // The renewed pair is what the next connection presents.
      expect(
        settings.resolveHeaders(renewed)['Authorization'],
        'Bearer second-access',
      );
      expect(settings.resolveOAuthRefreshToken(renewed), 'rotated-refresh');
    },
  );
}
