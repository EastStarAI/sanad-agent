import 'package:flutter/material.dart';
import 'package:intl/intl.dart' as intl;

import '../../../../core/theme/app_typography.dart';
import '../../../../features/conversations/domain/models/llm_usage_snapshot.dart';
import '../../../../features/conversations/domain/models/session.dart';
import '../../../../features/conversations/domain/models/session_execution_snapshot.dart';
import '../../../../features/conversations/presentation/widgets/sidebar/sidebar_conversation_row.dart'
    show formatCompactRelativeTime;
import '../../../../features/devices/domain/models/device_config.dart';
import '../../../../features/devices/presentation/utils/device_ui_mapper.dart';
import '../../../../infrastructure/local_tools/workspace_policy.dart';
import '../../../../l10n/app_localizations.dart';

/// Presentational conversation details shown in the right panel.
///
/// Every field is optional: a missing source renders nothing rather than a
/// placeholder, so the tab stays useful before a session, device, or usage
/// snapshot is available. Values are supplied by the owning connector.
class ConversationDetailsTab extends StatelessWidget {
  const ConversationDetailsTab({
    super.key,
    this.session,
    this.device,
    this.execution,
    this.usage,
    this.permissionMode,
  });

  final Session? session;
  final DeviceConfig? device;
  final SessionExecutionSnapshot? execution;
  final LlmUsageSnapshot? usage;
  final WorkspacePermissionMode? permissionMode;

  static String _number(int value) => intl.NumberFormat.decimalPattern().format(value);

  static String? _text(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  static String _stateLabel(
    SessionExecutionState state,
    AppLocalizations l10n,
  ) {
    switch (state) {
      case SessionExecutionState.idle:
        return l10n.rightPanelStateIdle;
      case SessionExecutionState.queued:
        return l10n.rightPanelStateQueued;
      case SessionExecutionState.running:
        return l10n.rightPanelStateRunning;
      case SessionExecutionState.waiting:
        return l10n.rightPanelStateWaiting;
      case SessionExecutionState.blocked:
        return l10n.rightPanelStateBlocked;
      case SessionExecutionState.resuming:
        return l10n.rightPanelStateResuming;
      case SessionExecutionState.stopping:
        return l10n.rightPanelStateStopping;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final title = _text(session?.title);
    final model = _text(session?.modelDisplay) ?? _text(session?.model);
    final provider = _text(session?.modelProvider);
    final thinkingMode = _text(session?.thinkingMode);
    final workspace =
        _text(session?.workspacePath) ?? _text(session?.workspaceName);
    final deviceName = device == null ? null : _text(device!.displayName(l10n));
    final state = execution?.state;
    final fraction = usage?.usageFraction;
    final inputTokens = usage?.inputTokens;
    final contextWindow = usage?.contextWindowTokens;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null)
            _DetailRow(label: l10n.rightPanelDetailsConversation, value: title),
          if (state != null)
            _DetailRow(
              label: l10n.rightPanelDetailsState,
              value: _stateLabel(state, l10n),
            ),
          if (permissionMode != null)
            _DetailRow(
              label: l10n.rightPanelDetailsPermissionMode,
              value: switch (permissionMode!) {
                WorkspacePermissionMode.defaultMode =>
                  l10n.workspacePermissionModeDefault,
                WorkspacePermissionMode.fullAccess =>
                  l10n.workspacePermissionModeFullAccess,
              },
            ),
          if (workspace != null)
            _DetailRow(
              label: l10n.workspaceLabel,
              value: workspace,
              monospace: true,
              latin: true,
            ),
          if (deviceName != null)
            _DetailRow(
              label: l10n.rightPanelDetailsDevice,
              value: device!.isOnline
                  ? '$deviceName · ${l10n.connected}'
                  : '$deviceName · ${l10n.disconnected}',
            ),
          if (model != null) _DetailRow(label: l10n.model, value: model),
          if (provider != null)
            _DetailRow(label: l10n.rightPanelDetailsProvider, value: provider),
          if (thinkingMode != null)
            _DetailRow(
              label: l10n.rightPanelDetailsThinkingMode,
              value: thinkingMode,
            ),
          if (session != null)
            _DetailRow(
              label: l10n.rightPanelDetailsUpdated,
              value: formatCompactRelativeTime(
                session!.updatedAt,
                localeOverride: Localizations.maybeLocaleOf(context),
              ),
              latin: true,
            ),
          if (fraction != null && inputTokens != null && contextWindow != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: _ContextUsageCard(
                fraction: fraction,
                inputTokens: inputTokens,
                contextWindow: contextWindow,
              ),
            ),
        ],
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.label,
    required this.value,
    this.monospace = false,
    this.latin = false,
  });

  final String label;
  final String value;
  final bool monospace;
  final bool latin;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      key: ValueKey('right-panel-detail-$label'),
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: monospace
                ? AppTypography.mono(textStyle: theme.textTheme.bodyMedium)
                : theme.textTheme.bodyMedium,
            textDirection: latin ? TextDirection.ltr : null,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _ContextUsageCard extends StatelessWidget {
  const _ContextUsageCard({
    required this.fraction,
    required this.inputTokens,
    required this.contextWindow,
  });

  final double fraction;
  final int inputTokens;
  final int contextWindow;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.rightPanelDetailsContextUse,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              Text(
                l10n.rightPanelDetailsContextPercent(
                  (fraction * 100).round(),
                ),
                style: theme.textTheme.labelSmall,
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(value: fraction, minHeight: 4),
          ),
          const SizedBox(height: 6),
          Text(
            l10n.rightPanelDetailsContextTokens(
              ConversationDetailsTab._number(inputTokens),
              ConversationDetailsTab._number(contextWindow),
            ),
            textDirection: TextDirection.ltr,
            style: AppTypography.mono(
              textStyle: theme.textTheme.labelSmall,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
