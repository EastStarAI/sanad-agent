import 'package:flutter/widgets.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_block_cache.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';

/// Immutable handle exposed by [MarkdownRenderScope].
class MarkdownRenderScopeHandle {
  const MarkdownRenderScopeHandle({
    required this.cache,
    required this.probe,
    required this.scopeKey,
  });

  final MarkdownBlockCache cache;
  final MarkdownRenderProbe? probe;
  final String scopeKey;
}

/// Owns the conversation-scoped Markdown parse handoff.
///
/// [scopeKey] combines presented ownership (device, session, history open
/// revision, and authenticated account/ownership epoch). When it changes the
/// cache clears in place without changing the child's timeline key or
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
    );
  }

  @override
  void didUpdateWidget(covariant MarkdownRenderScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.scopeKey != oldWidget.scopeKey || widget.cache != oldWidget.cache || widget.probe != oldWidget.probe) {
      if (widget.cache != oldWidget.cache) {
        _ownedCache?.clear();
      }
      _cache.clear();
      _handle = _buildHandle();
    }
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
    // A scope-key change clears the same cache instance in place; dependents
    // already reading that cache remain valid, so only a cache/probe identity
    // change requires an inherited notification.
    return oldWidget.handle.cache != handle.cache || oldWidget.handle.probe != handle.probe;
  }
}
