import 'package:sanad_client/features/conversations/domain/models/workspace_file_content.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

/// Stub for a target without `dart:io` (Web): no disk read is possible, so the
/// one workspace file source always uses the connection path.
Future<WorkspaceFileContent?> readLocalWorkspaceFile({
  required DeviceConfig? device,
  required String? workspaceRootPath,
  required String relativePath,
  int offset = 0,
  int? limit,
  String? expectedRevision,
}) async => null;
