import 'package:test/test.dart';
import 'package:sanad_agent/core/secrets_redactor.dart';

void main() {
  const redactor = SecretsRedactor();

  group('SecretsRedactor.redact — key prefixes', () {
    test('redacts OpenAI sk- keys', () {
      const input = 'Request failed: invalid key sk-proj-AbCdEf1234567890';
      final out = redactor.redact(input);
      expect(out.contains('sk-proj-AbCdEf1234567890'), isFalse);
      expect(out, contains('sk-***'));
    });

    test('redacts NVIDIA nvapi- keys', () {
      const input = 'nvapi-1234567890abcdefghijklmnopqrstuvwxyz';
      final out = redactor.redact(input);
      expect(
        out.contains('nvapi-1234567890abcdefghijklmnopqrstuvwxyz'),
        isFalse,
      );
      expect(out, contains('nvapi-***'));
    });

    test('redacts GitHub tokens', () {
      final out = redactor.redact(
        'token ghp_AbCdEf123456789012345678901234567890 rejected',
      );
      expect(out.contains('ghp_AbCdEf123456789012345678901234567890'), isFalse);
      expect(out, contains('ghp_***'));
    });

    test('preserves short non-secret text', () {
      expect(redactor.redact('hello world'), equals('hello world'));
    });

    test('empty string is unchanged', () {
      expect(redactor.redact(''), isEmpty);
    });
  });

  group('SecretsRedactor.redact — Authorization headers', () {
    test('redacts Bearer tokens', () {
      const input =
          'Authorization: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.payload.sig';
      final out = redactor.redact(input);
      expect(out.contains('eyJhbGci'), isFalse);
      expect(out, contains('***'));
    });

    test('redacts x-api-key header', () {
      const input = 'x-api-key: my-super-secret-key-value-here1234';
      final out = redactor.redact(input);
      expect(out.contains('my-super-secret-key-value-here1234'), isFalse);
      expect(out, contains('x-api-key: ***'));
    });

    test('redacts Authorization header value', () {
      const input = 'Authorization: some-opaque-token-1234567890';
      final out = redactor.redact(input);
      expect(out.contains('some-opaque-token-1234567890'), isFalse);
    });
  });

  group('SecretsRedactor.redact — assignments', () {
    test('redacts api_key=value', () {
      const input = 'api_key=ABCDEFGHIJKLMNOP123456';
      final out = redactor.redact(input);
      expect(out.contains('ABCDEFGHIJKLMNOP123456'), isFalse);
      expect(out, contains('api_key: ***'));
    });

    test('redacts "token":"value" JSON field', () {
      const input = '{"token": "abc123def456ghi789", "ok": true}';
      final out = redactor.redact(input);
      expect(out.contains('abc123def456ghi789'), isFalse);
      expect(out, contains('"token": "***"'));
    });

    test('redacts "api_key":"value" JSON field', () {
      const input = '{"api_key":"sk-secretvalue1234", "model":"gpt-4o"}';
      final out = redactor.redact(input);
      expect(out.contains('sk-secretvalue1234'), isFalse);
    });
  });

  group('SecretsRedactor.redact — self-identifying cloud credentials', () {
    test('redacts an AWS access key id', () {
      const input = 'aws s3 sync failed with AKIAIOSFODNN7EXAMPLE';
      final out = redactor.redact(input);
      expect(out.contains('AKIAIOSFODNN7EXAMPLE'), isFalse);
      expect(out, contains('AKIA***'));
      expect(out, contains('s3 sync failed'));
    });

    test('redacts an STS temporary access key id', () {
      const input = 'ASIAY34FZKBOKMUTVV7A';
      final out = redactor.redact(input);
      expect(out.contains('ASIAY34FZKBOKMUTVV7A'), isFalse);
      expect(out, contains('ASIA***'));
    });

    test('redacts GitHub and GitLab tokens', () {
      const github = 'push rejected: ghp_16C7e42F292c6912E7710c838347Ae178B4a';
      const fineGrained =
          'github_pat_11ABCDEFG0123456789_abcdefghijklmnopqrstuvwxyz';
      const gitlab = 'glpat-ABCDEFGHIJKLMNOPQRST';

      for (final input in [github, fineGrained, gitlab]) {
        final out = redactor.redact(input);
        expect(
          out.contains(input.split(': ').last),
          isFalse,
          reason: 'the token body must not survive: $input',
        );
        expect(out, contains('***'));
      }

      expect(redactor.redact(github), contains('ghp_***'));
      expect(redactor.redact(gitlab), contains('glpat-***'));
    });

    test('keeps ordinary prose that merely looks key-like', () {
      const input = 'The AKIA preview in the docs is a placeholder, not a key.';
      expect(redactor.redact(input), input);
    });
  });

  group('SecretsRedactor.redact — flag-separated credentials', () {
    test('redacts a short --password=value', () {
      const input = 'Running: mysql --user=root --password=hunt4 -e "select 1"';
      final out = redactor.redact(input);
      expect(out.contains('hunt4'), isFalse);
      expect(out, contains('mysql'));
      expect(out, contains('--user=root'));
    });

    test('redacts a space-separated --token value', () {
      const input = 'curl --token abc123 https://api.example.test/v1';
      final out = redactor.redact(input);
      expect(out.contains('abc123'), isFalse);
      expect(out, contains('curl'));
      expect(out, contains('https://api.example.test/v1'));
    });

    test('redacts a space-separated --api-key value', () {
      const input = 'tool --api-key sk-live-9f8e7d6c5b';
      final out = redactor.redact(input);
      expect(out.contains('sk-live-9f8e7d6c5b'), isFalse);
    });

    test('keeps a named flag without a value', () {
      const input = 'Pass --force to overwrite, and read the token docs first.';
      expect(redactor.redact(input), input);
    });
  });

  group('SecretsRedactor.redact — preserves provider context', () {
    test('keeps model names and status text', () {
      const input =
          'Unknown Model, please check the model code. model=gpt-4o status=404';
      final out = redactor.redact(input);
      expect(out, contains('Unknown Model'));
      expect(out, contains('gpt-4o'));
      expect(out, contains('404'));
    });

    test('scrubs a key embedded inside a provider error body', () {
      const input =
          '401 Unauthorized. Provided key sk-live-AbCdEfGhIjKlMnOpQrStUv was rejected.';
      final out = redactor.redact(input);
      expect(out.contains('sk-live-AbCdEfGhIjKlMnOpQrStUv'), isFalse);
      expect(out, contains('401'));
      expect(out, contains('Unauthorized'));
    });
  });

  group('SecretsRedactor.redact — URL credentials and account ids', () {
    test('redacts credentials embedded in a URL', () {
      const input =
          'request failed for https://user:pass@host.example/v1/chat: 502';
      final out = redactor.redact(input);
      expect(out, isNot(contains('user:pass')));
      expect(out, contains('host.example'));
      expect(out, contains('502'));
    });

    test('redacts a provider account id', () {
      const input = 'billing failure for acct_123456789012345 on upstream';
      final out = redactor.redact(input);
      expect(out, isNot(contains('acct_123456789012345')));
      expect(out, contains('acct-***'));
      expect(out, contains('upstream'));
    });
  });

  group('SecretsRedactor.redact — overlapping rules', () {
    test('each union renders once with the leftmost label', () {
      // Every sample of both parents' tests, plus the critic's overlaps, with
      // the exact output: detect on the original text, union intersecting
      // spans, render once. A leftover suffix or a nested label fails here.
      final cases = <(String, String)>[
        (
          'Request failed: invalid key sk-proj-AbCdEf1234567890',
          'Request failed: invalid key sk-***',
        ),
        ('nvapi-1234567890abcdefghijklmnopqrstuvwxyz', 'nvapi-***'),
        (
          'token ghp_AbCdEf123456789012345678901234567890 rejected',
          'token ghp_*** rejected',
        ),
        (
          'Authorization: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.payload.sig',
          'Authorization: ***',
        ),
        ('x-api-key: my-super-secret-key-value-here1234', 'x-api-key: ***'),
        ('Authorization: some-opaque-token-1234567890', 'Authorization: ***'),
        ('api_key=ABCDEFGHIJKLMNOP123456', 'api_key: ***'),
        (
          '{"token": "abc123def456ghi789", "ok": true}',
          '{"token": "***", "ok": true}',
        ),
        (
          '{"api_key":"sk-secretvalue1234", "model":"gpt-4o"}',
          '{"api_key": "***", "model":"gpt-4o"}',
        ),
        (
          'aws s3 sync failed with AKIAIOSFODNN7EXAMPLE',
          'aws s3 sync failed with AKIA***',
        ),
        ('ASIAY34FZKBOKMUTVV7A', 'ASIA***'),
        (
          'push rejected: ghp_16C7e42F292c6912E7710c838347Ae178B4a',
          'push rejected: ghp_***',
        ),
        (
          'github_pat_11ABCDEFG0123456789_abcdefghijklmnopqrstuvwxyz',
          'github_pat_***',
        ),
        ('glpat-ABCDEFGHIJKLMNOPQRST', 'glpat-***'),
        (
          'Running: mysql --user=root --password=hunt4 -e "select 1"',
          'Running: mysql --user=root --password *** -e "select 1"',
        ),
        (
          'curl --token abc123 https://api.example.test/v1',
          'curl --token *** https://api.example.test/v1',
        ),
        ('tool --api-key sk-live-9f8e7d6c5b', 'tool --api-key ***'),
        (
          '401 Unauthorized. Provided key sk-live-AbCdEfGhIjKlMnOpQrStUv was '
              'rejected.',
          '401 Unauthorized. Provided key sk-*** was rejected.',
        ),
        (
          'request failed for https://user:pass@host.example/v1/chat: 502',
          'request failed for https://***:***@host.example/v1/chat: 502',
        ),
        (
          'billing failure for acct_123456789012345 on upstream',
          'billing failure for acct-*** on upstream',
        ),
        ('Bearer abc.def.ghi', 'Bearer ***'),
        // The critic's overlaps: a prefix rule used to mask first and leave the
        // rest of the value outside the wider rule, and a flag next to an
        // assignment in either order.
        (
          'pre x-api-key: ghp_abc123def456.extra post',
          'pre x-api-key: *** post',
        ),
        (
          'pre x-api-key: AKIAABCDEFGHIJKLMNOP.extra post',
          'pre x-api-key: *** post',
        ),
        ('pre --token api_key = hunt4 post', 'pre --token *** post'),
        ('pre --token=abcd!tail post', 'pre --token *** post'),
        // `-token` ends a bare key, not a flag: the left boundary is the
        // original one, so the next word is not taken as a value.
        ('pre sk-abcdefghijkl-token ordinary text', 'pre sk-*** ordinary text'),
        // A flag inside a quoted JSON value must not eat the closing quote,
        // comma, or brace.
        ('{"token":"--token=abcd","ok":true}', '{"token": "***","ok":true}'),
        // Review r3: a comma inside a quoted value stays one JSON field, and a
        // value that opens with a quote is masked whole.
        (
          '{"token":"--token=abcd,tail","ok":true}',
          '{"token": "***","ok":true}',
        ),
        ('--token="sample"', '--token ***'),
        // Review r3: a rule restarts inside its own hit.
        ('pre x-api-key: x-api-key: sample post', 'pre x-api-key: *** post'),
        ('token=token= sample', 'token: ***'),
        // Final scope: an empty flag before a next JSON member keeps the
        // boundary - the quote opens that member, not a quoted operand.
        ('{"token":"--token=","ok":true}', '{"token": "***","ok":true}'),
        (
          '{"message":"--token=","ok":true}',
          '{"message":"--token=","ok":true}',
        ),
      ];
      for (final (input, expected) in cases) {
        expect(redactor.redact(input), expected, reason: input);
      }
    });
  });

  group('SecretsRedactor.redact — linear time', () {
    test('near-miss and dense overlap inputs scale linearly', () {
      // A near miss: long runs that start a rule but never complete it.
      String nearMiss(int size) =>
          '${'A' * size} sk- ghp_${'A' * 11} --token ${'A' * size} tail';

      // Dense overlap: every segment makes a header, a GitHub prefix, and a
      // flag cross each other.
      String dense(int repeats) => [
        for (var i = 0; i < repeats; i++)
          'x-api-key: ghp_abcd1234efgh.$i --token sk-abcdefghijkl ',
      ].join();

      Duration time(String input) {
        final watch = Stopwatch()..start();
        redactor.redact(input);
        return watch.elapsed;
      }

      // Warm up the regex engine on both shapes.
      time(nearMiss(1000));
      time(dense(100));

      // The large inputs are about 50,000 characters, the cap on one command's
      // output, so the guard covers the size real text reaches.
      final smallMiss = time(nearMiss(6250));
      final largeMiss = time(nearMiss(25000));
      final smallDense = time(dense(250));
      final largeDense = time(dense(1000));

      // Four times the input must not cost quadratically more; the slack
      // absorbs timer noise on a shared machine.
      void expectLinear(Duration small, Duration large) {
        expect(
          large.inMicroseconds,
          lessThan(small.inMicroseconds * 12 + 100000),
        );
      }

      expectLinear(smallMiss, largeMiss);
      expectLinear(smallDense, largeDense);

      // Trailing context is copied verbatim, and no-hit input is returned as
      // the same string.
      expect(redactor.redact(nearMiss(2000)), endsWith(' tail'));
      expect(
        redactor.redact('plain text with no secret'),
        'plain text with no secret',
      );
      expect(redactor.redact(dense(2)), endsWith('--token *** '));
    });
  });

  group('SecretsRedactor.redactValue — structured payloads', () {
    test('redacts nested maps and lists without changing structure', () {
      final out =
          redactor.redactValue({
                'message': 'Bearer abc.def.ghi',
                'headers': {'x-api-key': 'super-secret-value-123456'},
                'items': [
                  {'token': 'abc123def456ghi789'},
                  'api_key=ABCDEFGHIJKLMNOP123456',
                ],
                'ok': true,
              })
              as Map<String, dynamic>;

      expect(out['message'], equals('Bearer ***'));
      expect(out['headers']['x-api-key'], equals('***'));
      expect(out['items'][0]['token'], equals('***'));
      expect(out['items'][1], equals('api_key: ***'));
      expect(out['ok'], isTrue);
    });

    test('redacts a nested secrets map without echoing values', () {
      final out =
          redactor.redactValue({
                'command': 'save_mcp_server',
                'payload': {
                  'config': {'name': 'docs', 'url': 'https://example.test/mcp'},
                  'secrets': {'bearer_token': 'super-secret-value'},
                },
              })
              as Map<String, dynamic>;

      expect(out['payload']['secrets'], equals('***'));
      expect(out.toString(), isNot(contains('super-secret-value')));
      expect(out['payload']['config']['name'], 'docs');
    });

    test('hides credential-family field names but keeps token counters', () {
      final out = redactor.redactMap({
        'client_secret': 'cw-secret-value',
        'db_password': 'pw-secret-value',
        'user_token': 'tok-secret-value',
        'nested': {'app_secret': 'nested-secret-value'},
        'max_tokens': 42,
        'input_tokens': 7,
        'token_count': 3,
      });
      expect(out['client_secret'], '***');
      expect(out['db_password'], '***');
      expect(out['user_token'], '***');
      expect((out['nested'] as Map)['app_secret'], '***');
      expect(out.toString(), isNot(contains('cw-secret-value')));
      expect(out.toString(), isNot(contains('pw-secret-value')));
      expect(out.toString(), isNot(contains('tok-secret-value')));
      expect(out.toString(), isNot(contains('nested-secret-value')));
      expect(out['max_tokens'], 42);
      expect(out['input_tokens'], 7);
      expect(out['token_count'], 3);
    });

    test('keeps pagination token fields visible while hiding credentials', () {
      final out = redactor.redactMap({
        'page_token': 'page-value',
        'next_page_token': 'next-value',
        'continuation_token': 'cont-value',
        'sync_token': 'sync-value',
        'client_secret': 'cw-secret-value',
        'user_token': 'tok-secret-value',
      });
      expect(out['page_token'], 'page-value');
      expect(out['next_page_token'], 'next-value');
      expect(out['continuation_token'], 'cont-value');
      expect(out['sync_token'], 'sync-value');
      expect(out['client_secret'], '***');
      expect(out['user_token'], '***');
    });

    test('redactForLog never interpolates nested secret values', () {
      const canary = 'g6-canary-bearer-9f3a7c2e1b88';
      final logged = redactor.redactForLog({
        'command': 'save_mcp_server',
        'payload': {
          'secrets': {'bearer_token': canary},
          'config': {'name': 'docs'},
        },
      });
      expect(logged, isNot(contains(canary)));
      expect(logged, contains('***'));
      expect(logged, contains('docs'));
    });
  });
}
