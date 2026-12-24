/// A suspended request answer the Agent refused before consuming it.
///
/// The card stays waiting; [code] lets presentation localize a known refusal.
class SuspendedAnswerFailure extends StateError {
  SuspendedAnswerFailure(String message, {this.code}) : super(message);

  /// The Agent refused because the conversation's folder is unavailable.
  static const workspaceUnavailable = 'WORKSPACE_UNAVAILABLE';

  final String? code;

  bool get isWorkspaceUnavailable => code == workspaceUnavailable || code == 'workspace_unavailable';
}
