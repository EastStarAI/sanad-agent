import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/presentation/utils/locale_date_time.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';

import 'model_brand_icon.dart';

/// Sticky provider header for the model picker: brand, readiness, usage ring,
/// and a refresh action. The frame and ring are the shared picker parts;
/// this delegate owns only the usage projection. Split out of the dialog so
/// each file owns one job.
class ProviderPickerHeaderDelegate extends SliverPersistentHeaderDelegate {
  final String providerId;
  final String displayName;
  final bool runtimeReady;
  final int visibleCount;
  final int totalCount;
  final DeviceConfig? agent;

  ProviderPickerHeaderDelegate({
    required this.providerId,
    required this.displayName,
    required this.runtimeReady,
    required this.visibleCount,
    required this.totalCount,
    required this.agent,
  });

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final theme = Theme.of(context);
    return PickerProviderHeader(
      name: displayName,
      icon: ModelBrandIcon(
        providerId: providerId,
        displayName: displayName,
        size: 18,
      ),
      selected: runtimeReady,
      errorSlot: runtimeReady
          ? null
          : Icon(Icons.error_outline, size: 14, color: theme.colorScheme.error),
      // Keep this header's present opaque look over the dialog glass.
      tint: theme.colorScheme.surface,
      overlapsContent: overlapsContent,
      countLabel: totalCount.toString(),
      usageSlot: BlocBuilder<ProviderUsageCubit, ProviderUsageState>(
        builder: (context, usageState) {
          final deviceId =
              agent?.id ?? getIt<ProviderUsageCubit>().localDeviceId;
          final entry = usageState.entry(deviceId, providerId);
          final supports = usageState.support.supports(deviceId, providerId);

          if (!supports ||
              entry == null ||
              entry.phase == ProviderUsagePhase.hidden) {
            return const SizedBox.shrink();
          }

          final isLoading =
              entry.phase == ProviderUsagePhase.loading ||
              entry.backgroundRefreshing;
          final hasSnapshot = entry.hasVisibleSnapshot;

          double? progress;
          if (hasSnapshot && entry.result?.snapshot?.windows != null) {
            double maxProgress = 0.0;
            for (final window in entry.result!.snapshot!.windows) {
              final remaining = window.remainingPercent;
              final used = window.usedPercent;
              final p =
                  (used ?? (remaining != null ? 100.0 - remaining : 0.0)) /
                  100.0;
              if (p > maxProgress) {
                maxProgress = p;
              }
            }
            progress = maxProgress.clamp(0.0, 1.0);
          }

          String formatPercent(double value) {
            return value == value.roundToDouble()
                ? value.toInt().toString()
                : value.toStringAsFixed(1);
          }

          final List<String> tooltipLines = [];
          String formatRelativeTime(DateTime at) {
            final local = at.toLocal();
            final delta = DateTime.now().difference(local);
            if (delta.inSeconds < 30) return 'updated just now';
            if (delta.inMinutes < 1) {
              final sec = delta.inSeconds;
              return 'updated $sec second${sec == 1 ? '' : 's'} ago';
            }
            if (delta.inHours < 1) {
              final min = delta.inMinutes;
              return 'updated $min minute${min == 1 ? '' : 's'} ago';
            }
            if (delta.inHours < 24) {
              final hr = delta.inHours;
              return 'updated $hr hour${hr == 1 ? '' : 's'} ago';
            }
            return 'updated on ${formatLocaleDateTime(context, local, 'EEE, MMM d, HH:mm')}';
          }

          if (entry.fetchedAt != null) {
            tooltipLines.add(formatRelativeTime(entry.fetchedAt!));

            if (entry.result?.snapshot?.windows != null) {
              for (final window in entry.result!.snapshot!.windows) {
                final label = window.label;
                final remaining = window.remainingPercent;
                final used = window.usedPercent;
                final double? remainingVal =
                    remaining ??
                    (used != null ? (100.0 - used).clamp(0.0, 100.0) : null);
                if (remainingVal != null) {
                  var line =
                      '$label: ${formatPercent(remainingVal)}% remaining';
                  if (window.resetAt != null) {
                    final resetString = _formatResetRelative(
                      Localizations.localeOf(context),
                      window.resetAt!,
                    );
                    line += ' (resets $resetString)';
                  }
                  tooltipLines.add(line);
                }
              }
            }

            final resets = entry.result?.snapshot?.availableResets ?? 0;
            if (resets > 0) {
              tooltipLines.add('Resets: $resets available');
            }
          } else if (isLoading) {
            tooltipLines.add('Loading usage...');
          } else {
            tooltipLines.add('No usage data fetched yet');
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
                    : Icon(
                        Icons.refresh,
                        size: 18,
                        color: theme.colorScheme.primary,
                      ),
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
      ),
    );
  }

  @override
  double get maxExtent => 36.0;

  @override
  double get minExtent => 36.0;

  @override
  bool shouldRebuild(covariant ProviderPickerHeaderDelegate oldDelegate) {
    return oldDelegate.providerId != providerId ||
        oldDelegate.displayName != displayName ||
        oldDelegate.runtimeReady != runtimeReady ||
        oldDelegate.visibleCount != visibleCount ||
        oldDelegate.totalCount != totalCount ||
        oldDelegate.agent?.id != agent?.id;
  }
}

String _formatResetRelative(Locale locale, DateTime resetAt) {
  final local = resetAt.toLocal();
  final now = DateTime.now();
  final delta = local.difference(now);
  if (delta.isNegative) return 'any moment';
  if (delta.inMinutes < 1) return 'in a moment';
  if (delta.inHours < 1) return 'in ${delta.inMinutes}m';
  if (delta.inHours < 24) return 'in ${delta.inHours}h';
  if (delta.inDays <= 6) return 'in ${delta.inDays}d';
  return 'on ${formatLocaleDateTimeForLocale(locale, local, 'MMM d, HH:mm')}';
}
