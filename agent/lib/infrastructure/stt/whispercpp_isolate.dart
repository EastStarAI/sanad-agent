/// Background isolate that owns a whisper.cpp context.
///
/// Same protocol as the sherpa worker (`package:sanad_stt_sherpa`), so the daemon-side
/// engine, session and events are unchanged: only the decode call differs.
/// Recognition is CPU bound and must never run on the daemon's event loop.
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'stt_decode_params.dart';
import 'stt_repetition_guard.dart';
import 'stt_segmenter.dart';
import 'stt_speech_gate.dart';
import 'stt_types.dart';
import 'whispercpp_bindings.dart';

/// Mandatory entry point for the whisper.cpp worker isolate.
void whisperCppWorkerEntry(SendPort out) {
  final inbox = ReceivePort();
  out.send({'evt': 'port', 'port': inbox.sendPort});
  final worker = _WhisperCppWorker(out);
  inbox.listen((message) {
    if (message is! Map) return;
    try {
      worker.handle(message);
    } on SttException catch (error) {
      worker.sendError(error.code, error.message);
    } on Object catch (error) {
      worker.sendError('decode_failed', '$error');
    }
  });
}

class _WhisperCppWorker {
  _WhisperCppWorker(this._out);

  final SendPort _out;

  Pointer<Void> _context = nullptr;
  WhisperCppLibrary? _library;
  String _modelId = '';

  /// Decode language of the loaded entry (`stt.language` / catalog language).
  ///
  /// The worker runs in its own isolate with no config access, so the value
  /// travels with `init`; hardcoding one language silently mistranscribed every
  /// other catalog entry.
  String _language = 'ar';

  /// Encoder window of the loaded model, in mel frames, or 0 when unknown.
  ///
  /// Read once at load: a computed window is clamped to it because whisper
  /// rejects a window larger than the model's own.
  int _modelAudioCtx = 0;
  int _seq = 0;
  bool _disposed = false;

  /// Take of the command being handled; every answer copies it back so the
  /// engine can ignore answers belonging to an abandoned take.
  int _take = 0;

  void _send(Map<String, Object?> message) {
    message['take'] = _take;
    _out.send(message);
  }

  void sendError(String code, String message) => _send({
        'evt': 'error',
        'code': code,
        'message': message,
      });

  /// The whole utterance is held and decoded once on stop when no VAD is
  /// available, exactly like before: a decode per chunk is what cut words in
  /// half.
  final List<Float32List> _speech = <Float32List>[];
  int _bufferedSamples = 0;

  /// whisper.cpp decodes in 30 s windows; keep groups well under that.
  static const int _maxGroupSamples = 24 * 16000;

  /// Hard ceiling for the fallback take: 5 minutes of 16 kHz mono PCM16.
  static const int _maxBufferedSamples = 5 * 60 * 16000;

  /// Optional Silero VAD state. Null means today's batch path.
  Pointer<Void> _vadContext = nullptr;
  SilenceSegmenter? _segmenter;
  Float32List _vadCarry = Float32List(0);
  double _lastVadProbability = 0;
  int _liveFinals = 0;

  bool get _live => _vadContext != nullptr && _segmenter != null;

  void handle(Map message) {
    _take = message['take'] as int? ?? _take;
    switch (message['cmd']) {
      case 'init':
        _init(message);
      case 'audio':
        _audio(message['pcm'] as Uint8List);
      case 'finish':
        _finish(message['threads'] as int? ?? 0);
      case 'cancel':
        _clearTake();
        _send({'evt': 'idle'});
      case 'reset':
        // The loaded context survives; only this session's audio goes away.
        _clearTake();
        _send({'evt': 'idle'});
      case 'dispose':
        _dispose();
      default:
        _send({
          'evt': 'error',
          'code': 'protocol',
          'message': 'unknown command ${message['cmd']}',
        });
    }
  }

  /// Forwards one metadata line to the daemon's own logger.
  ///
  /// A worker isolate does not share the daemon's log listener, and printing
  /// here duplicated nothing while it polluted stdout: the line travels back
  /// over the existing port instead. Numbers and codes only — never audio or
  /// transcript text.
  void _log(String message) =>
      _send({'evt': 'log', 'message': message});

  void _init(Map message) {
    final stopwatch = Stopwatch()..start();
    _modelId = message['modelId'] as String? ?? '';
    final language = message['language'] as String?;
    if (language != null && language.trim().isNotEmpty) {
      _language = language.trim();
    }
    final library = WhisperCppLibrary.open(message['library'] as String?);
    _library = library;
    final modelPath = message['model'] as String;
    final useGpu = message['useGpu'] as bool? ?? true;
    try {
      _context = library.loadModel(modelPath, useGpu: useGpu);
    } on SttException catch (error) {
      // A model that cannot open on Metal must still dictate: reopen on the CPU
      // rather than failing the session. The reason is a code, never audio.
      if (!useGpu) rethrow;
      _log('metal load failed (${error.code}); falling back to CPU');
      _context = library.loadModel(modelPath, useGpu: false);
    }
    stopwatch.stop();
    _modelAudioCtx = _context == nullptr ? 0 : library.modelAudioCtx(_context);
    _threadsForDecode = message['threads'] as int? ?? 0;
    _initVad(library, (message['vad'] as String? ?? '').trim());
    _send({
      'evt': 'ready',
      'modelId': _modelId,
      'loadMs': stopwatch.elapsedMilliseconds,
    });
    _send({'evt': 'idle'});
  }

  /// Loads the optional Silero VAD. Missing model, missing shim exports, or a
  /// load failure all leave the worker on today's batch path (D3).
  void _initVad(WhisperCppLibrary library, String vadPath) {
    _vadContext = nullptr;
    _segmenter = null;
    if (!library.supportsVad) {
      _log('dictation vad unavailable: missing_symbols');
      return;
    }
    if (vadPath.isEmpty || !File(vadPath).existsSync()) {
      _log('dictation vad unavailable: model_missing');
      return;
    }
    try {
      _vadContext = library.loadVadModel(vadPath, threads: 1, useGpu: false);
      _segmenter = SilenceSegmenter(
        encoderFloor: kWhisperAudioCtxFloorDuration,
      );
      _log('dictation vad enabled');
    } on SttException catch (error) {
      _vadContext = nullptr;
      _segmenter = null;
      _log('dictation vad unavailable: ${error.code}');
    }
  }

  void _clearTake() {
    _speech.clear();
    _bufferedSamples = 0;
    _segmenter?.reset();
    _vadCarry = Float32List(0);
    _lastVadProbability = 0;
    _liveFinals = 0;
    final vad = _vadContext;
    final library = _library;
    if (vad != nullptr && library != null) library.resetVadModel(vad);
  }

  void _audio(Uint8List pcm16) {
    if (_context == nullptr) {
      throw const SttException('not_ready', 'whisper context is not loaded');
    }
    if (_live) {
      _audioLive(_pcm16ToFloat32(pcm16));
      _send({'evt': 'idle'});
      return;
    }
    if (_bufferedSamples >= _maxBufferedSamples) {
      _send({'evt': 'idle'});
      return;
    }
    final samples = _pcm16ToFloat32(pcm16);
    _speech.add(samples);
    _bufferedSamples += samples.length;
    _send({'evt': 'idle'});
  }

  /// Feeds complete 512-sample VAD windows and decodes every closed segment
  /// immediately, while later audio may still be arriving.
  void _audioLive(Float32List samples) {
    final library = _library;
    final vad = _vadContext;
    final segmenter = _segmenter;
    if (library == null || vad == nullptr || segmenter == null) return;
    Float32List all = samples;
    if (_vadCarry.isNotEmpty) {
      all = Float32List(_vadCarry.length + samples.length)
        ..setRange(0, _vadCarry.length, _vadCarry)
        ..setRange(_vadCarry.length, _vadCarry.length + samples.length, samples);
      _vadCarry = Float32List(0);
    }
    final usable =
        (all.length ~/ kWhisperVadWindowSamples) * kWhisperVadWindowSamples;
    if (usable > 0) {
      final windows = usable ~/ kWhisperVadWindowSamples;
      final slice = usable == all.length ? all : all.sublist(0, usable);
      final probs = library.vadDetect(vad, slice);
      if (probs.length != windows) {
        throw SttException(
          'decode_failed',
          'vad returned ${probs.length} probabilities for $windows windows',
        );
      }
      for (var i = 0; i < windows; i++) {
        final probability = probs[i].toDouble();
        _lastVadProbability = probability;
        final chunk = slice.sublist(
          i * kWhisperVadWindowSamples,
          (i + 1) * kWhisperVadWindowSamples,
        );
        final closed = segmenter.addFrame(
          SpeechFrame(samples: chunk, speechProbability: probability),
        );
        for (final segment in closed) {
          _decodeLiveSegment(library, segment, threads: _threadsForDecode);
        }
      }
    }
    if (usable < all.length) _vadCarry = all.sublist(usable);
  }

  /// Thread count used by live group decodes; the engine's `finish` passes the
  /// session value, so live decodes read the same init value.
  int _threadsForDecode = 0;

  /// Decodes one closed segment and emits its final with the next `seq`.
  void _decodeLiveSegment(
    WhisperCppLibrary library,
    SpeechSegment segment, {
    required int threads,
  }) {
    final audioSamples = segment.samples.length;
    if (audioSamples <= 0) return;
    final stats = _statsOf(<Float32List>[segment.samples]);
    final gate = evaluateSpeechGate(peak: stats.peak, rms: stats.rms);
    if (!gate.decode) {
      _log(
        'dictation gate blocked: reason=${gate.reason} '
        'samples=$audioSamples ms=${audioSamples * 1000 ~/ 16000} '
        'peak=${gate.peak.toStringAsFixed(4)} '
        'rms=${gate.rms.toStringAsFixed(4)} '
        'crest=${gate.crest.toStringAsFixed(2)} minCrest=$kSpeechMinCrest '
        'minPeak=$kSpeechMinPeak',
      );
      return;
    }
    final gain = stats.peak <= 0 ? 1.0 : decodeGain(stats.peak);
    if ((gain - 1).abs() >= 0.01) {
      for (var i = 0; i < segment.samples.length; i++) {
        segment.samples[i] = segment.samples[i] * gain;
      }
    }
    final total = audioSamples + kWhisperTailPadSamples;
    final decodeBuffer = paddedForDecode(segment.samples);
    final audioCtx = audioCtxForSamples(
      total,
      modelAudioCtx: _modelAudioCtx > 0
          ? _modelAudioCtx
          : kWhisperAudioCtxCeiling,
    );
    final decode = Stopwatch()..start();
    final text = decodeGroupGuarded(
      audioCtx: audioCtx,
      audioSeconds: audioSamples / 16000,
      decode: (window) {
        _log(
          'dictation decode: samples=$total audio_ctx=$window '
          'threads=$threads',
        );
        return library
            .run(
              _context,
              decodeBuffer,
              language: _language,
              threads: threads,
              audioCtx: window,
            )
            .text;
      },
      log: _log,
    );
    decode.stop();
    if (text.isNotEmpty) {
      _liveFinals++;
      _send({
        'evt': 'final',
        'seq': _seq++,
        'text': text,
        'audioMs': audioSamples * 1000 ~/ 16000,
        'decodeMs': decode.elapsedMilliseconds,
      });
    }
  }

  void _finishLive(WhisperCppLibrary library, int threads) {
    final vad = _vadContext;
    final segmenter = _segmenter;
    if (vad == nullptr || segmenter == null) return;
    if (_vadCarry.isNotEmpty) {
      final carry = _vadCarry;
      _vadCarry = Float32List(0);
      final probs = library.vadDetect(vad, carry);
      if (probs.isNotEmpty) {
        // Keep a word that ends mid-window: the padded detection must not turn
        // the last fragment into silence when the preceding window was speech.
        final probability = math.max(
          probs.first.toDouble(),
          _lastVadProbability,
        );
        for (final segment in segmenter.addFrame(
          SpeechFrame(samples: carry, speechProbability: probability),
        )) {
          _decodeLiveSegment(library, segment, threads: threads);
        }
      }
    }
    for (final segment in segmenter.finish()) {
      _decodeLiveSegment(library, segment, threads: threads);
    }
    final finals = _liveFinals;
    _clearTake();
    _send({'evt': 'done', 'segments': finals});
    _send({'evt': 'idle'});
  }

  void _finish(int threads) {
    final library = _library;
    if (library == null || _context == nullptr) {
      _send({'evt': 'done', 'segments': 0});
      return;
    }
    if (_live) {
      _finishLive(library, threads);
      return;
    }
    final audioSamples = _bufferedSamples;
    final stats = _stats();
    final gate = evaluateSpeechGate(peak: stats.peak, rms: stats.rms);
    if (!gate.decode) {
      // whisper invents text on silence ("شكراً للمشاهدة" and friends), which
      // would insert junk into the composer. The guard is scale-invariant: a
      // muted mic has no peak, and steady noise is not peaky.
      _log(
        'dictation gate blocked: reason=${gate.reason} '
        'samples=$audioSamples ms=${audioSamples * 1000 ~/ 16000} '
        'peak=${gate.peak.toStringAsFixed(4)} '
        'rms=${gate.rms.toStringAsFixed(4)} '
        'crest=${gate.crest.toStringAsFixed(2)} minCrest=$kSpeechMinCrest '
        'minPeak=$kSpeechMinPeak',
      );
      _speech.clear();
      _bufferedSamples = 0;
      _send({'evt': 'done', 'segments': 0});
      return;
    }
    final gain = _normaliseForDecode(stats.peak);
    _log(
      'dictation gate passed: samples=$audioSamples '
      'peak=${gate.peak.toStringAsFixed(4)} '
      'rms=${gate.rms.toStringAsFixed(4)} '
      'crest=${gate.crest.toStringAsFixed(2)} gain=${gain.toStringAsFixed(2)}x',
    );
    final decode = Stopwatch()..start();
    final text = _transcribeAll(library, threads);
    decode.stop();
    _speech.clear();
    _bufferedSamples = 0;
    if (text.isNotEmpty) {
      _send({
        'evt': 'final',
        'seq': _seq++,
        'text': text,
        'audioMs': audioSamples * 1000 ~/ 16000,
        'decodeMs': decode.elapsedMilliseconds,
      });
    }
    _send({'evt': 'done', 'segments': text.isEmpty ? 0 : 1});
    _send({'evt': 'idle'});
  }

  /// Cheap energy gate: a session that never rose above the noise floor is not
  /// worth a decode, and decoding it would hallucinate text.
  ///
  /// A plain average is not enough: steady room noise (music, a fan, traffic)
  /// lifts the mean while containing no speech. So this counts the share of
  /// loud frames instead — speech always has peaks, noise does not.
  /// Peak and RMS over the buffered utterance.
  ///
  /// Sampling every 8th frame is plenty for a level decision and keeps the
  /// measurement cheaper than the decode it guards.
  ({double peak, double rms}) _stats() => _statsOf(_speech);

  ({double peak, double rms}) _statsOf(Iterable<Float32List> chunks) {
    var peak = 0.0;
    var sum = 0.0;
    var count = 0;
    for (final chunk in chunks) {
      for (var i = 0; i < chunk.length; i += 8) {
        final value = chunk[i];
        final magnitude = value.abs();
        if (magnitude > peak) peak = magnitude;
        sum += value * value;
        count++;
      }
    }
    return (peak: peak, rms: count == 0 ? 0.0 : math.sqrt(sum / count));
  }

  /// Scales the buffered utterance to a fixed peak and returns the gain used.
  ///
  /// Applied in place before decoding: whisper.cpp has no automatic gain, so a
  /// quiet take (this microphone delivers peaks around 0.05–0.09) reached the
  /// decoder at a level it transcribes poorly.
  double _normaliseForDecode(double peak) {
    if (peak <= 0) return 1;
    final gain = decodeGain(peak);
    if ((gain - 1).abs() < 0.01) return 1;
    for (final chunk in _speech) {
      for (var i = 0; i < chunk.length; i++) {
        chunk[i] = chunk[i] * gain;
      }
    }
    return gain;
  }

  /// Decodes the buffered utterance in groups and joins the results into the
  /// single transcript the user sees.
  String _transcribeAll(WhisperCppLibrary library, int threads) {
    if (_speech.isEmpty) return '';
    final parts = <String>[];
    var group = <Float32List>[];
    var groupSamples = 0;

    void decodeGroup() {
      if (group.isEmpty) return;
      final speechSamples = groupSamples;
      final total = groupSamples + kWhisperTailPadSamples;
      final samples = Float32List(total);
      var offset = 0;
      for (final chunk in group) {
        samples.setRange(offset, offset + chunk.length, chunk);
        offset += chunk.length;
      }
      group = <Float32List>[];
      groupSamples = 0;
      final audioCtx = audioCtxForSamples(
        total,
        modelAudioCtx: _modelAudioCtx > 0
            ? _modelAudioCtx
            : kWhisperAudioCtxCeiling,
      );
      // A loop is evidence that the window ended too close to the audio, so the
      // retry asks for the full window instead of a smaller one. One INFO line
      // per decode, plus one recovery line when it fires: numbers only, never
      // audio or transcript text.
      final text = decodeGroupGuarded(
        audioCtx: audioCtx,
        audioSeconds: speechSamples / 16000,
        decode: (window) {
          _log(
            'dictation decode: samples=$total audio_ctx=$window '
            'threads=$threads',
          );
          return library
              .run(
                _context,
                samples,
                language: _language,
                threads: threads,
                audioCtx: window,
              )
              .text;
        },
        log: _log,
      );
      if (text.isNotEmpty) parts.add(text);
    }

    for (final segment in _speech) {
      if (groupSamples > 0 && groupSamples + segment.length > _maxGroupSamples) {
        decodeGroup();
      }
      group.add(segment);
      groupSamples += segment.length;
    }
    decodeGroup();
    return parts.join(' ').trim();
  }

  void _dispose() {
    if (_disposed) return;
    _disposed = true;
    final library = _library;
    final vad = _vadContext;
    if (vad != nullptr && library != null) {
      library.freeVadModel(vad);
    }
    _vadContext = nullptr;
    if (_context != nullptr && library != null) {
      library.freeModel(_context);
    }
    _context = nullptr;
    _send({'evt': 'closed'});
    Isolate.exit();
  }

  static Float32List _pcm16ToFloat32(Uint8List pcm16) {
    final count = pcm16.lengthInBytes ~/ 2;
    final samples = Float32List(count);
    final view = ByteData.sublistView(pcm16, 0, count * 2);
    for (var i = 0; i < count; i++) {
      samples[i] = view.getInt16(i * 2, Endian.little) / 32768.0;
    }
    return samples;
  }
}
