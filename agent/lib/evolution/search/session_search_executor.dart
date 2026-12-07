import 'dart:async';
import 'dart:isolate';

import 'package:logging/logging.dart';
import 'package:sqlite3/sqlite3.dart';

import '../db/agent_state_database.dart';
import '../models/session_search.dart';
import 'session_search_query.dart';

/// Raised when a queued search was replaced by a newer one before it ran.
///
/// The replacement rule keeps at most one pending request, so a burst of typing
/// can never build a backlog of statements. The displaced request is answered
/// with this typed outcome instead of a result; the daemon turns it into a
/// counted lifecycle event and never into a user-visible failure message.
class SearchSupersededException implements Exception {
  const SearchSupersededException();

  @override
  String toString() => 'SearchSupersededException';
}

/// Raised when the worker could not serve the request at all.
class SearchFailedException implements Exception {
  final String reason;

  const SearchFailedException(this.reason);

  @override
  String toString() => 'SearchFailedException($reason)';
}

/// Executes one conversation search.
///
/// Two implementations exist: an in-process engine (used by the standalone CLI
/// and by tests) and [IsolateSessionSearchExecutor], which keeps the daemon's
/// canonical event pump free while a search runs. Callers only see this
/// interface, so the transport decision never reaches the protocol layer.
abstract class SessionSearchExecutor {
  Future<SessionSearchResult> search(SessionSearchRequest request);

  Future<void> dispose();
}

/// Runs the search on the calling isolate.
///
/// `package:sqlite3` executes statements synchronously on the isolate that owns
/// the connection, so this implementation stalls whatever else that isolate is
/// doing for the duration of the statement. The daemon never uses it on the
/// event pump; it exists for tests, the CLI, and the offline benchmark.
class InlineSessionSearchExecutor implements SessionSearchExecutor {
  final SessionSearchQueryEngine _engine;

  InlineSessionSearchExecutor(Database db)
    : _engine = SessionSearchQueryEngine(db);

  @override
  Future<SessionSearchResult> search(SessionSearchRequest request) async =>
      _engine.search(request);

  @override
  Future<void> dispose() async {}
}

/// One accepted search request, before or while it runs.
class SearchQueuedRequest {
  final int id;
  final SessionSearchRequest request;

  const SearchQueuedRequest({required this.id, required this.request});
}

/// Single-flight, newest-wins request queue.
///
/// Exactly one request is dispatched at a time. While it runs, one request may
/// wait; a newer submission replaces that waiting request, which is completed
/// with [SearchSupersededException]. Queue depth therefore never exceeds one,
/// and a caller can never be left without an outcome: every submitted request
/// ends in a result, a superseded outcome, or a failure.
///
/// The queue is transport-free so the rule can be proved deterministically; the
/// isolate executor and the tests both drive it through the same callbacks.
class SearchDispatchQueue {
  final void Function(SearchQueuedRequest request) _dispatch;

  SearchDispatchQueue({
    required void Function(SearchQueuedRequest request) dispatch,
  }) : _dispatch = dispatch;

  final Map<int, _QueueEntry> _entries = <int, _QueueEntry>{};
  int _nextId = 1;
  int? _inFlight;
  int? _pending;

  bool get isBusy => _inFlight != null;

  /// Number of requests accepted but not yet finished.
  int get pendingCount => _pending == null ? 0 : 1;

  Future<SessionSearchResult> submit(SessionSearchRequest request) {
    final id = _nextId++;
    final entry = _QueueEntry(id, request, Completer<SessionSearchResult>());
    _entries[id] = entry;
    if (_inFlight == null) {
      _inFlight = id;
      _dispatch(SearchQueuedRequest(id: id, request: request));
      return entry.completer.future;
    }
    final displaced = _pending;
    _pending = id;
    if (displaced != null) {
      final displacedEntry = _entries[displaced];
      if (displacedEntry != null) {
        _settleEntry(displacedEntry, error: const SearchSupersededException());
      }
    }
    return entry.completer.future;
  }

  /// Completes the in-flight request and starts the pending one.
  void settle(int id, SessionSearchResult result) {
    final entry = _entries[id];
    if (entry == null) return;
    if (_inFlight == id) {
      _inFlight = null;
      _settleEntry(entry, result: result);
      _dispatchPending();
      return;
    }
    // A superseded request can still report back; it must not resurrect.
    if (_pending == id) _pending = null;
    _settleEntry(entry, result: result);
  }

  /// Fails the in-flight request and starts the pending one.
  void reject(int id, Object error) {
    final entry = _entries[id];
    if (entry == null) return;
    if (_inFlight != id) return;
    _inFlight = null;
    _settleEntry(
      entry,
      error:
          error is SearchFailedException || error is SearchSupersededException
          ? error
          : SearchFailedException(error.runtimeType.toString()),
    );
    _dispatchPending();
  }

  /// Fails every accepted request; used when the worker is gone for good.
  void failAll(Object error) {
    final pending = <_QueueEntry>[..._entries.values];
    _inFlight = null;
    _pending = null;
    for (final entry in pending) {
      _settleEntry(
        entry,
        error: error is SearchFailedException
            ? error
            : SearchFailedException(error.runtimeType.toString()),
      );
    }
  }

  void _dispatchPending() {
    final id = _pending;
    if (id == null) return;
    _pending = null;
    final entry = _entries[id];
    if (entry == null) return;
    _inFlight = id;
    _dispatch(SearchQueuedRequest(id: id, request: entry.request));
  }

  void _settleEntry(
    _QueueEntry entry, {
    SessionSearchResult? result,
    Object? error,
  }) {
    if (!_entries.containsKey(entry.id)) return;
    _entries.remove(entry.id);
    if (entry.completer.isCompleted) return;
    if (result != null) {
      entry.completer.complete(result);
    } else {
      entry.completer.completeError(
        error ?? const SearchFailedException('unknown'),
      );
    }
  }
}

class _QueueEntry {
  final int id;
  final SessionSearchRequest request;
  final Completer<SessionSearchResult> completer;

  _QueueEntry(this.id, this.request, this.completer);
}

/// Runs searches in one long-lived worker isolate with its own read-only WAL
/// connection.
///
/// Guarantees:
/// * **single flight** — at most one statement executes at a time;
/// * **coalescing** — at most one pending request, newest wins; a displaced
///   pending request is answered with [SearchSupersededException];
/// * **no per-request isolate** — the connection, its page cache, and the
///   `-shm` mapping are created once and reused;
/// * **no cancellation** — `package:sqlite3` exposes no interrupt, so an
///   abandoned statement runs to completion in the worker. That is the price of
///   never blocking the pump, and the coalescing rule bounds it to the running
///   statement plus the newest queued one;
/// * **bounded failure recovery** — a worker that dies fails its outstanding
///   request with [SearchFailedException] and is recreated on the next search.
class IsolateSessionSearchExecutor implements SessionSearchExecutor {
  static final Logger _logger = Logger('SessionSearchWorker');

  final String databasePath;

  IsolateSessionSearchExecutor(this.databasePath) {
    _queue = SearchDispatchQueue(dispatch: _send);
  }

  late final SearchDispatchQueue _queue;
  final Map<int, SessionSearchRequest> _requests =
      <int, SessionSearchRequest>{};

  SendPort? _worker;
  ReceivePort? _responses;
  ReceivePort? _exit;
  ReceivePort? _errors;
  Isolate? _isolate;
  Completer<void>? _starting;
  bool _disposed = false;

  @override
  Future<SessionSearchResult> search(SessionSearchRequest request) {
    if (_disposed) {
      return Future<SessionSearchResult>.error(
        const SearchFailedException('disposed'),
      );
    }
    return _queue.submit(request);
  }

  void _send(SearchQueuedRequest request) {
    _requests[request.id] = request.request;
    unawaited(
      _start().then(
        (worker) {
          if (_disposed) {
            _requests.remove(request.id);
            _queue.reject(request.id, const SearchFailedException('disposed'));
            return;
          }
          worker.send(<String, Object?>{
            'request': request.id,
            'query': request.request.query,
            'limit': request.request.limit,
            'cursor': request.request.cursor,
          });
        },
        onError: (Object error) {
          _requests.remove(request.id);
          _queue.reject(
            request.id,
            error is SearchFailedException
                ? error
                : SearchFailedException('worker_start'),
          );
        },
      ),
    );
  }

  Future<SendPort> _start() {
    final existing = _worker;
    if (existing != null) return Future<SendPort>.value(existing);
    final pendingStart = _starting;
    if (pendingStart != null) {
      return pendingStart.future.then((_) => _worker!);
    }
    final completer = Completer<void>();
    _starting = completer;
    _responses ??= ReceivePort()..listen(_handleMessage);
    _exit = ReceivePort();
    _errors = ReceivePort();
    _exit!.listen((_) => _handleWorkerGone('exit'));
    _errors!.listen((_) => _handleWorkerGone('error'));
    Isolate.spawn(
      _sessionSearchWorkerMain,
      <String, Object?>{'db': databasePath, 'toMain': _responses!.sendPort},
      onExit: _exit!.sendPort,
      onError: _errors!.sendPort,
      errorsAreFatal: true,
      debugName: 'sanad-session-search',
    ).then(
      (isolate) {
        _isolate = isolate;
      },
      onError: (Object error, StackTrace stack) {
        _starting = null;
        if (!completer.isCompleted) {
          completer.completeError(
            SearchFailedException(error.runtimeType.toString()),
          );
        }
        _handleWorkerGone('spawn');
      },
    );
    return completer.future.then((_) => _worker!);
  }

  void _handleMessage(Object? message) {
    if (message is! Map) return;
    if (message['ready'] == true) {
      final port = message['port'];
      if (port is! SendPort) return;
      _worker = port;
      final starter = _starting;
      _starting = null;
      if (starter != null && !starter.isCompleted) starter.complete();
      return;
    }
    if (message['ready'] == false) {
      final starter = _starting;
      _starting = null;
      if (starter != null && !starter.isCompleted) {
        starter.completeError(const SearchFailedException('worker_start'));
      }
      return;
    }
    final id = message['request'];
    if (id is! int) return;
    final request = _requests.remove(id);
    if (request == null) return;
    final error = message['error'];
    if (error != null) {
      _queue.reject(id, SearchFailedException(error.toString()));
      return;
    }
    final rows = <Map<String, Object?>>[
      for (final row in (message['rows'] as List?) ?? const <Object?>[])
        if (row is Map) row.cast<String, Object?>(),
    ];
    final snippets = <String?>[
      for (final snippet in (message['snippets'] as List?) ?? const <Object?>[])
        if (snippet is String) snippet else null,
    ];
    // The worker answers with the same arm and pending fields the in-process
    // path reports, so `session_search ... arm= pending_sessions=` describes the
    // search that actually ran on either execution path.
    final armName = message['arm'];
    final arm = SessionSearchArm.values.firstWhere(
      (value) => value.name == armName,
      orElse: () => SessionSearchArm.none,
    );
    final pending = message['pending'];
    try {
      _queue.settle(
        id,
        SessionSearchQueryEngine.buildResult(
          rows: rows,
          snippets: snippets,
          request: request,
          arm: arm,
          pendingSessions: pending is int ? pending : 0,
        ),
      );
    } on Object catch (buildError) {
      _queue.reject(
        id,
        SearchFailedException(buildError.runtimeType.toString()),
      );
    }
  }

  void _handleWorkerGone(String reason) {
    _worker = null;
    _isolate = null;
    final starter = _starting;
    _starting = null;
    final failure = SearchFailedException('worker_$reason');
    if (starter != null && !starter.isCompleted) {
      starter.completeError(failure);
    }
    _requests.clear();
    _queue.failAll(failure);
    if (!_disposed) {
      _logger.warning(
        'Session search worker stopped ($reason); restarting on next search',
      );
    }
    _closeLifecyclePorts();
  }

  void _closeLifecyclePorts() {
    _exit?.close();
    _errors?.close();
    _exit = null;
    _errors = null;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _requests.clear();
    _queue.failAll(const SearchFailedException('disposed'));
    _worker?.send(const <String, Object?>{'close': true});
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _worker = null;
    _closeLifecyclePorts();
    _responses?.close();
    _responses = null;
  }
}

/// Worker entry point.
///
/// Opens one read-only connection, registers the normalization function the
/// fallback arm still needs, and answers one request at a time. It never writes
/// and never resolves a Sanad Home: its only input is the database path handed
/// to it by its owner.
void _sessionSearchWorkerMain(Map<String, Object?> message) {
  final toMain = message['toMain'] as SendPort;
  final path = message['db'] as String;
  final inbound = ReceivePort();
  final Database database;
  try {
    AgentStateDatabase.ensureSqliteOverride();
    database = sqlite3.open(path, mode: OpenMode.readOnly);
    database.execute('PRAGMA busy_timeout = 5000');
    database.execute('PRAGMA query_only = ON');
    // The fallback arm still normalizes legacy rows with this function; the
    // projection arm never calls it.
    database.createFunction(
      functionName: 'sanad_search_normalize',
      argumentCount: const AllowedArgumentCount(1),
      deterministic: true,
      function: (arguments) {
        final value = arguments.first;
        return value is String ? SessionSearchRequest.normalize(value) : '';
      },
    );
  } on Object catch (error) {
    toMain.send(<String, Object?>{
      'ready': false,
      'error': error.runtimeType.toString(),
    });
    return;
  }
  final engine = SessionSearchQueryEngine(database);
  toMain.send(<String, Object?>{'ready': true, 'port': inbound.sendPort});
  inbound.listen((raw) {
    if (raw is! Map) return;
    if (raw['close'] == true) {
      database.dispose();
      inbound.close();
      return;
    }
    final id = raw['request'];
    if (id is! int) return;
    try {
      final request = SessionSearchRequest(
        query: raw['query'] as String,
        limit: raw['limit'] as int,
        cursor: raw['cursor'] as String?,
      );
      final rows = engine.selectRows(request);
      // The lifecycle line is produced by the daemon, not by this isolate, so the
      // arm and the pending count travel with the page. Both are already known
      // here: the arm from which side produced candidates, and the pending count
      // from the incomplete-session scan the fallback arm just performed.
      toMain.send(<String, Object?>{
        'request': id,
        'rows': rows,
        'snippets': engine.snippetSources(rows),
        'arm': engine.lastArm.name,
        'pending': engine.lastPendingSessions,
      });
    } on Object catch (error) {
      toMain.send(<String, Object?>{
        'request': id,
        'error': error.runtimeType.toString(),
      });
    }
  });
}
