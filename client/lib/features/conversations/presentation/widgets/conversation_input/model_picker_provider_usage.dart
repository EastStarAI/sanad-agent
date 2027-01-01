import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/presentation/utils/locale_date_time.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';

/// The usage slot of one provider header in the chat model picker: the shared
/// [PickerUsageRing] with its tap-to-reveal details plus the provider's own
/// refresh button. Hidden until the provider reports usage support.
class ModelPickerProviderUsage extends StatelessWidget {
  const ModelPickerProviderUsage({
    super.key,
    required this.providerId,
    required this.agent,
  });

  final String providerId;
  final DeviceConfig? agent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    return BlocBuilder<ProviderUsageCubit, ProviderUsageState>(
      builder: (context, usageState) {
        final deviceId = agent?.id ?? context.read<ProviderUsageCubit>().localDeviceId;
        final entry = usageState.entry(deviceId, providerId);
        final supports = usageState.support.supports(deviceId, providerId);

        if (!supports || entry == null || entry.phase == ProviderUsagePhase.hidden) {
          return const SizedBox.shrink();
        }

        final isLoading = entry.phase == ProviderUsagePhase.loading || entry.backgroundRefreshing;
        final hasSnapshot = entry.hasVisibleSnapshot;

        double? progress;
        if (hasSnapshot && entry.result?.snapshot?.windows != null) {
          double maxProgress = 0.0;
          for (final window in entry.result!.snapshot!.windows) {
            final remaining = window.remainingPercent;
            final used = window.usedPercent;
            final p = (used ?? (remaining != null ? 100.0 - remaining : 0.0)) / 100.0;
            if (p > maxProgress) {
              maxProgress = p;
            }
          }
          progress = maxProgress.clamp(0.0, 1.0);
        }

        String formatPercent(double value) =>
            value == value.roundToDouble() ? value.toInt().toString() : value.toStringAsFixed(1);

        final List<String> tooltipLines = [];
        String formatRelativeTime(DateTime at) {
          final local = at.toLocal();
          final delta = DateTime.now().difference(local);
          if (delta.inSeconds < 30) return l10n.providerUsageUpdatedJustNow;
          final String when;
          if (delta.inMinutes < 1) {
            when = l10n.providerUsageAgoSeconds(delta.inSeconds);
          } else if (delta.inHours < 1) {
            when = l10n.providerUsageAgoMinutes(delta.inMinutes);
          } else if (delta.inHours < 24) {
            when = l10n.providerUsageAgoHours(delta.inHours);
          } else {
            when = formatLocaleDateTime(context, local, 'EEE, MMM d, HH:mm');
          }
          return l10n.providerUsageUpdated(when);
        }

        if (entry.fetchedAt != null) {
          tooltipLines.add(formatRelativeTime(entry.fetchedAt!));

          if (entry.result?.snapshot?.windows != null) {
            for (final window in entry.result!.snapshot!.windows) {
              final label = switch (window.type) {
                'session' => l10n.providerUsageWindowSession,
                'weekly' => l10n.providerUsageWindowWeekly,
                'monthly' => l10n.providerUsageWindowMonthly,
                _ => window.label,
              };
              final remaining = window.remainingPercent;
              final used = window.usedPercent;
              final double? remainingVal =
                  remaining ?? (used != null ? (100.0 - used).clamp(0.0, 100.0) : null);
              if (remainingVal != null) {
                final percent = formatPercent(remainingVal);
                tooltipLines.add(
                  window.resetAt == null
                      ? l10n.pickerUsageRemaining(label, percent)
                      : l10n.pickerUsageRemainingLine(
                          label,
                          percent,
                          _formatResetRelative(context, l10n, window.resetAt!),
                        ),
                );
              }
            }
          }

          final resets = entry.result?.snapshot?.availableResets ?? 0;
          if (resets > 0) {
            tooltipLines.add(l10n.pickerUsageResetsAvailable(resets));
          }
        } else if (isLoading) {
          tooltipLines.add(l10n.providerUsageLoading);
        } else {
          tooltipLines.add(l10n.pickerUsageNoData);
        }
        final tooltipMessage = tooltipLines.join('\n');

        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            PickerUsageRing(value: progress, tooltip: tooltipMessage),
            const SizedBox(width: 6),
            IconButton(
              icon: isLoading
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: AppProgressIndicator(strokeWidth: 1.5),
                    )
                  : Icon(Icons.refresh, size: 18, color: theme.colorScheme.primary),
              onPressed: isLoading
                  ? null
                  : () => context.read<ProviderUsageCubit>().refresh(
                      instanceId: providerId,
                      agent: agent,
                    ),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
              visualDensity: VisualDensity.compact,
              tooltip: AppLocalizations.of(context)!.refreshUsage,
            ),
          ],
        );
      },
    );
  }
}

String _formatResetRelative(BuildContext context, AppLocalizations l10n, DateTime resetAt) {
  final local = resetAt.toLocal();
  final delta = local.difference(DateTime.now());
  if (delta.isNegative) return l10n.pickerUsageResetAnyMoment;
  if (delta.inMinutes < 1) return l10n.pickerUsageResetInMoment;
  if (delta.inHours < 1) return l10n.pickerUsageResetInMinutes(delta.inMinutes);
  if (delta.inDays < 1) return l10n.pickerUsageResetInHours(delta.inHours);
  if (delta.inDays <= 6) return l10n.pickerUsageResetInDays(delta.inDays);
  return l10n.pickerUsageResetOnDate(formatLocaleDateTime(context, local, 'MMM d, HH:mm'));
}
