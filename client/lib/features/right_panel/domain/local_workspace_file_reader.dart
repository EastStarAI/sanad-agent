import 'package:sanad_client/features/conversations/domain/models/workspace_file_content.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

import 'local_workspace_file_reader_stub.dart'
    if (dart.library.io) 'local_workspace_file_reader_io.dart' as impl;

/// Reads one bounded page straight from the disk when the Agent is on this
/// machine and the workspace root exists here.
///
/// Returns null whenever the connection path must be used: a non-desktop
/// platform, a remote Agent, a missing or unreadable root, a path outside the
/// workspace (including through a link), a sensitive file, a revision change
/// or any read failure. `dart:io` lives only in the conditional `io` branch so
/// it never reaches the Web build.
Future<WorkspaceFileContent?> readLocalWorkspaceFile({
  required DeviceConfig? device,
  required String? workspaceRootPath,
  required String relativePath,
  int offset = 0,
  int? limit,
  String? expectedRevision,
}) => impl.readLocalWorkspaceFile(
  device: device,
  workspaceRootPath: workspaceRootPath,
  relativePath: relativePath,
  offset: offset,
  limit: limit,
  expectedRevision: expectedRevision,
);
