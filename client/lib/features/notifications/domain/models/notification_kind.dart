/// The notification taxonomy.
///
/// The Agent owns every decision about an Agent-raised notification: whether an
/// event notifies, its kind, its urgency, its copy, and its target. The Client
/// only projects the kind it is handed, so the wire token — never a positional
/// enum index — is the identity that crosses the socket.
///
/// The taxonomy has exactly six kinds. An ask is either a permission request or
/// a question; a finished piece of work is either completed, failed, a scheduled
/// result, or a background task done. Anything else that used to be announced is
/// folded into `failed` or no longer notifies.
enum NotificationKind {
  permissionRequest('permission_request'),
  userQuestion('user_question'),
  completed('completed'),
  failed('failed'),
  scheduledResult('scheduled_result'),
  backgroundTaskDone('background_task_done');

  const NotificationKind(this.wire);

  /// The token the Agent sends and the Client stores in preferences.
  final String wire;

  /// Whether a fresh device enables this kind before the user chooses.
  ///
  /// Every kind starts on except `background_task_done`, which is opt-in: it
  /// only fires for a background task while other work continues, so it stays
  /// quiet until the user asks for it. An older Client that never declares this
  /// kind therefore never receives it.
  bool get isEnabledByDefault => this != NotificationKind.backgroundTaskDone;

  /// Resolves a wire token, or `null` for a kind this Client does not know.
  ///
  /// An unknown kind is never guessed into a known one: the Agent may add a
  /// kind this build predates, and raising it under the wrong identity would
  /// notify for something the user never enabled. The retired `blocked` and
  /// `provider_quota` tokens fold into [failed].
  static NotificationKind? fromWire(Object? value) {
    if (value is! String) return null;
    final token = value.trim();
    if (token.isEmpty) return null;
    if (token == 'blocked' || token == 'provider_quota') {
      return NotificationKind.failed;
    }
    for (final kind in NotificationKind.values) {
      if (kind.wire == token) return kind;
    }
    return null;
  }

  /// Whether the run is blocked on the user, so the notification represents an
  /// ask that a resolution, answer, or terminal request state ends.
  ///
  /// Finished-work notifications are never ended by a terminal turn state; they
  /// are withdrawn when their conversation opens instead.
  bool get isAsk =>
      this == NotificationKind.permissionRequest ||
      this == NotificationKind.userQuestion;

  /// Whether this kind announces finished work rather than an open ask.
  bool get isResult => !isAsk;

  /// Whether the relay posts this kind under its shared Android tray tag
  /// (`session:kind@request_id`, id 0): the two asks and the finished-work
  /// kinds the relay tags (`completed`, `failed`, `scheduled_result`).
  /// `background_task_done` is never tagged by the relay, so the Client
  /// copy must not claim that identity either.
  bool get usesRelayTrayTag => this != NotificationKind.backgroundTaskDone;

  /// Whether the notification carries an execution decision that can be
  /// answered straight from the notification surface.
  ///
  /// Only a permission request is an approval. A question needs free text, so
  /// its notification opens the session instead of offering an answer button.
  bool get supportsApprovalActions => this == NotificationKind.permissionRequest;
}
