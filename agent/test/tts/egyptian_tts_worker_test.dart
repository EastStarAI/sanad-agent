// Egyptian read-aloud worker against a fake helper (Dart script, no Python).
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/infrastructure/tts/egyptian_tts_worker.dart';
import 'package:sanad_agent/infrastructure/tts/tts_egyptian_config.dart';
import 'package:sanad_agent/infrastructure/tts/tts_engine.dart';
import 'package:test/test.dart';

import 'support/fake_helper_dir.dart';

void main() {
  late Directory kernelDir;
  late Directory compileHome;
  late File kernel;
  final helpers = <FakeHelperDir>[];
  final workers = <EgyptianTtsWorker>[];

  setUpAll(() async {
    kernelDir = await Directory.systemTemp.createTemp('sanad_tts_kernel_');
    compileHome = await Directory.systemTemp.createTemp('sanad_tts_compile_');
    kernel = File(p.join(kernelDir.path, 'fake_eghelper.dill'));
    final result = await Process.run(
      Platform.resolvedExecutable,
      <String>[
        'compile',
        'kernel',
        'test/tts/support/fake_eghelper.dart',
        '-o',
        kernel.path,
      ],
      environment: <String, String>{
        'SANAD_HOME': compileHome.path,
        'SANAD_STATE_HOME': compileHome.path,
      },
    );
    expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
  });

  tearDownAll(() async {
    if (kernelDir.existsSync()) await kernelDir.delete(recursive: true);
    if (compileHome.existsSync()) await compileHome.delete(recursive: true);
  });

  Future<FakeHelperDir> fake(String mode) async {
    final helper = await createFakeHelperDir(kernel, mode);
    helpers.add(helper);
    return helper;
  }

  EgyptianTtsWorker workerFor(
    String? helperDir, {
    Duration idleTimeout = const Duration(minutes: 2),
    Duration shutdownTimeout = const Duration(milliseconds: 300),
    Duration progressTimeout = const Duration(seconds: 15),
    Duration readyTimeout = const Duration(seconds: 20),
  }) {
    final worker = EgyptianTtsWorker(
      config: TtsEgyptianConfig(
        helperDir: helperDir,
        idleTimeout: idleTimeout,
        readyTimeout: readyTimeout,
        shutdownTimeout: shutdownTimeout,
        progressTimeout: progressTimeout,
      ),
    );
    workers.add(worker);
    return worker;
  }

  Future<List<Uint8List>> collect(Stream<Uint8List> stream) => stream.toList();

  Future<void> waitFor(bool Function() condition, String what) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('timed out waiting for $what');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<void> waitReaped(int pid) => waitFor(
    () => !Process.killPid(pid, ProcessSignal.sigterm),
    'helper pid $pid to be reaped',
  );

  tearDown(() async {
    for (final worker in workers) {
      await worker.close();
    }
    workers.clear();
    for (final helper in helpers) {
      await helper.dispose();
    }
    helpers.clear();
  });

  test(
    'ready handshake, states, voices and exact minimal environment',
    () async {
      final helper = await fake('normal');
      final worker = workerFor(helper.path);
      expect(worker.state, TtsWorkerState.stopped);
      expect(worker.isInstalled, isTrue);
      expect(worker.voices, <TtsVoice>[TtsVoice.male, TtsVoice.female]);

      final chunks = await collect(worker.speak('salam', id: 'u1'));
      expect(worker.state, TtsWorkerState.ready);
      expect(chunks, hasLength(2));
      expect(chunks.every((chunk) => chunk.isNotEmpty), isTrue);
      expect(helper.notes, contains('start ${helper.pids.single}'));
      expect(helper.notes, contains('speak u1'));

      final envLine = helper.notes.firstWhere(
        (line) => line.startsWith('env '),
      );
      final keys = envLine.substring(4).split(',');
      // CoreFoundation adds its text-encoding variable inside the runtime; the
      // Agent passes exactly PATH and LANG and nothing inherited.
      expect(keys.where((key) => key != '__CF_USER_TEXT_ENCODING'), <String>[
        'LANG',
        'PATH',
      ]);
      expect(keys.any((key) => key.startsWith('SANAD_')), isFalse);
      expect(keys, isNot(contains('HOME')));

      await worker.close();
      expect(worker.state, TtsWorkerState.stopped);
    },
  );

  test('two sentences are spoken in order', () async {
    final helper = await fake('normal');
    final worker = workerFor(helper.path);

    final firstPending = collect(worker.speak('first sentence', id: 'a'));
    final secondPending = collect(worker.speak('second one', id: 'b'));
    final [first, second] = await Future.wait([
      firstPending,
      secondPending,
    ]).timeout(const Duration(seconds: 5));
    expect(first, hasLength(2));
    expect(second, hasLength(2));
    expect(first.first, isNot(equals(second.first)));
    expect(helper.count('start '), 1);
    final speaks = helper.notes
        .where((line) => line.startsWith('speak '))
        .toList();
    expect(speaks, <String>['speak a', 'speak b']);
  });

  test('a request cancelled during cold start is dropped locally', () async {
    final helper = await fake('delayed-ready');
    final worker = workerFor(helper.path);

    final cancelledChunks = <Uint8List>[];
    final cancelledDone = Completer<void>();
    final first = worker.speak('never sent', id: 'cold');
    first.listen(
      cancelledChunks.add,
      onDone: cancelledDone.complete,
      onError: (Object error) => cancelledDone.completeError(error),
    );
    await waitFor(
      () => worker.state == TtsWorkerState.starting,
      'the worker to be starting',
    );
    await worker.cancel('cold');
    await cancelledDone.future.timeout(const Duration(seconds: 2));
    expect(cancelledChunks, isEmpty);

    final chunks = await collect(
      worker.speak('after ready', id: 'warm'),
    ).timeout(const Duration(seconds: 5));
    expect(chunks, hasLength(2));
    expect(worker.state, TtsWorkerState.ready);
    expect(helper.notes, isNot(contains('speak cold')));
    expect(helper.notes, contains('speak warm'));
    expect(helper.count('start '), 1);
  });

  test(
    'a queued sentence cancelled behind the active one finishes promptly',
    () async {
      final helper = await fake('queue');
      final worker = workerFor(helper.path);

      final aDone = collect(worker.speak('first', id: 'a'));
      final bChunks = <Uint8List>[];
      final bDone = Completer<void>();
      worker
          .speak('queued', id: 'b')
          .listen(
            bChunks.add,
            onDone: bDone.complete,
            onError: (Object error) => bDone.completeError(error),
          );
      await waitFor(
        () => helper.notes.contains('speak b'),
        'the queued sentence to reach the helper',
      );
      final stopwatch = Stopwatch()..start();
      await worker.cancel('b');
      await bDone.future.timeout(const Duration(milliseconds: 300));
      stopwatch.stop();
      expect(bChunks, isEmpty);
      expect(stopwatch.elapsedMilliseconds, lessThan(300));
      await waitFor(
        () => helper.notes.contains('cancel b'),
        'the cancel to reach the helper',
      );

      final a = await aDone.timeout(const Duration(seconds: 5));
      expect(a, hasLength(4));
      final c = await collect(
        worker.speak('after', id: 'c'),
      ).timeout(const Duration(seconds: 5));
      expect(c, hasLength(4));
    },
  );

  test('cancelling an unknown or finished id is a no-op', () async {
    final helper = await fake('normal');
    final worker = workerFor(helper.path);

    expect(await collect(worker.speak('done', id: 'f1')), hasLength(2));
    await worker.cancel('f1');
    await worker.cancel('unknown');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(helper.count('cancel '), 0);
    expect(await collect(worker.speak('still', id: 'f2')), hasLength(2));
  });

  test(
    'a crash during a cancel is cleaned up and the helper restarts',
    () async {
      final helper = await fake('crash-on-cancel');
      final worker = workerFor(helper.path);

      final received = <Uint8List>[];
      final firstChunk = Completer<void>();
      final closed = Completer<void>();
      worker
          .speak('long', id: 'k1')
          .listen(
            (chunk) {
              received.add(chunk);
              if (!firstChunk.isCompleted) firstChunk.complete();
            },
            onDone: closed.complete,
            onError: (Object _) => closed.complete(),
          );
      await firstChunk.future.timeout(const Duration(seconds: 5));
      await worker.cancel('k1');
      await closed.future.timeout(const Duration(seconds: 2));
      expect(received, isNotEmpty);
      await waitFor(
        () => worker.state == TtsWorkerState.stopped,
        'the crashed session to finish teardown',
      );

      final chunks = await collect(
        worker.speak('again', id: 'k2'),
      ).timeout(const Duration(seconds: 5));
      expect(chunks, hasLength(4));
      expect(helper.count('start '), 2);
    },
  );

  test(
    'same-id reuse after a cancel ignores late frames of the old id',
    () async {
      final helper = await fake('late-cancel');
      final worker = workerFor(helper.path);

      final oldChunks = <Uint8List>[];
      final oldClosed = Completer<void>();
      worker
          .speak('old text', id: 'r')
          .listen(
            oldChunks.add,
            onDone: oldClosed.complete,
            onError: (Object _) => oldClosed.complete(),
          );
      await waitFor(() => oldChunks.isNotEmpty, 'the first old chunk');
      await worker.cancel('r');
      await oldClosed.future.timeout(const Duration(seconds: 2));

      final newChunks = await collect(
        worker.speak('new text', id: 'r'),
      ).timeout(const Duration(seconds: 5));
      expect(newChunks, hasLength(4));
      for (final chunk in newChunks) {
        final text = String.fromCharCodes(chunk);
        expect(text, contains('new text'));
        expect(text, isNot(contains('old text')));
      }
    },
  );

  test('same-id reuse after a crash starts clean on the new helper', () async {
    final helper = await fake('crash-once');
    final worker = workerFor(helper.path);

    await expectLater(
      worker.speak('boom', id: 'x1'),
      emitsError(
        isA<TtsException>().having((e) => e.code, 'code', 'helper_crashed'),
      ),
    );
    final chunks = await collect(worker.speak('fresh', id: 'x1'));
    expect(chunks, hasLength(2));
    expect(helper.count('start '), 2);
  });

  test(
    'an oversized unterminated stdout line is a protocol error and the helper is reaped',
    () async {
      final helper = await fake('oversized');
      final worker = workerFor(helper.path);

      await expectLater(
        worker.speak('big', id: 'o1'),
        emitsError(
          isA<TtsException>().having((e) => e.code, 'code', 'protocol_error'),
        ),
      );
      await waitReaped(helper.pids.single);
      await waitFor(
        () => worker.state == TtsWorkerState.stopped,
        'the worker to settle after the protocol error',
      );
    },
  );

  test(
    'wrong JSON field types in a sound frame are a protocol error',
    () async {
      final helper = await fake('bad-sound-types');
      final worker = workerFor(helper.path);

      await expectLater(
        worker.speak('bad sound', id: 's1'),
        emitsError(
          isA<TtsException>().having((e) => e.code, 'code', 'protocol_error'),
        ),
      );
      await waitReaped(helper.pids.single);
    },
  );

  test(
    'wrong JSON field types in an error frame are a protocol error',
    () async {
      final helper = await fake('bad-error-types');
      final worker = workerFor(helper.path);

      await expectLater(
        worker.speak('bad error', id: 'e1'),
        emitsError(
          isA<TtsException>().having((e) => e.code, 'code', 'protocol_error'),
        ),
      );
      await waitReaped(helper.pids.single);
    },
  );

  test('progress resets on every frame while a slow sentence runs', () async {
    final helper = await fake('queue');
    final worker = workerFor(
      helper.path,
      progressTimeout: const Duration(milliseconds: 220),
    );

    final chunks = await collect(
      worker.speak('slow but moving', id: 'p1'),
    ).timeout(const Duration(seconds: 5));
    expect(chunks, hasLength(4));
    expect(worker.state, TtsWorkerState.ready);
  });

  test(
    'a helper that stalls after ready is torn down with helper_stalled',
    () async {
      final helper = await fake('stall');
      final worker = workerFor(
        helper.path,
        progressTimeout: const Duration(milliseconds: 250),
      );

      final received = <Uint8List>[];
      final error = Completer<Object>();
      final done = Completer<void>();
      worker
          .speak('stalls', id: 'st1')
          .listen(
            received.add,
            onError: (Object e) {
              if (!error.isCompleted) error.complete(e);
            },
            onDone: done.complete,
          );
      final failure = await error.future.timeout(const Duration(seconds: 5));
      expect(failure, isA<TtsException>());
      expect((failure as TtsException).code, 'helper_stalled');
      await done.future.timeout(const Duration(seconds: 2));
      expect(received, hasLength(1));
      await waitReaped(helper.pids.single);
      await waitFor(
        () => worker.state == TtsWorkerState.stopped,
        'the stalled worker to settle',
      );
    },
  );

  test('a startup error survives immediate helper exit', () async {
    final helper = await fake('startup-error');
    final worker = workerFor(helper.path);
    await expectLater(
      worker.speak('hello', id: 'startup'),
      emitsError(
        isA<TtsException>().having((e) => e.code, 'code', 'lexicon_missing'),
      ),
    );
    await waitReaped(helper.pids.single);
  });

  test(
    'a second request cannot write to a spawned but unready helper',
    () async {
      final helper = await fake('never-ready');
      final worker = workerFor(
        helper.path,
        readyTimeout: const Duration(seconds: 2),
      );
      final readyTimeout = emitsError(
        isA<TtsException>().having((e) => e.code, 'code', 'ready_timeout'),
      );
      final first = expectLater(
        worker.speak('first', id: 'first'),
        readyTimeout,
      );
      await waitFor(
        () => helper.pids.isNotEmpty,
        'the unready helper to spawn',
      );
      final second = expectLater(
        worker.speak('second', id: 'second'),
        readyTimeout,
      );
      await Future.wait([first, second]);
      expect(helper.count('speak '), 0);
      expect(helper.pids, hasLength(1));
    },
  );

  test('close joins an idle teardown already in progress', () async {
    final helper = await fake('ignore-quit');
    final worker = workerFor(helper.path, idleTimeout: Duration.zero);
    expect(await collect(worker.speak('first', id: 'first')), hasLength(2));
    await waitFor(() => helper.notes.contains('quit'), 'the idle quit command');
    await worker.close();
    expect(worker.state, TtsWorkerState.stopped);
    expect(Process.killPid(helper.pids.single, ProcessSignal.sigterm), isFalse);
  });

  test('closing while the helper is not ready returns promptly', () async {
    for (final mode in <String>['delayed-ready', 'never-ready']) {
      final helper = await fake(mode);
      final worker = workerFor(helper.path);
      final speakError = <Object>[];
      final speakDone = Completer<void>();
      worker
          .speak('hello', id: 'n1')
          .listen((_) {}, onError: speakError.add, onDone: speakDone.complete);
      await waitFor(
        () => helper.notes.any((line) => line.startsWith('start ')),
        'the helper to start for $mode',
      );
      final stopwatch = Stopwatch()..start();
      await worker.close().timeout(const Duration(seconds: 2));
      stopwatch.stop();
      expect(stopwatch.elapsedMilliseconds, lessThan(2000), reason: mode);
      expect(worker.state, TtsWorkerState.stopped, reason: mode);
      await speakDone.future.timeout(const Duration(seconds: 2));
      if (speakError.isNotEmpty) {
        expect(
          (speakError.single as TtsException).code,
          'closed',
          reason: mode,
        );
      }
      await waitReaped(helper.pids.single);
    }
  });

  test(
    'stdout closed while the child lives is a crash, reaped, with restart',
    () async {
      final helper = await fake('close-stdout-once');
      final worker = workerFor(helper.path);

      await expectLater(
        worker.speak('closed pipe', id: 'q1'),
        emitsError(
          isA<TtsException>().having((e) => e.code, 'code', 'helper_crashed'),
        ),
      );
      await waitReaped(helper.pids.single);
      expect(helper.notes, contains('close-stdout'));

      final chunks = await collect(
        worker.speak('after restart', id: 'q2'),
      ).timeout(const Duration(seconds: 5));
      expect(chunks, hasLength(2));
      expect(helper.count('start '), 2);
    },
  );

  test('a crash restarts the helper once', () async {
    final helper = await fake('crash-once');
    final worker = workerFor(helper.path);

    await expectLater(
      worker.speak('boom', id: 'x1'),
      emitsError(
        isA<TtsException>().having((e) => e.code, 'code', 'helper_crashed'),
      ),
    );
    final chunks = await collect(worker.speak('again', id: 'x2'));
    expect(chunks, hasLength(2));
    expect(helper.count('start '), 2);
  });

  test('a second crash reports an error and does not restart again', () async {
    final helper = await fake('crash-always');
    final worker = workerFor(helper.path);

    for (final id in <String>['y1', 'y2', 'y3']) {
      await expectLater(
        worker.speak('boom', id: id),
        emitsError(
          isA<TtsException>().having((e) => e.code, 'code', 'helper_crashed'),
        ),
      );
    }
    expect(helper.count('start '), 2);
  });

  test('garbage on stdout is ignored', () async {
    final helper = await fake('garbage');
    final worker = workerFor(helper.path);

    final chunks = await collect(worker.speak('still works', id: 'g1'));
    expect(chunks, hasLength(2));
    expect(worker.isInstalled, isTrue);
  });

  test('a missing folder is the not_installed state', () async {
    final missing = p.join(
      Directory.systemTemp.path,
      'sanad_tts_missing_${DateTime.now().microsecondsSinceEpoch}',
    );
    final worker = workerFor(missing);
    expect(worker.isInstalled, isFalse);
    expect(worker.voices, isNotEmpty);
    await expectLater(
      worker.speak('hello', id: 'm1'),
      emitsError(
        isA<TtsException>().having((e) => e.code, 'code', 'not_installed'),
      ),
    );
    final unset = workerFor(null);
    expect(unset.isInstalled, isFalse);
    await expectLater(
      unset.speak('hello', id: 'm2'),
      emitsError(
        isA<TtsException>().having((e) => e.code, 'code', 'not_installed'),
      ),
    );
  });

  test(
    'idle stop closes the helper and the next sentence restarts it',
    () async {
      final helper = await fake('normal');
      final worker = workerFor(
        helper.path,
        idleTimeout: const Duration(milliseconds: 250),
      );

      expect(await collect(worker.speak('one', id: 'i1')), hasLength(2));
      await waitFor(
        () => worker.state == TtsWorkerState.stopped,
        'the helper to be stopped and reaped after idle',
      );
      expect(helper.notes, contains('quit'));
      final firstPid = helper.pids.single;

      expect(await collect(worker.speak('two', id: 'i2')), hasLength(2));
      expect(helper.count('start '), 2);
      expect(helper.pids.last, isNot(firstPid));
    },
  );

  test(
    'close stops the helper, joins duplicate closes and leaves no orphan',
    () async {
      final helper = await fake('normal');
      final worker = workerFor(helper.path);

      expect(await collect(worker.speak('bye', id: 'z1')), hasLength(2));
      final pid = helper.pids.single;
      final first = worker.close();
      final second = worker.close();
      expect(identical(first, second), isTrue);
      await Future.wait([first, second]);
      expect(worker.state, TtsWorkerState.stopped);
      expect(helper.notes, contains('quit'));
      expect(Process.killPid(pid, ProcessSignal.sigterm), isFalse);
      await worker.close();
    },
  );

  test(
    'closeStarted never constructs a worker and completes immediately when idle',
    () async {
      final stopwatch = Stopwatch()..start();
      await EgyptianTtsWorker.closeStarted();
      stopwatch.stop();
      expect(stopwatch.elapsedMilliseconds, lessThan(200));
    },
  );

  test('closeStarted bounds an unresponsive helper and never throws', () async {
    final helper = await fake('ignore-quit');
    final worker = workerFor(
      helper.path,
      shutdownTimeout: const Duration(milliseconds: 1200),
    );
    expect(await collect(worker.speak('stubborn', id: 'u1')), hasLength(2));
    final pid = helper.pids.single;
    final stopwatch = Stopwatch()..start();
    await EgyptianTtsWorker.closeStarted();
    stopwatch.stop();
    expect(stopwatch.elapsedMilliseconds, lessThan(1000));
    await worker.close();
    await waitReaped(pid);
  });
}
