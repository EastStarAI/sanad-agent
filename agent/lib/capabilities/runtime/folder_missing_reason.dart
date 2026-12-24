import 'dart:io';

/// The one typed missing-folder reason shared by workspace path throws and
/// resume refusal checks.
enum FolderMissingReason {
  executionRoot('Execution root directory does not exist.'),
  workspaceUnavailable(
    'Workspace folder is unavailable. Reconnect it before continuing.',
  );

  const FolderMissingReason(this.message);

  final String message;
}

class MissingFolderFileSystemException extends FileSystemException {
  final FolderMissingReason reason;

  MissingFolderFileSystemException(this.reason, [String? path])
    : super(reason.message, path);
}

class MissingFolderStateError extends StateError {
  final FolderMissingReason reason;

  MissingFolderStateError(this.reason) : super(reason.message);
}

FolderMissingReason? folderMissingReasonOf(Object error) {
  if (error is MissingFolderFileSystemException) return error.reason;
  if (error is MissingFolderStateError) return error.reason;
  return null;
}
