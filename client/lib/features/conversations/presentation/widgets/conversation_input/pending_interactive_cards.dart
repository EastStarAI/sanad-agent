import 'package:flutter/material.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../../domain/models/device_suspended_request.dart';
import 'conversation_permission_card.dart';
import 'permission_request_presentation.dart';

/// Trailing conversation-scroll cards for pending requests, kept alive across
/// timeline scrolling and announced via a semantics live region.
class PendingInteractiveCards extends StatefulWidget {
  final List<DeviceSuspendedRequest> requests;

  /// The tool call whose card the Background tasks tab asked for; its card is
  /// outlined so a tail with several cards is unambiguous.
  final String? highlightedToolCallId;

  const PendingInteractiveCards({
    super.key,
    required this.requests,
    this.highlightedToolCallId,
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
        widget.highlightedToolCallId != null && request.toolCallId == widget.highlightedToolCallId;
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
            Container(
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
            ),
        ],
      ),
    );
  }
}
