import 'package:sanad_agent/core/provider_runtime/provider_endpoint_resolver.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:test/test.dart';

void main() {
  group('ProviderEndpointResolver userinfo', () {
    test('rejects user:password@ before any endpoint is built', () {
      expect(
        () => ProviderEndpointResolver.parseHttpBaseUrl(
          'https://user:s3cret-fixture@api.example.com/v1',
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            isNot(contains('s3cret-fixture')),
          ),
        ),
      );
      expect(
        () => ProviderEndpointResolver.resolveModelsEndpoint(
          'https://user:s3cret-fixture@api.example.com/v1',
          ProviderProtocol.openaiCompatible,
        ),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => ProviderEndpointResolver.resolveChatEndpoint(
          'https://user@api.example.com/v1',
          ProviderProtocol.anthropicCompatible,
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('accepts ordinary http/https bases unchanged', () {
      expect(
        ProviderEndpointResolver.parseHttpBaseUrl(
          'https://api.example.com/v1',
        ).toString(),
        'https://api.example.com/v1',
      );
      expect(
        ProviderEndpointResolver.parseHttpBaseUrl(
          'http://localhost:11434',
        ).toString(),
        'http://localhost:11434',
      );
    });
  });
}
