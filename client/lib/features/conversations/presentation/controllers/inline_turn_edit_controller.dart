import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/controllers/slash_command_text_controller.dart';
import 'package:sanad_client/features/conversations/presentation/utils/draft_attachment_error_text.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/user_message_tile.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:uuid/uuid.dart';

/// Owns the transient inline edit draft for the latest root user turn:
/// the editing turn id, chip-preserving text controller, attachment draft
/// list, validation error, and replay serialization.
///
/// The owner is created and disposed by the conversation view, which supplies
/// the attachment capability and localization lookups and receives change
/// notifications; the draft never enters a cubit, cache, or socket payload
/// until the user submits it through the replay callback.
class InlineTurnEditController {
  InlineTurnEditController({
    required AppLocalizations Function() l10n,
    required Capability? Function() attachmentCapability,
    required bool Function() isMounted,
    required void Function() onChanged,
  }) : _l10n = l10n,
       _attachmentCapability = attachmentCapability,
       _isMounted = isMounted,
       _onChanged = onChanged;

  final AppLocalizations Function() _l10n;
  final Capability? Function() _attachmentCapability;
  final bool Function() _isMounted;
  final void Function() _onChanged;

  /// Fallback when no device capability is wired: the canonical limits.
  static const Capability _defaultAttachmentCapability = Capability(supportsAttachments: true);

  /// Renders file references as icon+name chips, like the composer, and
  /// exports them back to their exact link text on save.
  SlashCommandTextController? _editController;
  String? _editingEventId;
  List<InlineEditAttachment> _editAttachments = const [];
  String? _editAttachmentError;

  bool isEditing(String eventId) => _editingEventId == eventId;

  SlashCommandTextController? controllerFor(String eventId) => _editingEventId == eventId ? _editController : null;

  List<InlineEditAttachment> attachmentsFor(String eventId) =>
      _editingEventId == eventId ? _editAttachments : const [];

  String? attachmentErrorFor(String eventId) => _editingEventId == eventId ? _editAttachmentError : null;

  void begin(CanonicalEvent event) {
    _editController?.dispose();
    _editController = SlashCommandTextController()..setDraftText(event.text);
    _editingEventId = event.id;
    _editAttachments = List.unmodifiable(event.userAttachments.map(InlineEditAttachment.existing));
    _editAttachmentError = null;
    _onChanged();
  }

  void cancel({bool notify = true}) {
    _editController?.dispose();
    _editController = null;
    _editingEventId = null;
    _editAttachments = const [];
    _editAttachmentError = null;
    if (notify && _isMounted()) _onChanged();
  }

  Future<void> addAttachments({Future<List<InlineEditAttachmentSelection>> Function()? pickFiles}) async {
    List<InlineEditAttachmentSelection> selections;
    try {
      selections = await (pickFiles?.call() ?? _pickInlineEditAttachments());
    } on Object {
      if (_isMounted()) {
        _editAttachmentError = _attachmentL10n.attachmentErrorOpenFailed;
        _onChanged();
      }
      return;
    }
    for (final selection in selections) {
      if (!_isMounted() || _editingEventId == null) return;
      final bytes = selection.bytes;
      final name = _safeAttachmentName(selection.name);
      final error = _inlineAttachmentValidationError(bytes.length);
      final item = InlineEditAttachment(
        id: const Uuid().v4(),
        name: name,
        sizeBytes: bytes.length,
        isImage: RegExp(
          r'\.(png|jpe?g|gif|webp)$',
          caseSensitive: false,
        ).hasMatch(name),
        isExisting: false,
        bytes: bytes,
        status: error == null ? InlineEditAttachmentStatus.ready : InlineEditAttachmentStatus.failed,
        error: error,
      );
      _editAttachments = List.unmodifiable([..._editAttachments, item]);
      _editAttachmentError = error;
      _onChanged();
    }
  }

  Future<List<InlineEditAttachmentSelection>> _pickInlineEditAttachments() async {
    final files = await openFiles();
    final selections = <InlineEditAttachmentSelection>[];
    for (final file in files) {
      selections.add(
        InlineEditAttachmentSelection(
          name: file.name,
          bytes: await file.readAsBytes(),
        ),
      );
    }
    return selections;
  }

  String? _inlineAttachmentValidationError(
    int nextBytes, {
    String? excludingId,
  }) {
    final retained = _editAttachments.where((attachment) => attachment.id != excludingId).toList(growable: false);
    final rejection = DraftAttachmentPolicy.check(
      // Inline edit edits an already-admitted turn, so it always admits
      // attachments and applies only the device's size and count limits.
      capability: _inlineAttachmentLimits(),
      existingCount: retained.length,
      existingBytes: retained.fold<int>(0, (sum, item) => sum + item.sizeBytes),
      nextBytes: nextBytes,
    );
    if (rejection == null) return null;
    return DraftAttachmentErrorText.describe(_attachmentL10n, rejection);
  }

  AppLocalizations get _attachmentL10n => _l10n();

  Capability _inlineAttachmentLimits() {
    final capability = _attachmentCapability();
    if (capability == null) return _defaultAttachmentCapability;
    return Capability(
      supportsAttachments: true,
      attachmentMaxFileBytes: capability.attachmentMaxFileBytes,
      attachmentMaxFilesPerMessage: capability.attachmentMaxFilesPerMessage,
      attachmentMaxTotalBytesPerMessage: capability.attachmentMaxTotalBytesPerMessage,
    );
  }

  void dismissAttachmentError() {
    if (_editAttachmentError == null) return;
    _editAttachmentError = null;
    _onChanged();
  }

  static String _safeAttachmentName(String input) {
    final name = input.split(RegExp(r'[/\\]')).last.trim();
    return name.isEmpty || name == '.' || name == '..' ? 'attachment' : name;
  }

  void removeAttachment(String id) {
    _editAttachments = List.unmodifiable(
      _editAttachments.where((attachment) => attachment.id != id),
    );
    _editAttachmentError = null;
    _onChanged();
  }

  void retryAttachment(String id) {
    final index = _editAttachments.indexWhere((attachment) => attachment.id == id);
    if (index < 0) return;
    final item = _editAttachments[index];
    final error = item.bytes == null
        ? _attachmentL10n.attachmentErrorReadFailed
        : _inlineAttachmentValidationError(
            item.bytes!.length,
            excludingId: item.id,
          );
    _editAttachments = List.unmodifiable([
      for (var i = 0; i < _editAttachments.length; i++)
        if (i == index)
          InlineEditAttachment(
            id: item.id,
            name: item.name,
            sizeBytes: item.sizeBytes,
            isImage: item.isImage,
            isExisting: item.isExisting,
            attachment: item.attachment,
            bytes: item.bytes,
            status: error == null ? InlineEditAttachmentStatus.ready : InlineEditAttachmentStatus.failed,
            error: error,
          )
        else
          _editAttachments[i],
    ]);
    _editAttachmentError = error;
    _onChanged();
  }

  Future<void> submitEdit(
    CanonicalEvent event, {
    required Future<void> Function(CanonicalEvent event, String message) replay,
  }) async {
    final text = _editController?.exportPlainText().trim() ?? '';
    if (text.isEmpty && _editAttachments.isEmpty) return;
    if (_editAttachments.any(
      (attachment) => attachment.status == InlineEditAttachmentStatus.failed,
    )) {
      _editAttachmentError = _attachmentL10n.attachmentErrorResolveFailedBeforeSend;
      _onChanged();
      return;
    }
    await replay(event, text);
  }

  List<Map<String, dynamic>> serializeAttachments() => List.unmodifiable(
    _editAttachments.map((attachment) {
      if (attachment.isExisting) {
        return <String, dynamic>{'reference_id': attachment.id};
      }
      final bytes = attachment.bytes!;
      return <String, dynamic>{
        'name': attachment.name,
        'size_bytes': bytes.length,
        'sha256': sha256.convert(bytes).toString(),
        'data_base64': base64Encode(bytes),
      };
    }),
  );

  void dispose() {
    _editController?.dispose();
    _editController = null;
  }
}
