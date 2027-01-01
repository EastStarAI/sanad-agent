import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/media/media_failure_surface.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Owns the media hydration lifecycle shared by the standalone media card and
/// the generated picture slot: the one load per descriptor, the permanent
/// unavailable answer, the temporary failure surface with its user-initiated
/// retry through the same loader, and the loading state while bytes arrive.
class MediaHydration extends StatefulWidget {
  const MediaHydration({
    super.key,
    required this.media,
    required this.sessionId,
    this.statusToken,
    this.loader,
    required this.retryKey,
    required this.loadingBuilder,
    required this.builder,
  });

  final ViewImageMedia? media;
  final String sessionId;

  /// Changes with the owning event's status so a finished result re-reads its
  /// descriptor exactly once; streaming updates keep the same token.
  final Object? statusToken;

  final ViewImageMediaLoader? loader;
  final Key retryKey;
  final WidgetBuilder loadingBuilder;
  final Widget Function(BuildContext context, Uint8List bytes) builder;

  @override
  State<MediaHydration> createState() => _MediaHydrationState();
}

class _MediaHydrationState extends State<MediaHydration> {
  ViewImageMediaLoad? _load;
  MediaLoadFailure? _blocked;

  @override
  void initState() {
    super.initState();
    _startLoad();
  }

  @override
  void didUpdateWidget(covariant MediaHydration oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.media?.mediaId != widget.media?.mediaId ||
        oldWidget.media?.isAvailable != widget.media?.isAvailable ||
        oldWidget.sessionId != widget.sessionId ||
        oldWidget.statusToken != widget.statusToken) {
      _load?.cancel();
      _startLoad();
    }
  }

  void _startLoad() {
    _load = null;
    _blocked = null;
    final media = widget.media;
    final sessionId = widget.sessionId;
    if (media == null || sessionId.isEmpty) {
      _blocked = MediaLoadFailure.unavailable;
      return;
    }
    if (!media.isAvailable) {
      // The descriptor is the authoritative statement that the media is gone.
      _blocked = MediaLoadFailure.permanentlyMissing;
      return;
    }
    final loader = widget.loader ?? ViewImageMediaRepository.local();
    _load = loader.load(media: media, sessionId: sessionId);
  }

  /// Re-runs hydration after a temporary failure. The retry is user-initiated
  /// and goes through the same loader, so it is admitted like any other load.
  void _retry() {
    if (!mounted) return;
    _load?.cancel();
    setState(_startLoad);
  }

  @override
  void dispose() {
    _load?.cancel();
    super.dispose();
  }

  Widget _failureSurface(BuildContext context, MediaLoadFailure failure) {
    final l10n = AppLocalizations.of(context)!;
    return switch (failure) {
      MediaLoadFailure.temporarilyUnavailable => TemporaryMediaSurface(
        message: l10n.mediaImageTemporaryFailure,
        retryKey: widget.retryKey,
        onRetry: _retry,
      ),
      MediaLoadFailure.permanentlyMissing => const UnavailableViewImage(
        permanentlyMissing: true,
      ),
      MediaLoadFailure.unavailable => const UnavailableViewImage(),
    };
  }

  @override
  Widget build(BuildContext context) {
    final load = _load;
    if (load == null) {
      return _failureSurface(context, _blocked ?? MediaLoadFailure.unavailable);
    }
    return FutureBuilder<Uint8List>(
      future: load.bytes,
      initialData: load.cachedBytes,
      builder: (context, snapshot) {
        final error = snapshot.error;
        if (error != null) {
          return _failureSurface(context, classifyMediaLoadFailure(error));
        }
        final bytes = snapshot.data;
        if (bytes == null) return widget.loadingBuilder(context);
        return widget.builder(context, bytes);
      },
    );
  }
}
