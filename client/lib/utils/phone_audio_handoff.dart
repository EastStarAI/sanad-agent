/// Orders the phone's read-aloud cleanup before voice or dictation starts.
class PhoneAudioHandoff {
  static final shared = PhoneAudioHandoff();

  Future<void> Function()? releaseReading;
  Object? _dictation;

  bool get dictating => _dictation != null;

  Future<void>? stopReading() => releaseReading?.call();

  Future<void> startDictation(Object owner) async {
    _dictation = owner;
    await stopReading();
  }

  void stopDictation(Object owner) {
    if (identical(_dictation, owner)) _dictation = null;
  }
}
