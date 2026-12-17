import 'dart:async';
import 'dart:math';

import 'provider_dispatch_hold_repository.dart';

/// Per-`provider_instance_id` sliding-window rate limiter (Plan 30 §6.3).
///
/// Keeps a rolling list of request timestamps within the last minute for each
/// instance. Before invoking the LLM, the caller asks for a [Permit]. If the
/// window is full, the limiter reports how long to wait and provides a
/// cancellable future that resolves when a slot opens.
///
/// - `0` requests/minute means unlimited: [acquire] returns a granted permit
///   immediately.
/// - Each instance is isolated: a rate-limited instance never blocks a
///   different instance.
/// - Cancelling the returned future (e.g. on stop or provider change) aborts
///   the wait without leaking state.
class ProviderRateLimiter {
  /// Per-instance rolling timestamps of accepted requests.
  final Map<String, List<DateTime>> _windows = {};

  /// Per-instance ordinary throttle cooldowns observed from upstream 429s.
  ///
  /// In memory only and per process, exactly as before: an ordinary retryable
  /// throttle is not durable provider state, is not restored by a rebuilt
  /// runtime, and never changes how a pending turn is woken.
  final Map<String, DateTime> _cooldowns = {};

  /// In-process projection of the durable validated usage-window hold. Only a
  /// validated provider usage reset is durable provider state.
  final Map<String, DateTime> _usageHolds = {};

  /// Durable provider-instance hold owner for a validated usage-window reset.
  /// When present, the hold is restored before admission and survives a stop
  /// or a daemon restart.
  final ProviderDispatchHoldRepository? holdRepository;

  /// Optional override of the configured limit, keyed by instance id. Useful
  /// for tests and for forcing a synthetic ceiling.
  final Map<String, int> _overrides = {};

  final DateTime Function() _now;
  final Random _random;

  ProviderRateLimiter({
    DateTime Function()? now,
    Random? random,
    this.holdRepository,
  }) : _now = now ?? DateTime.now,
       _random = random ?? Random();

  /// Remaining duration of any admission hold (ordinary cooldown or usage
  /// window), or null when none.
  Duration? activeHold(String providerInstanceId) {
    final until = _activeCooldown(providerInstanceId);
    if (until == null) return null;
    final remaining = until.difference(_now());
    return remaining.isNegative ? null : remaining;
  }

  /// Remaining duration of the validated usage-window hold, or null.
  Duration? usageHold(String providerInstanceId) {
    final until = usageHoldUntil(providerInstanceId);
    if (until == null) return null;
    final remaining = until.difference(_now());
    return remaining.isNegative ? null : remaining;
  }

  /// Absolute UTC instant of the validated usage-window hold, or null.
  DateTime? usageHoldUntil(String providerInstanceId) {
    final inMemory = _usageHolds[providerInstanceId];
    if (inMemory != null && !inMemory.isAfter(_now())) {
      _usageHolds.remove(providerInstanceId);
    }
    final memory = _usageHolds[providerInstanceId];
    final persisted = holdRepository?.activeHoldUntil(providerInstanceId);
    if (persisted == null) return memory;
    if (memory == null || persisted.isAfter(memory)) return persisted;
    return memory;
  }

  /// Whether the instance is currently locally rate-limited (rpm > 0).
  bool isLimited(String providerInstanceId, int requestsPerMinute) {
    return effectiveLimit(providerInstanceId, requestsPerMinute) > 0;
  }

  /// Effective limit: explicit override wins, else the configured rpm.
  int effectiveLimit(String providerInstanceId, int requestsPerMinute) {
    final override = _overrides[providerInstanceId];
    if (override != null) return override;
    return requestsPerMinute;
  }

  /// Override the configured limit for an instance (tests / runtime ceilings).
  void overrideLimit(String providerInstanceId, int limit) {
    if (limit < 0) {
      throw ArgumentError(
        'Rate limit override must be >= 0 (0 = unlimited). Got $limit.',
      );
    }
    _overrides[providerInstanceId] = limit;
  }

  /// Clears the override for an instance (falls back to configured rpm).
  void clearOverride(String providerInstanceId) {
    _overrides.remove(providerInstanceId);
  }

  /// Attempts to acquire a permit for [providerInstanceId].
  ///
  /// Returns a [Permit] immediately when:
  /// - the configured limit is `0` (unlimited), or
  /// - there is room in the current 1-minute window.
  ///
  /// Otherwise returns a [Permit] with `granted = false` and [Permit.retryAfter]
  /// describing how long to wait. Use [waitForSlot] to block until a slot opens.
  Permit tryAcquire(String providerInstanceId, int requestsPerMinute) {
    final cooldown = _activeCooldown(providerInstanceId);
    if (cooldown != null) {
      final retryAfter = cooldown.difference(_now());
      return Permit(
        providerInstanceId: providerInstanceId,
        granted: false,
        retryAfter: retryAfter.isNegative ? Duration.zero : retryAfter,
      );
    }
    final limit = effectiveLimit(providerInstanceId, requestsPerMinute);
    if (limit <= 0) {
      return Permit.granted(providerInstanceId);
    }
    final now = _now();
    final windowStart = now.subtract(const Duration(minutes: 1));
    final window = (_windows[providerInstanceId] ?? const <DateTime>[])
        .where((t) => t.isAfter(windowStart))
        .toList();
    if (window.length < limit) {
      window.add(now);
      _windows[providerInstanceId] = window;
      return Permit.granted(providerInstanceId);
    }
    // Window is full: the oldest accepted request determines when a slot
    // opens.
    final oldest = window.reduce((a, b) => a.isBefore(b) ? a : b);
    final opensAt = oldest.add(const Duration(minutes: 1));
    final retryAfter = opensAt.difference(now);
    return Permit(
      providerInstanceId: providerInstanceId,
      granted: false,
      retryAfter: retryAfter.isNegative ? Duration.zero : retryAfter,
    );
  }

  /// Waits until a slot opens for [providerInstanceId], then records a request
  /// and returns a granted permit. The wait is cancellable: if [cancelToken]
  /// completes or [isCancelled] becomes true first, a [Permit.cancelled] is
  /// returned, no request is recorded, and no permit is granted.
  ///
  /// [isCancelled] is checked before every acquisition attempt so a caller
  /// whose cancellation completed synchronously (a closed publication scope)
  /// cannot slip through the first or a later slot check.
  ///
  /// A provider-instance hold is enforced even when the configured RPM limit is
  /// zero: unlimited local throughput never means an unlimited account window.
  ///
  /// A small jitter (0–500 ms) is added to the wait to desynchronize multiple
  /// sessions hitting the same provider at the same instant (Plan 30 §7.2).
  Future<Permit> waitForSlot(
    String providerInstanceId,
    int requestsPerMinute, {
    Future<void>? cancelToken,
    bool Function()? isCancelled,
  }) async {
    while (true) {
      if (isCancelled?.call() ?? false) {
        return Permit.cancelled(providerInstanceId);
      }
      final permit = tryAcquire(providerInstanceId, requestsPerMinute);
      if (permit.granted) return permit;

      // Jitter desynchronizes an ordinary throttle herd, while a validated
      // provider reset is waited for exactly so its deadline is not shifted.
      final jitterMs = usageHold(providerInstanceId) != null
          ? 0
          : _random.nextInt(500);
      final wait = permit.retryAfter + Duration(milliseconds: jitterMs);

      if (cancelToken == null) {
        await Future.delayed(wait);
      } else {
        // Race the delay against cancellation.
        final raceCompleter = Completer<void>();
        final timer = Timer(wait, () {
          if (!raceCompleter.isCompleted) raceCompleter.complete();
        });
        bool cancelled = false;
        cancelToken.whenComplete(() {
          cancelled = true;
          if (!raceCompleter.isCompleted) raceCompleter.complete();
        });
        try {
          await raceCompleter.future;
        } finally {
          timer.cancel();
        }
        if (cancelled) {
          return Permit.cancelled(providerInstanceId);
        }
      }
    }
  }

  /// Records an ordinary provider throttle cooldown for this process only.
  ///
  /// Legacy semantics are unchanged: it is never durable, never restored by a
  /// rebuilt runtime, and never treated as a usage-window hold.
  void recordProviderCooldown(String providerInstanceId, Duration retryAfter) {
    final until = _now().add(retryAfter);
    final current = _activeCooldown(providerInstanceId);
    if (current == null || until.isAfter(current)) {
      _cooldowns[providerInstanceId] = until;
    }
  }

  /// Records the validated usage-window hold until one canonical UTC instant.
  ///
  /// The hold is durable provider state: it is never shortened by a later
  /// shorter hint, never cleared by a session stop or route change, and is
  /// restored before admission by a reconstructed runtime. Returns the
  /// effective hold instant, which is the later of the stored and new instant.
  DateTime recordUsageHoldUntil(String providerInstanceId, DateTime until) {
    final target = until.toUtc();
    final current = usageHoldUntil(providerInstanceId);
    final effective = current != null && current.isAfter(target)
        ? current
        : target;
    _usageHolds[providerInstanceId] = effective;
    holdRepository?.holdUntil(providerInstanceId, effective);
    return effective;
  }

  DateTime? _activeCooldown(String providerInstanceId) {
    final until = _cooldowns[providerInstanceId];
    if (until != null && !until.isAfter(_now())) {
      _cooldowns.remove(providerInstanceId);
    }
    final cooldown = _cooldowns[providerInstanceId];
    final usage = usageHoldUntil(providerInstanceId);
    if (usage == null) return cooldown;
    if (cooldown == null || usage.isAfter(cooldown)) return usage;
    return cooldown;
  }

  /// Clears the local sliding window and ordinary throttle cooldowns (used on
  /// stop, failover, or tests). A validated usage-window hold is provider
  /// state and is never cleared here.
  void reset([String? providerInstanceId]) {
    if (providerInstanceId == null) {
      _windows.clear();
      _cooldowns.clear();
    } else {
      _windows.remove(providerInstanceId);
      _cooldowns.remove(providerInstanceId);
    }
  }
}

/// Result of a rate-limit acquisition attempt.
class Permit {
  final String providerInstanceId;
  final bool granted;
  final bool cancelled;
  final Duration retryAfter;

  const Permit({
    required this.providerInstanceId,
    required this.granted,
    this.cancelled = false,
    this.retryAfter = Duration.zero,
  });

  const Permit.granted(String providerInstanceId)
    : this(providerInstanceId: providerInstanceId, granted: true);

  const Permit.cancelled(String providerInstanceId)
    : this(
        providerInstanceId: providerInstanceId,
        granted: false,
        cancelled: true,
      );
}
