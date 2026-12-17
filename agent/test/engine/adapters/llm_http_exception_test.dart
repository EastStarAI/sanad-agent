import 'dart:io';

import 'package:sanad_agent/engine/adapters/llm_http_exception.dart';
import 'package:test/test.dart';

void main() {
  group('LlmHttpException.resolveRetryAfter', () {
    final now = DateTime.utc(2026, 7, 10, 12, 0, 0);

    Duration? resolve({
      Map<String, String> headers = const {},
      String body = '',
    }) {
      return LlmHttpException.resolveRetryAfter(
        headers: headers,
        body: body,
        now: now,
      );
    }

    test('prefers retry-after-ms over Retry-After', () {
      final delay = resolve(
        headers: const {'retry-after-ms': '1500', 'Retry-After': '30'},
      );
      expect(delay, equals(const Duration(milliseconds: 1500)));
    });

    test('parses Retry-After seconds', () {
      final delay = resolve(headers: const {'Retry-After': '12'});
      expect(delay, equals(const Duration(seconds: 12)));
    });

    test('parses Retry-After HTTP-date', () {
      final delay = resolve(
        headers: const {'Retry-After': 'Fri, 10 Jul 2026 12:00:45 GMT'},
      );
      expect(delay, equals(const Duration(seconds: 45)));
    });

    test('parses OpenAI reset only when matching remaining is zero', () {
      final delay = resolve(
        headers: const {
          'X-RateLimit-Remaining-Requests': '0',
          'X-RateLimit-Reset-Requests': '17s',
        },
      );
      expect(delay, equals(const Duration(seconds: 17)));
    });

    test('parses Anthropic reset only when matching remaining is zero', () {
      final delay = resolve(
        headers: const {
          'Anthropic-RateLimit-Requests-Remaining': '0',
          'Anthropic-RateLimit-Requests-Reset': '2026-07-10T12:03:00Z',
        },
      );
      expect(delay, equals(const Duration(minutes: 3)));
    });

    test(
      'uses the farthest exhausted dimension when multiple resets apply',
      () {
        final delay = resolve(
          headers: const {
            'x-ratelimit-remaining-requests': '0',
            'x-ratelimit-reset-requests': '15s',
            'x-ratelimit-remaining-tokens': '0',
            'x-ratelimit-reset-tokens': '30s',
          },
        );
        expect(delay, equals(const Duration(seconds: 30)));
      },
    );

    test('ignores reset when remaining is above zero', () {
      final delay = resolve(
        headers: const {
          'x-ratelimit-remaining-requests': '1',
          'x-ratelimit-reset-requests': '15s',
        },
      );
      expect(delay, isNull);
    });

    test('parses explicit reset timestamp from body', () {
      final delay = resolve(
        body:
            'Usage limit reached for 5 hour. Your limit will reset at 2026-07-10 17:21:28',
      );
      expect(delay, equals(const Duration(hours: 5, minutes: 21, seconds: 28)));
    });

    test('treats body timestamps without timezone as UTC', () {
      final delay = resolve(
        body: 'Your limit will reset at 2026-07-10 12:05:00',
      );
      expect(delay, equals(const Duration(minutes: 5)));
    });

    test('supports absolute epoch reset headers', () {
      final delay = resolve(
        headers: const {
          'x-ratelimit-remaining-requests': '0',
          'x-ratelimit-reset-requests': '1783684830000',
        },
      );
      expect(delay, equals(const Duration(seconds: 30)));
    });

    test('ignores malformed, negative, expired, and unknown-unit hints', () {
      expect(resolve(headers: const {'retry-after-ms': '-1'}), isNull);
      expect(resolve(headers: const {'Retry-After': '-1'}), isNull);
      expect(
        resolve(
          headers: const {'Retry-After': 'Fri, 10 Jul 2026 11:59:00 GMT'},
        ),
        isNull,
      );
      expect(
        resolve(
          headers: const {
            'x-ratelimit-remaining-requests': '0',
            'x-ratelimit-reset-requests': '4d',
          },
        ),
        isNull,
      );
      expect(
        resolve(
          headers: const {
            'anthropic-ratelimit-requests-remaining': '0',
            'anthropic-ratelimit-requests-reset': 'NaN',
          },
        ),
        isNull,
      );
    });

    test('rejects invalid calendar timestamps instead of normalizing them', () {
      expect(
        resolve(body: 'Your limit will reset at 2026-13-01 00:00:00'),
        isNull,
      );
      expect(
        resolve(body: 'Your limit will reset at 2026-02-30 00:00:00'),
        isNull,
      );
      expect(
        resolve(body: 'Your limit will reset at 2026-07-10 25:00:00'),
        isNull,
      );
      expect(
        resolve(
          headers: const {
            'x-ratelimit-remaining-requests': '0',
            'x-ratelimit-reset-requests': '2026-13-01T00:00:00Z',
          },
        ),
        isNull,
      );
    });

    test('uses a single injected now even at the reset boundary', () {
      final boundaryNow = DateTime.utc(2026, 7, 10, 12, 0, 0);
      final delay = LlmHttpException.resolveRetryAfter(
        headers: const {'Retry-After': 'Fri, 10 Jul 2026 12:00:00 GMT'},
        body: '',
        now: boundaryNow,
      );
      expect(delay, isNull);

      final oneMillisecondBefore = boundaryNow.subtract(
        const Duration(milliseconds: 1),
      );
      final almostExpired = LlmHttpException.resolveRetryAfter(
        headers: const {'Retry-After': 'Fri, 10 Jul 2026 12:00:00 GMT'},
        body: '',
        now: oneMillisecondBefore,
      );
      expect(almostExpired, equals(const Duration(milliseconds: 1)));
    });
  });

  group('LlmHttpException usage-window reset', () {
    // The verbatim ChatGPT/Codex envelope from Issue #442. The fixture clock is
    // the instant that makes `resets_at` and `resets_in_seconds` agree.
    const payload =
        '{"error":{"type":"usage_limit_reached","message":"The usage limit '
        'has been reached","plan_type":"plus","resets_at":1794611691,'
        '"eligible_promo":null,"limit_window_minutes":300,'
        '"resets_in_seconds":6593}}';
    final now = DateTime.fromMillisecondsSinceEpoch(
      (1794611691 - 6593) * 1000,
      isUtc: true,
    );

    Duration? resolve(
      String body, {
      Map<String, String> headers = const {},
      DateTime? at,
    }) {
      return LlmHttpException.resolveRetryAfter(
        headers: headers,
        body: body,
        now: at ?? now,
      );
    }

    test('reads the validated usage-window reset from the error envelope', () {
      expect(resolve(payload), equals(const Duration(seconds: 6593)));
      expect(
        LlmHttpException.resolveUsageWindowReset(
          headers: const {},
          body: payload,
          now: now,
        ),
        equals(const Duration(seconds: 6593)),
      );
    });

    test('a shorter or zero throttle header never overrides the window', () {
      expect(
        resolve(payload, headers: const {'retry-after': '0'}),
        equals(const Duration(seconds: 6593)),
      );
      expect(
        resolve(payload, headers: const {'Retry-After': '12'}),
        equals(const Duration(seconds: 6593)),
      );
      expect(
        resolve(
          payload,
          headers: const {'x-ratelimit-remaining-requests': '0'},
        ),
        equals(const Duration(seconds: 6593)),
      );
    });

    test('a separately valid later constraint wins over the window', () {
      expect(
        resolve(payload, headers: const {'retry-after': '9000'}),
        equals(const Duration(seconds: 9000)),
      );
    });

    test('the absolute reset wins over a conflicting relative value', () {
      final absolute = now.add(const Duration(seconds: 7000));
      final body =
          '{"error":{"type":"usage_limit_reached",'
          '"resets_at":${absolute.millisecondsSinceEpoch ~/ 1000},'
          '"resets_in_seconds":100}}';
      expect(resolve(body), equals(const Duration(seconds: 7000)));
    });

    test('a rejected absolute falls back to the relative value', () {
      final expired =
          '{"error":{"type":"usage_limit_reached",'
          '"resets_at":${now.subtract(const Duration(seconds: 100)).millisecondsSinceEpoch ~/ 1000},'
          '"resets_in_seconds":6593}}';
      expect(resolve(expired), equals(const Duration(seconds: 6593)));

      final malformed =
          '{"error":{"type":"usage_limit_reached",'
          '"resets_at":"soon","resets_in_seconds":6593}}';
      expect(resolve(malformed), equals(const Duration(seconds: 6593)));
    });

    test('no magnitude guessing and no out-of-bound reset is trusted', () {
      // A millisecond epoch is not an epoch-seconds reset: it is out of bound.
      final millis =
          '{"error":{"type":"usage_limit_reached",'
          '"resets_at":${now.millisecondsSinceEpoch + 6593 * 1000}}}';
      expect(resolve(millis), isNull);

      final overBound =
          '{"error":{"type":"usage_limit_reached",'
          '"resets_at":${now.add(const Duration(days: 8)).millisecondsSinceEpoch ~/ 1000}}}';
      expect(resolve(overBound), isNull);

      final overBoundRelative =
          '{"error":{"type":"usage_limit_reached",'
          '"resets_in_seconds":${Duration(days: 8).inSeconds}}}';
      expect(resolve(overBoundRelative), isNull);

      for (final value in ['0', '-5', '0.0', '"NaN"', '"Infinity"']) {
        final body =
            '{"error":{"type":"usage_limit_reached",'
            '"resets_in_seconds":$value}}';
        expect(resolve(body), isNull, reason: 'resets_in_seconds=$value');
        final absolute =
            '{"error":{"type":"usage_limit_reached","resets_at":$value}}';
        expect(resolve(absolute), isNull, reason: 'resets_at=$value');
      }
    });

    test('rejects a finite overflow and a sub-resolution value without throwing', () {
      final overflowRelative =
          '{"error":{"type":"usage_limit_reached",'
          '"resets_in_seconds":1e308}}';
      expect(resolve(overflowRelative), isNull);

      final overflowAbsolute =
          '{"error":{"type":"usage_limit_reached","resets_at":1e308}}';
      expect(resolve(overflowAbsolute), isNull);

      // A positive value that rounds to zero is not a valid deadline.
      final subResolution =
          '{"error":{"type":"usage_limit_reached",'
          '"resets_in_seconds":1e-9}}';
      expect(resolve(subResolution), isNull);
    });

    test('compares every independently valid header constraint for the envelope', () {
      // A zero retry-after-ms must not hide a later, separately valid
      // Retry-After that is longer than the usage-window reset.
      expect(
        resolve(
          payload,
          headers: const {'retry-after-ms': '0', 'Retry-After': '9000'},
        ),
        equals(const Duration(seconds: 9000)),
      );
      // A shorter later header never shortens the window itself.
      expect(
        resolve(
          payload,
          headers: const {'retry-after-ms': '0', 'Retry-After': '12'},
        ),
        equals(const Duration(seconds: 6593)),
      );
      // A provider reset header is an independent valid constraint too.
      expect(
        resolve(
          payload,
          headers: const {
            'x-ratelimit-remaining-requests': '0',
            'x-ratelimit-reset-requests': '7000s',
          },
        ),
        equals(const Duration(seconds: 7000)),
      );
    });

    test('a non-429 response never trusts the usage-window envelope reset', () {
      final exception = LlmHttpException(
        statusCode: 503,
        body: payload,
        headers: const {},
        operation: 'codex.responses',
      );
      expect(exception.usageWindowReset, isNull);
      expect(exception.retryAfter, isNull);
    });

    test('translates a provider-clock reset through the response Date', () {
      final providerNow = now.add(const Duration(hours: 1));
      final resetsAt = providerNow.add(const Duration(seconds: 6593));
      final body =
          '{"error":{"type":"usage_limit_reached",'
          '"resets_at":${resetsAt.millisecondsSinceEpoch ~/ 1000}}}';
      final date = HttpDate.format(providerNow).toString();
      expect(date, contains('GMT'));
      expect(
        resolve(body, headers: {'date': date}),
        equals(const Duration(seconds: 6593)),
      );
    });

    test('non-usage bodies and existing sources stay byte-identical', () {
      expect(resolve('Too Many Requests'), isNull);
      expect(resolve('Too Many Requests', headers: const {'retry-after': '7'}),
          equals(const Duration(seconds: 7)));
      // A different structured error never opts into the usage-window path.
      final other =
          '{"error":{"type":"rate_limit_exceeded","resets_in_seconds":6593}}';
      expect(resolve(other), isNull);
      expect(
        LlmHttpException.resolveUsageWindowReset(
          headers: const {},
          body: other,
          now: now,
        ),
        isNull,
      );
    });
  });
}
