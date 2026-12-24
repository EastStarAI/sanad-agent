import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/interfaces/runtime/permission_decision_validation.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_resume_service.dart';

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
  String? message;
  try {
    message = await service.folderMissingMessageForSession(sessionId);
  } on NoSuchMethodError {
    return null;
  } on UnimplementedError {
    return null;
  }
  if (message == null) return null;
  return PermissionDecisionOutcome.failure(
    outcome: 'folder_missing',
    errorCode: 'WORKSPACE_UNAVAILABLE',
    errorMessage: message,
  );
}
