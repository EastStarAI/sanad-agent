import 'dart:async';
import 'dart:typed_data';

import 'package:sanad_agent/infrastructure/tts/tts_engine.dart';

/// One sentence the engine was asked to speak; the test drives its sound.
class FakeUtterance {
  FakeUtterance(this.id, this.text, this.voice);

  final String id;
  final String text;
  final TtsVoice voice;
  final StreamController<Uint8List> sound = StreamController<Uint8List>();
}

class FakeTtsEngine implements TtsEngine {
  final List<FakeUtterance> spoken = <FakeUtterance>[];
  final List<String> cancelled = <String>[];

  @override
  List<TtsVoice> get voices => TtsVoice.values;

  @override
  Stream<Uint8List> speak(
    String text, {
    required String id,
    TtsVoice voice = TtsVoice.male,
    double speed = 1.0,
  }) {
    final utterance = FakeUtterance(id, text, voice);
    spoken.add(utterance);
    return utterance.sound.stream;
  }

  @override
  Future<void> cancel(String id) async => cancelled.add(id);

  @override
  Future<void> close() async {}
}
