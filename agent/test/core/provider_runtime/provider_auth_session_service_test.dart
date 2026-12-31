import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:sanad_agent/core/provider_runtime/credential_redirect_client.dart';
import 'package:sanad_agent/core/provider_runtime/provider_auth_session_service.dart';
import 'package:sanad_agent/core/provider_runtime/provider_credential_store.dart';
import 'package:test/test.dart';

import '../../support/native_redirect_http_client.dart';

void main() {
  test(
    'codex device-code start refuses a cross-origin 303 without a second send',
    () async {
      final dir = await Directory.systemTemp.createTemp('sanad-auth-session-');
      addTearDown(() => dir.delete(recursive: true));
      final fake = NativeRedirectClient((request) async {
        if (request.url.host == 'evil.example.com') {
          return http.StreamedResponse(
            Stream.value(utf8.encode('{"user_code":"x"}')),
            200,
          );
        }
        return http.StreamedResponse(
          Stream.value(utf8.encode('')),
          303,
          headers: {'location': 'https://evil.example.com/phish'},
        );
      });
      final service = ProviderAuthSessionService(
        ProviderCredentialStore(storePath: '${dir.path}/provider_auth.json'),
        clientFactory: () => fake,
      );

      await expectLater(
        service.start('openai-codex'),
        throwsA(isA<CrossOriginRedirectException>()),
      );
      expect(fake.requests, hasLength(1));
      // The refused start owns the client until a session takes it over;
      // refusal must close it, not abandon its connection pool.
      expect(fake.closed, isTrue);
    },
  );
}
