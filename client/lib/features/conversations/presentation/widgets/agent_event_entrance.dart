import 'dart:async';

import 'package:flutter/material.dart';

/// Gives a structurally new agent event one fade/slide entrance transition.
///
/// Once the animation completes the child is returned directly so no opacity
/// or transform composition stays in the tree.
class AgentEventEntrance extends StatefulWidget {
  const AgentEventEntrance({
    super.key,
    required this.animate,
    required this.child,
  });

  final bool animate;
  final Widget child;

  @override
  State<AgentEventEntrance> createState() => _AgentEventEntranceState();
}

class _AgentEventEntranceState extends State<AgentEventEntrance> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _progress;
  final GlobalKey _childHostKey = GlobalKey();
  late bool _isComplete;

  @override
  void initState() {
    super.initState();
    _isComplete = !widget.animate;
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      value: widget.animate ? 0 : 1,
    )..addStatusListener(_handleAnimationStatus);
    _progress = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
    );
    if (widget.animate) {
      unawaited(_controller.forward());
    }
  }

  void _handleAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted && !_isComplete) {
      setState(() => _isComplete = true);
    }
  }

  @override
  void didUpdateWidget(covariant AgentEventEntrance oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animate && !oldWidget.animate) {
      _isComplete = false;
      _controller.value = 0;
      unawaited(_controller.forward());
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_handleAnimationStatus);
    _controller.dispose();
    super.dispose();
  }

  Widget _hostChild() => KeyedSubtree(key: _childHostKey, child: widget.child);

  @override
  Widget build(BuildContext context) {
    if (_isComplete) return _hostChild();

    return FadeTransition(
      opacity: _progress,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.04),
          end: Offset.zero,
        ).animate(_progress),
        child: _hostChild(),
      ),
    );
  }
}
