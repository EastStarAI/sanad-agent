import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'persisted_tool_media.dart';
import 'tool_execution_result.dart';

enum CanonicalMediaAvailability { available, unavailable }

/// Byte-free descriptor shared by internal completion callbacks and public
/// live/history projections. It never carries a source path or image payload.
class ViewImageMediaMetadata {
  const ViewImageMediaMetadata({
    required this.mediaId,
    required this.safeName,
    required this.mimeType,
    required this.width,
    required this.height,
    required this.availability,
  });

  final String mediaId;
  final String safeName;
  final String mimeType;
  final int width;
  final int height;
  final CanonicalMediaAvailability availability;

  Map<String, dynamic> toPublicJson() => {
    'media_id': mediaId,
    'name': safeName,
    'mime_type': mimeType,
    'width': width,
    'height': height,
    'availability': availability.name,
  };

  static ViewImageMediaMetadata? fromPublicJson(Object? value) {
    if (value is! Map || value.keys.any((key) => !_publicKeys.contains(key))) {
      return null;
    }
    final id = value['media_id'];
    final name = value['name'];
    final mime = value['mime_type'];
    final width = value['width'];
    final height = value['height'];
    final availability = value['availability'];
    if (id is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(id) ||
        mime is! String ||
        !ToolImageBlock.supportedMimeTypes.contains(mime) ||
        name is! String ||
        name != safeNameFor(mime) ||
        width is! int ||
        width <= 0 ||
        height is! int ||
        height <= 0 ||
        (availability != 'available' && availability != 'unavailable')) {
      return null;
    }
    return ViewImageMediaMetadata(
      mediaId: id,
      safeName: name,
      mimeType: mime,
      width: width,
      height: height,
      availability: availability == 'available'
          ? CanonicalMediaAvailability.available
          : CanonicalMediaAvailability.unavailable,
    );
  }

  static const _publicKeys = {
    'media_id',
    'name',
    'mime_type',
    'width',
    'height',
    'availability',
  };
  static String safeNameFor(String mime) => switch (mime) {
    'image/jpeg' => 'view-image.jpg',
    'image/webp' => 'view-image.webp',
    _ => 'view-image.png',
  };

  /// Tools whose successful result may carry one projected image block and
  /// therefore publish canonical media metadata (`view_image`, the screenshot
  /// tool, and the trial `generate_image` tool, which share the same media card
  /// and relay path).
  static const Set<String> mediaToolNames = {
    'view_image',
    'show_image',
    'system_screenshot',
    'generate_image',
  };

  /// Whether [toolName] is a media-bearing tool owned by this projection.
  static bool isMediaTool(String? toolName) =>
      toolName != null && mediaToolNames.contains(toolName);

  static ViewImageMediaMetadata? project({
    required String sessionId,
    required String? toolName,
    required String? toolCallId,
    required ToolExecutionResult? result,
    List<PersistedToolImageMedia> persisted = const [],
  }) {
    if (!isMediaTool(toolName) ||
        toolCallId == null ||
        toolCallId.isEmpty ||
        result == null ||
        result.isError) {
      return null;
    }
    final index = result.blocks.indexWhere((block) => block is ToolImageBlock);
    final image = index < 0 ? null : result.blocks[index] as ToolImageBlock;
    if (image == null) {
      // The inline payload was pruned from the model-facing history. The
      // durable reference carries the identity the Client already knows, so the
      // conversation keeps its media instead of falling back to a block index.
      final durable = _firstPersisted(persisted);
      if (durable != null) {
        return ViewImageMediaMetadata(
          mediaId: durable.mediaId,
          safeName: safeNameFor(durable.mimeType),
          mimeType: durable.mimeType,
          width: durable.width,
          height: durable.height,
          availability: CanonicalMediaAvailability.available,
        );
      }
    }
    RegExpMatch? summary;
    for (final block in result.blocks.whereType<ToolTextBlock>()) {
      summary = _summaryPattern.firstMatch(block.text);
      if (summary != null) break;
    }
    if (image == null && summary == null) return null;
    final mime = image?.mimeType ?? summary!.group(3)!;
    return ViewImageMediaMetadata(
      mediaId: mediaIdFor(
        sessionId: sessionId,
        toolCallId: toolCallId,
        blockIndex: index < 0 ? _legacyMissingImageBlockIndex : index,
      ),
      safeName: safeNameFor(mime),
      mimeType: mime,
      width: image?.width ?? int.parse(summary!.group(1)!),
      height: image?.height ?? int.parse(summary!.group(2)!),
      availability: image == null
          ? CanonicalMediaAvailability.unavailable
          : CanonicalMediaAvailability.available,
    );
  }

  /// Stable media identity for the image block at [blockIndex] of one tool call.
  ///
  /// This is the identity published while the image is live, and the identity a
  /// durable reference preserves after history pruning.
  static String mediaIdFor({
    required String sessionId,
    required String toolCallId,
    required int blockIndex,
  }) => sha256
      .convert(utf8.encode('$sessionId\u0000$toolCallId\u0000$blockIndex'))
      .toString();

  /// Block position a legacy text-only result historically projected.
  static const int _legacyMissingImageBlockIndex = 1;

  static PersistedToolImageMedia? _firstPersisted(
    List<PersistedToolImageMedia> persisted,
  ) {
    PersistedToolImageMedia? first;
    for (final media in persisted) {
      if (first == null || media.blockIndex < first.blockIndex) first = media;
    }
    return first;
  }

  static final _summaryPattern = RegExp(
    r'^Image loaded \(([1-9][0-9]*)×([1-9][0-9]*), (image/(?:png|jpeg|webp)),',
  );
}
