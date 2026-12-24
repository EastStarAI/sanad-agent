import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/suspended_answer_failure.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/utils/pending_card_reveal_controller.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/pending_interactive_cards.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/toast_utils.dart';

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
/// highlights the named card and scrolls it into view. The intent survives
/// this widget being unmounted, so a request made while the lazy tail is out
/// of the viewport applies when it mounts.
class PendingCardsTail extends StatefulWidget {
  const PendingCardsTail({
    super.key,
    required this.cardsKey,
    required this.sessionId,
    required this.reveal,
    this.onRevealCard,
    required this.onLayoutChanged,
    this.translucent = true,
  });

  /// Keys the cards themselves so the conversation can measure the tail.
  final GlobalKey cardsKey;
  final String? sessionId;
  final PendingCardRevealController? reveal;
  final ValueChanged<BuildContext>? onRevealCard;
  final VoidCallback onLayoutChanged;

  /// Whether the cards share the composer's translucent fill; false when the
  /// composer's own blur is off and its surface is solid.
  final bool translucent;

  @override
  State<PendingCardsTail> createState() => _PendingCardsTailState();
}

class _PendingCardsTailState extends State<PendingCardsTail> {
  int _appliedRevision = -1;
  String? _highlightedRequestId;

  @override
  void initState() {
    super.initState();
    widget.reveal?.addListener(_handleReveal);
    // An intent that arrived while the lazy tail was unmounted applies now.
    WidgetsBinding.instance.addPostFrameCallback((_) => _handleReveal());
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
    final reveal = widget.reveal;
    if (reveal == null || !mounted || reveal.revision == _appliedRevision) return;
    _appliedRevision = reveal.revision;
    final intent = reveal.intent;
    if (intent == null || intent.sessionId != widget.sessionId) return;
    setState(() => _highlightedRequestId = intent.requestId);
    reveal.consume(intent);
  }

  @override
  Widget build(BuildContext context) => NotificationListener<SizeChangedLayoutNotification>(
    onNotification: (_) {
      widget.onLayoutChanged();
      return false;
    },
    child: SizeChangedLayoutNotifier(
      child: BlocConsumer<ConversationInputCubit, ConversationInputState>(
        listenWhen: (previous, current) =>
            previous.error != current.error && current.error == SuspendedAnswerFailure.workspaceUnavailable,
        listener: (context, state) => ToastUtils.showError(
          context,
          AppLocalizations.of(context)!.suspendedAnswerFolderMissing,
          key: const ValueKey('suspended-answer-folder-missing'),
        ),
        buildWhen: (previous, current) => pendingRequestsChanged(previous, current, widget.sessionId),
        builder: (context, state) => PendingInteractiveCards(
          key: widget.cardsKey,
          requests: pendingRequestsFor(state, widget.sessionId),
          highlightedRequestId: _highlightedRequestId,
          revealRevision: _appliedRevision,
          onRevealCard: widget.onRevealCard,
          translucent: widget.translucent,
        ),
      ),
    ),
  );
}
