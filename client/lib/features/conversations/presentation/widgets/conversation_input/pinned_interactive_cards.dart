import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../domain/models/device_suspended_request.dart';
import '../../bloc/conversation_input_cubit.dart';
import '../../bloc/conversation_input_state.dart';
import 'conversation_permission_card.dart';
import 'permission_request_presentation.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Pinned pending interactive cards above the composer, ordered by request
/// time and height-bounded so the composer stays usable on compact viewports.
class PinnedInteractiveCards extends StatelessWidget {
  final double maxHeight;
  const PinnedInteractiveCards({super.key, required this.maxHeight});

  static double maxHeightFor(double viewportHeight) {
    if (viewportHeight <= 0) return 0;
    return math.min(math.max(0.0, viewportHeight - 160.0), viewportHeight * 0.5).clamp(0.0, 420.0);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return BlocBuilder<ConversationInputCubit, ConversationInputState>(
      buildWhen: (prev, curr) => !listEquals(
        prev.effectivePendingSuspendedRequests,
        curr.effectivePendingSuspendedRequests,
      ),
      builder: (context, state) {
        final requests = state.effectivePendingSuspendedRequests;
        if (requests.isEmpty || maxHeight <= 0) return const SizedBox.shrink();
        final l10n = AppLocalizations.of(context)!;
        String titleFor(DeviceSuspendedRequest request) => request.toolName == 'system_ask_user'
            ? l10n.clarifyingQuestionHeader(1, request.questions.length)
            : request.isSecretRequest
            ? l10n.secretRequestTitle
            : PermissionRequestPresentation.fromRequest(request, l10n).title;
        return Semantics(
          key: const Key('pinned_interactive_cards_live_region'),
          container: true,
          liveRegion: true,
          label: requests.map(titleFor).join('. '),
          child: ConstrainedBox(
            key: const Key('pinned_interactive_cards'),
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: SingleChildScrollView(
              key: const Key('pinned_interactive_cards_scroll'),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final request in requests)
                    Container(
                      key: ValueKey('pinned_card:${request.requestId}'),
                      width: double.infinity,
                      margin: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: scheme.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: scheme.outline.withValues(alpha: 0.30)),
                      ),
                      child: ConversationPermissionCard(
                        key: ValueKey(request.requestId),
                        request: request,
                        borderColor: scheme.outline.withValues(alpha: 0.20),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
