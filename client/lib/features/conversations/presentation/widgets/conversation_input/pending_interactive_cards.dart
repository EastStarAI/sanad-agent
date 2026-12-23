import 'package:flutter/material.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../../domain/models/device_suspended_request.dart';
import 'conversation_permission_card.dart';
import 'permission_request_presentation.dart';

/// Trailing conversation-scroll cards for pending requests, kept alive across
/// timeline scrolling and announced via a semantics live region.
class PendingInteractiveCards extends StatefulWidget {
  final List<DeviceSuspendedRequest> requests;

  /// The request whose card the Background tasks tab asked for; its card is
  /// outlined and scrolled into view so a tail with several cards is
  /// unambiguous.
  final String? highlightedRequestId;

  const PendingInteractiveCards({
    super.key,
    required this.requests,
    this.highlightedRequestId,
  });

  @override
  State<PendingInteractiveCards> createState() => _PendingInteractiveCardsState();
}

class _PendingInteractiveCardsState extends State<PendingInteractiveCards>
    with AutomaticKeepAliveClientMixin<PendingInteractiveCards> {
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
      child: Column(
        key: const Key('pending_interactive_cards'),
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final request in requests)
            Builder(
              builder: (cardContext) {
                // The card itself is the only context that measures exactly
                // this card, so a reveal centers it instead of the list end.
                if (isHighlighted(request)) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (cardContext.mounted) {
                      Scrollable.ensureVisible(cardContext, alignment: 0.5);
                    }
                  });
                }
                return Container(
                  key: ValueKey('pending_card:${request.requestId}'),
                  width: double.infinity,
                  margin: const EdgeInsets.only(top: 8),
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: isHighlighted(request)
                        ? scheme.primary.withValues(alpha: 0.06)
                        : scheme.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isHighlighted(request)
                          ? scheme.primary
                          : scheme.outline.withValues(alpha: 0.30),
                    ),
                  ),
                  child: ConversationPermissionCard(key: ValueKey('${request.sessionId}:${request.requestId}'), request: request, borderColor: scheme.outline.withValues(alpha: 0.20)),
                );
              },
            ),
        ],
      ),
    );
  }
}
