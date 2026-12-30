import 'dart:async';

import 'package:logging/logging.dart';

import '../../capabilities/image/image_worker.dart';
import '../../core/provider_runtime/runtime_recovery_exception.dart';
import '../adapters/provider_request_cancelled_exception.dart';
import '../adapters/rate_limited_llm_adapter.dart';
import 'post_boundary_usage_reservation.dart';
import 'runner_compaction_orchestrator.dart';

/// Wraps one turn stream so cancelling it finalizes an undispatched usage
/// reservation and detaches the inner generator unwind: Stop acknowledgement
/// never awaits the unwind, and a generator that resumes after cancel and
/// throws cannot crash the daemon zone (its error is contained here).
class CancellableTurnStream {
  CancellableTurnStream({
    required RunnerCompactionOrchestrator Function() compaction,
    required String Function() sessionIdOf,
    Logger? logger,
  }) : _compaction = compaction,
       _sessionIdOf = sessionIdOf,
       _logger = logger ?? Logger('RunnerCoordinator');

  final RunnerCompactionOrchestrator Function() _compaction;
  final String Function() _sessionIdOf;
  final Logger _logger;

  Future<void> _detachedUnwind = Future<void>.value();

  /// Completes once the most recently cancelled turn stream has unwound.
  Future<void> get detachedUnwind => _detachedUnwind;

  Stream<String> wrap(
    Stream<String> source, {
    required StreamReservationHolder holder,
  }) {
    late StreamController<String> controller;
    StreamSubscription<String>? sub;

    controller = StreamController<String>(
      onListen: () {
        sub = source.listen(
          (data) => controller.add(data),
          onError: (Object e, StackTrace st) => controller.addError(e, st),
          onDone: () => controller.close(),
        );
      },
      onCancel: () {
        if (!holder.confirmed) {
          final res = holder.dispatchedReservation;
          if (res != null) {
            holder.dispatchedReservation = null;
            _compaction().finalizeReservation(res, 'no_provider_usage');
          }
        }
        // Stop acknowledgement must not await generator unwind (F3), so the
        // inner cancel future is detached. A generator suspended at an await
        // (for example a 429 `waitForRetry`) resumes after cancel and may
        // throw; that error completes this future with no listener. Contain
        // it here so a stopped run can never crash the daemon zone.
        final pending = sub?.cancel();
        if (pending != null) {
          _detachedUnwind = pending.then<void>(
            (_) {},
            onError: _reportDetachedUnwindError,
          );
        }
      },
    );
    return controller.stream;
  }

  static bool _isCancellationUnwindError(Object error) =>
      error is RuntimeRecoveryCancelled ||
      error is RateLimitCancelled ||
      error is ProviderRequestCancelledException ||
      error is ImageProcessingCancelled;

  void _reportDetachedUnwindError(Object error, StackTrace stack) {
    // Cancellation signals are the expected end of a stopped run.
    if (_isCancellationUnwindError(error)) return;
    // Real failures still surface. Log the type only: error payloads can
    // carry provider bodies or user content and must not enter logs.
    _logger.severe(
      'Cancelled turn stream failed while unwinding for session '
      '${_sessionIdOf()}: ${error.runtimeType}',
      null,
      stack,
    );
  }
}
