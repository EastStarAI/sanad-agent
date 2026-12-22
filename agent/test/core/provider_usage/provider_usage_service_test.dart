// Focused tests for the CLI provider-usage live read, last-good cache, and
// allowlisted projection (Task 662 G2).
//
// Controlled fakes only: no test reaches a provider, the OS credential vault,
// or a real Home. Every timing test uses an injected short deadline and a real
// monotonic timer; assertions are on externally visible projections, transport
// effects (abort/close, no request after the deadline), cache outcomes, and
// log/output redaction.

import 'dart:async';
import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/secret_record.dart';
import 'package:sanad_agent/core/provider_usage/chatgpt_usage_adapter.dart';
import 'package:sanad_agent/core/provider_usage/opencode_go_usage_adapter.dart';
import 'package:sanad_agent/core/provider_usage/provider_usage_adapter.dart';
import 'package:sanad_agent/core/provider_usage/provider_usage_cli_contract.dart';
import 'package:sanad_agent/core/provider_usage/provider_usage_models.dart';
import 'package:sanad_agent/core/provider_usage/provider_usage_service.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:test/test.dart';

import '../../support/memory_provider_secret_store.dart';

const _sentinelApiKey = 'sk-sentinel-secret-123';
const _sentinelCreditId = 'cred-sentinel-999';
const _sentinelTask = 'tok-sentinel-chatgpt';

ProviderInstance _instance(
  String id, {
  String templateId = 'opencode-go',
  String status = InstanceStatus.ready,
  int configRevision = 1,
  int credentialRevision = 1,
}) {
  return ProviderInstance(
    id: id,
    templateId: templateId,
    displayName: 'Test $id',
    protocol: 'openai_compatible',
    authMethod: ProviderAuthMethod.apiKey,
    baseUrl: 'https://example.invalid/v1',
    status: status,
    configRevision: configRevision,
    credentialRevision: credentialRevision,
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 1, 1),
  );
}

ProviderUsageSnapshot _snapshot({
  required String instanceId,
  String templateId = 'opencode-go',
  String source = 'scripted_usage',
  DateTime? fetchedAt,
  String? planName = 'Plus',
  List<ProviderUsageWindow>? windows,
  int availableResets = 2,
  int? applicableResets = 1,
  List<ProviderUsageResetCredit>? resetCredits,
}) {
  return ProviderUsageSnapshot(
    providerInstanceId: instanceId,
    providerTemplateId: templateId,
    source: source,
    fetchedAt: fetchedAt ?? DateTime.utc(2026, 12, 19, 2, 10),
    planName: planName,
    windows:
        windows ??
        const [
          ProviderUsageWindow(
            type: ProviderUsageWindowType.session,
            label: 'Session',
            usedPercent: 23,
            remainingPercent: 77,
            detail: '23 of 100 requests',
          ),
          ProviderUsageWindow(
            type: ProviderUsageWindowType.weekly,
            label: 'Weekly',
            usedPercent: 41.5,
            remainingPercent: 58.5,
          ),
        ],
    availableResets: availableResets,
    applicableResets: applicableResets,
    resetCredits:
        resetCredits ??
        const [
          ProviderUsageResetCredit(
            expiresAt: null,
            grantedAt: null,
            creditId: _sentinelCreditId,
          ),
        ],
    extraDetails: const ['Credits balance: \$5.00'],
  );
}

class _CountingSecretStore extends MemoryProviderSecretStore {
  int readCount = 0;
  Object? readError;

  @override
  SecretRecord? read(String instanceId) {
    readCount++;
    if (readError != null) throw readError!;
    return super.read(instanceId);
  }
}

class _ScriptedAdapter implements ProviderUsageAdapter {
  @override
  final String templateId = 'opencode-go';

  Future<ProviderUsageSnapshot> Function(ProviderUsageContext context) onFetch;
  int fetchCount = 0;
  final List<ProviderUsageContext> contexts = [];

  _ScriptedAdapter({Future<ProviderUsageSnapshot> Function(ProviderUsageContext)? onFetch})
    : onFetch = onFetch ?? ((_) => Future.error(StateError('fetch not configured')));

  @override
  String get sourceLabel => 'scripted_usage';

  @override
  bool canFetch(ProviderUsageContext context) => true;

  @override
  Future<ProviderUsageSnapshot> fetch(ProviderUsageContext context) {
    fetchCount++;
    contexts.add(context);
    return onFetch(context);
  }
}

class _ScriptedResetAdapter extends _ScriptedAdapter
    implements ProviderUsageResetAdapter {
  Future<ProviderUsageResetAdapterResult> Function(ProviderUsageContext)? onReset;
  int resetCount = 0;

  _ScriptedResetAdapter({super.onFetch, this.onReset});

  @override
  Future<ProviderUsageResetAdapterResult> reset(
    ProviderUsageContext context, {
    required String idempotencyKey,
    String? creditId,
  }) {
    resetCount++;
    return (onReset ?? (_) async => const ProviderUsageResetAdapterResult(ProviderUsageResetStatus.reset))(
      context,
    );
  }
}

class _RecordingTransport implements ProviderUsageHttpClient {
  final Future<ProviderUsageHttpResponse> Function(
    Uri url,
    Map<String, String>? headers,
    Duration? timeout,
  )
  onGet;
  final List<Uri> requested = [];
  final List<Map<String, String>> requestHeaders = [];
  bool closed = false;
  int closeCount = 0;

  _RecordingTransport(this.onGet);

  @override
  Future<ProviderUsageHttpResponse> get(
    Uri url, {
    Map<String, String>? headers,
    Duration? timeout,
  }) {
    requested.add(url);
    requestHeaders.add(headers ?? const {});
    return onGet(url, headers, timeout);
  }

  @override
  Future<ProviderUsageHttpResponse> post(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Duration? timeout,
  }) {
    throw UnimplementedError('Usage reads never POST.');
  }

  @override
  void close() {
    closed = true;
    closeCount++;
  }
}

Future<void> _flush() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  late AgentStateDatabase db;
  late ProviderInstanceRepository repo;
  late _CountingSecretStore secrets;

  setUp(() {
    db = AgentStateDatabase.inMemory();
    repo = ProviderInstanceRepository.fromDatabase(db.db);
    secrets = _CountingSecretStore();
  });

  tearDown(() {
    db.dispose();
  });

  ProviderUsageService serviceWith({
    required ProviderUsageRegistry registry,
    ProviderUsageHttpClient Function()? httpClientFactory,
    DateTime Function()? now,
    Duration cliDeadline = providerUsageCliDeadline,
    Duration freshness = providerUsageCliFreshness,
    int maxConcurrentCliReads = 4,
    int maxCachedInstances = 64,
  }) {
    return ProviderUsageService(
      instanceRepository: repo,
      secretStore: secrets,
      registry: registry,
      httpClientFactory:
          httpClientFactory ?? () => throw StateError('unexpected HTTP client'),
      now: now,
      cliDeadline: cliDeadline,
      freshness: freshness,
      maxConcurrentCliReads: maxConcurrentCliReads,
      maxCachedInstances: maxCachedInstances,
    );
  }

  ProviderUsageRegistry registryWith(ProviderUsageAdapter adapter) {
    final registry = ProviderUsageRegistry();
    registry.register(adapter);
    return registry;
  }

  group('live read and cached fallback', () {
    test(
      'successful live read returns an allowlisted projection with counts only',
      () async {
        repo.createInstance(_instance('inst-1'));
        await secrets.write(
          'inst-1',
          const SecretRecord(
            instanceId: 'inst-1',
            apiKey: _sentinelApiKey,
            authMethod: ProviderAuthMethod.apiKey,
          ),
        );
        final now = DateTime.utc(2026, 12, 19, 2, 11, 4);
        final adapter = _ScriptedAdapter(
          onFetch: (_) async => _snapshot(
            instanceId: 'inst-1',
            fetchedAt: now.subtract(const Duration(seconds: 10)),
          ),
        );
        var httpFactoryCalls = 0;
        final service = serviceWith(
          registry: registryWith(adapter),
          now: () => now,
          httpClientFactory: () {
            httpFactoryCalls++;
            return _RecordingTransport(
              (_, _, _) => Future.error(StateError('must not be used')),
            );
          },
        );

        final usage = await service.readCliUsage('inst-1');

        expect(usage, {
          'status': 'available',
          'cached': false,
          'stale': false,
          'age_seconds': 10,
          'provider_instance_id': 'inst-1',
          'provider_template_id': 'opencode-go',
          'source': 'scripted_usage',
          'fetched_at': now.subtract(const Duration(seconds: 10)).toIso8601String(),
          'plan_name': 'Plus',
          'windows': [
            {
              'type': 'session',
              'label': 'Session',
              'used_percent': 23.0,
              'remaining_percent': 77.0,
              'detail': '23 of 100 requests',
            },
            {
              'type': 'weekly',
              'label': 'Weekly',
              'used_percent': 41.5,
              'remaining_percent': 58.5,
            },
          ],
          'available_resets': 2,
          'applicable_resets': 1,
          'extra_details': ['Credits balance: \$5.00'],
        });
        final encoded = jsonEncode(usage);
        expect(encoded.contains('credit_id'), isFalse);
        expect(encoded.contains('reset_credits'), isFalse);
        expect(encoded.contains(_sentinelCreditId), isFalse);
        expect(encoded.contains(_sentinelApiKey), isFalse);
        expect(httpFactoryCalls, 0);
        expect(adapter.fetchCount, 1);
      },
    );

    test(
      'failed live read falls back to the last-good reading with unchanged fetched_at, age, and stale',
      () async {
        repo.createInstance(_instance('inst-age'));
        final t0 = DateTime.utc(2026, 12, 19, 2, 11, 4);
        final fetchedAt = t0.subtract(const Duration(seconds: 10));
        var now = t0;
        var fail = false;
        final adapter = _ScriptedAdapter(
          onFetch: (_) async {
            if (fail) {
              throw const ProviderUsageAuthException('sign in again');
            }
            return _snapshot(instanceId: 'inst-age', fetchedAt: fetchedAt);
          },
        );
        final service = serviceWith(
          registry: registryWith(adapter),
          now: () => now,
        );

        final live = await service.readCliUsage('inst-age');
        expect(live['status'], 'available');
        expect(live['cached'], isFalse);

        fail = true;
        final fresh = await service.readCliUsage('inst-age');
        expect(fresh['status'], 'available');
        expect(fresh['cached'], isTrue);
        expect(fresh['stale'], isFalse);
        expect(fresh['age_seconds'], 10);
        expect(fresh['attempt_failure'], 'auth_required');
        expect(fresh['fetched_at'], fetchedAt.toIso8601String());
        expect(fresh['windows'], live['windows']);

        // A failure never refreshes the reading's age.
        now = t0.add(const Duration(seconds: 60));
        final stale = await service.readCliUsage('inst-age');
        expect(stale['status'], 'available');
        expect(stale['cached'], isTrue);
        expect(stale['stale'], isTrue);
        expect(stale['age_seconds'], 70);
        expect(stale['fetched_at'], fetchedAt.toIso8601String());
        expect(stale['attempt_failure'], 'auth_required');
      },
    );

    test(
      'no reading after a daemon-memory restart reports not_fetched with the typed failure and no invented age or windows',
      () async {
        repo.createInstance(_instance('inst-restart'));
        final adapter1 = _ScriptedAdapter(
          onFetch: (_) async => _snapshot(instanceId: 'inst-restart'),
        );
        final first = serviceWith(registry: registryWith(adapter1));
        expect((await first.readCliUsage('inst-restart'))['status'], 'available');

        final failing = _ScriptedAdapter(
          onFetch: (_) async => throw const ProviderUsageUnavailableException(),
        );
        final restarted = serviceWith(registry: registryWith(failing));
        final usage = await restarted.readCliUsage('inst-restart');
        expect(usage, {
          'status': 'not_fetched',
          'cached': false,
          'attempt_failure': 'unavailable',
          'provider_instance_id': 'inst-restart',
          'provider_template_id': 'opencode-go',
        });
        expect(usage.containsKey('age_seconds'), isFalse);
        expect(usage.containsKey('windows'), isFalse);
        expect(usage.containsKey('fetched_at'), isFalse);
      },
    );

    test(
      'hung transport is actually aborted and the read returns a typed timeout without waiting for cleanup',
      () async {
        repo.createInstance(_instance('inst-hung'));
        await secrets.write(
          'inst-hung',
          const SecretRecord(
            instanceId: 'inst-hung',
            apiKey: _sentinelApiKey,
            authMethod: ProviderAuthMethod.apiKey,
          ),
        );
        final pending = Completer<ProviderUsageHttpResponse>();
        var failNext = false;
        final transport = _RecordingTransport(
          (_, _, _) => failNext
              ? Future.error(Exception('transport down'))
              : pending.future,
        );
        final service = serviceWith(
          registry: registryWith(OpenCodeGoUsageAdapter()),
          httpClientFactory: () => transport,
          cliDeadline: const Duration(milliseconds: 60),
        );

        final stopwatch = Stopwatch()..start();
        final usage = await service.readCliUsage('inst-hung');
        stopwatch.stop();

        expect(usage['status'], 'not_fetched');
        expect(usage['cached'], isFalse);
        expect(usage['attempt_failure'], 'timeout');
        expect(transport.closed, isTrue, reason: 'the attempt transport must be aborted');
        expect(transport.requested, hasLength(1));
        expect(stopwatch.elapsedMilliseconds, lessThan(1000));

        // A late transport completion cannot publish into the original
        // service's cache: the next read of that same service, now with a
        // failing transport, must report a typed failure instead of a cached
        // available reading.
        pending.complete(
          const ProviderUsageHttpResponse(
            200,
            '{"usage":{"weekly":{"percent":42}}}',
          ),
        );
        await _flush();
        failNext = true;
        final later = await service.readCliUsage('inst-hung');
        expect(later['status'], 'not_fetched');
        expect(later['attempt_failure'], 'unavailable');
      },
    );

    test(
      'sequential detail request shares the deadline and never starts after it expires',
      () async {
        repo.createInstance(_instance('inst-codex', templateId: 'openai-codex'));
        await secrets.write(
          'inst-codex',
          const SecretRecord(
            instanceId: 'inst-codex',
            accessToken: _sentinelTask,
            authMethod: ProviderAuthMethod.deviceCode,
          ),
        );
        final first = Completer<ProviderUsageHttpResponse>();
        final transport = _RecordingTransport((url, _, _) {
          if (url.path.endsWith('/usage')) return first.future;
          return Future.error(StateError('detail request must not start'));
        });
        final service = serviceWith(
          registry: registryWith(ChatGptUsageAdapter()),
          httpClientFactory: () => transport,
          cliDeadline: const Duration(milliseconds: 60),
        );

        final usage = await service.readCliUsage('inst-codex');
        expect(usage['status'], 'not_fetched');
        expect(usage['attempt_failure'], 'timeout');
        expect(transport.requested, hasLength(1));
        expect(transport.closed, isTrue);

        // The first response arrives after the deadline. The adapter then asks
        // for its credit-detail request, which the aborted attempt client must
        // refuse instead of starting new network work.
        first.complete(
          const ProviderUsageHttpResponse(
            200,
            '{"rate_limit":{"primary_window":{"used_percent":10,"reset_at":"2026-12-20T00:00:00Z"}},"rate_limit_reset_credits":{"available_count":1}}',
          ),
        );
        await _flush();
        expect(transport.requested, hasLength(1));
      },
    );

    test(
      'concurrent same-instance reads coalesce and share one deadline without restarting it',
      () async {
        repo.createInstance(_instance('inst-coalesce'));
        final pending = Completer<ProviderUsageSnapshot>();
        final adapter = _ScriptedAdapter(onFetch: (_) => pending.future);
        final service = serviceWith(
          registry: registryWith(adapter),
          cliDeadline: const Duration(milliseconds: 120),
        );

        final first = service.readCliUsage('inst-coalesce');
        final second = service.readCliUsage('inst-coalesce');
        await _flush();
        expect(adapter.fetchCount, 1);

        pending.complete(_snapshot(instanceId: 'inst-coalesce'));
        final results = await Future.wait([first, second]);
        expect(results[0]['status'], 'available');
        expect(results[1]['status'], 'available');
        expect(adapter.fetchCount, 1);

        // A second caller arriving later does not extend the deadline.
        repo.createInstance(_instance('inst-coalesce-timeout'));
        final hanging = Completer<ProviderUsageSnapshot>();
        final timeoutAdapter = _ScriptedAdapter(onFetch: (_) => hanging.future);
        final timeoutService = serviceWith(
          registry: registryWith(timeoutAdapter),
          cliDeadline: const Duration(milliseconds: 120),
        );
        final firstTimeout = timeoutService.readCliUsage('inst-coalesce-timeout');
        await Future<void>.delayed(const Duration(milliseconds: 70));
        final stopwatch = Stopwatch()..start();
        final secondTimeout = timeoutService.readCliUsage('inst-coalesce-timeout');
        final timeoutResults = await Future.wait([firstTimeout, secondTimeout]);
        stopwatch.stop();
        expect(timeoutResults.every((r) => r['status'] == 'not_fetched'), isTrue);
        expect(timeoutResults.every((r) => r['attempt_failure'] == 'timeout'), isTrue);
        expect(timeoutAdapter.fetchCount, 1);
        expect(
          stopwatch.elapsedMilliseconds,
          lessThan(220),
          reason: 'the second caller must not restart the deadline',
        );
      },
    );

    test(
      'in-flight work across instances is bounded and queued reads never start after their budget is spent',
      () async {
        repo.createInstance(_instance('inst-a'));
        repo.createInstance(_instance('inst-b'));
        final fetched = <String>[];
        final adapter = _ScriptedAdapter(
          onFetch: (context) {
            fetched.add(context.instanceId);
            return Completer<ProviderUsageSnapshot>().future;
          },
        );
        final service = serviceWith(
          registry: registryWith(adapter),
          cliDeadline: const Duration(milliseconds: 80),
          maxConcurrentCliReads: 1,
        );

        // A Client refresh holds the only live slot without a CLI deadline.
        unawaited(service.getUsage(instanceId: 'inst-a'));
        await Future<void>.delayed(const Duration(milliseconds: 10));
        final queued = await service.readCliUsage('inst-b');
        expect(queued['status'], 'not_fetched');
        expect(queued['attempt_failure'], 'timeout');
        expect(
          fetched,
          ['inst-a'],
          reason: 'queued network work must not start after its budget is spent',
        );
      },
    );

    test(
      'queued read starts when the slot frees inside its own budget',
      () async {
        repo.createInstance(_instance('inst-slot-a'));
        repo.createInstance(_instance('inst-slot-b'));
        final pendingA = Completer<ProviderUsageSnapshot>();
        final adapter = _ScriptedAdapter(
          onFetch: (context) => context.instanceId == 'inst-slot-a'
              ? pendingA.future
              : Future.value(_snapshot(instanceId: 'inst-slot-b')),
        );
        final service = serviceWith(
          registry: registryWith(adapter),
          cliDeadline: const Duration(milliseconds: 300),
          maxConcurrentCliReads: 1,
        );
        final readA = service.readCliUsage('inst-slot-a');
        await Future<void>.delayed(const Duration(milliseconds: 10));
        final readB = service.readCliUsage('inst-slot-b');
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(adapter.fetchCount, 1);
        pendingA.complete(_snapshot(instanceId: 'inst-slot-a'));
        final results = await Future.wait([readA, readB]);
        expect(results[0]['status'], 'available');
        expect(results[1]['status'], 'available');
        expect(adapter.fetchCount, 2);
      },
    );

    test(
      'late adapter completion after timeout never publishes a reading',
      () async {
        repo.createInstance(_instance('inst-late'));
        final pending = Completer<ProviderUsageSnapshot>();
        var throwNext = true;
        final adapter = _ScriptedAdapter(
          onFetch: (_) => throwNext
              ? pending.future
              : Future.error(const ProviderUsageAuthException()),
        );
        final service = serviceWith(
          registry: registryWith(adapter),
          cliDeadline: const Duration(milliseconds: 40),
        );
        final timedOut = await service.readCliUsage('inst-late');
        expect(timedOut['attempt_failure'], 'timeout');

        throwNext = false;
        pending.complete(_snapshot(instanceId: 'inst-late'));
        await _flush();
        final later = await service.readCliUsage('inst-late');
        expect(later['status'], 'not_fetched');
      },
    );

    test(
      'typed live failures report auth_required, unavailable, and failed distinctly',
      () async {
        repo.createInstance(_instance('inst-fail'));
        ProviderUsageException error = const ProviderUsageAuthException();
        final adapter = _ScriptedAdapter(onFetch: (_) => Future.error(error));
        final service = serviceWith(registry: registryWith(adapter));
        expect(
          (await service.readCliUsage('inst-fail'))['attempt_failure'],
          'auth_required',
        );
        error = const ProviderUsageUnavailableException();
        expect(
          (await service.readCliUsage('inst-fail'))['attempt_failure'],
          'unavailable',
        );
        error = const ProviderUsageException('generic failure');
        expect(
          (await service.readCliUsage('inst-fail'))['attempt_failure'],
          'failed',
        );
      },
    );
  });

  group('unsupported and zero-I/O boundaries', () {
    test(
      'template without an adapter reports unsupported with zero credential or adapter I/O',
      () async {
        repo.createInstance(_instance('inst-anthropic', templateId: 'anthropic'));
        final adapter = _ScriptedAdapter();
        var httpFactoryCalls = 0;
        final service = serviceWith(
          registry: registryWith(adapter),
          httpClientFactory: () {
            httpFactoryCalls++;
            return _RecordingTransport(
              (_, _, _) => Future.error(StateError('must not be used')),
            );
          },
        );

        final usage = await service.readCliUsage('inst-anthropic');
        expect(usage, {
          'status': 'unsupported',
          'provider_instance_id': 'inst-anthropic',
          'provider_template_id': 'anthropic',
          'reason': 'no_usage_adapter_for_template',
        });
        expect(secrets.readCount, 0);
        expect(adapter.fetchCount, 0);
        expect(httpFactoryCalls, 0);
      },
    );

    test(
      'deleted or unknown instance reports unsupported with no fetch, credential lookup, or old reading',
      () async {
        repo.createInstance(_instance('inst-gone'));
        final adapter = _ScriptedAdapter(
          onFetch: (_) async => _snapshot(instanceId: 'inst-gone'),
        );
        final service = serviceWith(registry: registryWith(adapter));
        expect((await service.readCliUsage('inst-gone'))['status'], 'available');
        final readsBefore = secrets.readCount;

        repo.delete('inst-gone');
        final usage = await service.readCliUsage('inst-gone');
        expect(usage, {
          'status': 'unsupported',
          'provider_instance_id': 'inst-gone',
          'reason': 'provider_instance_not_found',
        });
        expect(secrets.readCount, readsBefore);
        expect(adapter.fetchCount, 1);
        expect(usage.containsKey('windows'), isFalse);
        expect(usage.containsKey('age_seconds'), isFalse);
      },
    );
  });

  group('cache validation and races', () {
    test(
      'configuration or credential revision change invalidates the cached reading',
      () async {
        repo.createInstance(_instance('inst-rev'));
        var fail = false;
        final adapter = _ScriptedAdapter(
          onFetch: (_) async {
            if (fail) throw const ProviderUsageAuthException();
            return _snapshot(instanceId: 'inst-rev', source: 'rev-1');
          },
        );
        final service = serviceWith(registry: registryWith(adapter));
        expect((await service.readCliUsage('inst-rev'))['status'], 'available');

        final current = repo.findById('inst-rev')!;
        repo.update(current.copyWith(configRevision: 2));
        fail = true;
        final rotated = await service.readCliUsage('inst-rev');
        expect(rotated['status'], 'not_fetched');
        expect(rotated['attempt_failure'], 'auth_required');
        expect(rotated.containsKey('windows'), isFalse);

        // A successful read under the new revision is published.
        repo.update(current.copyWith(configRevision: 2, credentialRevision: 2));
        fail = false;
        final recovered = await service.readCliUsage('inst-rev');
        expect(recovered['status'], 'available');
        expect(recovered['cached'], isFalse);
      },
    );

    test(
      'overlapping client refreshes preserve the newest completion',
      () async {
        repo.createInstance(_instance('inst-order'));
        final pendingA = Completer<ProviderUsageSnapshot>();
        final pendingB = Completer<ProviderUsageSnapshot>();
        var call = 0;
        final adapter = _ScriptedAdapter(
          onFetch: (_) {
            call++;
            return call == 1 ? pendingA.future : pendingB.future;
          },
        );
        final service = serviceWith(registry: registryWith(adapter));

        final first = service.getUsage(instanceId: 'inst-order');
        final second = service.getUsage(instanceId: 'inst-order');
        pendingB.complete(_snapshot(instanceId: 'inst-order', source: 'B'));
        await second;
        pendingA.complete(_snapshot(instanceId: 'inst-order', source: 'A'));
        await first;

        adapter.onFetch = (_) async => throw const ProviderUsageAuthException();
        final fallback = await service.readCliUsage('inst-order');
        expect(fallback['status'], 'available');
        expect(fallback['cached'], isTrue);
        expect(fallback['source'], 'B');
      },
    );

    test(
      'a completion after rotation cannot publish and the newer reading wins',
      () async {
        repo.createInstance(_instance('inst-rotate'));
        final pendingOld = Completer<ProviderUsageSnapshot>();
        var call = 0;
        final adapter = _ScriptedAdapter(
          onFetch: (_) {
            call++;
            if (call == 1) return pendingOld.future;
            return Future.value(_snapshot(instanceId: 'inst-rotate', source: 'new'));
          },
        );
        final service = serviceWith(registry: registryWith(adapter));
        final oldAttempt = service.readCliUsage('inst-rotate');

        final current = repo.findById('inst-rotate')!;
        repo.update(current.copyWith(configRevision: 2));
        final newRead = await service.readCliUsage('inst-rotate');
        expect(newRead['status'], 'available');
        expect(newRead['cached'], isFalse);

        pendingOld.complete(_snapshot(instanceId: 'inst-rotate', source: 'old'));
        await oldAttempt;
        await _flush();

        adapter.onFetch = (_) async => throw const ProviderUsageAuthException();
        final fallback = await service.readCliUsage('inst-rotate');
        expect(fallback['source'], 'new');
      },
    );

    test(
      'revision rotation during an in-flight attempt blocks the cached fallback',
      () async {
        repo.createInstance(_instance('inst-mid-rotate'));
        var calls = 0;
        final adapter = _ScriptedAdapter(
          onFetch: (_) async {
            calls++;
            if (calls == 1) {
              return _snapshot(instanceId: 'inst-mid-rotate', source: 'rev-1');
            }
            final current = repo.findById('inst-mid-rotate')!;
            repo.update(current.copyWith(credentialRevision: 2));
            throw const ProviderUsageAuthException();
          },
        );
        final service = serviceWith(registry: registryWith(adapter));
        final first = await service.readCliUsage('inst-mid-rotate');
        expect(first['status'], 'available');
        expect(first['source'], 'rev-1');

        final rotated = await service.readCliUsage('inst-mid-rotate');
        expect(rotated['status'], 'not_fetched');
        expect(rotated['attempt_failure'], 'auth_required');
        expect(rotated.containsKey('windows'), isFalse);
        expect(rotated.containsKey('source'), isFalse);
      },
    );

    test(
      'deletion during an in-flight attempt answers unsupported instead of serving the old reading',
      () async {
        repo.createInstance(_instance('inst-mid-delete'));
        var calls = 0;
        final adapter = _ScriptedAdapter(
          onFetch: (_) async {
            calls++;
            if (calls == 1) {
              return _snapshot(instanceId: 'inst-mid-delete');
            }
            repo.delete('inst-mid-delete');
            throw const ProviderUsageAuthException();
          },
        );
        final service = serviceWith(registry: registryWith(adapter));
        expect(
          (await service.readCliUsage('inst-mid-delete'))['status'],
          'available',
        );

        final deleted = await service.readCliUsage('inst-mid-delete');
        expect(deleted, {
          'status': 'unsupported',
          'provider_instance_id': 'inst-mid-delete',
          'reason': 'provider_instance_not_found',
        });
      },
    );

    test(
      'memory-only cache is bounded to maxCachedInstances',
      () async {
        for (var i = 0; i < 3; i++) {
          repo.createInstance(_instance('inst-bound-$i'));
        }
        final adapter = _ScriptedAdapter(
          onFetch: (context) async =>
              _snapshot(instanceId: context.instanceId),
        );
        final service = serviceWith(
          registry: registryWith(adapter),
          maxCachedInstances: 2,
        );
        await service.readCliUsage('inst-bound-0');
        await service.readCliUsage('inst-bound-1');
        await service.readCliUsage('inst-bound-2');

        adapter.onFetch = (_) async => throw const ProviderUsageAuthException();
        // The earliest entry was evicted; the newest two remain.
        expect(
          (await service.readCliUsage('inst-bound-0'))['status'],
          'not_fetched',
        );
        expect(
          (await service.readCliUsage('inst-bound-1'))['cached'],
          isTrue,
        );
        expect(
          (await service.readCliUsage('inst-bound-2'))['cached'],
          isTrue,
        );
      },
    );
  });

  group('reset interaction and privacy', () {
    test(
      'effective reset invalidates the pre-reset reading and repopulates only on a valid refresh',
      () async {
        repo.createInstance(_instance('inst-reset'));
        var fetches = 0;
        final adapter = _ScriptedResetAdapter(
          onFetch: (_) async {
            fetches++;
            if (fetches > 2) {
              throw const ProviderUsageUnavailableException();
            }
            return _snapshot(
              instanceId: 'inst-reset',
              source: 'pre-reset',
              windows: const [
                ProviderUsageWindow(
                  type: ProviderUsageWindowType.weekly,
                  label: 'Weekly',
                  usedPercent: 100,
                  remainingPercent: 0,
                ),
              ],
              availableResets: 1,
            );
          },
          onReset: (_) async =>
              const ProviderUsageResetAdapterResult(ProviderUsageResetStatus.reset),
        );
        final service = serviceWith(registry: registryWith(adapter));
        expect((await service.readCliUsage('inst-reset'))['status'], 'available');

        final reset = await service.resetUsage(
          instanceId: 'inst-reset',
          idempotencyKey: 'reset-1',
        );
        expect(reset.status, ProviderUsageResetStatus.reset);
        expect(reset.refreshFailed, isTrue);
        final afterFailedRefresh = await service.readCliUsage('inst-reset');
        expect(afterFailedRefresh['status'], 'not_fetched');
        expect(afterFailedRefresh.containsKey('windows'), isFalse);

        // A second service whose reset refresh succeeds repopulates the cache.
        var refreshes = 0;
        final refreshed = _ScriptedResetAdapter(
          onFetch: (_) async {
            if (refreshes == 0) {
              return _snapshot(
                instanceId: 'inst-reset',
                source: 'preflight',
                windows: const [
                  ProviderUsageWindow(
                    type: ProviderUsageWindowType.weekly,
                    label: 'Weekly',
                    usedPercent: 100,
                    remainingPercent: 0,
                  ),
                ],
                availableResets: 1,
              );
            }
            refreshes++;
            return _snapshot(instanceId: 'inst-reset', source: 'refresh-ok');
          },
          onReset: (_) async {
            refreshes++;
            return const ProviderUsageResetAdapterResult(
              ProviderUsageResetStatus.reset,
            );
          },
        );
        final service2 = serviceWith(registry: registryWith(refreshed));
        expect(
          (await service2.readCliUsage('inst-reset'))['status'],
          'available',
        );
        final reset2 = await service2.resetUsage(
          instanceId: 'inst-reset',
          idempotencyKey: 'reset-2',
        );
        expect(reset2.status, ProviderUsageResetStatus.reset);
        refreshed.onFetch = (_) async =>
            throw const ProviderUsageAuthException();
        final fallback = await service2.readCliUsage('inst-reset');
        expect(fallback['cached'], isTrue);
        expect(fallback['source'], 'refresh-ok');
      },
    );

    test(
      'credential lookup failures and adapter exceptions never leak sentinel values into logs or output',
      () async {
        repo.createInstance(_instance('inst-privacy'));
        final records = <LogRecord>[];
        final sub = Logger.root.onRecord.listen(records.add);
        addTearDown(sub.cancel);

        secrets.readError = Exception('vault exploded $_sentinelApiKey');
        final service = serviceWith(
          registry: registryWith(_ScriptedAdapter()),
        );
        final usage = await service.readCliUsage('inst-privacy');
        expect(usage['status'], 'not_fetched');
        expect(usage['attempt_failure'], 'failed');
        final getResult = await service.getUsage(instanceId: 'inst-privacy');
        expect(getResult.status, ProviderUsageResultStatus.failed);
        expect(usage.toString().contains(_sentinelApiKey), isFalse);
        expect((getResult.message ?? '').contains(_sentinelApiKey), isFalse);

        secrets.readError = null;
        repo.createInstance(
          _instance('inst-privacy-chatgpt', templateId: 'openai-codex'),
        );
        await secrets.write(
          'inst-privacy-chatgpt',
          const SecretRecord(
            instanceId: 'inst-privacy-chatgpt',
            accessToken: _sentinelTask,
            authMethod: ProviderAuthMethod.deviceCode,
          ),
        );
        final transport = _RecordingTransport(
          (_, _, _) => Future.error(Exception('boom $_sentinelApiKey')),
        );
        final service2 = serviceWith(
          registry: registryWith(ChatGptUsageAdapter()),
          httpClientFactory: () => transport,
          cliDeadline: const Duration(milliseconds: 200),
        );
        final usage2 = await service2.readCliUsage('inst-privacy-chatgpt');
        expect(usage2['status'], 'not_fetched');
        expect(usage2['attempt_failure'], 'unavailable');

        final logged = records.map((r) => r.message).join('\n');
        expect(logged.contains(_sentinelApiKey), isFalse);
        expect(logged.contains(_sentinelTask), isFalse);
        expect(jsonEncode(usage2).contains(_sentinelApiKey), isFalse);
        expect(jsonEncode(usage2).contains(_sentinelTask), isFalse);
      },
    );

    test(
      'usage success and failure leave instance status and revisions untouched',
      () async {
        repo.createInstance(_instance('inst-ready'));
        var fail = false;
        final adapter = _ScriptedAdapter(
          onFetch: (_) async {
            if (fail) throw const ProviderUsageUnavailableException();
            return _snapshot(instanceId: 'inst-ready');
          },
        );
        final service = serviceWith(registry: registryWith(adapter));
        await service.readCliUsage('inst-ready');
        var current = repo.findById('inst-ready')!;
        expect(current.status, InstanceStatus.ready);
        expect(current.configRevision, 1);
        expect(current.credentialRevision, 1);

        fail = true;
        await service.readCliUsage('inst-ready');
        current = repo.findById('inst-ready')!;
        expect(current.status, InstanceStatus.ready);
        expect(current.configRevision, 1);
        expect(current.credentialRevision, 1);
      },
    );
  });
}
