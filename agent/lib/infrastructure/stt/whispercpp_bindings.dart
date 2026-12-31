/// dart:ffi binding to `libsanad_whisper` (a thin C shim over whisper.cpp).
///
/// whisper.cpp returns `struct whisper_full_params` by value, so binding it
/// directly would break on every upstream bump. The shim keeps the ABI to four
/// flat functions and lives in `agent/native/whispercpp/sanad_whisper.c`.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';

import 'stt_native_platform.dart';
import 'stt_types.dart';

typedef _LoadNative =
    Pointer<Void> Function(Pointer<Utf8>, Int32, Pointer<Uint8>, Int32);
typedef _LoadDart =
    Pointer<Void> Function(Pointer<Utf8>, int, Pointer<Uint8>, int);

typedef _FreeNative = Void Function(Pointer<Void>);
typedef _FreeDart = void Function(Pointer<Void>);

typedef _AudioCtxNative = Int32 Function(Pointer<Void>);
typedef _AudioCtxDart = int Function(Pointer<Void>);

typedef _RunNative =
    Int32 Function(
      Pointer<Void>,
      Pointer<Float>,
      Int32,
      Pointer<Utf8>,
      Int32,
      Int32,
      Bool,
      Bool,
      Int32,
      Pointer<Uint8>,
      Int32,
      Pointer<Int32>,
      Pointer<Int32>,
    );
typedef _RunDart =
    int Function(
      Pointer<Void>,
      Pointer<Float>,
      int,
      Pointer<Utf8>,
      int,
      int,
      bool,
      bool,
      int,
      Pointer<Uint8>,
      int,
      Pointer<Int32>,
      Pointer<Int32>,
    );

typedef _InitLogNative = Void Function();
typedef _InitLogDart = void Function();

/// Window length of the pinned Silero v6.2.0 ggml VAD model (512 samples =
/// 32 ms at 16 kHz, read from the model header's `n_window`).
const int kWhisperVadWindowSamples = 512;

typedef _VadLoadNative =
    Pointer<Void> Function(Pointer<Utf8>, Int32, Int32, Pointer<Uint8>, Int32);
typedef _VadLoadDart =
    Pointer<Void> Function(Pointer<Utf8>, int, int, Pointer<Uint8>, int);

typedef _VadFreeNative = Void Function(Pointer<Void>);
typedef _VadFreeDart = void Function(Pointer<Void>);

typedef _VadResetNative = Void Function(Pointer<Void>);
typedef _VadResetDart = void Function(Pointer<Void>);

typedef _VadDetectNative =
    Int32 Function(Pointer<Void>, Pointer<Float>, Int32, Pointer<Float>, Int32);
typedef _VadDetectDart =
    int Function(Pointer<Void>, Pointer<Float>, int, Pointer<Float>, int);

/// Loads the shim once per process and exposes the two calls the worker needs.
class WhisperCppLibrary {
  WhisperCppLibrary._(
    this._lib,
    this._load,
    this._free,
    this._audioCtx,
    this._run, {
    _InitLogDart? initLog,
    _VadLoadDart? vadLoad,
    _VadFreeDart? vadFree,
    _VadResetDart? vadReset,
    _VadDetectDart? vadDetect,
  }) : _initLog = initLog,
       _vadLoad = vadLoad,
       _vadFree = vadFree,
       _vadReset = vadReset,
       _vadDetect = vadDetect;

  final DynamicLibrary _lib;
  final _LoadDart _load;
  final _FreeDart _free;
  final _AudioCtxDart _audioCtx;
  final _RunDart _run;
  final _InitLogDart? _initLog;
  final _VadLoadDart? _vadLoad;
  final _VadFreeDart? _vadFree;
  final _VadResetDart? _vadReset;
  final _VadDetectDart? _vadDetect;

  /// True when this shim exports the whole optional Silero VAD surface.
  bool get supportsVad =>
      _vadLoad != null &&
      _vadFree != null &&
      _vadReset != null &&
      _vadDetect != null;

  /// Kept alive so the underlying handle is never closed while in use.
  DynamicLibrary get library => _lib;

  static WhisperCppLibrary? _instance;
  static String? _loadedFrom;

  /// Architecture-qualified runtime target for this process, or null when the
  /// local engine does not exist for the running ABI.
  static SttNativeTarget? get target => SttNativeTarget.tryCurrent();

  /// Where the shim is expected: an explicit env override, next to the running
  /// executable, or inside the checkout (tests and `dart run`).
  static String get defaultLibraryPath {
    final override = Platform.environment['SANAD_WHISPER_LIB'];
    if (override != null && override.isNotEmpty) return override;
    final candidates = _candidates;
    for (final candidate in candidates) {
      if (File(candidate).existsSync()) return candidate;
    }
    return candidates.isEmpty ? _fallbackLibraryName : candidates.first;
  }

  static const String _libraryBase = 'libsanad_whisper';

  /// Native extension differs per OS; the shim is the same C file everywhere.
  ///
  /// The architecture never changes the file name: macOS Intel and Apple
  /// Silicon both load `libsanad_whisper.dylib`, so the directory (not the
  /// name) keeps the two builds apart.
  static String get libraryFileName =>
      target?.shimFileName ?? _fallbackLibraryName;

  static String get _fallbackLibraryName {
    if (Platform.isMacOS) return '$_libraryBase.dylib';
    if (Platform.isWindows) return 'sanad_whisper.dll';
    return '$_libraryBase.so';
  }

  /// Directory that holds the prebuilt shim and its ggml/whisper libraries.
  static String get platformDir {
    final resolved = target;
    if (resolved != null) return resolved.nativeDirectory;
    if (Platform.isMacOS) return 'macos';
    if (Platform.isWindows) return 'windows';
    return 'linux';
  }

  static List<String> get _candidates {
    final resolved = target;
    if (resolved == null) return const [];
    return nativeLibraryCandidates(
      target: resolved,
      executableDirectory: File(Platform.resolvedExecutable).parent.path,
      workingDirectory: Directory.current.path,
      overridePath: Platform.environment['SANAD_WHISPER_LIBRARY'],
    );
  }

  /// True when the shim **and every library it loads** are on disk for the
  /// architecture this process runs as.
  ///
  /// Readiness uses this instead of opening the library: a missing runtime must
  /// be reportable without loading anything into the daemon. Existence alone is
  /// not enough, because a leftover build for the other architecture would make
  /// readiness promise a runtime that cannot load — and neither is the shim
  /// alone, because whisper.cpp and ggml ship beside it and the loader resolves
  /// them from that directory. A directory holding one file of the set reported
  /// `ready: true` and then failed on the first press, which is the one answer
  /// readiness must never give.
  static bool get isAvailable {
    final resolved = target;
    if (resolved == null) return false;
    for (final candidate in _candidates) {
      if (!File(candidate).existsSync()) continue;
      if (!nativeLibraryMatchesTarget(candidate, resolved)) continue;
      if (missingLibrariesBeside(candidate, resolved).isEmpty) return true;
    }
    return false;
  }

  /// Libraries missing beside the shim this process would load, in set order.
  ///
  /// Empty when no shim exists at all for this ABI (that is plainly "missing",
  /// and naming four siblings would hide the real fact) and when the runtime is
  /// complete. The list exists for the local log: it names the file the loader
  /// would have failed on.
  static List<String> get missingRuntimeLibraries {
    final resolved = target;
    if (resolved == null) return const [];
    for (final candidate in _candidates) {
      if (!File(candidate).existsSync()) continue;
      if (!nativeLibraryMatchesTarget(candidate, resolved)) continue;
      return missingLibrariesBeside(candidate, resolved);
    }
    return const [];
  }

  /// True when the shim is being built or downloaded right now.
  ///
  /// `ensure_native_stt` writes this marker while it works and removes it when
  /// it finishes, so the UI can show "preparing" instead of "missing". Stale
  /// markers (a killed build) expire so the state never sticks.
  static bool get isBeingPrepared {
    final resolved = target;
    if (resolved == null) return false;
    final markers = preparingMarkerCandidates(
      target: resolved,
      executableDirectory: File(Platform.resolvedExecutable).parent.path,
      workingDirectory: Directory.current.path,
    );
    for (final path in markers) {
      final marker = File(path);
      if (!marker.existsSync()) continue;
      final age = DateTime.now().difference(marker.lastModifiedSync());
      if (age < sttPreparingMarkerMaxAge) return true;
    }
    return false;
  }

  static WhisperCppLibrary open([String? path]) {
    final targetPath = path ?? defaultLibraryPath;
    final cached = _instance;
    if (cached != null && _loadedFrom == targetPath) return cached;
    if (!File(targetPath).existsSync()) {
      throw SttException(
        'engine_missing',
        'the whisper.cpp library is missing at $targetPath',
      );
    }
    _loadWindowsDependencies(targetPath);
    final DynamicLibrary lib;
    try {
      lib = DynamicLibrary.open(targetPath);
    } on ArgumentError catch (error) {
      // Windows reports a missing or unloadable dependency as a bare
      // "module could not be found" for the shim itself, which hides the real
      // cause. Naming the sibling that failed turns an opaque 126 into a fix.
      final failures = _windowsDependencyFailures;
      final detail = failures.isEmpty
          ? 'every sibling loaded'
          : 'sibling load failures: ${failures.join('; ')}';
      throw SttException('engine_load_failed', '$error ($detail)');
    }
    final instance = _bind(lib);
    _instance = instance;
    _loadedFrom = targetPath;
    return instance;
  }

  /// Binds the four shim exports, mapping a missing export to the typed load
  /// failure the dictation status contract already carries.
  ///
  /// A shim that loads but does not export one of the four calls is a build
  /// mismatch, not a decode failure: the shim on disk predates the source the
  /// daemon binds (the `sanad_whisper_audio_ctx` gap). Leaving that lookup
  /// unguarded reported it as `decode_failed`, which reached the Client as a
  /// generic start failure — so the one actionable fact, that the installed
  /// runtime is older than the Agent, was lost on every press.
  static WhisperCppLibrary _bind(DynamicLibrary lib) {
    try {
      final load = lib.lookupFunction<_LoadNative, _LoadDart>(
        'sanad_whisper_load',
      );
      final free = lib.lookupFunction<_FreeNative, _FreeDart>(
        'sanad_whisper_free',
      );
      final audioCtx = lib.lookupFunction<_AudioCtxNative, _AudioCtxDart>(
        'sanad_whisper_audio_ctx',
      );
      final run = lib.lookupFunction<_RunNative, _RunDart>(
        'sanad_whisper_run',
      );
      _InitLogDart? initLog;
      try {
        initLog = lib.lookupFunction<_InitLogNative, _InitLogDart>(
          'sanad_whisper_init_log',
        );
      } on ArgumentError {
        // An older shim initializes the quiet logger inside its own loads.
        initLog = null;
      }
      // Must complete before any worker calls into whisper/ggml.
      initLog?.call();
      _VadLoadDart? vadLoad;
      _VadFreeDart? vadFree;
      _VadResetDart? vadReset;
      _VadDetectDart? vadDetect;
      try {
        vadLoad = lib.lookupFunction<_VadLoadNative, _VadLoadDart>(
          'sanad_whisper_vad_load',
        );
        vadFree = lib.lookupFunction<_VadFreeNative, _VadFreeDart>(
          'sanad_whisper_vad_free',
        );
        vadReset = lib.lookupFunction<_VadResetNative, _VadResetDart>(
          'sanad_whisper_vad_reset',
        );
        vadDetect = lib.lookupFunction<_VadDetectNative, _VadDetectDart>(
          'sanad_whisper_vad_detect',
        );
      } on ArgumentError {
        // A shim older than the VAD surface still loads; the worker runs
        // today's batch path unchanged (capability-gated fallback).
        vadLoad = null;
        vadFree = null;
        vadReset = null;
        vadDetect = null;
      }
      return WhisperCppLibrary._(
        lib,
        load,
        free,
        audioCtx,
        run,
        initLog: initLog,
        vadLoad: vadLoad,
        vadFree: vadFree,
        vadReset: vadReset,
        vadDetect: vadDetect,
      );
    } on ArgumentError catch (error) {
      throw SttException(
        'engine_load_failed',
        'a required shim export is missing ($error)',
      );
    }
  }

  /// Test seam for [_bind].
  ///
  /// It is the only way to prove the missing-export mapping without shipping a
  /// deliberately broken shim: `DynamicLibrary.process()` resolves no whisper
  /// symbol on any platform, so every lookup here fails exactly like a stale
  /// shim's does.
  @visibleForTesting
  static WhisperCppLibrary bindLibrary(DynamicLibrary lib) => _bind(lib);

  /// The DLLs that ship beside the shim on Windows, **dependencies first**.
  ///
  /// The builder stages exactly this set, and [open] loads each one before the
  /// shim: Windows resolves a DLL's imports from the application directory, the
  /// system directories, and `PATH`, never from the directory of the DLL being
  /// loaded, so opening the shim first fails with "module could not be found"
  /// (error 126) even though every file is present. The order is the dependency
  /// graph, not the file list: `ggml.dll` and `whisper.dll` import `ggml-base`,
  /// so loading them first fails the same way for the same reason.
  static const windowsRuntimeLibraries = [
    'ggml-base.dll',
    'ggml-cpu.dll',
    'ggml.dll',
    'whisper.dll',
  ];

  /// Registers the sibling runtime DLLs with the Windows loader.
  ///
  /// A dependency the loader already has cannot be loaded twice, so an
  /// already-loaded sibling is ignored; a real failure is recorded in
  /// [_windowsDependencyFailures] for the shim error message.
  static void _loadWindowsDependencies(String shimPath) {
    _windowsDependencyFailures = const [];
    if (!Platform.isWindows) return;
    final failures = <String>[];
    final directory = File(shimPath).parent.path;
    for (final name in windowsRuntimeLibraries) {
      final file = File('$directory${Platform.pathSeparator}$name');
      if (!file.existsSync()) {
        failures.add('$name: missing');
        continue;
      }
      try {
        DynamicLibrary.open(file.path);
      } on Object catch (error) {
        failures.add('$name: $error');
      }
    }
    _windowsDependencyFailures = failures;
  }

  static List<String> _windowsDependencyFailures = const [];

  /// Opens a ggml model with mmap. Throws [SttException] with the C reason.
  ///
  /// [useGpu] selects Metal; whisper.cpp binds the backend when the model is
  /// created, so a CPU fallback means reopening the model with this flag off.
  Pointer<Void> loadModel(String path, {bool useGpu = true}) {
    _initLog?.call();
    final pathPtr = path.toNativeUtf8();
    final error = calloc<Uint8>(256);
    try {
      final handle = _load(pathPtr, useGpu ? 1 : 0, error, 256);
      if (handle == nullptr) {
        throw SttException('model_load_failed', _readCString(error, 256));
      }
      return handle;
    } finally {
      calloc.free(pathPtr);
      calloc.free(error);
    }
  }

  void freeModel(Pointer<Void> handle) => _free(handle);

  /// Encoder window of the loaded model, in mel frames (1500 for the shipped
  /// checkpoints), or 0 when the shim cannot report it.
  ///
  /// The daemon clamps a computed window to this value: whisper rejects any
  /// window larger than the model's.
  int modelAudioCtx(Pointer<Void> handle) => _audioCtx(handle);

  /// Decodes one 16 kHz mono buffer and returns the joined segment text.
  ///
  /// [audioCtx] is the encoder window in mel frames, or 0 for whisper's own
  /// full window (the repetition guard's retry). Callers should derive it with
  /// `audioCtxForSamples` so every short utterance gets a small window.
  WhisperCppResult run(
    Pointer<Void> handle,
    Float32List samples, {
    required String language,
    required int threads,
    required int audioCtx,
  }) {
    final languagePtr = language.toNativeUtf8();
    final samplePtr = calloc<Float>(samples.length);
    final out = calloc<Uint8>(_outCapacity);
    final audioMs = calloc<Int32>(1);
    final decodeMs = calloc<Int32>(1);
    final watch = Stopwatch()..start();
    try {
      samplePtr.asTypedList(samples.length).setAll(0, samples);
      final written = _run(
        handle,
        samplePtr,
        samples.length,
        languagePtr,
        threads,
        audioCtx,
        false,
        true,
        1000,
        out,
        _outCapacity,
        audioMs,
        decodeMs,
      );
      watch.stop();
      if (written < 0) {
        throw const SttException('decode_failed', 'whisper.cpp decode failed');
      }
      return WhisperCppResult(
        text: _readCString(out, written).trim(),
        audioMs: audioMs.value,
        decodeMs: watch.elapsedMilliseconds,
      );
    } finally {
      calloc.free(languagePtr);
      calloc.free(samplePtr);
      calloc.free(out);
      calloc.free(audioMs);
      calloc.free(decodeMs);
    }
  }

  /// Loads the ggml Silero VAD model; requires [supportsVad].
  Pointer<Void> loadVadModel(
    String path, {
    int threads = 1,
    bool useGpu = false,
  }) {
    _initLog?.call();
    final load = _vadLoad;
    if (load == null) {
      throw const SttException(
        'engine_load_failed',
        'the whisper shim has no VAD exports',
      );
    }
    final pathPtr = path.toNativeUtf8();
    final error = calloc<Uint8>(256);
    try {
      final handle = load(
        pathPtr,
        threads,
        useGpu ? 1 : 0,
        error,
        256,
      );
      if (handle == nullptr) {
        throw SttException('vad_load_failed', _readCString(error, 256));
      }
      return handle;
    } finally {
      calloc.free(pathPtr);
      calloc.free(error);
    }
  }

  void freeVadModel(Pointer<Void> handle) => _vadFree?.call(handle);

  void resetVadModel(Pointer<Void> handle) => _vadReset?.call(handle);

  /// Runs streaming VAD over [samples] (complete 512-sample windows, or a
  /// final shorter remainder) and returns one probability per window.
  Float32List vadDetect(Pointer<Void> handle, Float32List samples) {
    final detect = _vadDetect;
    if (detect == null) {
      throw const SttException(
        'engine_load_failed',
        'the whisper shim has no VAD exports',
      );
    }
    final expected =
        (samples.length + kWhisperVadWindowSamples - 1) ~/
        kWhisperVadWindowSamples;
    final input = calloc<Float>(samples.length);
    final out = calloc<Float>(expected);
    try {
      input.asTypedList(samples.length).setAll(0, samples);
      final count = detect(handle, input, samples.length, out, expected);
      if (count < 0) {
        throw const SttException('decode_failed', 'vad detection failed');
      }
      final probs = Float32List(count);
      probs.setAll(0, out.asTypedList(count));
      return probs;
    } finally {
      calloc.free(input);
      calloc.free(out);
    }
  }

  /// 64 KiB of UTF-8 text: a 30 s segment is far below this.
  static const int _outCapacity = 64 * 1024;

  static String _readCString(Pointer<Uint8> ptr, int length) {
    final bytes = ptr.asTypedList(length);
    var end = 0;
    while (end < length && bytes[end] != 0) {
      end++;
    }
    // whisper.cpp emits UTF-8; decoding byte-by-byte would break Arabic.
    return utf8.decode(bytes.sublist(0, end), allowMalformed: true);
  }
}

class WhisperCppResult {
  const WhisperCppResult({
    required this.text,
    required this.audioMs,
    required this.decodeMs,
  });

  final String text;
  final int audioMs;
  final int decodeMs;
}
