import 'tool_execution_result.dart';

/// Binary-free reference to one tool-result image block whose verified bytes the
/// Agent keeps in its protected media store.
///
/// The reference is stored in [metadataKey] on the owning tool message. It
/// carries the exact media identity that was published when the image was live,
/// so conversation retrieval never has to recompute an identity from a block
/// index that history rewriting may have changed.
final class PersistedToolImageMedia {
  const PersistedToolImageMedia({
    required this.mediaId,
    required this.mimeType,
    required this.width,
    required this.height,
    required this.blockIndex,
    required this.sha256,
    required this.sizeBytes,
  });

  /// Message metadata key owned by this model.
  static const String metadataKey = 'tool_media';

  /// Hard ceiling for one stored image; the validated inline block ceiling is
  /// smaller, so this only rejects corrupt metadata.
  static const int maxStoredBytes = 4 * 1024 * 1024;

  static final RegExp _digestPattern = RegExp(r'^[a-f0-9]{64}$');

  /// Live media identity (`ViewImageMediaMetadata.mediaId`).
  final String mediaId;

  /// Verified image MIME type: `image/png`, `image/jpeg`, or `image/webp`.
  final String mimeType;
  final int width;
  final int height;

  /// Position of the image block in the result that produced it.
  final int blockIndex;

  /// SHA-256 of the stored bytes.
  final String sha256;
  final int sizeBytes;

  Map<String, dynamic> toJson() => {
    'media_id': mediaId,
    'mime_type': mimeType,
    'width': width,
    'height': height,
    'block_index': blockIndex,
    'sha256': sha256,
    'size_bytes': sizeBytes,
  };

  /// Parses one stored reference, rejecting any malformed or inconsistent
  /// value instead of trusting a partial record.
  static PersistedToolImageMedia? fromJson(Object? value) {
    if (value is! Map || value.keys.any((key) => !_jsonKeys.contains(key))) {
      return null;
    }
    final mediaId = value['media_id'];
    final mimeType = value['mime_type'];
    final width = value['width'];
    final height = value['height'];
    final blockIndex = value['block_index'];
    final sha256 = value['sha256'];
    final sizeBytes = value['size_bytes'];
    if (mediaId is! String ||
        !_digestPattern.hasMatch(mediaId) ||
        mimeType is! String ||
        !ToolImageBlock.supportedMimeTypes.contains(mimeType) ||
        width is! int ||
        width <= 0 ||
        height is! int ||
        height <= 0 ||
        blockIndex is! int ||
        blockIndex < 0 ||
        sha256 is! String ||
        !_digestPattern.hasMatch(sha256) ||
        sizeBytes is! int ||
        sizeBytes <= 0 ||
        sizeBytes > maxStoredBytes) {
      return null;
    }
    return PersistedToolImageMedia(
      mediaId: mediaId,
      mimeType: mimeType,
      width: width,
      height: height,
      blockIndex: blockIndex,
      sha256: sha256,
      sizeBytes: sizeBytes,
    );
  }

  static const _jsonKeys = {
    'media_id',
    'mime_type',
    'width',
    'height',
    'block_index',
    'sha256',
    'size_bytes',
  };

  /// Reads every valid reference in message [metadata], ordered by block
  /// position. One malformed entry invalidates the whole list, because a
  /// partial identity set could resolve the wrong image.
  static List<PersistedToolImageMedia> readFromMetadata(
    Map<String, dynamic>? metadata,
  ) {
    final raw = metadata?[metadataKey];
    if (raw == null) return const [];
    if (raw is! List) return const [];
    final parsed = <PersistedToolImageMedia>[];
    final seen = <String>{};
    for (final entry in raw) {
      final media = fromJson(entry);
      if (media == null || !seen.add(media.mediaId)) return const [];
      parsed.add(media);
    }
    parsed.sort((left, right) => left.blockIndex.compareTo(right.blockIndex));
    return List<PersistedToolImageMedia>.unmodifiable(parsed);
  }

  /// Whether [metadata] carries a `tool_media` value that cannot be read as a
  /// complete valid list.
  ///
  /// A writer must not rebuild that list from a partial read: doing so would
  /// silently drop a sibling entry it could not parse. Callers that cannot
  /// handle it narrowly keep the existing value and the inline bytes untouched.
  static bool hasUnreadableMetadata(Map<String, dynamic>? metadata) {
    final raw = metadata?[metadataKey];
    if (raw == null) return false;
    if (raw is! List) return true;
    return raw.isNotEmpty && readFromMetadata(metadata).isEmpty;
  }

  /// Returns [metadata] with [media] recorded by identity, preserving every
  /// other key. An existing entry with the same media identity is replaced so a
  /// repeated save stays idempotent.
  static Map<String, dynamic> withMedia(
    Map<String, dynamic>? metadata,
    PersistedToolImageMedia media,
  ) {
    final merged = <String, PersistedToolImageMedia>{
      for (final existing in readFromMetadata(metadata))
        existing.mediaId: existing,
    };
    merged[media.mediaId] = media;
    final ordered = merged.values.toList()
      ..sort((left, right) => left.blockIndex.compareTo(right.blockIndex));
    return {
      ...?metadata,
      metadataKey: [for (final entry in ordered) entry.toJson()],
    };
  }
}
