import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/notifications/application/notification_presence_store.dart';

/// Reports which pending ask cards are actually visible in the viewport.
///
/// A card exists in the timeline whether or not the user is looking at its
/// position; only a card intersecting the visible screen counts. When the
/// surface provides no individual card keys, the whole card group's visibility
/// stands for every request in it.
class NotificationAskCardPresenceReporter extends StatefulWidget {
  const NotificationAskCardPresenceReporter({
    super.key,
    required this.requests,
    required this.cardKeys,
    required this.child,
  });

  final List<DeviceSuspendedRequest> requests;
  final Map<String, GlobalKey> cardKeys;
  final Widget child;

  @override
  State<NotificationAskCardPresenceReporter> createState() => _NotificationAskCardPresenceReporterState();
}

class _NotificationAskCardPresenceReporterState extends State<NotificationAskCardPresenceReporter> {
  final GlobalKey _groupKey = GlobalKey();
  NotificationPresenceStore? _store;
  ScrollPosition? _position;
  bool _scheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _store = context.read<NotificationPresenceStore?>();
    final nextPosition = Scrollable.maybeOf(context)?.position;
    if (!identical(nextPosition, _position)) {
      _position?.removeListener(_schedule);
      _position = nextPosition;
      _position?.addListener(_schedule);
    }
    _schedule();
  }

  @override
  void didUpdateWidget(covariant NotificationAskCardPresenceReporter oldWidget) {
    super.didUpdateWidget(oldWidget);
    _schedule();
  }

  void _schedule() {
    if (_scheduled || !mounted) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      _report();
    });
  }

  void _report() {
    if (!mounted) return;
    final store = _store;
    if (store == null) return;
    final requests = widget.requests;
    if (requests.isEmpty) {
      store.reportVisibleAskCards(const <String>{});
      return;
    }
    final screenHeight = MediaQuery.maybeSizeOf(context)?.height;
    bool isVisible(RenderBox? box) {
      if (box == null || !box.attached || screenHeight == null) return false;
      final top = box.localToGlobal(Offset.zero).dy;
      final bottom = top + box.size.height;
      return bottom > 0 && top < screenHeight;
    }

    final visible = <String>{};
    var anyCardKey = false;
    for (final request in requests) {
      final key = widget.cardKeys[request.requestId];
      if (key != null) anyCardKey = true;
      final context = key?.currentContext;
      final box = context?.findRenderObject();
      if (isVisible(box is RenderBox ? box : null)) {
        visible.add(request.requestId);
      }
    }
    if (!anyCardKey) {
      final groupContext = _groupKey.currentContext;
      final groupBox = groupContext?.findRenderObject();
      if (isVisible(groupBox is RenderBox ? groupBox : null)) {
        visible.addAll(requests.map((request) => request.requestId));
      }
    }
    store.reportVisibleAskCards(visible);
  }

  @override
  void dispose() {
    _position?.removeListener(_schedule);
    final store = _store;
    if (store != null) {
      // Unmounting must not immediately read as "nothing visible": a
      // replacement reporter for the same surface re-reports on the next
      // frame, and clearing in the gap reports seen-then-not-seen. Defer
      // the clear two frames; a replacement's report (generation moved)
      // cancels it, while a card that truly left keeps the clear.
      final generation = store.askVisibilityGeneration;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (store.askVisibilityGeneration == generation) {
            store.reportVisibleAskCards(const <String>{});
          }
        });
      });
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => KeyedSubtree(
    key: _groupKey,
    child: widget.child,
  );
}
