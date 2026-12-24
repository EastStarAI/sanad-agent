import 'package:sanad_agent/capabilities/runtime/folder_missing_reason.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/interfaces/runtime/permission_decision_validation.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_resume_service.dart';

/// Builds the existing folder-missing refusal reply from the typed reason.
PermissionDecisionOutcome folderMissingOutcomeForReason(
  FolderMissingReason reason,
) => PermissionDecisionOutcome.failure(
  outcome: 'folder_missing',
  errorCode: 'WORKSPACE_UNAVAILABLE',
  errorMessage: reason.message,
);

/// Returns the existing folder-missing refusal for [sessionId], or null when
/// the answer may proceed. Only known missing-folder results from the service
/// owner refuse; an absent or non-conforming service leaves today's path.
Future<PermissionDecisionOutcome?> folderMissingOutcome(
  String sessionId, [
  SuspendedResumeService? resumeService,
]) async {
  final service =
      resumeService ??
      (getIt.isRegistered<SuspendedResumeService>()
          ? getIt<SuspendedResumeService>()
          : null);
  if (service == null) return null;
  FolderMissingReason? reason;
  try {
    reason = await service.folderMissingReasonForSession(sessionId);
  } on NoSuchMethodError {
    return null;
  } on UnimplementedError {
    return null;
  }
  if (reason == null) return null;
  return folderMissingOutcomeForReason(reason);
}

FolderMissingReason? _takeFolderMissingReason(
  SuspendedResumeService service,
  String requestId,
) {
  try {
    return service.takeFolderMissingReason(requestId);
  } on NoSuchMethodError {
    return null;
  } on UnimplementedError {
    return null;
  }
}

/// Builds the answer for a resume that did not accept the decision: a typed
/// folder refusal keeps the card without an `already_resolved` event, while
/// every other unclaimed decision keeps the existing already-resolved reply.
({PermissionDecisionOutcome failure, bool emitAlreadyResolved})
unresolvedResumeReply(SuspendedResumeService service, String requestId) {
  final missingFolder = _takeFolderMissingReason(service, requestId);
  if (missingFolder != null) {
    return (
      failure: folderMissingOutcomeForReason(missingFolder),
      emitAlreadyResolved: false,
    );
  }
  return (
    failure: const PermissionDecisionOutcome.failure(
      outcome: 'already_resolved',
      errorCode: 'ALREADY_RESOLVED',
      errorMessage: 'Request was already resolved or could not be claimed.',
    ),
    emitAlreadyResolved: true,
  );
}
