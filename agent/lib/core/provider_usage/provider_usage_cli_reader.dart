/// Daemon-owned live read, last-good cache, and allowlisted CLI projection for
/// provider account usage (Task 662 O1/O2/O5).
///
/// Separated from [ProviderUsageService] so the client-facing
/// `provider.usage.get` path and the CLI path share one adapter/registry
/// authority while keeping independent freshness and lifecycle rules:
///
///   • The CLI read is a bounded live attempt (one monotonic deadline covering
///     credential resolution, adapter fetch, any sequential detail request, and
///     body reads). Expiry aborts the attempt-owned transport and never waits
///     for hung cleanup.
///   • Only successful readings enter the daemon-memory cache, tagged with the
///     instance configuration and credential revisions.
///   • A failed live attempt falls back to the last-good reading with its
///     unchanged `fetched_at`, nonnegative `age_seconds`, and `stale` after the
///     freshness threshold; without a reading it reports `not_fetched` with
///     the typed live failure. No reading is invented and failures never
///     refresh age.
///   • Concurrent same-instance reads share one attempt without restarting its
///     deadline, and queued network work across instances is bounded and never
///     starts after its budget is spent.
///   • The projection is an allowlist: reset counts only, no credit ids, raw
///     bodies, headers, account ids, or arbitrary exception text.
library;

import 'dart:async';
import 'dart:collection';

import 'package:logging/logging.dart';

import '../provider_runtime/provider_instance.dart';
import '../provider_runtime/provider_instance_repository.dart';
import '../provider_runtime/secret_record.dart';
import '../provider_runtime/secret_store.dart';
import 'provider_usage_adapter.dart';
import 'provider_usage_cli_contract.dart';
import 'provider_usage_models.dart';

/// Sequence-guarded last-good reading for one instance (daemon memory only).
class _CachedReading {
  final ProviderUsageSnapshot snapshot;
  final int configRevision;
  final int credentialRevision;

  const _CachedReading({
    required this.snapshot,
    required this.configRevision,
    required this.credentialRevision,
  });
}

/// One live CLI attempt, shared by coalesced same-instance callers.
class _LiveAttempt {
  final int anchorEpoch;
  final int configRevision;
  final int credentialRevision;
  final Future<_LiveOutcome> future;

  const _LiveAttempt({
    required this.anchorEpoch,
    required this.configRevision,
    required this.credentialRevision,
    required this.future,
  });
}

class _LiveOutcome {
  final ProviderUsageSnapshot? snapshot;
  final String? failureCode;

  const _LiveOutcome.success(this.snapshot) : failureCode = null;
  const _LiveOutcome.failure(this.failureCode) : snapshot = null;
}

/// Coordinates the daemon-side CLI usage contract.
class ProviderUsageCliReader {
  ProviderUsageCliReader({
    required ProviderInstanceRepository instanceRepository,
    required SecretStore secretStore,
    required ProviderUsageRegistry registry,
    required ProviderUsageHttpClient Function() httpClientFactory,
    DateTime Function()? now,
    this.deadline = providerUsageCliDeadline,
    this.freshness = providerUsageCliFreshness,
    this.maxConcurrentReads = providerUsageCliMaxConcurrentReads,
    this.maxCachedInstances = providerUsageCliMaxCachedInstances,
  }) : _instanceRepository = instanceRepository,
       _secretStore = secretStore,
       _registry = registry,
       _httpClientFactory = httpClientFactory,
       _now = now ?? _systemUtcNow;

  final ProviderInstanceRepository _instanceRepository;
  final SecretStore _secretStore;
  final ProviderUsageRegistry _registry;
  final ProviderUsageHttpClient Function() _httpClientFactory;
  final DateTime Function() _now;
  final Duration deadline;
  final Duration freshness;
  final int maxConcurrentReads;
  final int maxCachedInstances;

  final _log = Logger('ProviderUsageCliReader');
  final LinkedHashMap<String, _CachedReading> _cache =
      LinkedHashMap<String, _CachedReading>();
  final Map<String, _LiveAttempt> _live = {};
  final Map<String, int> _epochs = {};
  final Map<String, int> _publicationSequence = {};
  int _activeLive = 0;
  final Queue<_SlotWaiter> _slotWaiters = Queue<_SlotWaiter>();

  static DateTime _systemUtcNow() => DateTime.now().toUtc();

  /// Current invalidation epoch of one instance.
  ///
  /// Bumped on every effective reset so an older completion can never replace
  /// a newer reading.
  int epochOf(String instanceId) => _epochs[instanceId] ?? 0;

  /// Allocates a publication sequence for a successful read that starts now.
  ///
  /// An older completion can never replace a newer reading because publication
  /// requires a strictly newer sequence for the instance.
  int beginPublication(String instanceId) {
    final next = (_publicationSequence[instanceId] ?? 0) + 1;
    _publicationSequence[instanceId] = next;
    return next;
  }

  /// Invalidates the last-good reading and any in-flight publication authority
  /// for [instanceId] (used after an effective reset).
  void invalidate(String instanceId) {
    _epochs[instanceId] = (_epochs[instanceId] ?? 0) + 1;
    _cache.remove(instanceId);
  }

  /// Performs one bounded live CLI usage read and returns the allowlisted
  /// projection.
  ///
  /// Never throws: absent/deleted instances and adapter-less templates answer
  /// `unsupported` with zero credential or network I/O; live failures answer
  /// from the last-good reading or `not_fetched`.
  Future<Map<String, dynamic>> read(String instanceId) async {
    final instance = _instanceRepository.findById(instanceId);
    if (instance == null) {
      _cache.remove(instanceId);
      return <String, dynamic>{
        'status': ProviderUsageCliProjection.statusUnsupported,
        'provider_instance_id': instanceId,
        'reason': ProviderUsageCliProjection.reasonInstanceNotFound,
      };
    }

    if (_registry.adapterFor(instance.templateId) == null) {
      return <String, dynamic>{
        'status': ProviderUsageCliProjection.statusUnsupported,
        'provider_instance_id': instanceId,
        'provider_template_id': instance.templateId,
        'reason': ProviderUsageCliProjection.reasonNoAdapterForTemplate,
      };
    }

    // Drop a reading whose identity or revisions no longer match before any
    // fallback can serve it.
    final cached = _cache[instanceId];
    if (cached != null && !_matches(cached, instance)) {
      _cache.remove(instanceId);
    }

    final attempt = _attemptFor(instance);
    final outcome = await attempt.future;
    return _project(instance, outcome);
  }

  _LiveAttempt _attemptFor(ProviderInstance instance) {
    final existing = _live[instance.id];
    if (existing != null &&
        existing.configRevision == instance.configRevision &&
        existing.credentialRevision == instance.credentialRevision) {
      return existing;
    }

    final anchorEpoch = epochOf(instance.id);
    final startedAt = _now();
    final future = _runAttempt(
      instance,
      anchorEpoch: anchorEpoch,
      startedAt: startedAt,
      configRevision: instance.configRevision,
      credentialRevision: instance.credentialRevision,
    );
    final attempt = _LiveAttempt(
      anchorEpoch: anchorEpoch,
      configRevision: instance.configRevision,
      credentialRevision: instance.credentialRevision,
      future: future,
    );
    _live[instance.id] = attempt;
    future.whenComplete(() {
      if (identical(_live[instance.id], attempt)) {
        _live.remove(instance.id);
      }
    });
    return attempt;
  }

  Future<_LiveOutcome> _runAttempt(
    ProviderInstance instance, {
    required int anchorEpoch,
    required DateTime startedAt,
    required int configRevision,
    required int credentialRevision,
  }) async {
    final sequence = beginPublication(instance.id);
    final stopwatch = Stopwatch()..start();
    final acquired = await _acquireSlot(stopwatch);
    if (!acquired) {
      return const _LiveOutcome.failure(
        ProviderUsageCliProjection.failureTimeout,
      );
    }
    final remaining = deadline - stopwatch.elapsed;
    if (remaining <= Duration.zero) {
      _releaseSlot();
      return const _LiveOutcome.failure(
        ProviderUsageCliProjection.failureTimeout,
      );
    }
    try {
      return await _executeAttempt(
        instance,
        anchorEpoch: anchorEpoch,
        publicationSequence: sequence,
        attemptBudget: remaining,
      );
    } finally {
      _releaseSlot();
    }
  }

  /// Runs one explicit Client refresh under the same cross-instance in-flight
  /// bound as CLI reads. Unlike a CLI read the refresh has no CLI deadline: it
  /// queues until a slot frees, and a CLI waiter whose own budget expires while
  /// this refresh holds the slot returns a typed timeout without starting work.
  Future<T> runClientFetch<T>(Future<T> Function() action) async {
    while (_activeLive >= maxConcurrentReads) {
      final waiter = _SlotWaiter(Stopwatch());
      _slotWaiters.add(waiter);
      final granted = await waiter.completer.future;
      if (granted) {
        try {
          return await action();
        } finally {
          _releaseSlot();
        }
      }
    }
    _activeLive++;
    try {
      return await action();
    } finally {
      _releaseSlot();
    }
  }

  Future<bool> _acquireSlot(Stopwatch stopwatch) async {
    if (_activeLive < maxConcurrentReads) {
      _activeLive++;
      return true;
    }
    final remaining = deadline - stopwatch.elapsed;
    if (remaining <= Duration.zero) return false;
    final waiter = _SlotWaiter(stopwatch);
    _slotWaiters.add(waiter);
    waiter.timer = Timer(remaining, () {
      if (!waiter.completer.isCompleted) {
        _slotWaiters.remove(waiter);
        waiter.completer.complete(false);
      }
    });
    final granted = await waiter.completer.future;
    waiter.timer?.cancel();
    return granted;
  }

  void _releaseSlot() {
    while (_slotWaiters.isNotEmpty) {
      final next = _slotWaiters.removeFirst();
      if (next.completer.isCompleted) continue;
      // A queued attempt whose own budget is already spent must never start
      // network work; it receives a typed timeout instead of a slot.
      if (next.stopwatch.elapsed >= deadline) {
        next.completer.complete(false);
        continue;
      }
      // Keep the slot counted for the granted attempt.
      next.completer.complete(true);
      return;
    }
    _activeLive--;
  }

  Future<_LiveOutcome> _executeAttempt(
    ProviderInstance instance, {
    required int anchorEpoch,
    required int publicationSequence,
    required Duration attemptBudget,
  }) async {
    final attemptTransport = _AttemptHttpClient(
      _httpClientFactory,
      onAbort: () {},
    );

    SecretRecord? credential;
    try {
      credential = _secretStore.read(instance.id);
    } catch (_) {
      // A credential/config lookup failure is typed and contained; the real
      // exception value (which may echo secrets) never reaches a message/log.
      _log.fine('Usage credential lookup failed for instance ${instance.id}');
      return const _LiveOutcome.failure(
        ProviderUsageCliProjection.failureFailed,
      );
    }

    final context = ProviderUsageContext(
      instanceId: instance.id,
      templateId: instance.templateId,
      baseUrl: instance.effectiveBaseUrl ?? '',
      credential: credential,
      httpClientFactory: () => attemptTransport,
    );
    final adapter = _registry.adapterFor(instance.templateId)!;
    if (!adapter.canFetch(context)) {
      return const _LiveOutcome.failure(
        ProviderUsageCliProjection.failureAuthRequired,
      );
    }

    if (attemptBudget <= Duration.zero) {
      attemptTransport._abort();
      return const _LiveOutcome.failure(
        ProviderUsageCliProjection.failureTimeout,
      );
    }

    final result = Completer<_LiveOutcome>();
    final timer = Timer(attemptBudget, () {
      if (result.isCompleted) return;
      attemptTransport._abort();
      result.complete(
        const _LiveOutcome.failure(ProviderUsageCliProjection.failureTimeout),
      );
    });

    Future<void>.microtask(() async {
      try {
        final snapshot = await adapter.fetch(context);
        if (result.isCompleted) return;
        timer.cancel();
        attemptTransport._abortIfOpen();
        _publish(
          instance,
          snapshot,
          anchorEpoch: anchorEpoch,
          publicationSequence: publicationSequence,
        );
        result.complete(_LiveOutcome.success(snapshot));
      } on ProviderUsageAuthException {
        if (result.isCompleted) return;
        timer.cancel();
        attemptTransport._abortIfOpen();
        result.complete(
          const _LiveOutcome.failure(
            ProviderUsageCliProjection.failureAuthRequired,
          ),
        );
      } on ProviderUsageUnavailableException {
        if (result.isCompleted) return;
        timer.cancel();
        attemptTransport._abortIfOpen();
        result.complete(
          const _LiveOutcome.failure(
            ProviderUsageCliProjection.failureUnavailable,
          ),
        );
      } on ProviderUsageException {
        if (result.isCompleted) return;
        timer.cancel();
        attemptTransport._abortIfOpen();
        result.complete(
          const _LiveOutcome.failure(ProviderUsageCliProjection.failureFailed),
        );
      } catch (_) {
        if (result.isCompleted) return;
        timer.cancel();
        attemptTransport._abortIfOpen();
        _log.fine('Usage live read failed for instance ${instance.id}');
        result.complete(
          const _LiveOutcome.failure(ProviderUsageCliProjection.failureFailed),
        );
      }
    });

    return result.future;
  }

  /// Publishes a successful reading that was fetched outside a CLI attempt
  /// (for example a Client `provider.usage.get` refresh), under the same
  /// identity, revision, epoch, and sequence guards.
  void publish(
    ProviderInstance instance,
    ProviderUsageSnapshot snapshot, {
    required int anchorEpoch,
    required int publicationSequence,
  }) {
    _publish(
      instance,
      snapshot,
      anchorEpoch: anchorEpoch,
      publicationSequence: publicationSequence,
    );
  }

  void _publish(
    ProviderInstance instance,
    ProviderUsageSnapshot snapshot, {
    required int anchorEpoch,
    required int publicationSequence,
  }) {
    // Validate identity and revisions before publishing a successful read.
    final current = _instanceRepository.findById(instance.id);
    if (current == null ||
        current.templateId != instance.templateId ||
        current.configRevision != instance.configRevision ||
        current.credentialRevision != instance.credentialRevision) {
      return;
    }
    if (epochOf(instance.id) != anchorEpoch) return;
    // An older completion can never replace a newer reading.
    if (publicationSequence < (_publicationSequence[instance.id] ?? 0)) {
      return;
    }
    _cache.remove(instance.id);
    _cache[instance.id] = _CachedReading(
      snapshot: snapshot,
      configRevision: instance.configRevision,
      credentialRevision: instance.credentialRevision,
    );
    while (_cache.length > maxCachedInstances) {
      _cache.remove(_cache.keys.first);
    }
  }

  bool _matches(_CachedReading reading, ProviderInstance instance) =>
      reading.configRevision == instance.configRevision &&
      reading.credentialRevision == instance.credentialRevision;

  Map<String, dynamic> _project(
    ProviderInstance instance,
    _LiveOutcome outcome,
  ) {
    // Re-read the instance so a rotation or deletion that happened while the
    // live attempt was in flight can never serve the pre-change cache entry or
    // a reading for a deleted instance.
    final current = _instanceRepository.findById(instance.id);
    if (current == null) {
      _cache.remove(instance.id);
      return <String, dynamic>{
        'status': ProviderUsageCliProjection.statusUnsupported,
        'provider_instance_id': instance.id,
        'reason': ProviderUsageCliProjection.reasonInstanceNotFound,
      };
    }
    final snapshot = outcome.snapshot;
    if (snapshot != null) {
      final ageSeconds = _ageSeconds(snapshot);
      return _allowlist(
        current,
        snapshot,
        cached: false,
        ageSeconds: ageSeconds,
        stale: ageSeconds >= freshness.inSeconds,
      );
    }

    final reading = _cache[instance.id];
    if (reading != null &&
        _matches(reading, current) &&
        reading.snapshot.providerTemplateId == current.templateId) {
      final ageSeconds = _ageSeconds(reading.snapshot);
      return _allowlist(
        current,
        reading.snapshot,
        cached: true,
        ageSeconds: ageSeconds,
        stale: ageSeconds >= freshness.inSeconds,
        attemptFailure: outcome.failureCode,
      );
    }

    return <String, dynamic>{
      'status': ProviderUsageCliProjection.statusNotFetched,
      'cached': false,
      'provider_instance_id': current.id,
      'provider_template_id': current.templateId,
      if (outcome.failureCode != null)
        'attempt_failure': outcome.failureCode,
    };
  }

  int _ageSeconds(ProviderUsageSnapshot snapshot) {
    final age = _now().toUtc().difference(snapshot.fetchedAt.toUtc());
    return age.isNegative ? 0 : age.inSeconds;
  }

  /// The single allowlisted CLI projection. Reset credits appear as counts
  /// only; credit ids, raw bodies, headers, account ids, and extra diagnostic
  /// text never cross this boundary.
  Map<String, dynamic> _allowlist(
    ProviderInstance instance,
    ProviderUsageSnapshot snapshot, {
    required bool cached,
    int ageSeconds = 0,
    bool stale = false,
    String? attemptFailure,
  }) {
    return <String, dynamic>{
      'status': ProviderUsageCliProjection.statusAvailable,
      'cached': cached,
      'stale': stale,
      'age_seconds': ageSeconds,
      'provider_instance_id': snapshot.providerInstanceId,
      'provider_template_id': snapshot.providerTemplateId,
      'source': snapshot.source,
      'fetched_at': snapshot.fetchedAt.toUtc().toIso8601String(),
      if (snapshot.planName != null) 'plan_name': snapshot.planName,
      'windows': [
        for (final window in snapshot.windows)
          <String, dynamic>{
            'type': window.type,
            'label': window.label,
            'used_percent': ?window.usedPercent,
            'remaining_percent': ?window.remainingPercent,
            if (window.resetAt != null)
              'reset_at': window.resetAt!.toUtc().toIso8601String(),
            'detail': ?window.detail,
          },
      ],
      'available_resets': snapshot.availableResets,
      'applicable_resets': ?snapshot.applicableResets,
      if (snapshot.extraDetails.isNotEmpty)
        'extra_details': List<String>.from(snapshot.extraDetails),
      'attempt_failure': ?attemptFailure,
    };
  }
}

class _SlotWaiter {
  final Stopwatch stopwatch;
  final Completer<bool> completer = Completer<bool>();
  Timer? timer;

  _SlotWaiter(this.stopwatch);
}

/// Attempt-owned transport wrapper.
///
/// All HTTP clients created by the adapter during one live attempt route
/// through this wrapper, so expiry can abort every open transport and start no
/// further request from the attempt that already spent its budget.
class _AttemptHttpClient implements ProviderUsageHttpClient {
  _AttemptHttpClient(this._factory, {required this.onAbort});

  final ProviderUsageHttpClient Function() _factory;
  final void Function() onAbort;
  final List<ProviderUsageHttpClient> _clients = [];
  bool _aborted = false;

  @override
  Future<ProviderUsageHttpResponse> get(
    Uri url, {
    Map<String, String>? headers,
    Duration? timeout,
  }) {
    if (_aborted) {
      return Future.error(
        const ProviderUsageUnavailableException(
          'Usage read already timed out.',
        ),
      );
    }
    final client = _factory();
    _clients.add(client);
    if (_aborted) {
      client.close();
      return Future.error(
        const ProviderUsageUnavailableException(
          'Usage read already timed out.',
        ),
      );
    }
    return client.get(url, headers: headers, timeout: timeout);
  }

  @override
  Future<ProviderUsageHttpResponse> post(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Duration? timeout,
  }) {
    throw UnsupportedError('Usage reads are read-only.');
  }

  @override
  void close() => _abortIfOpen();

  void _abortIfOpen() {
    if (_aborted) return;
    _aborted = true;
    for (final client in _clients) {
      try {
        client.close();
      } catch (_) {}
    }
  }

  void _abort() {
    if (_aborted) return;
    _aborted = true;
    onAbort();
    for (final client in _clients) {
      try {
        client.close();
      } catch (_) {}
    }
  }
}
