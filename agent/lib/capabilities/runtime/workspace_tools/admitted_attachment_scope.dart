import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../evolution/attachments/attachment_store.dart';
import '../../../evolution/media/tool_result_media_store.dart';

const String attachmentNotAvailableMessage = 'Attachment is not available.';

/// Match the admitted name before resolving anything on disk. Store grants
/// name direct `<store>/<id>/<payload>` entries; only the store root may
/// resolve through an alias, never either component below it.
({bool matched, String? availablePath}) matchAdmittedAttachment(
  String inputPath,
  String? workspacePath,
  List<String> admittedAttachmentPaths,
) {
  if (!p.isAbsolute(inputPath) && workspacePath == null) {
    return (matched: false, availablePath: null);
  }
  final name = p.normalize(p.join(workspacePath ?? '', inputPath));
  for (final path in admittedAttachmentPaths) {
    if (!p.isAbsolute(path) || !p.equals(p.normalize(path), name)) continue;
    final directory = p.dirname(name);
    final root = p.dirname(directory);
    try {
      if (const {
            AttachmentStore.storageDirectoryName,
            ToolResultMediaStore.storageDirectoryName,
          }.contains(p.basename(root)) &&
          FileSystemEntity.typeSync(directory, followLinks: false) ==
              FileSystemEntityType.directory &&
          FileSystemEntity.typeSync(name, followLinks: false) ==
              FileSystemEntityType.file) {
        final expected = p.join(
          Directory(root).resolveSymbolicLinksSync(),
          p.basename(directory),
          p.basename(name),
        );
        if (p.equals(File(name).resolveSymbolicLinksSync(), expected)) {
          return (matched: true, availablePath: expected);
        }
      }
    } on FileSystemException {
      // A matched name stays admitted but unavailable if resolution fails.
    }
    return (matched: true, availablePath: null);
  }
  return (matched: false, availablePath: null);
}
