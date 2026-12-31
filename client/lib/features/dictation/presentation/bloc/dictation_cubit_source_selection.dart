part of 'dictation_cubit.dart';

/// Refusing and adopting the transcription source (card 801): the one place
/// that adopts a changed source and keeps a refused choice from ending a
/// session it never started. Sending the choice itself lives in
/// `dictation_cubit_transcription_source.dart` (task 1277), the one owner.
extension DictationSourceSelection on DictationCubit {
  /// Whether [deviceId]'s Agent can choose the transcription source: the
  /// capability answer when one is known, otherwise the presence of the
  /// source projection an older Agent never sends.
  bool sourceSelectionSupportedFor(String deviceId) =>
      _sourceSelectionSupported?.call(deviceId) ?? state.model.source != null;

  /// The device now in front of the user for source decisions: the transport
  /// device when one is open, else the device of the last command. Null
  /// before either exists.
  String? get sourceDeviceId => _transportDeviceId ?? _lastCommandDevice?.id;

  /// Device whose transport actually answered the status now in
  /// [DictationCubit.state]: set only on an answer, never by a command, so
  /// surfaces can prefer this projection over an older page read.
  String? get answeredSourceDeviceId => _answeredStatusDeviceId;

  /// Attach counter of the dictation transport: changes when a connection
  /// is (re)made, even if no distinct state was emitted for the loss.
  int get transportGeneration => _transportGeneration;

  /// Whether the transport currently open serves [deviceId].
  bool transportOpenFor(String deviceId) =>
      _transport?.isOpen == true && _transportDeviceId == deviceId;

  /// A press learned a different cloud source while refreshing: the new
  /// source is already published in the projection, so the press ends with
  /// the same one line a refused start shows, and the next press names it.
  void refuseUnseenSourceChange() {
    // A repeated refusal must still emit: clearing first keeps an equal
    // state from being deduped away before the mic can announce it.
    if (state.errorCode == 'source_changed') {
      _emitState(state.copyWith(clearError: true));
    }
    _emitState(state.copyWith(errorCode: 'source_changed'));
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
      // A refused choice is not a session: keep the transport and projection.
      // The same code during an active take means the provider vanished
      // mid-take, so it ends the take through the normal cleanup and a late
      // `dictation_done` cannot replace the specific reason.
      if (state.isActive) {
        _fail(effective);
      } else {
        _emitState(state.copyWith(errorCode: effective));
      }
      return true;
    }
    return false;
  }
}
