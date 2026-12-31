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
    Duration shutdownTimeout = const Duration(seconds: 2),
  }) {
    final worker = EgyptianTtsWorker(
      config: TtsEgyptianConfig(
        helperDir: helperDir,
        idleTimeout: idleTimeout,
        readyTimeout: const Duration(seconds: 20),
        shutdownTimeout: shutdownTimeout,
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

  test('ready handshake, voices and minimal environment', () async {
    final helper = await fake('normal');
    final worker = workerFor(helper.path);
    expect(worker.isInstalled, isTrue);
    expect(worker.voices, <TtsVoice>[TtsVoice.male, TtsVoice.female]);

    final chunks = await collect(worker.speak('salam', id: 'u1'));
    expect(chunks, hasLength(2));
    expect(chunks.every((chunk) => chunk.isNotEmpty), isTrue);
    expect(helper.notes, contains('start ${helper.pids.single}'));
    expect(helper.notes, contains('speak u1'));

    final envLine = helper.notes.firstWhere((line) => line.startsWith('env '));
    final keys = envLine.substring(4).split(',');
    expect(keys.any((key) => key.startsWith('SANAD_')), isFalse);
    expect(keys, isNot(contains('HOME')));
    expect(keys, contains('PATH'));
  });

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

  test('cancel in the middle stops the active sentence', () async {
    final helper = await fake('slow');
    final worker = workerFor(helper.path);

    final received = <Uint8List>[];
    final firstChunk = Completer<void>();
    final stream = worker.speak('long sentence', id: 'c1');
    final done = Completer<void>();
    stream.listen(
      (chunk) {
        received.add(chunk);
        if (!firstChunk.isCompleted) firstChunk.complete();
      },
      onDone: done.complete,
      onError: (Object error) => done.completeError(error),
    );
    await firstChunk.future;
    await worker.cancel('c1');
    await done.future;
    expect(received.length, lessThan(4));
    expect(helper.notes, contains('cancel c1'));

    final second = await collect(worker.speak('after', id: 'c2'));
    expect(second, hasLength(4));
  });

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
        () => helper.notes.contains('quit'),
        'the helper to be stopped after idle',
      );
      final firstPid = helper.pids.single;

      expect(await collect(worker.speak('two', id: 'i2')), hasLength(2));
      expect(helper.count('start '), 2);
      expect(helper.pids.last, isNot(firstPid));
    },
  );

  test('close stops the helper and leaves no orphan process', () async {
    final helper = await fake('normal');
    final worker = workerFor(helper.path);

    expect(await collect(worker.speak('bye', id: 'z1')), hasLength(2));
    final pid = helper.pids.single;
    await worker.close();
    expect(helper.notes, contains('quit'));
    expect(Process.killPid(pid, ProcessSignal.sigterm), isFalse);
    await worker.close();
  });

  test('config reads the helper folder from config.yaml', () async {
    final home = await Directory.systemTemp.createTemp('sanad_tts_home_');
    addTearDown(() => home.delete(recursive: true));
    expect(TtsEgyptianConfig.load(sanadHome: home.path).helperDir, isNull);
    File(
      p.join(home.path, 'config.yaml'),
    ).writeAsStringSync('tts:\n  egyptian_helper_dir: /opt/eghelper\n');
    expect(
      TtsEgyptianConfig.load(sanadHome: home.path).helperDir,
      '/opt/eghelper',
    );
  });
}
