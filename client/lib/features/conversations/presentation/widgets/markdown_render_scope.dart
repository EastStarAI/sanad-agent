import 'package:flutter/widgets.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_block_cache.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_row_completion_witness.dart';

/// Immutable handle exposed by [MarkdownRenderScope].
class MarkdownRenderScopeHandle {
  const MarkdownRenderScopeHandle({
    required this.cache,
    required this.probe,
    required this.scopeKey,
    required this.completionWitness,
  });

  final MarkdownBlockCache cache;
  final MarkdownRenderProbe? probe;
  final String scopeKey;

  /// Pairs mounted live rows with distinct-ID terminal settle rows in this
  /// scope; replaced with the handle on every scope/cache/probe change.
  final MarkdownRowCompletionWitness completionWitness;
}

/// Owns the conversation-scoped Markdown parse handoff.
///
/// [scopeKey] combines presented ownership (device, session, history open
/// revision, and authenticated account/ownership epoch). When it changes the
/// scope publishes a fresh owned cache and notifies mounted consumers so they
/// reset their row entries without changing the child's timeline key or
/// resetting scroll; disposal clears it as well.
class MarkdownRenderScope extends StatefulWidget {
  const MarkdownRenderScope({
    super.key,
    required this.scopeKey,
    required this.child,
    this.probe,
    this.cache,
  });

  final String scopeKey;
  final Widget child;
  final MarkdownRenderProbe? probe;
  final MarkdownBlockCache? cache;

  static MarkdownRenderScopeHandle? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<_MarkdownRenderScopeInherited>()?.handle;
  }

  @override
  State<MarkdownRenderScope> createState() => _MarkdownRenderScopeState();
}

class _MarkdownRenderScopeState extends State<MarkdownRenderScope> {
  MarkdownBlockCache? _ownedCache;
  late MarkdownRenderScopeHandle _handle;

  MarkdownBlockCache get _cache => widget.cache ?? (_ownedCache ??= MarkdownBlockCache(probe: widget.probe));

  @override
  void initState() {
    super.initState();
    _handle = _buildHandle();
  }

  MarkdownRenderScopeHandle _buildHandle() {
    return MarkdownRenderScopeHandle(
      cache: _cache,
      probe: widget.probe,
      scopeKey: widget.scopeKey,
      completionWitness: MarkdownRowCompletionWitness(),
    );
  }

  @override
  void didUpdateWidget(covariant MarkdownRenderScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    final scopeChanged = widget.scopeKey != oldWidget.scopeKey;
    final cacheChanged = widget.cache != oldWidget.cache;
    final probeChanged = widget.probe != oldWidget.probe;
    if (!scopeChanged && !cacheChanged && !probeChanged) return;
    final outgoingCache = _handle.cache;
    if (widget.cache == null && (scopeChanged || probeChanged || cacheChanged)) {
      _ownedCache?.clear();
      _ownedCache = MarkdownBlockCache(probe: widget.probe);
    } else if (cacheChanged) {
      _ownedCache?.clear();
      widget.cache?.clear();
    } else {
      _cache.clear();
    }
    if (!identical(outgoingCache, _cache)) {
      outgoingCache.clear();
    }
    _handle = _buildHandle();
  }

  @override
  void dispose() {
    final cache = widget.cache ?? _ownedCache;
    cache?.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _MarkdownRenderScopeInherited(
      handle: _handle,
      child: widget.child,
    );
  }
}

class _MarkdownRenderScopeInherited extends InheritedWidget {
  const _MarkdownRenderScopeInherited({
    required this.handle,
    required super.child,
  });

  final MarkdownRenderScopeHandle handle;

  @override
  bool updateShouldNotify(covariant _MarkdownRenderScopeInherited oldWidget) {
    return !identical(oldWidget.handle, handle);
  }
}
