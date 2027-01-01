import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_bloc/flutter_bloc.dart';
// ignore: depend_on_referenced_packages
import 'package:markdown/markdown.dart' as md;
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/read_aloud/data/read_aloud_client.dart';
import 'package:sanad_client/features/read_aloud/data/read_aloud_player.dart';
import 'package:sanad_client/features/read_aloud/domain/read_aloud_catalogue.dart';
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
    this.sampleVoice,
    this.sampleError,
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

  /// `providerId|model|voice` of the sample sounding now, else null. A
  /// sample rides the reading machinery on this cubit's one player, so
  /// its status transitions reuse the reading ones.
  final String? sampleVoice;

  /// Wire error code of a failed sample, present only in its last state.
  final String? sampleError;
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
    bool Function()? microphoneBusy,
  }) : _microphoneBusy = microphoneBusy,
       _client = client,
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

  /// Over the cloud the next sentence is asked this long before the present
  /// sound ends, keeping the pause small while at most one sentence is in
  /// flight.
  static const _cloudAskLead = Duration(milliseconds: 500);

  final bool Function()? _microphoneBusy;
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
  ({String providerId, String model, String voice, String language})? _sample;
  String? get _sampleKey => switch (_sample) {
    (:final providerId, :final model, :final voice, language: _) => '$providerId|$model|$voice',
    null => null,
  };
  DateTime? _soundEndsAt;
  int _playGeneration = 0;
  bool _playing = false;
  bool _playAgain = false;
  Timer? _sentenceEnd;
  Timer? _nextAsk;
  Timer? _responseDeadline;

  Stream<void> get connectionChanges => _client.connectionChanges;

  /// The device readings are addressed to, as last set by the scope.
  DeviceConfig? get device => _device;

  /// The wire client behind this cubit, for the voice catalogue commands.
  ReadAloudClient get client => _client;

  StoredReadAloudChoice? _choice;

  // The last catalogue answers this run read per device, so the voice window
  // opens on them at once while it reads the list again quietly.
  final Map<String, ReadAloudCatalogue> _catalogues = {};
  final Map<String, Map<String, List<ReadAloudVoice>>> _voices = {};

  /// The last voice catalogue this run read for [deviceId], null until then.
  ReadAloudCatalogue? catalogueFor(String deviceId) => _catalogues[deviceId];

  /// Keeps the catalogue answer [deviceId]'s Agent just sent.
  void rememberCatalogue(String deviceId, ReadAloudCatalogue catalogue) {
    _catalogues[deviceId] = catalogue;
  }

  /// The last voices this run read for one model of [deviceId], null until
  /// then; an empty list is a known empty answer.
  List<ReadAloudVoice>? voicesFor(
    String deviceId,
    String providerId,
    String model,
  ) => _voices[deviceId]?['$providerId|$model'];

  /// Keeps the voices answer just read for one model of [deviceId].
  void rememberVoices(
    String deviceId,
    String providerId,
    String model,
    List<ReadAloudVoice> voices,
  ) {
    (_voices[deviceId] ??= {})['$providerId|$model'] = voices;
  }

  /// The last choice this device's Agent stated, learned when the voice
  /// window opens or after it stores a new one; null until then.
  StoredReadAloudChoice? get storedChoice => _choice;

  /// Asks the Agent for its stored choice now and remembers the answer
  /// for this device (an unanswered question forgets the old one, so no
  /// stale mark survives a device or route change). Returns what the
  /// Agent stated, or null when it did not answer.
  Future<StoredReadAloudChoice?> refreshChoice(DeviceConfig device) async {
    final answer = await _client.storedChoice(device);
    if (_device?.id == device.id) _choice = answer;
    return _device?.id == device.id ? answer : null;
  }

  /// Identity of the live cloud route to [device] (device, wire target and
  /// connection epoch), or null when the route is local or not connected.
  Object? cloudRoute(DeviceConfig device) => _client.cloudRoute(device);

  /// Asks the Agent on [device] whether it can read aloud now; null when it
  /// does not answer (an older Agent has no such command).
  Future<bool?> askState(DeviceConfig device) => _client.state(device);

  /// [capable] is the Agent's declaration; the button also needs a live route.
  void setDevice(DeviceConfig? device, {required bool capable}) {
    final available = capable && device != null && _client.isLive(device);
    if (device?.id != _device?.id) _choice = null;
    if (device?.id != _device?.id || (state.available && !available)) stop();
    _device = device;
    if (available != state.available) {
      emit(
        ReadAloudState(
          available: available,
          sampleVoice: state.sampleVoice,
          sampleError: state.sampleError,
        ),
      );
    }
  }

  /// Reads [blocks], the parsed blocks the renderer drew for [answerId].
  void start(String answerId, List<List<md.Node>> blocks) {
    if (!state.available) return;
    stop();
    final device = _device;
    _sentences = spokenSentencesFromBlocks(blocks);
    if (device == null || _sentences.isEmpty) return;
    if (!_client.open(device, onEvent: _onEvent, onLost: stop)) return _fail('failed');
    _client.beginReading();
    _answerId = answerId;
    _blockTexts = [for (final block in blocks) spokenTextOfBlock(block).text];
    _begin(0);
  }

  /// Whether a sample must wait: a reading is loading, playing or paused,
  /// or its sound is still buffered in the player (`_soundEndsAt` ahead
  /// of now on a live request). A sounding sample never blocks itself.
  bool get sampleBlocked =>
      _sampleKey == null &&
      (state.status != ReadAloudStatus.idle ||
          (_current != null && _soundEndsAt != null && _soundEndsAt!.isAfter(_now())));

  /// Plays the fixed sample sentence of one voice through the reading
  /// machinery (one sentence, the shared player, ordinary endings).
  /// Returns `reading_active` when a reply reading owns the player, null
  /// once the sample is asked. A sample already sounding is stopped
  /// first, so one press never stacks a second sound.
  String? startSample({
    required DeviceConfig device,
    required String providerId,
    required String model,
    required String voice,
    required String language,
  }) {
    if (sampleBlocked) return 'reading_active';
    if (_microphoneBusy?.call() == true) return 'microphone_busy';
    if (!_client.isLive(device)) return 'offline';
    stopSample();
    if (!_client.open(device, onEvent: _onEvent, onLost: stopSample)) {
      return 'failed';
    }
    _client.beginReading();
    _sample = (
      providerId: providerId,
      model: model,
      voice: voice,
      language: language,
    );
    _sentences = [SpokenSentence(0, 0, 1, '', false)];
    _answerId = null;
    _blockTexts = const [];
    _index = 0;
    _soundEndsAt = null;
    _begin(0);
    return null;
  }

  /// Silences the sounding sample and cancels its request; a no-op when
  /// no sample is sounding.
  void stopSample() {
    if (_sample != null) stop();
  }

  void pause() {
    if (_sampleKey != null) return stopSample();
    if (_current == null) return;
    _silence();
    _emit(ReadAloudStatus.paused);
  }

  /// Starts again at the beginning of the sentence that was paused.
  void resume() {
    if (state.status != ReadAloudStatus.paused) return;
    _client.beginReading();
    _begin(_index);
  }

  void stop() {
    _silence();
    _client.close();
    _sample = null;
    if (state.status != ReadAloudStatus.idle || state.sampleVoice != null) {
      emit(ReadAloudState(available: state.available));
    }
  }

  void _fail(String code) {
    final sample = _sample != null;
    stop();
    emit(ReadAloudState(available: state.available, error: sample ? null : code, sampleError: sample ? code : null));
  }

  void _silence() {
    _playGeneration++;
    _sentenceEnd?.cancel();
    _nextAsk?.cancel();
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
      sampleVoice: _sampleKey,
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
    final sample = _sample;
    if (sample != null) {
      _client.sample(
        request.id,
        providerId: sample.providerId,
        model: sample.model,
        voice: sample.voice,
        language: sample.language,
      );
    } else {
      // The stored local speaker, when the Agent stated one; the Agent's
      // stored choice wins either way, this only keeps the wire honest.
      final voice = _choice?.providerId == 'local' ? _choice?.voice : null;
      _client.speak(request.id, _sentences[index].text, voice: voice ?? 'male');
    }
    return request;
  }

  void _begin(int index) {
    if (index >= _sentences.length) return stop();
    _nextAsk?.cancel();
    _index = index;
    _current = _next ?? _ask(index);
    _next = null;
    _soundEndsAt = null;
    if (_current!.audio.isEmpty) _emit(ReadAloudStatus.loading);
    unawaited(_play());
  }

  /// Over the cloud at most one sentence is in flight: the next is asked a
  /// short lead before the present sound ends, so a silent disconnect wastes
  /// one sentence at most. The local connection keeps asking one ahead.
  void _askNextNearEnd(_Request request, DateTime soundEnd) {
    if (_next != null || _index + 1 >= _sentences.length) return;
    _nextAsk?.cancel();
    void ask() {
      if (!identical(_current, request) || _next != null || _index + 1 >= _sentences.length) return;
      _next = _ask(_index + 1);
    }

    final delay = soundEnd.subtract(_cloudAskLead).difference(_now());
    if (delay <= Duration.zero) {
      ask();
    } else {
      _nextAsk = Timer(delay, ask);
    }
  }

  /// Plays what has arrived of the current sentence and, once it is complete,
  /// schedules the next one for the moment its sound ends. Pushes await the
  /// player (which awaits phone-session setup on a fresh open); a generation
  /// change during that await — pause, stop, interruption — abandons the rest.
  Future<void> _play() async {
    if (_playing) {
      _playAgain = true;
      return;
    }
    _playing = true;
    try {
      while (true) {
        _playAgain = false;
        final request = _current;
        if (request == null) break;
        final generation = _playGeneration;
        final now = _now();
        var end = _soundEndsAt ?? now;
        if (end.isBefore(now)) end = now;
        var pushedAny = false;
        var cancelled = false;
        var failed = false;
        while (request.audio.isNotEmpty && identical(_current, request)) {
          final chunk = request.audio.removeAt(0);
          bool ok;
          try {
            ok = await _player.push(chunk.pcm, chunk.sampleRate);
          } on ArgumentError {
            // Dart FFI reports a missing native library or symbol as ArgumentError.
            ok = false;
          }
          if (generation != _playGeneration || !identical(_current, request)) {
            cancelled = true;
            break;
          }
          if (!ok) {
            failed = true;
            break;
          }
          final pushedAt = _now();
          if (end.isBefore(pushedAt)) end = pushedAt;
          pushedAny = true;
          end = end.add(Duration(microseconds: (chunk.pcm.length ~/ 2) * 1000000 ~/ chunk.sampleRate));
        }
        if (cancelled) continue;
        if (failed) {
          _fail('failed');
          break;
        }
        if (pushedAny) {
          if (_soundEndsAt == null) {
            _emit(ReadAloudStatus.playing);
            if (!_client.isCloudConnected && _index + 1 < _sentences.length) _next = _ask(_index + 1);
          }
          _soundEndsAt = end;
        }
        _responseDeadline?.cancel();
        if (!request.done) {
          _responseDeadline = Timer(_responseTimeout, () => _fail('failed'));
        } else {
          if (_client.isCloudConnected) _askNextNearEnd(request, end);
          if (_sentences[_index].pauseAfter) end = end.add(_headingPause);
          if (_index == _sentences.length - 1) end = end.add(_drainTime);
          _sentenceEnd?.cancel();
          _sentenceEnd = Timer(end.difference(_now()), () => _begin(_index + 1));
        }
        if (!_playAgain || _current == null) break;
      }
    } finally {
      _playing = false;
    }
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
    if (identical(request, _current)) unawaited(_play());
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
