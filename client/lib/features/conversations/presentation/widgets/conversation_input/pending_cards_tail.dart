import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/utils/pending_card_reveal_controller.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/pending_interactive_cards.dart';

/// The waiting cards of [sessionId] in [state], in request order.
List<DeviceSuspendedRequest> pendingRequestsFor(
  ConversationInputState state,
  String? sessionId,
) => sessionId == null
    ? const []
    : state.effectivePendingSuspendedRequests
        .where((request) => request.sessionId == sessionId)
        .toList(growable: false);

/// Whether [current] changes the waiting cards shown for [sessionId].
bool pendingRequestsChanged(
  ConversationInputState previous,
  ConversationInputState current,
  String? sessionId,
) => !listEquals(
  pendingRequestsFor(previous, sessionId),
  pendingRequestsFor(current, sessionId),
);

/// The conversation's trailing waiting cards.
///
/// Owns the tail's projection (which requests belong to this session), its
/// layout notifications, and the Background tasks tab's reveal: a request
/// scrolls the tail into view and highlights the named card. The conversation
/// keeps the scroll owner, so [onReveal] is its scroll entry.
class PendingCardsTail extends StatefulWidget {
  const PendingCardsTail({
    super.key,
    required this.cardsKey,
    required this.sessionId,
    required this.reveal,
    required this.onReveal,
    required this.onLayoutChanged,
  });

  /// Keys the cards themselves so the conversation can measure the tail.
  final GlobalKey cardsKey;
  final String? sessionId;
  final PendingCardRevealController? reveal;
  final VoidCallback onReveal;
  final VoidCallback onLayoutChanged;

  @override
  State<PendingCardsTail> createState() => _PendingCardsTailState();
}

class _PendingCardsTailState extends State<PendingCardsTail> {
  String? _highlightedToolCallId;

  @override
  void initState() {
    super.initState();
    widget.reveal?.addListener(_handleReveal);
  }

  @override
  void didUpdateWidget(PendingCardsTail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reveal != widget.reveal) {
      oldWidget.reveal?.removeListener(_handleReveal);
      widget.reveal?.addListener(_handleReveal);
    }
  }

  @override
  void dispose() {
    widget.reveal?.removeListener(_handleReveal);
    super.dispose();
  }

  void _handleReveal() {
    final toolCallId = widget.reveal?.toolCallId;
    if (toolCallId == null || !mounted) return;
    setState(() => _highlightedToolCallId = toolCallId);
    widget.onReveal();
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<SizeChangedLayoutNotification>(
        onNotification: (_) {
          widget.onLayoutChanged();
          return false;
        },
        child: SizeChangedLayoutNotifier(
          child: BlocBuilder<ConversationInputCubit, ConversationInputState>(
            buildWhen: (previous, current) =>
                pendingRequestsChanged(previous, current, widget.sessionId),
            builder: (context, state) => PendingInteractiveCards(
              key: widget.cardsKey,
              requests: pendingRequestsFor(state, widget.sessionId),
              highlightedToolCallId: _highlightedToolCallId,
            ),
          ),
        ),
      );
}
