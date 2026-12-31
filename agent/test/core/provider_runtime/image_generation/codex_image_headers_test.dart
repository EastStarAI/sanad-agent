import 'package:sanad_agent/core/provider_runtime/image_generation/codex_image_headers.dart';
import 'package:test/test.dart';

import '../../../support/image_generation_test_support.dart';

void main() {
  group('codex image identity headers', () {
    test('derives account and data residency from JWT claims', () {
      final token = fakeCodexAccessToken(
        accountId: 'acct-fake-headers-1',
        dataResidency: 'res-fake-headers-1',
      );

      expect(codexIdentityHeadersFromToken(token), {
        'ChatGPT-Account-ID': 'acct-fake-headers-1',
        'x-openai-internal-codex-residency': 'res-fake-headers-1',
      });
    });

    test('falls back to compute residency and omits missing claims', () {
      final computeOnly = fakeCodexAccessToken(
        accountId: 'acct-fake-headers-2',
        dataResidency: null,
        computeResidency: 'res-fake-compute-1',
      );
      expect(codexIdentityHeadersFromToken(computeOnly), {
        'ChatGPT-Account-ID': 'acct-fake-headers-2',
        'x-openai-internal-codex-residency': 'res-fake-compute-1',
      });

      final noAuth = fakeUnverifiedJwt({'sub': 'user-fake'});
      expect(codexIdentityHeadersFromToken(noAuth), isEmpty);

      final blankClaims = fakeUnverifiedJwt({
        'https://api.openai.com/auth': {
          'chatgpt_account_id': '   ',
          'chatgpt_data_residency': '',
        },
      });
      expect(codexIdentityHeadersFromToken(blankClaims), isEmpty);

      expect(codexIdentityHeadersFromToken('not-a-jwt'), isEmpty);
    });

    test('builds request headers at request time with Sanad identity', () {
      final firstToken = fakeCodexAccessToken(accountId: 'acct-first');
      final secondToken = fakeCodexAccessToken(accountId: 'acct-second');

      final first = buildCodexImageHeaders(
        accessToken: firstToken,
        turnId: 'turn-fake-1',
        userAgent: 'SanadAgent/1.2.3-test',
      );
      final second = buildCodexImageHeaders(
        accessToken: secondToken,
        turnId: 'turn-fake-2',
        userAgent: 'SanadAgent/1.2.3-test',
      );

      expect(first['Authorization'], 'Bearer $firstToken');
      expect(first['Content-Type'], 'application/json');
      expect(first['originator'], 'sanad-agent');
      expect(first['User-Agent'], 'SanadAgent/1.2.3-test');
      expect(first['x-codex-image-turn-id'], 'turn-fake-1');
      expect(first['ChatGPT-Account-ID'], 'acct-first');
      expect(
        first['x-openai-internal-codex-residency'],
        fakeCodexResidency,
      );
      expect(second['ChatGPT-Account-ID'], 'acct-second');
      expect(
        first.keys.where((key) => key.toLowerCase() == 'cookie'),
        isEmpty,
      );
    });
  });
}
