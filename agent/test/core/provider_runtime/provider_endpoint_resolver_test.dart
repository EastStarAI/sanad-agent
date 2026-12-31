import 'package:sanad_agent/core/provider_runtime/provider_endpoint_resolver.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:test/test.dart';

void main() {
  group('ProviderEndpointResolver userinfo', () {
    test(
      'a stored userinfo address still parses and resolves endpoints',
      () {
        final uri = ProviderEndpointResolver.parseHttpBaseUrl(
          'https://user:s3cret-fixture@api.example.com/v1',
        );
        expect(uri.host, 'api.example.com');
        expect(
          ProviderEndpointResolver.resolveModelsEndpoint(
            'https://user:s3cret-fixture@api.example.com/v1',
            ProviderProtocol.openaiCompatible,
          ).host,
          'api.example.com',
        );
        expect(
          ProviderEndpointResolver.resolveChatEndpoint(
            'https://user@api.example.com/v1',
            ProviderProtocol.anthropicCompatible,
          ).host,
          'api.example.com',
        );
      },
    );

    test('assertWritableBaseUrl refuses userinfo without echoing it', () {
      for (final address in [
        'https://user:s3cret-fixture@api.example.com/v1',
        'https://user@api.example.com/v1',
      ]) {
        expect(
          () => ProviderEndpointResolver.assertWritableBaseUrl(address),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              isNot(contains('s3cret-fixture')),
            ),
          ),
        );
      }
      expect(
        () => ProviderEndpointResolver.assertWritableBaseUrl(
          'https://api.example.com/v1',
        ),
        returnsNormally,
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
