part of 'dictation_cubit.dart';

/// Choosing and refusing the transcription source (card 801): the one place
/// that names a cloud source on the wire, adopts a changed one, and keeps a
/// refused choice from ending a session it never started.
extension DictationSourceSelection on DictationCubit {
  /// Whether [deviceId]'s Agent can choose the transcription source: the
  /// capability answer when one is known, otherwise the presence of the
  /// source projection an older Agent never sends.
  bool sourceSelectionSupportedFor(String deviceId) =>
      _sourceSelectionSupported?.call(deviceId) ?? state.model.source != null;

  /// Chooses one connected provider for transcription. No language is sent:
  /// the Agent takes it from the dictation settings.
  Future<void> selectTranscriptionSource(
    String providerId, {
    required DeviceConfig device,
  }) async {
    final transport = await _ensureTransport(device);
    if (transport == null) return;
    transport.sendCommand('selectTranscriptionSource', {
      'source': 'cloud',
      'provider_id': providerId,
    });
  }

  /// Handles a `dictation_error` that belongs to the source choice and
  /// returns true when it did. `source_changed` adopts the source the refusal
  /// carries and ends the press (the user presses again; never a retry
  /// here); a refused choice keeps the transport and projection so the sheet
  /// can show the cause and choose again.
  bool handleSourceRefusal(Map<String, dynamic> event, String effective) {
    if (effective == 'source_changed') {
      final changed = DictationTranscriptionSource.fromJson(event['source']);
      if (changed != null) {
        _emitState(state.copyWith(model: state.model.copyWith(source: changed)));
      }
      _fail(effective);
      return true;
    }
    if (effective == 'source_not_found' || effective == 'unsupported_source') {
      _emitState(state.copyWith(errorCode: effective));
      return true;
    }
    return false;
  }
}
