import 'package:flutter/material.dart';
import 'package:intl/intl.dart' as intl;

import '../../../../core/theme/app_typography.dart';
import '../../../../features/conversations/domain/models/llm_usage_snapshot.dart';
import '../../../../features/conversations/domain/models/session.dart';
import '../../../../features/conversations/domain/models/session_execution_snapshot.dart';
import '../../../../features/conversations/presentation/utils/provider_route_label.dart';
import '../../../../features/devices/domain/models/device_config.dart';
import '../../../../features/devices/presentation/utils/device_ui_mapper.dart';
import '../../../../l10n/app_localizations.dart';
import '../widgets/right_panel_sheet.dart';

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
    this.providerDisplayNames = const {},
    this.notificationsEnabled,
    this.onNotificationsChanged,
  });

  final Session? session;
  final DeviceConfig? device;
  final SessionExecutionSnapshot? execution;
  final LlmUsageSnapshot? usage;

  /// Provider display names of the conversation's logical device, the same
  /// projection the composer names a model route with.
  final Map<String, String> providerDisplayNames;

  /// The conversation's notification switch, or null when the connected
  /// Agent cannot persist it; a null value hides the row.
  final bool? notificationsEnabled;

  /// Receives the requested switch value.
  final ValueChanged<bool>? onNotificationsChanged;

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
    final model =
        modelRouteLabel(
          session: session,
          providerId: sessionModelProviderId(session),
          modelId: _text(session?.model),
          providerDisplayNames: providerDisplayNames,
        ) ??
        _text(session?.modelDisplay) ??
        _text(session?.model);
    final workspace = _text(session?.workspacePath) ?? _text(session?.workspaceName);
    final deviceName = device == null ? null : _text(device!.displayName(l10n));
    final state = execution?.state;
    final fraction = usage?.usageFraction;
    final inputTokens = usage?.inputTokens;
    final contextWindow = usage?.contextWindowTokens;

    return SingleChildScrollView(
      key: const PageStorageKey('right_panel_details_scroll'),
      controller: RightPanelSheet.isInSheet(context) ? PrimaryScrollController.maybeOf(context) : null,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null)
            _DetailRow(
              id: 'conversation',
              label: l10n.rightPanelDetailsConversation,
              value: title,
            ),
          if (state != null)
            _DetailRow(
              id: 'state',
              label: l10n.rightPanelDetailsState,
              value: _stateLabel(state, l10n),
            ),
          if (workspace != null)
            _DetailRow(
              id: 'workspace',
              label: l10n.workspaceLabel,
              value: workspace,
              monospace: true,
              latin: true,
              tooltip: true,
            ),
          if (deviceName != null)
            _DetailRow(
              id: 'device',
              label: l10n.rightPanelDetailsDevice,
              value: device!.isOnline ? '$deviceName · ${l10n.connected}' : '$deviceName · ${l10n.disconnected}',
            ),
          if (model != null) _DetailRow(id: 'model', label: l10n.model, value: model),
          if (notificationsEnabled != null)
            _NotificationSwitchRow(
              enabled: notificationsEnabled!,
              onChanged: onNotificationsChanged,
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
    required this.id,
    required this.label,
    required this.value,
    this.monospace = false,
    this.latin = false,
    this.tooltip = false,
  });

  final String id;
  final String label;
  final String value;
  final bool monospace;
  final bool latin;

  /// Whether the full value stays reachable when the two-line row ellipsizes.
  final bool tooltip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final valueText = Text(
      value,
      key: ValueKey('right-panel-detail-value-$id'),
      style: monospace ? AppTypography.mono(textStyle: theme.textTheme.bodyMedium) : theme.textTheme.bodyMedium,
      textDirection: latin ? TextDirection.ltr : null,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
    return Padding(
      key: ValueKey('right-panel-detail-$id'),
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
          if (tooltip) Tooltip(message: value, child: valueText) else valueText,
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
                key: const ValueKey('right-panel-detail-value-context-percent'),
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
            key: const ValueKey('right-panel-detail-value-context-tokens'),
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

/// The per-conversation notification switch.
///
/// On the phone sheet the whole label row is a touch-sized target; docked it is
/// a compact label and switch. A null [onChanged] disables the control.
class _NotificationSwitchRow extends StatelessWidget {
  const _NotificationSwitchRow({required this.enabled, this.onChanged});

  final bool enabled;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final onChanged = this.onChanged;
    final label = Text(
      l10n.rightPanelDetailsNotifications,
      style: theme.textTheme.labelSmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    final inSheet = RightPanelSheet.isInSheet(context);

    return Padding(
      key: const ValueKey('right-panel-detail-notifications'),
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: inSheet
                    ? InkWell(
                        onTap: onChanged == null ? null : () => onChanged(!enabled),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minHeight: RightPanelSheet.minTargetSize,
                          ),
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: label,
                          ),
                        ),
                      )
                    : label,
              ),
              Switch(
                key: const ValueKey('right-panel-detail-value-notifications'),
                value: enabled,
                onChanged: onChanged,
              ),
            ],
          ),
          if (!enabled)
            Text(
              l10n.rightPanelDetailsNotificationsOff,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }
}
