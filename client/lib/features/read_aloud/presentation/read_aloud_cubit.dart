import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_bloc/flutter_bloc.dart';
// ignore: depend_on_referenced_packages
import 'package:markdown/markdown.dart' as md;
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/read_aloud/data/read_aloud_client.dart';
import 'package:sanad_client/features/read_aloud/data/read_aloud_player.dart';
import 'package:sanad_client/features/read_aloud/domain/spoken_text.dart';
import 'package:uuid/uuid.dart';

enum ReadAloudStatus { idle, loading, playing, paused }

class ReadAloudState {
  const ReadAloudState({
    this.available = false,
    this.status = ReadAloudStatus.idle,
    this.answerId,
    this.blockTexts = const [],
    this.sentence,
    this.error,
  });

  /// The connected Agent declared that it can read aloud.
  final bool available;
  final ReadAloudStatus status;
  final String? answerId;

  /// The `spokenTextOfBlock` strings that [sentence]'s offsets point into.
  final List<String> blockTexts;
  final SpokenSentence? sentence;

  /// Wire error code, present only in the state that reports the failure.
  final String? error;
}

class _Request {
  final String id = const Uuid().v4();
  final List<({Uint8List pcm, int sampleRate})> audio = [];
  int nextSeq = 0;
  bool done = false;
}

/// Reads one answer of the open conversation, sentence by sentence.
class ReadAloudCubit extends Cubit<ReadAloudState> {
  ReadAloudCubit({
    required ReadAloudClient client,
    required ReadAloudPlayer player,
    ReadAloudAudioSession? session,
    DateTime Function() now = DateTime.now,
  }) : _client = client,
       _player = player,
       _session = session ?? PhoneReadAloudSession(),
       _now = now,
       super(const ReadAloudState()) {
    // An interruption pauses exactly like the user's pause; its ending is
    // never listened for, so the reading does not resume by itself.
    _interruption = _session.interruptionBegins.listen((_) => pause());
  }

  static const _headingPause = Duration(milliseconds: 400);

  /// The output still holds sound when the last samples' time is up, and
  /// closing it then drops that sound.
  static const _drainTime = Duration(milliseconds: 200);
  static const _responseTimeout = Duration(seconds: 30);

  final ReadAloudClient _client;
  final ReadAloudPlayer _player;
  final ReadAloudAudioSession _session;
  final DateTime Function() _now;
  late final StreamSubscription<void> _interruption;

  DeviceConfig? _device;
  String? _answerId;
  List<String> _blockTexts = const [];
  List<SpokenSentence> _sentences = const [];
  int _index = 0;
  _Request? _current;
  _Request? _next;
  DateTime? _soundEndsAt;
  Timer? _sentenceEnd;
  Timer? _responseDeadline;

  Stream<void> get connectionChanges => _client.connectionChanges;

  /// [capable] is the Agent's declaration; the button also needs a live route.
  void setDevice(DeviceConfig? device, {required bool capable}) {
    final available = capable && device != null && _client.isLive(device);
    if (device?.id != _device?.id || (state.available && !available)) stop();
    _device = device;
    if (available != state.available) emit(ReadAloudState(available: available));
  }

  /// Reads [blocks], the parsed blocks the renderer drew for [answerId].
  void start(String answerId, List<List<md.Node>> blocks) {
    if (!state.available) return;
    stop();
    final device = _device;
    _sentences = spokenSentencesFromBlocks(blocks);
    if (device == null || _sentences.isEmpty) return;
    if (!_client.open(device, onEvent: _onEvent, onLost: stop)) return _fail('failed');
    _answerId = answerId;
    _blockTexts = [for (final block in blocks) spokenTextOfBlock(block).text];
    _begin(0);
  }

  void pause() {
    if (_current == null) return;
    _silence();
    _emit(ReadAloudStatus.paused);
  }

  /// Starts again at the beginning of the sentence that was paused.
  void resume() {
    if (state.status == ReadAloudStatus.paused) _begin(_index);
  }

  void stop() {
    _silence();
    _client.close();
    if (state.status != ReadAloudStatus.idle) emit(ReadAloudState(available: state.available));
  }

  void _fail(String code) {
    stop();
    emit(ReadAloudState(available: state.available, error: code));
  }

  void _silence() {
    _sentenceEnd?.cancel();
    _responseDeadline?.cancel();
    _player.stop();
    for (final request in [_current, _next]) {
      if (request != null && !request.done) _client.cancel(request.id);
    }
    _current = _next = null;
  }

  void _emit(ReadAloudStatus status) => emit(
    ReadAloudState(
      available: state.available,
      status: status,
      answerId: _answerId,
      blockTexts: _blockTexts,
      sentence: switch (status) {
        ReadAloudStatus.playing => _sentences[_index],
        ReadAloudStatus.paused => state.sentence,
        _ => null,
      },
    ),
  );

  _Request _ask(int index) {
    final request = _Request();
    _client.speak(request.id, _sentences[index].text);
    return request;
  }

  void _begin(int index) {
    if (index >= _sentences.length) return stop();
    // Applies the phone session ahead of the first sound; the player applies
    // it again right after opening its stream, where it wins over the
    // category mp_audio_stream sets on init.
    unawaited(_session.activate());
    _index = index;
    _current = _next ?? _ask(index);
    _next = null;
    _soundEndsAt = null;
    if (_current!.audio.isEmpty) _emit(ReadAloudStatus.loading);
    _play();
  }

  /// Plays what has arrived of the current sentence and, once it is complete,
  /// schedules the next one for the moment its sound ends.
  void _play() {
    final request = _current!;
    final now = _now();
    var end = _soundEndsAt ?? now;
    if (end.isBefore(now)) end = now;
    if (request.audio.isNotEmpty) {
      for (final chunk in request.audio) {
        try {
          if (!_player.push(chunk.pcm, chunk.sampleRate)) return _fail('failed');
        } on ArgumentError {
          // Dart FFI reports a missing native library or symbol as ArgumentError.
          return _fail('failed');
        }
        end = end.add(Duration(microseconds: (chunk.pcm.length ~/ 2) * 1000000 ~/ chunk.sampleRate));
      }
      request.audio.clear();
      if (_soundEndsAt == null) {
        _emit(ReadAloudStatus.playing);
        if (_index + 1 < _sentences.length) _next = _ask(_index + 1);
      }
      _soundEndsAt = end;
    }
    _responseDeadline?.cancel();
    if (!request.done) {
      _responseDeadline = Timer(_responseTimeout, () => _fail('failed'));
      return;
    }
    if (_sentences[_index].pauseAfter) end = end.add(_headingPause);
    if (_index == _sentences.length - 1) end = end.add(_drainTime);
    _sentenceEnd = Timer(end.difference(now), () => _begin(_index + 1));
  }

  void _onEvent(String event, Map<String, dynamic> payload) {
    final id = payload['request_id'];
    final request = _current?.id == id ? _current : (_next?.id == id ? _next : null);
    if (request == null || request.done) return;
    switch (event) {
      case 'read_aloud.audio':
        final seq = payload['seq'];
        final rate = payload['sample_rate'];
        final pcm = payload['pcm'];
        if (seq is! int || rate is! int || rate <= 0 || pcm is! String) return _fail('failed');
        if (seq < request.nextSeq) return;
        request.nextSeq = seq + 1;
        try {
          request.audio.add((pcm: base64Decode(pcm), sampleRate: rate));
        } on FormatException {
          return _fail('failed');
        }
      case 'read_aloud.done':
        if (payload['cancelled'] == true) return stop();
        request.done = true;
      case 'read_aloud.error':
        return _fail(payload['code']?.toString() ?? 'failed');
      default:
        return;
    }
    if (identical(request, _current)) _play();
  }

  @override
  Future<void> close() {
    // Silence first, synchronously: a caller disposing the scope relies on
    // the output and timers stopping before any awaited cleanup.
    _silence();
    _client.close();
    unawaited(_interruption.cancel());
    return super.close();
  }
}
