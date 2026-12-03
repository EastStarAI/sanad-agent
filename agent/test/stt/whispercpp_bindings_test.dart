import 'dart:ffi';
import 'dart:io';

import 'package:sanad_agent/infrastructure/stt/stt_native_platform.dart';
import 'package:sanad_agent/infrastructure/stt/stt_types.dart';
import 'package:sanad_agent/infrastructure/stt/whispercpp_bindings.dart';
import 'package:test/test.dart';

/// The shim ABI is four flat calls, and a shim built before one of them existed
/// still loads. What it cannot do is resolve that call, and the daemon has to
/// report that as the typed load failure the Client can name — not as a generic
/// start failure the user can only retry.
///
/// #464 owns the durable identity that would have refused the stale shim before
/// it was used. This file proves the second half: once it is used, the failure is
/// classified.
void main() {
  test('a loaded library without the shim exports is a load failure', () {
    // `DynamicLibrary.process()` resolves no `sanad_whisper_*` symbol on any
    // platform, which is exactly what a stale shim's lookup set looks like.
    final process = DynamicLibrary.process();

    expect(
      () => WhisperCppLibrary.bindLibrary(process),
      throwsA(
        isA<SttException>().having((error) => error.code, 'code', 'engine_load_failed'),
      ),
    );
  });

  test('a path that is not a library is a load failure, not a crash', () {
    final directory = Directory.systemTemp.createTempSync('stt-bindings-');
    addTearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });
    final target = SttNativeTarget.tryCurrent();
    if (target == null) {
      markTestSkipped('no native dictation runtime target for this ABI');
      return;
    }
    final bogus = '${directory.path}/${target.shimFileName}';
    File(bogus).writeAsStringSync('not a shared library');

    expect(
      () => WhisperCppLibrary.open(bogus),
      throwsA(
        isA<SttException>().having((error) => error.code, 'code', 'engine_load_failed'),
      ),
    );
  });

  test('a missing shim is its own code, not a load failure', () {
    final directory = Directory.systemTemp.createTempSync('stt-bindings-miss-');
    addTearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });

    expect(
      () => WhisperCppLibrary.open('${directory.path}/libsanad_whisper.so'),
      throwsA(
        isA<SttException>().having((error) => error.code, 'code', 'engine_missing'),
      ),
    );
  });
}
