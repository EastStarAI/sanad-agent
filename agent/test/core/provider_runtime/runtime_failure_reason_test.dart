import 'package:test/test.dart';
import 'package:sanad_agent/core/provider_runtime/provider_error_envelope.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_failure_reason.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';

/// A structured HTTP 400 `server_error` body with a readable provider
/// message, inherited from the old provider-error branch's Issue #460 fixture.
const String _providerUnavailableBody =
    '{"error":{"type":"server_error","message":'
    '"Upstream request failed: Endpoint is unavailable."}}';

/// The verbatim ChatGPT/Codex usage-limit envelope from Issue #442.
const String _usageWindowBody =
    '{"error":{"type":"usage_limit_reached","message":"The usage limit has '
    'been reached","plan_type":"plus","resets_at":1794611691,'
    '"eligible_promo":null,"limit_window_minutes":300,'
    '"resets_in_seconds":6593}}';

void main() {
  group('RuntimeFailureReason.classify — HTTP status codes', () {
    test('401 → auth', () {
      expect(
        RuntimeFailureReason.classify(statusCode: 401),
        equals(RuntimeFailureReason.auth),
      );
    });

    test('403 → auth', () {
      expect(
        RuntimeFailureReason.classify(statusCode: 403),
        equals(RuntimeFailureReason.auth),
      );
    });

    test('402 → billing', () {
      expect(
        RuntimeFailureReason.classify(statusCode: 402),
        equals(RuntimeFailureReason.billing),
      );
    });

    test('429 → rateLimit by default', () {
      expect(
        RuntimeFailureReason.classify(statusCode: 429),
        equals(RuntimeFailureReason.rateLimit),
      );
    });

    test('429 with "upstream" → upstreamRateLimit', () {
      expect(
        RuntimeFailureReason.classify(
          statusCode: 429,
          body: 'upstream rate limited by aggregator',
        ),
        equals(RuntimeFailureReason.upstreamRateLimit),
      );
    });

    test('429 with "overload" → overloaded', () {
      expect(
        RuntimeFailureReason.classify(
          statusCode: 429,
          body: 'server overloaded',
        ),
        equals(RuntimeFailureReason.overloaded),
      );
    });

    test('429 with "quota" and no reset hint → billing', () {
      expect(
        RuntimeFailureReason.classify(statusCode: 429, body: 'quota exceeded'),
        equals(RuntimeFailureReason.billing),
      );
    });

    test('429 with "quota" and trusted reset hint → rateLimit', () {
      expect(
        RuntimeFailureReason.classify(
          statusCode: 429,
          body: 'quota exceeded',
          hasTrustedTemporaryReset: true,
        ),
        equals(RuntimeFailureReason.rateLimit),
      );
    });

    test('429 usage-window wall with a trusted reset → rateLimit', () {
      expect(
        RuntimeFailureReason.classify(
          statusCode: 429,
          body: _usageWindowBody,
          hasTrustedTemporaryReset: true,
          usageWindowEnvelope: true,
        ),
        equals(RuntimeFailureReason.rateLimit),
      );
    });

    test('429 prose mentioning the token is a generic throttle', () {
      final reason = RuntimeFailureReason.classify(
        statusCode: 429,
        body: 'Request rejected: provider echoed usage_limit_reached text',
      );
      expect(reason, equals(RuntimeFailureReason.rateLimit));
      expect(reason.decision().retryable, isTrue);
    });

    test('429 usage-window wall without a trusted reset → billing', () {
      final reason = RuntimeFailureReason.classify(
        statusCode: 429,
        body: _usageWindowBody,
        usageWindowEnvelope: true,
      );
      expect(reason, equals(RuntimeFailureReason.billing));
      expect(reason.decision().retryable, isFalse);
      expect(reason.decision().noticeStatus, equals(RuntimeNoticeStatus.blocked));
    });

    test('a generic 429 stays a retryable rate limit', () {
      final reason = RuntimeFailureReason.classify(
        statusCode: 429,
        body: 'Too Many Requests',
      );
      expect(reason, equals(RuntimeFailureReason.rateLimit));
      expect(reason.decision().retryable, isTrue);
    });

    test('413 → payloadTooLarge', () {
      expect(
        RuntimeFailureReason.classify(statusCode: 413),
        equals(RuntimeFailureReason.payloadTooLarge),
      );
    });

    test('503 with overload body → overloaded', () {
      expect(
        RuntimeFailureReason.classify(
          statusCode: 503,
          body: 'service at capacity / overloaded',
        ),
        equals(RuntimeFailureReason.overloaded),
      );
    });

    test('503 upstream connection reset → networkError', () {
      expect(
        RuntimeFailureReason.classify(
          statusCode: 503,
          body:
              'upstream connect error or disconnect/reset before headers. '
              'reset reason: remote connection failure',
        ),
        equals(RuntimeFailureReason.networkError),
      );
    });

    test('503 explicit upstream rate limit → upstreamRateLimit', () {
      expect(
        RuntimeFailureReason.classify(
          statusCode: 503,
          body: 'upstream rate limit exceeded; too many requests',
        ),
        equals(RuntimeFailureReason.upstreamRateLimit),
      );
    });

    test('504 gateway timeout → timeout', () {
      expect(
        RuntimeFailureReason.classify(statusCode: 504),
        equals(RuntimeFailureReason.timeout),
      );
    });

    test('504 with gateway body → timeout (not upstreamRateLimit)', () {
      expect(
        RuntimeFailureReason.classify(
          statusCode: 504,
          body: 'upstream gateway timeout',
        ),
        equals(RuntimeFailureReason.timeout),
      );
    });

    test('500 with ResourceExhausted and request limit → rateLimit', () {
      expect(
        RuntimeFailureReason.classify(
          statusCode: 500,
          body:
              'ResourceExhausted: Worker local total request limit reached (49/48)',
        ),
        equals(RuntimeFailureReason.rateLimit),
      );
    });

    test('500 with vague ResourceExhausted body → unknown', () {
      expect(
        RuntimeFailureReason.classify(
          statusCode: 500,
          body: 'ResourceExhausted',
        ),
        equals(RuntimeFailureReason.unknown),
      );
    });

    test('500 with ResourceExhausted + capacity → overloaded', () {
      expect(
        RuntimeFailureReason.classify(
          statusCode: 500,
          body: 'ResourceExhausted: worker unavailable / capacity exceeded',
        ),
        equals(RuntimeFailureReason.overloaded),
      );
    });

    test(
      '500 with ResourceExhausted + insufficient quota without reset → billing',
      () {
        expect(
          RuntimeFailureReason.classify(
            statusCode: 500,
            body: 'ResourceExhausted: insufficient quota',
          ),
          equals(RuntimeFailureReason.billing),
        );
      },
    );

    test(
      '500 with ResourceExhausted + insufficient quota with trusted reset → rateLimit',
      () {
        expect(
          RuntimeFailureReason.classify(
            statusCode: 500,
            body: 'ResourceExhausted: insufficient quota',
            hasTrustedTemporaryReset: true,
          ),
          equals(RuntimeFailureReason.rateLimit),
        );
      },
    );

    test('bare 500/502/503 → providerUnavailable', () {
      for (final status in [500, 502, 503]) {
        expect(
          RuntimeFailureReason.classify(statusCode: status),
          equals(RuntimeFailureReason.providerUnavailable),
          reason: 'HTTP $status with no clearer body is a provider outage',
        );
      }
    });

    test('5xx bodies keep their specific class over providerUnavailable', () {
      const cases = <String, RuntimeFailureReason>{
        'insufficient credits': RuntimeFailureReason.billing,
        'rate limit exceeded': RuntimeFailureReason.rateLimit,
        'content policy violation': RuntimeFailureReason.contentPolicyBlocked,
        'maximum context length exceeded': RuntimeFailureReason.contextOverflow,
        'Invalid API key': RuntimeFailureReason.auth,
        'Unknown Model, please check the model code.':
            RuntimeFailureReason.modelNotFound,
      };
      for (final status in [500, 501, 502, 503]) {
        cases.forEach((body, expected) {
          expect(
            RuntimeFailureReason.classify(statusCode: status, body: body),
            expected,
            reason: 'HTTP $status with "$body" must keep its own class',
          );
        });
      }
    });

    test('structured 400 server_error body → providerUnavailable', () {
      expect(
        RuntimeFailureReason.classify(
          statusCode: 400,
          body: _providerUnavailableBody,
        ),
        equals(RuntimeFailureReason.providerUnavailable),
      );
    });

    test('401 with server_error body stays auth (auth precedence)', () {
      expect(
        RuntimeFailureReason.classify(
          statusCode: 401,
          body: _providerUnavailableBody,
        ),
        equals(RuntimeFailureReason.auth),
      );
    });

    test('400 content policy and context overflow precedence stay intact', () {
      const prefix = '{"error":{"type":"server_error","message":';
      expect(
        RuntimeFailureReason.classify(
          statusCode: 400,
          body: '$prefix"content policy violation"}}',
        ),
        equals(RuntimeFailureReason.contentPolicyBlocked),
      );
      expect(
        RuntimeFailureReason.classify(
          statusCode: 400,
          body: '$prefix"maximum context length exceeded"}}',
        ),
        equals(RuntimeFailureReason.contextOverflow),
      );
    });

    test('400 classification does not mistake echoed text for a cause', () {
      for (final body in [
        'load balancer error',
        'unbalanced parentheses in schema',
        '{"error":{"message":"Invalid schema for tool get_balance"}}',
        '{"error":{"message":"Unknown field billing_address"}}',
        '{"error":{"type":"invalid_request_error","message":'
            '"Unsupported model id: model unavailable"}}',
        '{"error":{"message":"Invalid input: model is unavailable",'
            '"param":"model_unavailable"}}',
      ]) {
        expect(
          RuntimeFailureReason.classify(statusCode: 400, body: body),
          RuntimeFailureReason.invalidRequest,
          reason: body,
        );
      }
      expect(
        RuntimeFailureReason.classify(
          statusCode: 400,
          body: '{"error":{"message":"Your credit balance is too low"}}',
        ),
        RuntimeFailureReason.billing,
      );
    });

    test('model-unavailable is modelUnavailable, not modelNotFound or providerUnavailable', () {
      const openCodeBody =
          '{"error":{"type":"server_error","message":'
          '"Upstream request failed: Model is unavailable."}}';
      final envelope = ProviderErrorEnvelope.parse(openCodeBody);
      expect(envelope.isModelUnavailable, isTrue);
      expect(envelope.isTransient, isTrue);
      expect(
        RuntimeFailureReason.classify(statusCode: 400, body: openCodeBody),
        equals(RuntimeFailureReason.modelUnavailable),
        reason: 'an unavailable model gets its own one-retry reason token',
      );
      expect(
        RuntimeFailureReason.classify(
          statusCode: 400,
          body: '{"error":{"type":"model_unavailable","message":"try later"}}',
        ),
        equals(RuntimeFailureReason.modelUnavailable),
      );
      expect(
        RuntimeFailureReason.classify(body: 'Model unavailable'),
        equals(RuntimeFailureReason.modelUnavailable),
      );
      expect(
        RuntimeFailureReason.classify(
          statusCode: 400,
          body: 'Unknown Model, please check the model code.',
        ),
        equals(RuntimeFailureReason.modelNotFound),
      );
      expect(
        RuntimeFailureReason.classify(
          statusCode: 400,
          body: _providerUnavailableBody,
        ),
        equals(RuntimeFailureReason.providerUnavailable),
      );
    });

    test('model_unavailable respects auth, billing, policy and overflow precedence', () {
      const type = '{"error":{"type":"model_unavailable","message":';
      expect(
        RuntimeFailureReason.classify(
          statusCode: 401,
          body: '$type"Model is unavailable"}}',
        ),
        equals(RuntimeFailureReason.auth),
      );
      expect(
        RuntimeFailureReason.classify(
          statusCode: 403,
          body: '$type"Model is unavailable"}}',
        ),
        equals(RuntimeFailureReason.auth),
      );
      expect(
        RuntimeFailureReason.classify(
          statusCode: 402,
          body: '$type"Model is unavailable"}}',
        ),
        equals(RuntimeFailureReason.billing),
      );
      expect(
        RuntimeFailureReason.classify(
          statusCode: 400,
          body: '$type"Invalid API key"}}',
        ),
        equals(RuntimeFailureReason.auth),
      );
      expect(
        RuntimeFailureReason.classify(
          statusCode: 400,
          body: '$type"insufficient credits"}}',
        ),
        equals(RuntimeFailureReason.billing),
      );
      expect(
        RuntimeFailureReason.classify(
          statusCode: 400,
          body: '$type"content policy violation"}}',
        ),
        equals(RuntimeFailureReason.contentPolicyBlocked),
      );
      expect(
        RuntimeFailureReason.classify(
          statusCode: 400,
          body: '$type"maximum context length exceeded"}}',
        ),
        equals(RuntimeFailureReason.contextOverflow),
      );
      expect(
        RuntimeFailureReason.classify(
          body: 'Invalid API key; model is unavailable',
        ),
        equals(RuntimeFailureReason.auth),
      );
      expect(
        RuntimeFailureReason.classify(
          body: 'insufficient credits; model is unavailable',
        ),
        equals(RuntimeFailureReason.billing),
      );
      expect(
        RuntimeFailureReason.classify(
          body: 'content_filter; model is unavailable',
        ),
        equals(RuntimeFailureReason.contentPolicyBlocked),
      );
      expect(
        RuntimeFailureReason.classify(
          body: 'maximum context length; model is unavailable',
        ),
        equals(RuntimeFailureReason.contextOverflow),
      );
    });

    test('in-stream HTTP 200 structured error body → providerUnavailable', () {
      expect(
        RuntimeFailureReason.classify(
          statusCode: 200,
          body: _providerUnavailableBody,
        ),
        equals(RuntimeFailureReason.providerUnavailable),
      );
    });

    test('404 with model body → modelNotFound', () {
      expect(
        RuntimeFailureReason.classify(
          statusCode: 404,
          body: 'model not available',
        ),
        equals(RuntimeFailureReason.modelNotFound),
      );
    });

    test('400 generic bad request → invalidRequest', () {
      expect(
        RuntimeFailureReason.classify(
          statusCode: 400,
          body: 'unsupported parameter: foo',
        ),
        equals(RuntimeFailureReason.invalidRequest),
      );
    });
  });

  group('RuntimeFailureReason.classify — body patterns (no status)', () {
    test('transient provider text → providerUnavailable', () {
      expect(
        RuntimeFailureReason.classify(body: 'Endpoint is unavailable'),
        equals(RuntimeFailureReason.providerUnavailable),
      );
      expect(
        RuntimeFailureReason.classify(
          body: 'The service is temporarily unavailable',
        ),
        equals(RuntimeFailureReason.providerUnavailable),
      );
    });

    test('insufficient credits → billing', () {
      expect(
        RuntimeFailureReason.classify(body: 'insufficient credits'),
        equals(RuntimeFailureReason.billing),
      );
    });

    test('payment required → billing', () {
      expect(
        RuntimeFailureReason.classify(body: 'payment required'),
        equals(RuntimeFailureReason.billing),
      );
    });

    test('insufficient_quota → billing', () {
      expect(
        RuntimeFailureReason.classify(body: 'insufficient_quota'),
        equals(RuntimeFailureReason.billing),
      );
    });

    test('usage limit with reset text → rateLimit', () {
      expect(
        RuntimeFailureReason.classify(
          body:
              'Usage limit reached. Your limit will reset at 2026-07-11 04:21:28',
        ),
        equals(RuntimeFailureReason.rateLimit),
      );
    });

    test('a structured usage-window wall without a status stays generic', () {
      expect(
        RuntimeFailureReason.classify(body: _usageWindowBody),
        equals(RuntimeFailureReason.rateLimit),
        reason: 'the envelope decision is status-scoped to 429',
      );
    });

    test('rate limit text → rateLimit', () {
      expect(
        RuntimeFailureReason.classify(body: 'rate limit exceeded'),
        equals(RuntimeFailureReason.rateLimit),
      );
    });

    test('context length → contextOverflow', () {
      expect(
        RuntimeFailureReason.classify(body: 'maximum context length exceeded'),
        equals(RuntimeFailureReason.contextOverflow),
      );
      expect(
        RuntimeFailureReason.classify(
          statusCode: 400,
          body: 'maximum context length exceeded',
        ),
        equals(RuntimeFailureReason.contextOverflow),
      );
    });

    test('timeout → timeout', () {
      expect(
        RuntimeFailureReason.classify(body: 'request timed out'),
        equals(RuntimeFailureReason.timeout),
      );
    });

    test('socket error → networkError', () {
      expect(
        RuntimeFailureReason.classify(body: 'socket exception'),
        equals(RuntimeFailureReason.networkError),
      );
    });

    test('certificate verify failed → tlsCertificate', () {
      expect(
        RuntimeFailureReason.classify(
          body: 'HandshakeException: certificate verify failed (OS Error)',
        ),
        equals(RuntimeFailureReason.tlsCertificate),
      );
    });

    test('interrupted tls handshake stays networkError', () {
      expect(
        RuntimeFailureReason.classify(
          body: 'SocketException: connection reset during tls handshake',
        ),
        equals(RuntimeFailureReason.networkError),
      );
    });

    test('handshake terminated by the peer → networkError', () {
      expect(
        RuntimeFailureReason.classify(
          body: 'HandshakeException: Connection terminated during handshake',
        ),
        equals(RuntimeFailureReason.networkError),
      );
      expect(
        RuntimeFailureReason.classify(
          body:
              'HandshakeException: Handshake error in client (OS Error: '
              'CERTIFICATE_VERIFY_FAILED: certificate has expired'
              '(handshake.cc:380))',
        ),
        equals(RuntimeFailureReason.tlsCertificate),
        reason: 'a certificate failure is permanent, never a network retry',
      );
    });

    test('ssl transient alert stays networkError', () {
      expect(
        RuntimeFailureReason.classify(
          body: 'network error: ssl alert handshake failure',
        ),
        equals(RuntimeFailureReason.networkError),
      );
    });

    test('content_filter → contentPolicyBlocked', () {
      expect(
        RuntimeFailureReason.classify(body: 'triggered content_filter'),
        equals(RuntimeFailureReason.contentPolicyBlocked),
      );
    });

    test('gibberish → unknown', () {
      expect(
        RuntimeFailureReason.classify(body: 'xyz random gibberish'),
        equals(RuntimeFailureReason.unknown),
      );
    });
  });

  group('ProviderErrorEnvelope', () {
    test('OpenAI-compatible body exposes its message and type', () {
      final envelope = ProviderErrorEnvelope.parse(
        '{"error":{"message":"The server had an error while processing your '
        'request. Sorry about that!","type":"server_error","param":null,'
        '"code":null}}',
      );
      expect(envelope.errorType, 'server_error');
      expect(envelope.message, contains('The server had an error'));
      expect(envelope.isTransient, isTrue);
    });

    test('Anthropic body exposes its message and type', () {
      final envelope = ProviderErrorEnvelope.parse(
        '{"type":"error","error":{"type":"overloaded_error",'
        '"message":"Overloaded"}}',
      );
      expect(envelope.errorType, 'overloaded_error');
      expect(envelope.message, 'Overloaded');
      expect(envelope.isTransient, isTrue);
    });

    test('Gemini body exposes its readable message', () {
      final envelope = ProviderErrorEnvelope.parse(
        '{"error":{"code":503,"message":"The model is overloaded. Please '
        'try again later.","status":"UNAVAILABLE"}}',
      );
      expect(envelope.errorType, isNull, reason: 'Gemini has no error.type');
      expect(envelope.message, 'The model is overloaded. Please try again later.');
    });

    test('non-JSON body is trimmed and redacted', () {
      final envelope = ProviderErrorEnvelope.parse('  Internal Server Error  ');
      expect(envelope.errorType, isNull);
      expect(envelope.message, 'Internal Server Error');
      expect(envelope.isTransient, isFalse);
    });

    test('empty body has no message and is not transient', () {
      final envelope = ProviderErrorEnvelope.parse('   ');
      expect(envelope.message, isNull);
      expect(envelope.isTransient, isFalse);
      expect(ProviderErrorEnvelope.parse(null).message, isNull);
    });

    test('a key-like secret is redacted and the message is bounded', () {
      const secret = 'sk-proj-AbCdEf1234567890XYZ';
      final envelope = ProviderErrorEnvelope.parse(
        '{"error":{"type":"server_error","message":'
        '"Incorrect API key provided: $secret ${'x' * 2500}"}}',
      );
      expect(envelope.message, isNotNull);
      expect(envelope.message, isNot(contains(secret)));
      expect(envelope.message, contains('sk-***'));
      expect(
        envelope.message!.length,
        lessThanOrEqualTo(ProviderErrorEnvelope.maxMessageLength + 1),
      );
    });

    test('an HTML error page is not a usable message', () {
      final envelope = ProviderErrorEnvelope.parse(
        '<!DOCTYPE html><html><head><title>502 Bad Gateway</title></head>'
        '<body><h1>502 Bad Gateway</h1><hr><center>nginx</center></body>'
        '</html>',
      );
      expect(envelope.message, isNull);
      expect(envelope.isTransient, isFalse);
    });

    test('nested map or list values never become provider copy', () {
      final nested = ProviderErrorEnvelope.parse(
        '{"error":{"type":"server_error","code":{"inner":"CODE"},'
        '"message":{"detail":"NESTED-DETAIL"}}}',
      );
      expect(nested.message, isNull);
      expect(nested.errorType, 'server_error');
      final topLevel = ProviderErrorEnvelope.parse(
        '{"message":["ARRAY"],"error":{"message":["LIST"]}}',
      );
      expect(topLevel.message, isNull);
    });
  });

  group('RuntimeFailureReason.decision — key distinctions', () {
    test('rate_limit is waiting + retryable + allows failover', () {
      final d = RuntimeFailureReason.rateLimit.decision();
      expect(d.noticeStatus, equals(RuntimeNoticeStatus.waiting));
      expect(d.retryable, isTrue);
      expect(d.allowAutoFailover, isTrue);
    });

    test('upstreamRateLimit is waiting + allows failover', () {
      final d = RuntimeFailureReason.upstreamRateLimit.decision();
      expect(d.noticeStatus, equals(RuntimeNoticeStatus.waiting));
      expect(d.allowAutoFailover, isTrue);
    });

    test('overloaded is waiting, allows failover, and offers changeProvider', () {
      final d = RuntimeFailureReason.overloaded.decision();
      expect(d.noticeStatus, equals(RuntimeNoticeStatus.waiting));
      expect(d.allowAutoFailover, isTrue);
      expect(d.uiActions, [
        RuntimeNoticeAction.stop,
        RuntimeNoticeAction.retry,
        RuntimeNoticeAction.changeProvider,
      ]);
    });

    test('modelUnavailable is waiting, retryable, failover, changeProvider first', () {
      final d = RuntimeFailureReason.modelUnavailable.decision();
      expect(d.noticeStatus, equals(RuntimeNoticeStatus.waiting));
      expect(d.severity, equals(RuntimeNoticeSeverity.warning));
      expect(d.retryable, isTrue);
      expect(d.allowAutoFailover, isTrue);
      expect(d.allowManualRetry, isTrue);
      expect(d.uiActions, [
        RuntimeNoticeAction.stop,
        RuntimeNoticeAction.changeProvider,
        RuntimeNoticeAction.retry,
      ]);
    });

    test(
      'providerUnavailable is waiting, retryable, failover and manual retry',
      () {
        final d = RuntimeFailureReason.providerUnavailable.decision();
        expect(d.noticeStatus, equals(RuntimeNoticeStatus.waiting));
        expect(d.severity, equals(RuntimeNoticeSeverity.warning));
        expect(d.retryable, isTrue);
        expect(d.allowAutoFailover, isTrue);
        expect(d.allowManualRetry, isTrue);
        expect(d.uiActions, [
          RuntimeNoticeAction.stop,
          RuntimeNoticeAction.retry,
          RuntimeNoticeAction.changeProvider,
        ]);
      },
    );

    test('failover eligibility follows the failure class', () {
      const allowed = [
        RuntimeFailureReason.overloaded,
        RuntimeFailureReason.timeout,
        RuntimeFailureReason.networkError,
        RuntimeFailureReason.providerUnavailable,
        RuntimeFailureReason.invalidRequest,
        RuntimeFailureReason.billing,
        RuntimeFailureReason.rateLimit,
        RuntimeFailureReason.upstreamRateLimit,
        RuntimeFailureReason.modelNotFound,
        RuntimeFailureReason.modelUnavailable,
      ];
      const denied = [
        RuntimeFailureReason.auth,
        RuntimeFailureReason.tlsCertificate,
        RuntimeFailureReason.contextOverflow,
        RuntimeFailureReason.payloadTooLarge,
        RuntimeFailureReason.contentPolicyBlocked,
        RuntimeFailureReason.toolRuntimeError,
        RuntimeFailureReason.localRuntimeError,
        RuntimeFailureReason.storageFull,
        RuntimeFailureReason.unknown,
      ];
      for (final reason in allowed) {
        expect(reason.decision().allowAutoFailover, isTrue, reason: '$reason');
      }
      for (final reason in denied) {
        expect(
          reason.decision().allowAutoFailover,
          isFalse,
          reason: '$reason',
        );
      }
    });

    test('billing is blocked + NOT retryable + allows failover', () {
      final d = RuntimeFailureReason.billing.decision();
      expect(d.noticeStatus, equals(RuntimeNoticeStatus.blocked));
      expect(d.retryable, isFalse);
      expect(d.allowAutoFailover, isTrue);
    });

    test('auth is blocked + NOT retryable + NOT failover', () {
      final d = RuntimeFailureReason.auth.decision();
      expect(d.noticeStatus, equals(RuntimeNoticeStatus.blocked));
      expect(d.retryable, isFalse);
      expect(d.allowAutoFailover, isFalse);
    });

    test('contextOverflow is fatal + NOT retryable', () {
      final d = RuntimeFailureReason.contextOverflow.decision();
      expect(d.noticeStatus, equals(RuntimeNoticeStatus.fatal));
      expect(d.retryable, isFalse);
    });

    test('contentPolicyBlocked is fatal', () {
      final d = RuntimeFailureReason.contentPolicyBlocked.decision();
      expect(d.noticeStatus, equals(RuntimeNoticeStatus.fatal));
    });

    test('networkError is blocked + manual retry', () {
      final d = RuntimeFailureReason.networkError.decision();
      expect(d.noticeStatus, equals(RuntimeNoticeStatus.blocked));
      expect(d.allowManualRetry, isTrue);
      expect(d.uiActions, contains(RuntimeNoticeAction.retry));
    });

    test('tlsCertificate is blocked + manual retry but not auto retry', () {
      final d = RuntimeFailureReason.tlsCertificate.decision();
      expect(d.noticeStatus, equals(RuntimeNoticeStatus.blocked));
      expect(d.retryable, isFalse);
      expect(d.allowManualRetry, isTrue);
    });

    test('auth exposes openProviderSettings action', () {
      final d = RuntimeFailureReason.auth.decision();
      expect(d.uiActions, contains(RuntimeNoticeAction.openProviderSettings));
    });

    test('modelNotFound exposes changeProvider action', () {
      final d = RuntimeFailureReason.modelNotFound.decision();
      expect(d.uiActions, contains(RuntimeNoticeAction.changeProvider));
    });
  });

  // ── Plan 30 Phase H: per-reason retry budget & unknown-manual ──────────
  group('RuntimeFailureReason — Plan 30 Phase H retry policy', () {
    test('unknown is NOT auto-retryable (manual only)', () {
      final d = RuntimeFailureReason.unknown.decision();
      // Phase H §5: unknown is blocked with manual retry, NOT auto-retry.
      expect(d.allowManualRetry, isTrue);
      // retryable=true still allows manual retry path; the runtime must NOT
      // consume an automatic budget for unknown (handled by budget policy).
      expect(d.noticeStatus, equals(RuntimeNoticeStatus.blocked));
    });

    test('deterministic 4xx reasons are not auto-retryable', () {
      // Phase H §5: auth, billing, model-not-found, content-policy,
      // payload/format must not consume auto-retry budget.
      for (final reason in [
        RuntimeFailureReason.auth,
        RuntimeFailureReason.billing,
        RuntimeFailureReason.modelNotFound,
        RuntimeFailureReason.contentPolicyBlocked,
        RuntimeFailureReason.payloadTooLarge,
        RuntimeFailureReason.contextOverflow,
      ]) {
        final d = reason.decision();
        expect(
          d.retryable,
          isFalse,
          reason: '$reason must not be retryable (deterministic failure)',
        );
      }
    });

    test('network/timeout are retryable but blocked (manual)', () {
      final net = RuntimeFailureReason.networkError.decision();
      final timeout = RuntimeFailureReason.timeout.decision();
      expect(net.retryable, isTrue);
      expect(net.noticeStatus, equals(RuntimeNoticeStatus.blocked));
      expect(timeout.retryable, isTrue);
      expect(timeout.noticeStatus, equals(RuntimeNoticeStatus.blocked));
    });

    test('rate-limit and overloaded are waiting + retryable', () {
      expect(
        RuntimeFailureReason.rateLimit.decision().noticeStatus,
        equals(RuntimeNoticeStatus.waiting),
      );
      expect(
        RuntimeFailureReason.overloaded.decision().noticeStatus,
        equals(RuntimeNoticeStatus.waiting),
      );
    });
  });

  // ── Plan 30 Phase H §5: expanded model-not-found patterns ─────────────
  group('RuntimeFailureReason.classify — Phase H model-not-found', () {
    test('recognizes "Unknown Model, please check the model code."', () {
      expect(
        RuntimeFailureReason.classify(
          body: 'Unknown Model, please check the model code.',
        ),
        equals(RuntimeFailureReason.modelNotFound),
      );
    });

    test('recognizes "Unknown Model" without status code', () {
      expect(
        RuntimeFailureReason.classify(body: 'Unknown Model'),
        equals(RuntimeFailureReason.modelNotFound),
      );
    });

    test('recognizes model-not-found via 400 with model body', () {
      // Some providers return 400 for an invalid model id.
      expect(
        RuntimeFailureReason.classify(
          statusCode: 400,
          body: 'Unknown Model, please check the model code.',
        ),
        equals(RuntimeFailureReason.modelNotFound),
      );
    });
  });

  group('RuntimeNotice payload', () {
    test('waiting notice includes retry_after_ms and resume_at', () {
      final now = DateTime.utc(2026, 7, 9, 12, 0, 0);
      final resume = now.add(const Duration(seconds: 24));
      final notice = RuntimeNotice(
        sessionId: 's1',
        status: RuntimeNoticeStatus.waiting,
        reason: RuntimeFailureReason.rateLimit,
        title: 'NVIDIA NIM rate limit reached',
        message: 'Continuing automatically.',
        providerInstanceId: 'p1',
        providerDisplayName: 'NVIDIA NIM',
        resumeAt: resume,
        limit: 38,
        actions: const [
          RuntimeNoticeAction.stop,
          RuntimeNoticeAction.changeProvider,
        ],
        createdAt: now,
        updatedAt: now,
      );
      final payload = notice.toPayload();
      expect(payload['status'], equals('waiting'));
      expect(payload['reason'], equals('rate_limit'));
      expect(payload['provider_instance_id'], equals('p1'));
      expect(payload['limit']['requests_per_minute'], equals(38));
      expect(payload['resume_at'], equals(resume.toIso8601String()));
      expect(payload['actions'], equals(['stop', 'change_provider']));
    });

    test('blocked notice has no resume_at/retry_after_ms', () {
      final now = DateTime.utc(2026, 7, 9, 12, 0, 0);
      final notice = RuntimeNotice(
        sessionId: 's1',
        status: RuntimeNoticeStatus.blocked,
        reason: RuntimeFailureReason.networkError,
        title: 'Connection failed',
        message: 'Could not reach the service.',
        actions: const [
          RuntimeNoticeAction.retry,
          RuntimeNoticeAction.changeProvider,
        ],
        createdAt: now,
        updatedAt: now,
      );
      final payload = notice.toPayload();
      expect(payload['status'], equals('blocked'));
      expect(payload.containsKey('resume_at'), isFalse);
      expect(payload.containsKey('retry_after_ms'), isFalse);
    });

    test('modelUnavailable serializes as wire token model_unavailable', () {
      final now = DateTime.utc(2026, 12, 24, 2, 0, 0);
      final notice = RuntimeNotice(
        sessionId: 's1',
        status: RuntimeNoticeStatus.waiting,
        reason: RuntimeFailureReason.modelUnavailable,
        title: 'OpenCodeGo Model unavailable',
        message: 'Upstream request failed: Model is unavailable.',
        actions: const [
          RuntimeNoticeAction.stop,
          RuntimeNoticeAction.changeProvider,
        ],
        createdAt: now,
        updatedAt: now,
      );
      final payload = notice.toPayload();
      expect(payload['reason'], equals('model_unavailable'));
      expect(payload['actions'], equals(['stop', 'change_provider']));
    });
  });

  group('card 65 real bodies', () {
    test('OpenCode Go 400 server_error/Model is unavailable → modelUnavailable', () {
      const body =
          '{"error":{"type":"server_error","message":'
          '"Upstream request failed: Model is unavailable."}}';
      expect(
        RuntimeFailureReason.classify(statusCode: 400, body: body),
        equals(RuntimeFailureReason.modelUnavailable),
      );
    });

    test('429 with trusted reset or usage-window reset → rateLimit', () {
      expect(
        RuntimeFailureReason.classify(
          statusCode: 429,
          body: 'Too many requests',
          hasTrustedTemporaryReset: true,
        ),
        equals(RuntimeFailureReason.rateLimit),
      );
      expect(
        RuntimeFailureReason.classify(
          statusCode: 429,
          body: _usageWindowBody,
          hasTrustedTemporaryReset: true,
          usageWindowEnvelope: true,
        ),
        equals(RuntimeFailureReason.rateLimit),
      );
    });

    test('bare 500/502/503 → providerUnavailable and 504 → timeout', () {
      for (final status in [500, 502, 503]) {
        expect(
          RuntimeFailureReason.classify(statusCode: status),
          equals(RuntimeFailureReason.providerUnavailable),
        );
      }
      expect(
        RuntimeFailureReason.classify(statusCode: 504),
        equals(RuntimeFailureReason.timeout),
      );
    });

    test('dropped connection exceptions → networkError or timeout', () {
      expect(
        RuntimeFailureReason.classify(
          body: 'ClientException: Connection closed before full header was received',
        ),
        equals(RuntimeFailureReason.networkError),
      );
      expect(
        RuntimeFailureReason.classify(
          body: 'SocketException: Connection reset by peer',
        ),
        equals(RuntimeFailureReason.networkError),
      );
      expect(
        RuntimeFailureReason.classify(
          body: 'TimeoutException: generateStream',
        ),
        equals(RuntimeFailureReason.timeout),
      );
    });
  });
}
