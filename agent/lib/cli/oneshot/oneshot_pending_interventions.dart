import '../artifacts/run_artifacts.dart';
import '../models/cli_events.dart';

/// Records one permission-stream event a headless oneshot run cannot answer.
///
/// Returns `true` when [event] stays pending and the caller must stop handling
/// it. Ordinary tool permissions are consumed only when [allowAllTools] is
/// false: broad approval auto-approves those, so they fall through to the
/// caller's responder.
bool recordPendingHeadlessIntervention(
  CliPermissionRequestEvent event, {
  required RunArtifactCoordinator coordinator,
  required String sessionId,
  required bool allowAllTools,
  required bool json,
  required bool quiet,
  required StringSink output,
}) {
  // A secret request is never auto-approved or answered here: it stays pending
  // until a Sanad Client submits the values.
  if (event.isSecretRequest) {
    coordinator.recordPendingIntervention(
      kind: 'needs_input',
      requestId: event.requestId,
      toolName: event.toolName,
    );
    if (!json && !quiet) {
      output.writeln(event.secretRequestNotice(sessionId));
    }
    return true;
  }
  if (event.isUserQuestion) {
    coordinator.recordPendingIntervention(
      kind: 'needs_input',
      requestId: event.requestId,
      questions: event.questions,
    );

    // User clarification questions (system_ask_user) must NEVER be
    // auto-resolved by --allow-all-tools or given an empty answer. They remain
    // pending until an explicit matching answer arrives.
    if (!json && !quiet) {
      final questionText = event.questions.isNotEmpty
          ? event.questions
                .map((q) => q['question']?.toString() ?? '')
                .where((q) => q.isNotEmpty)
                .join('; ')
          : 'Clarification required';
      output.writeln(
        'Notice: Clarification question pending for session $sessionId (request ${event.requestId}): $questionText',
      );
    }
    return true;
  }

  if (allowAllTools) return false;
  coordinator.recordPendingIntervention(
    kind: 'needs_permission',
    requestId: event.requestId,
    toolName: event.toolName,
  );

  // Unresolved ordinary permissions remain fail-closed and pending for
  // explicit session permission/permit intervention.
  if (!json && !quiet) {
    output.writeln(
      'Notice: Gated tool "${event.toolName}" requires permission for session $sessionId (request ${event.requestId}). Intervene via: sanad session permission $sessionId -r ${event.requestId} --allow / --deny',
    );
  }
  return true;
}
