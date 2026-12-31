import 'package:path/path.dart' as p;

import '../../core/constants.dart';
import '../../core/di.dart';
import '../../core/models/user_attachment.dart';
import '../../evolution/attachments/attachment_store.dart';

/// User message attachments split by what the wire carries: provider-safe images
/// travel as pixels, and every attachment is disclosed as a file reference.
final class UserAttachmentPartition {
  const UserAttachmentPartition({
    required this.safeImages,
    required this.disclosedFiles,
  });

  /// Attachments eligible for wire image parts (PNG, JPEG, WebP, GIF).
  final List<UserAttachment> safeImages;

  /// Every attachment, in message order: each gets one file reference line. Only
  /// those also in [safeImages] are projected as image parts on the wire.
  final List<UserAttachment> disclosedFiles;

  bool get hasSafeImages => safeImages.isNotEmpty;
  bool get hasDisclosedFiles => disclosedFiles.isNotEmpty;
}

/// Shared wire discloser ensuring every user attachment is disclosed to the model
/// wire with an agent-side store reference and matching guidance, without leaking
/// client-side filesystem paths or transmitting unsupported image formats.
abstract final class UserAttachmentWireDiscloser {
  /// Provider-safe image MIME types admissible as wire image parts (e.g. image_url, input_image, images).
  /// Any other image MIME (e.g. image/heic, image/tiff, image/svg+xml) must be disclosed as a file
  /// reference and never projected as an image part.
  static const Set<String> providerSafeImageMimes = {
    'image/png',
    'image/jpeg',
    'image/webp',
    'image/gif',
  };

  /// Fixed English guidance sentence appended to one disclosed file reference.
  static const String guidanceSentence =
      'Use your tools to read this file; it is available on disk.';

  /// Fixed English guidance sentence appended to several disclosed file
  /// references.
  static const String pluralGuidanceSentence =
      'Use your tools to read these files; they are available on disk.';

  /// Fixed English sentence appended to one disclosed picture whose pixels are
  /// already on the wire. It offers the path for file work only and must never
  /// ask the model to open the picture again.
  static const String pictureGuidanceSentence =
      'The attached picture is also this file on disk; '
      'use the path to copy or move it.';

  /// Fixed English sentence appended to several disclosed pictures.
  static const String pluralPictureGuidanceSentence =
      'The attached pictures are also these files on disk; '
      'use the paths to copy or move them.';

  /// Maximum length for sanitized safe names in wire reference links.
  static const int maxSafeNameLength = 120;

  /// Whether [attachment] has a MIME type supported as a direct provider image part.
  ///
  /// The set is deliberately exact: anything else (including image aliases such
  /// as `image/jpg`, `image/heic`, `image/tiff` or `image/svg+xml`) is disclosed
  /// as a file reference and never projected as an image part.
  static bool isProviderSafeImage(UserAttachment attachment) =>
      providerSafeImageMimes.contains(attachment.mimeType.toLowerCase());

  /// Sanitizes a file basename for embedding in markdown links (`[<safe name>](...)`).
  ///
  /// Line breaks and control runes are removed; backslash, brackets, and
  /// backticks are Markdown-escaped rather than replaced, so the model reads
  /// back the real name (`My (1) \[v2\].pdf`) while the label can neither close
  /// early nor open a code span.
  static String sanitizeSafeName(String name) {
    final cleaned = name
        .replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f\u2028\u2029]'), '')
        .trim();
    final bounded = String.fromCharCodes(
      (cleaned.isEmpty ? 'attachment' : cleaned).runes.take(maxSafeNameLength),
    );
    return bounded.replaceAllMapped(RegExp(r'[\\\[\]`]'), (m) => '\\${m[0]}');
  }

  /// Resolves the absolute on-disk path for [attachment] inside the agent-side
  /// attachment store without reading any bytes.
  ///
  /// A store-owned attachment resolves through the store jail. When no store is
  /// available, the canonical `<state home>/attachments/<id>/payload` layout is
  /// derived from the opaque attachment id only. A foreign absolute or
  /// client-side reference is therefore never echoed; the result is either an
  /// agent-side store path or null.
  static String? resolveAgentAttachmentPath(
    UserAttachment attachment, {
    AttachmentStore? attachmentStore,
  }) {
    final store =
        attachmentStore ??
        (getIt.isRegistered<AttachmentStore>()
            ? getIt<AttachmentStore>()
            : null);
    if (store != null) {
      return store.resolveAttachmentPath(attachment);
    }
    final root = p.normalize(
      p.join(getSanadStateHome(), AttachmentStore.storageDirectoryName),
    );
    final canonical = p.normalize(
      p.join(root, attachment.id, AttachmentStore.payloadFileName),
    );
    return p.isWithin(root, canonical) ? canonical : null;
  }

  /// Formats a single file disclosure reference line:
  /// `[<safe name>](file:///<agent-side absolute path>)`.
  ///
  /// The destination is a percent-encoded `file://` URI, so spaces and
  /// non-ASCII path segments cannot break the link. Returns null when no
  /// agent-side store path can be derived for [attachment]; callers must then
  /// omit the line instead of projecting an external path.
  static String? formatReferenceLine(
    UserAttachment attachment, {
    AttachmentStore? attachmentStore,
  }) {
    final path = resolveAgentAttachmentPath(
      attachment,
      attachmentStore: attachmentStore,
    );
    if (path == null) return null;
    final safeName = sanitizeSafeName(attachment.safeName);
    return '[$safeName](${Uri.file(path)})';
  }

  /// Partitions [attachments] into provider-safe images (pixels) and the
  /// disclosed references, which cover every attachment in order.
  static UserAttachmentPartition partition(
    Iterable<UserAttachment> attachments,
  ) {
    return UserAttachmentPartition(
      safeImages: List.unmodifiable(attachments.where(isProviderSafeImage)),
      disclosedFiles: List.unmodifiable(attachments),
    );
  }

  /// Appends disclosure reference lines and the fixed guidance sentences to the
  /// user message content for [nonSafeAttachments], normally
  /// [UserAttachmentPartition.disclosedFiles].
  ///
  /// All lines form one list in message order. When it mixes files and
  /// pictures, the guidance names each kind by its position in that list, so
  /// the instruction to read a file never applies to a picture already on the
  /// wire. Without any resolvable reference, returns [originalContent] or an
  /// empty string.
  static String discloseContent({
    required String? originalContent,
    required List<UserAttachment> nonSafeAttachments,
    AttachmentStore? attachmentStore,
  }) {
    final lines = <String>[];
    final files = <int>[];
    final pictures = <int>[];
    for (final att in nonSafeAttachments) {
      final line = formatReferenceLine(att, attachmentStore: attachmentStore);
      // Never emit guidance for a reference that could not be resolved to an
      // agent-side store path.
      if (line == null) continue;
      lines.add(line);
      (isProviderSafeImage(att) ? pictures : files).add(lines.length);
    }
    if (lines.isEmpty) return originalContent ?? '';

    final trimmedContent = originalContent?.trim() ?? '';
    return [
      if (trimmedContent.isNotEmpty) trimmedContent,
      lines.join('\n'),
      if (pictures.isEmpty)
        files.length == 1 ? guidanceSentence : pluralGuidanceSentence
      else if (files.isEmpty)
        pictures.length == 1
            ? pictureGuidanceSentence
            : pluralPictureGuidanceSentence
      else ...[
        files.length == 1
            ? 'Attachment ${files.single} is a file; '
                  'use your tools to read it, it is available on disk.'
            : 'Attachments ${files.join(', ')} are files; '
                  'use your tools to read them, they are available on disk.',
        pictures.length == 1
            ? 'Attachment ${pictures.single} is the attached picture; '
                  'use its path only to copy or move it.'
            : 'Attachments ${pictures.join(', ')} are the attached pictures; '
                  'use their paths only to copy or move them.',
      ],
    ].join('\n\n');
  }
}
