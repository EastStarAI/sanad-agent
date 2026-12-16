/// Maps a daemon turn-replay outcome to the message shown to the user.
///
/// Kept with the presentation utilities so the timeline view stays focused on
/// scroll, projection, and widget orchestration.
String turnReplayErrorMessage(String outcome) => switch (outcome) {
  'not_latest_turn' => 'Only the latest user turn can be edited or retried.',
  'turn_boundary_not_found' => 'This message does not have a reliable turn boundary.',
  'session_not_idle' => 'Sanad could not finish stopping the active turn.',
  'already_in_progress' => 'A message edit or retry is already in progress.',
  'target_not_replayable_input' => 'Steering messages cannot be edited or retried.',
  'history_revision_mismatch' => 'This conversation changed before the edit could start.',
  'target_precedes_compaction' => 'Messages before context compaction cannot be edited or retried.',
  'identity_incomplete' => 'This message does not have a reliable turn boundary.',
  'steer_reinjection_confirmation_required' => 'Retrying this turn will not send its steering messages again.',
  'ownership_mismatch' => 'Attachment ownership could not be verified for replay.',
  'attachments_unsupported' => 'Attachment replay is not supported on this connection.',
  'missing_session' => 'No active conversation found for replay.',
  'disconnected' => 'Disconnected from agent. Reconnect and check conversation history before retrying.',
  'invalid_response' => 'Replay outcome could not be confirmed. Check conversation history before retrying.',
  'timeout' => 'Replay request timed out. Check conversation history before retrying.',
  'unconfirmed' => 'Replay outcome could not be confirmed. Check conversation history before retrying.',
  _ => 'Sanad could not edit or retry this message.',
};
