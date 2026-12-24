import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../../domain/models/device_suspended_request.dart';
import '../../bloc/conversation_input_state.dart';
import 'composer_surface.dart';
import 'conversation_permission_card.dart';
import 'permission_request_presentation.dart';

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

/// Trailing conversation-scroll cards for pending requests, kept alive across
/// timeline scrolling and announced via a semantics live region.
class PendingInteractiveCards extends StatefulWidget {
  final List<DeviceSuspendedRequest> requests;

  /// One stable place per request id, owned by the timeline: when a card moves
  /// between the tail run and its call's row (or either row is rebuilt), the
  /// same key carries the card's state - including a typed secret - instead of
  /// starting a fresh card.
  final Map<String, GlobalKey> cardKeys;

  /// The request whose card the Background tasks tab asked for; its card is
  /// outlined and scrolled into view so a tail with several cards is
  /// unambiguous.
  final String? highlightedRequestId;

  /// Monotonic counter identifying each reveal request so the same card can
  /// be revealed twice without re-scrolling on unrelated rebuilds.
  final int revealRevision;

  /// Scrolls the highlighted card into the conversation's visible band.
  final ValueChanged<BuildContext>? onRevealCard;

  /// Whether the card shares the composer's translucent fill; false when the
  /// composer's own blur is off and its surface is solid.
  final bool translucent;

  /// Called after the card group changes its laid-out size, so the timeline
  /// can reveal the newest card through its bounded follow path.
  final VoidCallback? onLayoutChanged;

  const PendingInteractiveCards({
    super.key,
    required this.requests,
    this.cardKeys = const {},
    this.highlightedRequestId,
    this.revealRevision = 0,
    this.onRevealCard,
    this.translucent = true,
    this.onLayoutChanged,
  });

  @override
  State<PendingInteractiveCards> createState() => _PendingInteractiveCardsState();
}

class _PendingInteractiveCardsState extends State<PendingInteractiveCards>
    with AutomaticKeepAliveClientMixin<PendingInteractiveCards> {
  int _revealedRevision = -1;
  String? _revealedRequestId;

  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final requests = widget.requests;
    if (requests.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    String titleFor(DeviceSuspendedRequest r) => r.toolName == 'system_ask_user'
        ? l10n.clarifyingQuestionHeader(1, r.questions.length)
        : r.isSecretRequest ? l10n.secretRequestTitle : PermissionRequestPresentation.fromRequest(r, l10n).title;
    bool isHighlighted(DeviceSuspendedRequest request) =>
        widget.highlightedRequestId != null &&
        request.requestId == widget.highlightedRequestId;
    return Semantics(
      key: const Key('pending_interactive_cards_live_region'),
      container: true,
      liveRegion: true,
      label: requests.map(titleFor).join('. '),
      child: NotificationListener<SizeChangedLayoutNotification>(
        onNotification: (_) {
          widget.onLayoutChanged?.call();
          return false;
        },
        child: SizeChangedLayoutNotifier(
          child: Column(
            key: const Key('pending_interactive_cards'),
            mainAxisSize: MainAxisSize.min,
            children: [
          for (final request in requests)
            Builder(
              // The column's immediate child carries the request identity:
              // answering one request reorders the rest by key instead of
              // rebuilding the survivor's card (and dropping its draft).
              key:
                  widget.cardKeys[request.requestId] ??
                  ValueKey('pending_card_slot:${request.requestId}'),
              builder: (cardContext) {
                // The card itself is the only context that measures exactly
                // this card; reveal it once per request through the timeline
                // owner so it fits above the composer (top-aligned if taller).
                if (isHighlighted(request) &&
                    (widget.revealRevision != _revealedRevision ||
                        request.requestId != _revealedRequestId)) {
                  _revealedRevision = widget.revealRevision;
                  _revealedRequestId = request.requestId;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (!cardContext.mounted) return;
                    final reveal = widget.onRevealCard;
                    if (reveal != null) {
                      reveal(cardContext);
                    } else {
                      Scrollable.ensureVisible(cardContext, alignment: 0.0);
                    }
                  });
                }
                final highlighted = isHighlighted(request);
                return Container(
                  key: ValueKey('pending_card:${request.requestId}'),
                  width: double.infinity,
                  margin: const EdgeInsets.only(top: 8),
                  child: ComposerSurface(
                    // The card scrolls with the conversation, so it takes the
                    // composer's own fill and leaves the backdrop filter to
                    // surfaces that do not repaint while scrolling; a composer
                    // without blur keeps a solid card too.
                    blur: false,
                    translucent: widget.translucent,
                    color: highlighted
                        ? ComposerSurface.fill(
                            scheme,
                            highlighted: true,
                            translucent: widget.translucent,
                          )
                        : null,
                    borderColor: highlighted ? scheme.primary : null,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: ConversationPermissionCard(
                        key: ValueKey('${request.sessionId}:${request.requestId}'),
                        request: request,
                        borderColor: scheme.outline.withValues(alpha: 0.20),
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
          ),
        ),
      ),
    );
  }
}
