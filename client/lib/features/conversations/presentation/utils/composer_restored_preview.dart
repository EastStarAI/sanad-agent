import 'dart:collection';
import 'dart:typed_data';
import 'dart:ui' as ui;

/// Builds the small preview the composer keeps for an image it owns.
///
/// The bytes come from the file the user chose in this Client; the result is a
/// downscaled PNG, never the original payload. A format the platform cannot
/// decode returns `null`, which the rail renders as the ordinary file icon.
Future<Uint8List?> buildComposerThumbnail(
  Uint8List bytes, {
  int targetWidth = 128,
}) async {
  ui.Codec? codec;
  ui.Image? image;
  try {
    codec = await ui.instantiateImageCodec(bytes, targetWidth: targetWidth);
    final frame = await codec.getNextFrame();
    image = frame.image;
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data?.buffer.asUint8List();
  } catch (_) {
    return null;
  } finally {
    image?.dispose();
    codec?.dispose();
  }
}

/// Process-wide, byte-bounded LRU of composer thumbnails for restored files.
///
/// This is the only way a restored row can show actual pixels: the daemon
/// recovery payload is metadata-only, and reading staged bytes would need a
/// new download authority. Entries are retained from the same Client's chosen
/// bytes at admission time, keyed by device, session, and the daemon's stable
/// attachment id, and are never persisted. A cold Client, a second Client, or
/// another device therefore has no entry and renders the labelled chip.
final class ComposerRestoredPreviewCache {
  ComposerRestoredPreviewCache({
    this.maximumEntries = 16,
    this.maximumBytes = 2 * 1024 * 1024,
  });

  static final ComposerRestoredPreviewCache shared = ComposerRestoredPreviewCache();

  final int maximumEntries;
  final int maximumBytes;

  final LinkedHashMap<String, Uint8List> _entries = LinkedHashMap();
  int _bytes = 0;
  String? _accountId;

  int get length => _entries.length;
  int get bytes => _bytes;

  /// A preview key always carries device, session, and the opaque daemon id.
  static String keyFor({
    required String deviceId,
    required String sessionId,
    required String attachmentId,
  }) => [deviceId, sessionId, attachmentId].join('\u0000');

  Uint8List? get(String key) {
    final value = _entries.remove(key);
    if (value != null) _entries[key] = value;
    return value;
  }

  void put(String key, Uint8List value) {
    if (value.length > maximumBytes) return;
    final replaced = _entries.remove(key);
    if (replaced != null) _bytes -= replaced.length;
    _entries[key] = value;
    _bytes += value.length;
    while (_entries.length > maximumEntries && _entries.isNotEmpty) {
      _bytes -= _entries.remove(_entries.keys.first)!.length;
    }
    while (_bytes > maximumBytes && _entries.isNotEmpty) {
      _bytes -= _entries.remove(_entries.keys.first)!.length;
    }
  }

  void remove(String key) {
    final value = _entries.remove(key);
    if (value != null) _bytes -= value.length;
  }

  /// Drops every entry of one device/session scope except [keep].
  void removeScope(
    String deviceId,
    String sessionId, {
    Set<String> keep = const {},
  }) {
    final prefix = [deviceId, sessionId, ''].join('\u0000');
    final stale = [
      for (final key in _entries.keys)
        if (key.startsWith(prefix) && !keep.contains(key.substring(prefix.length))) key,
    ];
    for (final key in stale) {
      remove(key);
    }
  }

  /// A sign-out or account change invalidates every retained preview: the
  /// drafts they belonged to are no longer this account's.
  void bindAccount(String? accountId) {
    if (accountId != null && accountId == _accountId) return;
    _accountId = accountId;
    clear();
  }

  void clear() {
    _entries.clear();
    _bytes = 0;
  }
}
