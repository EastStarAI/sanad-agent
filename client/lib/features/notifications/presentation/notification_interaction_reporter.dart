import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/notifications/application/notification_presence_store.dart';
import 'package:sanad_client/features/notifications/application/notification_seen_owner.dart';

/// Feeds local pointer and key actions to the seen owner without reporting any
/// activity to the Agent. The owner itself decides whether an action refreshes
/// presence or qualifies as returning after being away.
class NotificationInteractionReporter extends StatefulWidget {
  const NotificationInteractionReporter({
    super.key,
    required this.owner,
    required this.child,
  });

  final NotificationSeenOwner owner;
  final Widget child;

  @override
  State<NotificationInteractionReporter> createState() => _NotificationInteractionReporterState();
}

class _NotificationInteractionReporterState extends State<NotificationInteractionReporter> {
  bool _keyHandlerAttached = false;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    _keyHandlerAttached = true;
  }

  bool _onKey(KeyEvent event) {
    if (event is KeyDownEvent) {
      widget.owner.recordInteraction();
    }
    return false;
  }

  void _onPointer() => widget.owner.recordInteraction();

  @override
  void dispose() {
    if (_keyHandlerAttached) {
      HardwareKeyboard.instance.removeHandler(_onKey);
      _keyHandlerAttached = false;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: (_) => _onPointer(),
    onPointerHover: (_) => _onPointer(),
    onPointerSignal: (_) => _onPointer(),
    child: widget.child,
  );
}

/// Projects the visible conversation timeline's end state into presence.
abstract final class NotificationPresenceProjection {
  static void reportTailFrom(
    BuildContext context, {
    required bool atEnd,
  }) {
    final store = context.read<NotificationPresenceStore?>();
    store?.reportConversationTail(atEnd);
  }
}
