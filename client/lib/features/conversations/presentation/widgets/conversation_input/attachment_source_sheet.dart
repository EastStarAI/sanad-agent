import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Where a mobile attachment comes from.
///
/// [Files] keeps the document browser the `+` button has always opened, so the
/// desktop, web, and mobile `Files` paths all remain the same call.
enum AttachmentSource { camera, gallery, files }

/// Mobile-only source chooser. Desktop and web never mount it.
Future<AttachmentSource?> showAttachmentSourceSheet(BuildContext context) {
  final l10n = AppLocalizations.of(context)!;
  final titleStyle = Theme.of(context).textTheme.titleMedium;
  return showModalBottomSheet<AttachmentSource>(
    context: context,
    requestFocus: false,
    showDragHandle: true,
    builder: (sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(l10n.attachmentSourceTitle, style: titleStyle),
          ),
          ListTile(
            key: const Key('attachment_source_camera'),
            leading: const Icon(Symbols.photo_camera),
            title: Text(l10n.attachmentSourceCamera),
            onTap: () => Navigator.pop(sheetContext, AttachmentSource.camera),
          ),
          ListTile(
            key: const Key('attachment_source_gallery'),
            leading: const Icon(Symbols.photo_library),
            title: Text(l10n.attachmentSourceGallery),
            onTap: () => Navigator.pop(sheetContext, AttachmentSource.gallery),
          ),
          ListTile(
            key: const Key('attachment_source_files'),
            leading: const Icon(Symbols.folder_open),
            title: Text(l10n.attachmentSourceFiles),
            onTap: () => Navigator.pop(sheetContext, AttachmentSource.files),
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
}
