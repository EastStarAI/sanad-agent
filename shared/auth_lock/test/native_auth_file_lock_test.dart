import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:sanad_auth_lock/sanad_auth_lock.dart';
import 'package:test/test.dart';

const String _libraryUri = 'package:sanad_auth_lock/sanad_auth_lock.dart';
const String _holderScript = 'auth_lock_holder.dart';

/// How long a second process must be denied the lock before the test accepts
/// that the holder really owns it.
const Duration _blockedWindow = Duration(seconds: 1);

void main() {
  late Directory home;

  setUp(() async {
    home = await Directory.systemTemp.createTemp('sanad_auth_lock_test_');
  });

  tearDown(() async {
    if (await home.exists()) await home.delete(recursive: true);
  });

  test('serializes concurrent work inside one isolate', () async {
    final firstEntered = Completer<void>();
    final releaseFirst = Completer<void>();
    var secondEntered = false;

    final first = NativeAuthFileLock(home.path).runExclusive(() async {
      firstEntered.complete();
      await releaseFirst.future;
    });
    await firstEntered.future;
    final second = NativeAuthFileLock(home.path).runExclusive(() async {
      secondEntered = true;
    });

    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(secondEntered, isFalse);
    releaseFirst.complete();
    await Future.wait([first, second]);
    expect(secondEntered, isTrue);
  });

  test('serializes independent native processes', () async {
    final ready = File(_join(home.path, 'holder.ready'));
    final release = File(_join(home.path, 'holder.release'));
    final holder = await _LockHolder.start(
      home: home,
      ready: ready,
      release: release,
    );
    addTearDown(holder.stopIfRunning);

    // The holder signals readiness only after it owns the operating-system
    // lock, so this is a real synchronization event. Starting the holder is
    // never bounded by a guess at how long a cold child runtime needs.
    await holder.awaitLockHeld(ready);

    // Exclusion is proven by a bounded attempt that must be denied, not by
    // observing that nothing happened during a fixed delay.
    await expectLater(
      NativeAuthFileLock(
        home.path,
        acquisitionTimeout: _blockedWindow,
      ).runExclusive<void>(() async {
        throw StateError('acquired a lock already owned by the holder');
      }),
      throwsA(isA<AuthFileLockTimeout>()),
    );

    await release.writeAsString('release', flush: true);
    expect(
      await holder.awaitExit(),
      0,
      reason:
          'the holder must exit cleanly after the release.\n${holder.output}',
    );

    var releasedEntered = false;
    await NativeAuthFileLock(home.path).runExclusive(() async {
      releasedEntered = true;
    });
    expect(releasedEntered, isTrue);
  });

  test('releases the operating-system lock after an exception', () async {
    final firstLock = NativeAuthFileLock(home.path);
    final secondLock = NativeAuthFileLock(home.path);

    await expectLater(
      firstLock.runExclusive<void>(() async => throw StateError('failure')),
      throwsStateError,
    );

    var entered = false;
    await secondLock.runExclusive(() async {
      entered = true;
    });
    expect(entered, isTrue);
  });

  test('creates a stable owner-only lock file on Unix', () async {
    final lock = NativeAuthFileLock(home.path);
    await lock.runExclusive(() async {});

    final file = File(
      '${home.path}${Platform.pathSeparator}${NativeAuthFileLock.fileName}',
    );
    expect(await file.exists(), isTrue);
    if (!Platform.isWindows) {
      final mode = (await file.stat()).mode & 0x1ff;
      expect(mode, 0x180); // 0600
    }
  });
}

/// One independent native process that owns the authentication lock until the
/// test releases it.
class _LockHolder {
  _LockHolder(this._process);

  /// The holder is a cold Dart runtime that must compile the script before it
  /// can take the lock, so this budget only bounds a real failure; it is never
  /// used as the synchronization signal.
  static const Duration _startupBudget = Duration(seconds: 60);
  static const Duration _pollInterval = Duration(milliseconds: 20);

  final Process _process;
  final StringBuffer _output = StringBuffer();
  int? _exitCode;

  static Future<_LockHolder> start({
    required Directory home,
    required File ready,
    required File release,
  }) async {
    final packageRoot = await _packageRootPath();
    final holder = _LockHolder(
      await Process.start(Platform.resolvedExecutable, <String>[
        '--packages=${await _packageConfigPath(packageRoot)}',
        _join(packageRoot, 'tool', _holderScript),
        home.path,
        ready.path,
        release.path,
      ], workingDirectory: packageRoot),
    );

    // Draining both pipes keeps the child from blocking on a full buffer, and
    // its own words are the only useful evidence when it fails.
    holder._process.stdout.transform(utf8.decoder).listen(holder._output.write);
    holder._process.stderr.transform(utf8.decoder).listen(holder._output.write);
    unawaited(holder._process.exitCode.then((code) => holder._exitCode = code));
    return holder;
  }

  String get output {
    final text = _output.toString().trim();
    return text.isEmpty ? '<the holder wrote no output>' : text;
  }

  Future<void> awaitLockHeld(File ready) async {
    final deadline = DateTime.now().add(_startupBudget);
    while (DateTime.now().isBefore(deadline)) {
      if (await ready.exists()) return;
      final exited = _exitCode;
      if (exited != null) {
        fail(
          'The native lock holder exited with code $exited before it owned '
          'the lock. Holder output:\n$output',
        );
      }
      await Future<void>.delayed(_pollInterval);
    }
    fail(
      'The native lock holder did not own the lock within '
      '${_startupBudget.inSeconds}s. Holder output:\n$output',
    );
  }

  Future<int> awaitExit() async {
    final code = await _process.exitCode;
    _exitCode = code;
    return code;
  }

  Future<void> stopIfRunning() async {
    if (_exitCode != null) return;
    _process.kill();
    await awaitExit();
  }
}

Future<String> _packageRootPath() async {
  final resolved = await Isolate.resolvePackageUri(Uri.parse(_libraryUri));
  if (resolved == null || !resolved.isScheme('file')) {
    throw StateError('Unable to resolve the $_libraryUri package root.');
  }
  // <package root>/lib/sanad_auth_lock.dart
  return File.fromUri(resolved).parent.parent.path;
}

Future<String> _packageConfigPath(String packageRoot) async {
  final configured = Platform.packageConfig;
  if (configured != null) {
    final uri = Uri.tryParse(configured);
    final file = uri != null && uri.isScheme('file')
        ? File.fromUri(uri)
        : File(configured).absolute;
    if (await file.exists()) return file.path;
  }

  final fallback = File(
    _join(packageRoot, '.dart_tool', 'package_config.json'),
  );
  if (await fallback.exists()) return fallback.path;
  throw StateError(
    'The lock holder needs a package configuration; ${fallback.path} does '
    'not exist. Run dart pub get before this test.',
  );
}

String _join(String root, String name, [String? child]) =>
    <String>[root, name, if (child != null) child].join(Platform.pathSeparator);
