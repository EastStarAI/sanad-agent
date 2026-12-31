import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sanad_client/features/conversations/data/media/image_download_saver.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/l10n/app_localizations_en.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

/// One image shown by [ImageLightbox].
///
/// [load] starts the owning picture's existing load (local repository, media
/// relay, or cloud device) when the viewer shows this image or its neighbour;
/// it is never a fetch of the viewer's own.
final class LightboxImage {
  const LightboxImage({
    required this.semanticLabel,
    this.load,
    this.cachedBytes,
    this.preferredFileName,
    this.knownMissing = false,
  }) : assert(load != null || cachedBytes != null || knownMissing);

  /// Starts the image's own load; called once, only while it is shown or
  /// next to the shown image.
  final ViewImageMediaLoad Function()? load;

  /// Bytes already available synchronously (a cache hit or a resolved load).
  final Uint8List? cachedBytes;
  final String semanticLabel;

  /// Download name hint (an attachment's safe name); `null` uses
  /// `image-<timestamp>`.
  final String? preferredFileName;

  /// The descriptor already states this picture is gone: show the message.
  final bool knownMissing;
}

/// Lets tests and hosts replace the platform [ImageDownloadSaver]. Read from
/// the card's context before the dialog opens.
class ImageDownloadSaverScope extends InheritedWidget {
  const ImageDownloadSaverScope({super.key, required this.saver, required super.child});

  /// `null` hides the Download control.
  final ImageDownloadSaver? saver;

  static ImageDownloadSaver? resolve(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<ImageDownloadSaverScope>();
    return scope == null ? ImageDownloadSaver.forPlatform() : scope.saver;
  }

  @override
  bool updateShouldNotify(ImageDownloadSaverScope oldWidget) => saver != oldWidget.saver;
}

/// Opens [ImageLightbox] for [images] starting at [initialIndex].
///
/// The viewer is a full-window dialog: the app's window glass fills the whole
/// window (no inset, no rounded box) and its controls stay inside the safe
/// area. Its barrier is transparent, so the glass blurs the app behind it.
Future<void> showImageLightbox(
  BuildContext context, {
  required List<LightboxImage> images,
  required int initialIndex,
  required Key dialogKey,
  required Key closeKey,
}) {
  final saver = ImageDownloadSaverScope.resolve(context);
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.transparent,
    pageBuilder: (dialogContext, _, _) => ImageLightbox(
      key: dialogKey,
      images: images,
      initialIndex: initialIndex,
      saver: saver,
      closeKey: closeKey,
      onClose: () => Navigator.of(dialogContext).pop(),
    ),
  );
}

/// Full-window image viewer with conversation navigation, zoom, swipe and
/// download.
///
/// Navigation stops at the ends (no wrap). Previous/next follow reading
/// direction: in LTR previous is on the left and next on the right; in RTL
/// next is on the left. Each arrow points at its own screen edge whatever the
/// language, and an arrow key does what the arrow on that side does. A swipe
/// toward an edge reveals the picture on that side, and while the picture is
/// zoomed a drag moves the picture instead. Escape, the close button, the
/// system back gesture, and a tap beside the picture close the viewer.
class ImageLightbox extends StatefulWidget {
  const ImageLightbox({
    super.key,
    required this.images,
    required this.initialIndex,
    required this.onClose,
    required this.closeKey,
    this.saver,
  });

  static const previousKey = Key('lightbox_prev');
  static const nextKey = Key('lightbox_next');
  static const downloadKey = Key('lightbox_download');
  static const counterKey = Key('lightbox_counter');
  static const messageKey = Key('lightbox_download_message');
  static const unavailableKey = Key('lightbox_image_unavailable');

  final List<LightboxImage> images;
  final int initialIndex;
  final VoidCallback onClose;
  final Key closeKey;
  final ImageDownloadSaver? saver;

  @override
  State<ImageLightbox> createState() => _ImageLightboxState();
}

class _ImageLightboxState extends State<ImageLightbox> {
  /// How far a drag must travel before it changes the picture.
  static const double _swipeDistance = 48;

  /// What a double tap zooms to, around the tapped point.
  static const double _doubleTapScale = 2.5;

  /// How long a trackpad scroll waits for its next event before it counts as
  /// one swipe.
  static const Duration _trackpadSettle = Duration(milliseconds: 150);

  late int _index = widget.initialIndex.clamp(0, widget.images.length - 1);
  final Map<int, Uint8List> _resolved = {};
  final Set<int> _failed = {};
  final Set<int> _started = {};
  final Map<int, CancelMediaLoad> _cancels = {};
  final TransformationController _zoom = TransformationController();
  final GlobalKey _viewerKey = GlobalKey();
  bool _saving = false;
  String? _message;

  // The single-pointer drag in flight, and the trackpad gesture beside it.
  int? _swipePointer;
  Offset _swipeStart = Offset.zero;
  int _pointers = 0;
  Offset _trackpadPan = Offset.zero;
  Offset _trackpadScroll = Offset.zero;
  Timer? _trackpadTimer;

  // The last double tap's focal point in viewer coordinates.
  Offset _doubleTapFocus = Offset.zero;

  @override
  void initState() {
    super.initState();
    _loadAround(_index);
  }

  @override
  void dispose() {
    _trackpadTimer?.cancel();
    for (final cancel in _cancels.values) {
      cancel();
    }
    _zoom.dispose();
    super.dispose();
  }

  bool get _hasGroup => widget.images.length > 1;
  bool get _canGoPrevious => _index > 0;
  bool get _canGoNext => _index < widget.images.length - 1;
  bool get _isZoomed => _zoom.value.getMaxScaleOnAxis() > 1.01;

  /// Starts one load per picture, and only for the shown picture and its two
  /// neighbours, through the picture's own loader.
  void _loadAround(int index) {
    for (var i = index - 1; i <= index + 1; i++) {
      _ensureLoaded(i);
    }
  }

  void _ensureLoaded(int index) {
    if (index < 0 || index >= widget.images.length || !_started.add(index)) return;
    final image = widget.images[index];
    if (image.knownMissing) {
      _failed.add(index);
      return;
    }
    final cached = image.cachedBytes;
    if (cached != null) {
      _resolved[index] = cached;
      return;
    }
    final start = image.load;
    if (start == null) {
      _failed.add(index);
      return;
    }
    final load = start();
    _cancels[index] = load.cancel;
    final hit = load.cachedBytes;
    if (hit != null) {
      _resolved[index] = hit;
      return;
    }
    unawaited(
      load.bytes.then(
        (bytes) {
          if (mounted) setState(() => _resolved[index] = bytes);
        },
        onError: (Object _) {
          if (mounted) setState(() => _failed.add(index));
        },
      ),
    );
  }

  void _goTo(int index) {
    if (index < 0 || index >= widget.images.length || index == _index) return;
    _resetSwipe();
    setState(() {
      _index = index;
      _message = null;
      _zoom.value = Matrix4.identity();
      _loadAround(index);
    });
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _goTo(rtl ? _index + 1 : _index - 1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      _goTo(rtl ? _index - 1 : _index + 1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      widget.onClose();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ── Swipe and zoom ───────────────────────────────────────────────────────

  void _resetSwipe() {
    _swipePointer = null;
    _swipeStart = Offset.zero;
    _trackpadPan = Offset.zero;
    _trackpadScroll = Offset.zero;
    _trackpadTimer?.cancel();
    _trackpadTimer = null;
  }

  void _onPointerDown(PointerDownEvent event) {
    _pointers += 1;
    if (_pointers > 1) {
      // Two fingers pinch or pan the picture; they never swipe it.
      _swipePointer = null;
      return;
    }
    _swipePointer = event.pointer;
    _swipeStart = event.position;
  }

  void _onPointerUp(PointerUpEvent event) {
    if (_pointers > 0) _pointers -= 1;
    if (event.pointer != _swipePointer) return;
    _swipePointer = null;
    _swipeBy(event.position - _swipeStart);
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (_pointers > 0) _pointers -= 1;
    if (event.pointer == _swipePointer) _swipePointer = null;
  }

  void _onPanZoomUpdate(PointerPanZoomUpdateEvent event) => _trackpadPan += event.panDelta;

  void _onPanZoomEnd(PointerPanZoomEndEvent event) {
    final delta = _trackpadPan;
    _trackpadPan = Offset.zero;
    _swipeBy(delta);
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.kind != PointerDeviceKind.trackpad) return;
    _trackpadScroll += event.scrollDelta;
    _trackpadTimer?.cancel();
    _trackpadTimer = Timer(_trackpadSettle, () {
      final scroll = _trackpadScroll;
      _trackpadScroll = Offset.zero;
      if (mounted) _swipeBy(-scroll);
    });
  }

  /// A drag of [delta] of the picture changes the image when the picture is
  /// not zoomed and the drag is mostly horizontal: dragging toward the left
  /// edge reveals the picture on the right (next in LTR), dragging toward the
  /// right edge reveals the picture on the left (previous in LTR).
  void _swipeBy(Offset delta) {
    if (_isZoomed) return;
    if (delta.dx.abs() < _swipeDistance || delta.dx.abs() < delta.dy.abs() * 1.5) return;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final towardLeft = delta.dx < 0;
    _goTo(towardLeft == rtl ? _index - 1 : _index + 1);
  }

  void _rememberDoubleTap(TapDownDetails details) {
    final box = _viewerKey.currentContext?.findRenderObject();
    _doubleTapFocus = box is RenderBox ? box.globalToLocal(details.globalPosition) : Offset.zero;
  }

  void _toggleZoom() {
    if (_isZoomed) {
      _zoom.value = Matrix4.identity();
      return;
    }
    final focus = _doubleTapFocus;
    _zoom.value = Matrix4.identity()
      ..translateByDouble(focus.dx, focus.dy, 0, 1)
      ..scaleByDouble(_doubleTapScale, _doubleTapScale, 1, 1)
      ..translateByDouble(-focus.dx, -focus.dy, 0, 1);
  }

  // ── Download ─────────────────────────────────────────────────────────────

  Future<void> _download(AppLocalizations l10n) async {
    final saver = widget.saver;
    final bytes = _resolved[_index];
    if (saver == null || bytes == null || _saving) return;
    final index = _index;
    setState(() {
      _saving = true;
      _message = null;
    });
    String message;
    try {
      final result = await saver.save(bytes: bytes, preferredName: widget.images[index].preferredFileName);
      message = switch (result.outcome) {
        ImageDownloadOutcome.saved => l10n.lightboxDownloadSaved(result.fileName),
        ImageDownloadOutcome.savedToLibrary => l10n.lightboxDownloadSavedToLibrary(result.fileName),
        ImageDownloadOutcome.started => l10n.lightboxDownloadStarted(result.fileName),
      };
    } on ImageDownloadException catch (error) {
      message = switch (error.code) {
        ImageDownloadException.permissionDenied => l10n.lightboxDownloadPermissionDenied,
        ImageDownloadException.storageFull => l10n.lightboxDownloadStorageFull,
        ImageDownloadException.unsupportedFormat => l10n.lightboxDownloadUnsupportedFormat,
        _ => l10n.lightboxDownloadFailed,
      };
    } catch (_) {
      message = l10n.lightboxDownloadFailed;
    }
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (_index == index) _message = message;
    });
  }

  // ── Build ────────────────────────────────────────────────────────────────

  Widget _arrow({required Key key, required String tooltip, required IconData icon, required VoidCallback? onPressed}) =>
      // A tap on a disabled arrow stays on the arrow instead of reaching the
      // tap-to-close surface behind it.
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {},
        child: IconButton.filledTonal(
          key: key,
          tooltip: tooltip,
          onPressed: onPressed,
          // Painted from the left-to-right glyph, never mirrored by the reading
          // direction: the arrow points at its own screen edge.
          icon: Icon(icon, textDirection: TextDirection.ltr),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context) ?? AppLocalizationsEn();
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final image = widget.images[_index];
    final bytes = _resolved[_index];

    final Widget content;
    if (image.knownMissing || _failed.contains(_index)) {
      content = Center(
        key: ImageLightbox.unavailableKey,
        child: _Pill(child: Text(l10n.lightboxImageUnavailable)),
      );
    } else if (bytes != null) {
      content = KeyedSubtree(
        key: _viewerKey,
        child: InteractiveViewer(
          key: ValueKey('lightbox_viewer_$_index'),
          transformationController: _zoom,
          maxScale: 5,
          child: Center(
            child: GestureDetector(
              onTap: () {},
              onDoubleTapDown: _rememberDoubleTap,
              onDoubleTap: _toggleZoom,
              child: Image.memory(
                bytes,
                fit: BoxFit.contain,
                gaplessPlayback: true,
                semanticLabel: image.semanticLabel,
              ),
            ),
          ),
        ),
      );
    } else {
      content = const Center(child: CircularProgressIndicator());
    }

    return Focus(
      autofocus: true,
      onKeyEvent: _onKey,
      child: Material(
        color: Colors.transparent,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onClose,
          child: Listener(
            onPointerDown: _onPointerDown,
            onPointerUp: _onPointerUp,
            onPointerCancel: _onPointerCancel,
            onPointerPanZoomUpdate: _onPanZoomUpdate,
            onPointerPanZoomEnd: _onPanZoomEnd,
            onPointerSignal: _onPointerSignal,
            child: Stack(
              fit: StackFit.expand,
              children: [
                GlassBackdropFilter(
                  filter: AppGlass.dialogFilter,
                  grouped: false,
                  child: ColoredBox(color: AppGlass.dialogSurface(context)),
                ),
                Positioned.fill(child: Semantics(label: image.semanticLabel, child: content)),
                SafeArea(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (_hasGroup) ...[
                        PositionedDirectional(
                          start: 8,
                          top: 0,
                          bottom: 0,
                          child: Center(
                            child: _arrow(
                              key: ImageLightbox.previousKey,
                              tooltip: l10n.lightboxPreviousImage,
                              icon: rtl ? Icons.chevron_right : Icons.chevron_left,
                              onPressed: _canGoPrevious ? () => _goTo(_index - 1) : null,
                            ),
                          ),
                        ),
                        PositionedDirectional(
                          end: 8,
                          top: 0,
                          bottom: 0,
                          child: Center(
                            child: _arrow(
                              key: ImageLightbox.nextKey,
                              tooltip: l10n.lightboxNextImage,
                              icon: rtl ? Icons.chevron_left : Icons.chevron_right,
                              onPressed: _canGoNext ? () => _goTo(_index + 1) : null,
                            ),
                          ),
                        ),
                        Positioned(
                          top: 16,
                          left: 0,
                          right: 0,
                          child: Center(
                            child: _Pill(
                              child: Text(
                                l10n.lightboxCounter(_index + 1, widget.images.length),
                                key: ImageLightbox.counterKey,
                                // Position first, total second, left to right in
                                // every language: an RTL paragraph would flip
                                // the numbers around the slash.
                                textDirection: TextDirection.ltr,
                              ),
                            ),
                          ),
                        ),
                      ],
                      PositionedDirectional(
                        top: 8,
                        end: 8,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          excludeFromSemantics: true,
                          onTap: () {},
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (widget.saver != null)
                                IconButton.filledTonal(
                                  key: ImageLightbox.downloadKey,
                                  tooltip: l10n.lightboxDownload,
                                  onPressed: bytes != null && !_saving ? () => unawaited(_download(l10n)) : null,
                                  icon: _saving
                                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                                      : const Icon(Icons.download_rounded),
                                ),
                              IconButton.filledTonal(
                                key: widget.closeKey,
                                tooltip: l10n.lightboxClose,
                                onPressed: widget.onClose,
                                icon: const Icon(Icons.close),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (_message != null)
                        Positioned(
                          bottom: 16,
                          left: 16,
                          right: 16,
                          child: Center(
                            child: _Pill(
                              child: Text(
                                _message!,
                                key: ImageLightbox.messageKey,
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A control's own nearly-opaque surface, readable over a bright picture in
/// both themes; taps on it never reach the tap-to-close surface.
class _Pill extends StatelessWidget {
  const _Pill({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.92),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: DefaultTextStyle.merge(
            style: TextStyle(color: scheme.onSurface, fontSize: 13),
            child: child,
          ),
        ),
      ),
    );
  }
}
