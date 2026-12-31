import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/presentation/utils/locale_date_time.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_usage_dto.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

/// The reusable provider usage row group: header (`Remaining of usage`, last
/// update and Refresh), one row per window with the remaining percentage, a
/// fixed-width bar, the percentage and the reset time, and the reset-credit
/// action behind today's confirmation and idempotency-key flow.
///
/// Providers without usage render nothing (`unsupported`/`hidden`). Loading
/// keeps the header; a failed refresh keeps the visible snapshot and offers a
/// Retry. The manage page consumes it now, and the panel stays reusable for
/// the provider list without a second usage state owner.
class ProviderUsagePanel extends StatelessWidget {
  const ProviderUsagePanel({
    super.key,
    required this.agent,
    required this.instanceId,
    required this.cubit,
    this.onReconnect,
    this.onUpdateCredential,
    this.isApiKeyAuth = false,
    this.suppressReconnectAction = false,
  });

  final DeviceConfig? agent;
  final String instanceId;
  final ProviderUsageCubit cubit;
  final VoidCallback? onReconnect;
  final VoidCallback? onUpdateCredential;
  final bool isApiKeyAuth;

  /// The host already carries the one relink way out (the Manage connection
  /// card); the attention row then keeps its message without a second
  /// reconnect button. Non-reconnect actions (Retry, Update API key) are
  /// unaffected.
  final bool suppressReconnectAction;

  String _deviceId(BuildContext context) => agent?.id ?? context.read<ProviderUsageCubit>().localDeviceId;

  String _updatedLabel(BuildContext context, DateTime at) {
    final l10n = AppLocalizations.of(context)!;
    final local = at.toLocal();
    final delta = DateTime.now().difference(local);
    if (delta.inSeconds < 30) return l10n.providerUsageJustNow;
    if (delta.inMinutes < 1) return l10n.providerUsageAgoSeconds(delta.inSeconds);
    if (delta.inHours < 1) return l10n.providerUsageAgoMinutes(delta.inMinutes);
    if (delta.inHours < 24) return l10n.providerUsageAgoHours(delta.inHours);
    return formatLocaleDateTime(context, local, 'EEE, MMM d, HH:mm');
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final deviceId = _deviceId(context);
    return BlocBuilder<ProviderUsageCubit, ProviderUsageState>(
      buildWhen: (prev, next) => prev.entry(deviceId, instanceId) != next.entry(deviceId, instanceId),
      builder: (context, state) {
        final entry = state.entry(deviceId, instanceId);
        if (entry == null || entry.phase == ProviderUsagePhase.hidden) {
          return const SizedBox.shrink();
        }
        final loading = entry.phase == ProviderUsagePhase.loading && entry.result == null;
        final refreshing = entry.backgroundRefreshing || entry.phase == ProviderUsagePhase.staleRefreshing;
        final result = entry.result;
        final snapshot = result?.isAvailable == true ? result!.snapshot : null;
        return Container(
          key: Key('provider_usage_panel_$instanceId'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.providerManageUsageTitle,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (snapshot != null) ...[
                      Text(
                        entry.fetchedAt == null
                            ? l10n.providerUsageUpdatedJustNow
                            : l10n.providerUsageUpdated(
                                _updatedLabel(context, entry.fetchedAt!),
                              ),
                        style: TextStyle(
                          fontSize: 12,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      IconButton(
                        key: Key('provider_usage_panel_refresh_$instanceId'),
                        tooltip: l10n.providerUsageRefresh,
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 28,
                          minHeight: 28,
                        ),
                        iconSize: 18,
                        color: theme.colorScheme.primary,
                        onPressed: refreshing
                            ? null
                            : () => cubit.refresh(
                                instanceId: instanceId,
                                agent: agent,
                              ),
                        icon: const Icon(Icons.refresh),
                      ),
                    ],
                  ],
                ),
              ),
              if (loading)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: AppProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        l10n.providerUsageLoading,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ],
                  ),
                )
              else
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: GlassBackdropFilter(
                    filter: AppGlass.cardFilter,
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 7),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: AppGlass.cardBorder(context, opaqueAlpha: 0.55),
                        ),
                        color: AppGlass.cardColor(
                          context,
                          opaqueColor: theme.colorScheme.surfaceContainer,
                        ),
                      ),
                      child: _buildBody(
                        context,
                        l10n,
                        theme,
                        entry: entry,
                        snapshot: snapshot,
                        refreshing: refreshing,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildBody(
    BuildContext context,
    AppLocalizations l10n,
    ThemeData theme, {
    required ProviderUsageEntry entry,
    required ProviderUsageSnapshotDto? snapshot,
    required bool refreshing,
  }) {
    final attention = entry.attentionResult ?? (entry.phase == ProviderUsagePhase.needsAttention ? entry.result : null);
    final hasStaleSnapshot = attention != null && snapshot != null && entry.hasVisibleSnapshot;
    final rows = <Widget>[];
    if (snapshot != null) {
      for (final window in snapshot.windows) {
        rows.add(
          ProviderUsageWindowRow(
            instanceId: instanceId,
            window: window,
          ),
        );
      }
      if (snapshot.extraDetails.isNotEmpty) {
        for (final detail in snapshot.extraDetails) {
          rows.add(
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                detail,
                style: TextStyle(
                  fontSize: 11,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          );
        }
      }
      if (snapshot.availableResets > 0) {
        rows.add(const SizedBox(height: 6));
        rows.add(
          Divider(
            height: 1,
            color: theme.colorScheme.outline.withValues(alpha: 0.4),
          ),
        );
        rows.add(
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: _ResetCredits(
              cubit: cubit,
              agent: agent,
              instanceId: instanceId,
              entry: entry,
              snapshot: snapshot,
            ),
          ),
        );
      }
    }
    if (refreshing && snapshot != null) {
      rows.add(
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(
            children: [
              const SizedBox(
                width: 12,
                height: 12,
                child: AppProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 6),
              Text(
                l10n.providerUsageRefreshing,
                style: TextStyle(
                  fontSize: 11,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (attention != null) {
      rows.add(
        _AttentionRow(
          instanceId: instanceId,
          result: attention,
          hasStaleSnapshot: hasStaleSnapshot,
          isApiKeyAuth: isApiKeyAuth,
          suppressReconnectAction: suppressReconnectAction,
          onRetry: () => cubit.refresh(instanceId: instanceId, agent: agent),
          onReconnect: onReconnect,
          onUpdateCredential: onUpdateCredential,
        ),
      );
    }
    if (rows.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(
          l10n.providerUsageUnavailable,
          style: TextStyle(
            fontSize: 12,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: rows,
    );
  }
}

/// One window row: name, bar, percent and reset time.
///
/// Name, percent and reset columns have fixed widths so every bar starts and
/// ends at the same x for one to four windows. Shared by the Manage page
/// panel and the Models and Providers list (card 796), so the bar colours
/// and reset labels have one owner.
class ProviderUsageWindowRow extends StatelessWidget {
  const ProviderUsageWindowRow({required this.instanceId, required this.window});

  final String instanceId;
  final ProviderUsageWindowDto window;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final remaining = _remaining();
    final percent = remaining.clamp(0.0, 100.0);
    final color = _barColor(context, remaining);
    final textColor = remaining <= 20 ? color : theme.colorScheme.onSurface;
    return Padding(
      key: Key('provider_usage_panel_window_${instanceId}_${window.type}'),
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        children: [
          SizedBox(
            width: 52,
            child: Text(
              _windowLabel(l10n, window),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                key: Key('provider_usage_panel_bar_${instanceId}_${window.type}'),
                value: percent / 100,
                minHeight: 7,
                backgroundColor: theme.colorScheme.onSurface.withValues(alpha: 0.08),
                valueColor: AlwaysStoppedAnimation<Color>(color),
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 38,
            child: Text(
              l10n.providerManageRemainingPercent(_formatPercent(remaining)),
              key: Key('provider_usage_panel_percent_${instanceId}_${window.type}'),
              maxLines: 1,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: textColor,
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 92,
            child: window.resetAt == null
                ? const SizedBox.shrink()
                : Tooltip(
                    message: formatLocaleDateTime(
                      context,
                      window.resetAt!.toLocal(),
                      'EEEE, MMMM d, y, HH:mm:ss',
                    ),
                    child: Text(
                      _resetLabel(context, l10n, window.resetAt!),
                      // One rounded unit only (see _resetLabel), so the
                      // label stays on one line in the fixed column.
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.left,
                      style: TextStyle(
                        fontSize: 12,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  String _windowLabel(AppLocalizations l10n, ProviderUsageWindowDto window) {
    return switch (window.type) {
      'session' => l10n.providerUsageWindowSession,
      'weekly' => l10n.providerUsageWindowWeekly,
      'monthly' => l10n.providerUsageWindowMonthly,
      _ => window.label,
    };
  }

  double _remaining() {
    if (window.remainingPercent != null) return window.remainingPercent!;
    if (window.usedPercent != null) {
      return (100.0 - window.usedPercent!).clamp(0.0, 100.0);
    }
    return 0;
  }

  String _formatPercent(double value) {
    return value == value.roundToDouble() ? value.toInt().toString() : value.toStringAsFixed(1);
  }

  Color _barColor(BuildContext context, double remaining) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    if (remaining <= 5) {
      return dark ? const Color(0xFFFB7185) : theme.colorScheme.error;
    }
    if (remaining <= 20) {
      // No theme role carries the approved warning amber; keep it readable
      // on both brightnesses instead of fixing the dark value.
      return dark ? const Color(0xFFF0B95A) : const Color(0xFFB45309);
    }
    return dark ? const Color(0xFF60A5FA) : theme.colorScheme.primary;
  }

  String _resetLabel(BuildContext context, AppLocalizations l10n, DateTime at) {
    final local = at.toLocal();
    final delta = local.difference(DateTime.now());
    if (delta.isNegative) return l10n.providerManageResetInAnyMoment;
    if (delta.inMinutes < 1) return l10n.providerManageResetInMoment;
    // One unit only, rounded to the nearest: minutes below an hour, hours
    // below a day once rounded, then days. So 23 h 40 reads as 1 d and
    // 17 d 23 h as 18 d, matching the approved list copy.
    final seconds = delta.inSeconds;
    final minutes = (seconds / 60).round();
    if (minutes < 60) return l10n.providerManageResetInMinutes(minutes);
    final hours = (seconds / 3600).round();
    if (hours < 24) return l10n.providerManageResetInHours(hours);
    return l10n.providerManageResetInDays((seconds / 86400).round());
  }
}

class _ResetCredits extends StatelessWidget {
  const _ResetCredits({
    required this.cubit,
    required this.agent,
    required this.instanceId,
    required this.entry,
    required this.snapshot,
  });

  final ProviderUsageCubit cubit;
  final DeviceConfig? agent;
  final String instanceId;
  final ProviderUsageEntry entry;
  final ProviderUsageSnapshotDto snapshot;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final count = snapshot.availableResets;
    final countLabel = count == 1 ? l10n.providerUsageResetAvailableSingle : l10n.providerUsageResetsAvailable(count);
    final credits = snapshot.resetCredits.where((credit) => credit.expiresAt != null).toList()
      ..sort((a, b) => a.expiresAt!.compareTo(b.expiresAt!));
    final applicable = snapshot.applicableResets;
    final canReset = applicable == null || applicable > 0;
    final canTargetPerRow = credits.isNotEmpty && credits.every((credit) => credit.creditId != null);
    final children = <Widget>[];
    if (credits.isEmpty) {
      children.add(
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    countLabel,
                    key: Key('provider_usage_panel_reset_count_$instanceId'),
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
            _button(context, l10n, canReset: canReset),
          ],
        ),
      );
    } else {
      if (credits.length != count) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              countLabel,
              key: Key('provider_usage_panel_reset_count_$instanceId'),
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w400),
            ),
          ),
        );
      }
      for (var i = 0; i < credits.length; i++) {
        final credit = credits[i];
        final spendable = credit.expiresAt!.toLocal().isAfter(DateTime.now());
        children.add(
          Padding(
            key: Key('provider_usage_reset_credit_${instanceId}_$i'),
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        credits.length == 1
                            ? l10n.providerManageResetCreditLabelCount(count)
                            : l10n.providerUsageResetCreditLabel,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w400,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _relativeExpiry(l10n, credit.expiresAt!.toLocal()),
                        key: Key('provider_usage_reset_expiry_${instanceId}_$i'),
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (canTargetPerRow || i == 0)
                  _button(
                    context,
                    l10n,
                    canReset: canReset && spendable,
                    rowIndex: i,
                    creditId: credit.creditId,
                  ),
              ],
            ),
          ),
        );
      }
    }
    if (!canReset) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            l10n.providerUsageResetNotApplicable,
            key: Key('provider_usage_panel_reset_blocked_$instanceId'),
            style: TextStyle(
              fontSize: 12,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }
    final resetResult = entry.resetResult;
    if (resetResult != null && resetResult.status != 'confirmation_required') {
      children.add(
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            _resetResultMessage(l10n, resetResult),
            key: Key('provider_usage_panel_reset_result_$instanceId'),
            style: TextStyle(
              fontSize: 12,
              color: resetResult.status == 'reset' ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
  }

  Widget _button(
    BuildContext context,
    AppLocalizations l10n, {
    required bool canReset,
    int? rowIndex,
    String? creditId,
  }) {
    return OutlinedButton(
      key: Key(
        'provider_usage_panel_reset_$instanceId'
        '${rowIndex == null ? '' : '_$rowIndex'}',
      ),
      onPressed: entry.resetInProgress || !canReset ? null : () => _start(context, creditId),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 36),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        side: BorderSide(
          color: Theme.of(context).colorScheme.outline,
        ),
        textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
          fontSize: 13.5,
          fontWeight: FontWeight.w500,
        ),
      ),
      child: entry.resetInProgress
          ? const SizedBox(
              width: 14,
              height: 14,
              child: AppProgressIndicator(strokeWidth: 2),
            )
          : Text(l10n.providerUsageResetLimits),
    );
  }

  Future<void> _start(BuildContext context, String? creditId) async {
    final exhausted = snapshot.windows.any((window) => window.isExhausted);
    if (exhausted) {
      final approved = await showDialog<bool>(
        context: context,
        barrierColor: AppGlass.barrier,
        builder: (dialogContext) => GlassDialogSurface(
          borderRadius: BorderRadius.circular(16),
          child: AlertDialog(
            backgroundColor: Colors.transparent,
            elevation: 0,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Text(AppLocalizations.of(context)!.providerUsageResetDialogTitle),
            content: Text(AppLocalizations.of(context)!.providerUsageResetDialogBody),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(AppLocalizations.of(context)!.providerUsageCancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(AppLocalizations.of(context)!.providerUsageResetLimits),
              ),
            ],
          ),
        ),
      );
      if (approved != true || !context.mounted) return;
    }
    final result = await cubit.reset(
      instanceId: instanceId,
      agent: agent,
      creditId: creditId,
    );
    if (!context.mounted || result.status != 'confirmation_required') return;
    final token = result.confirmationToken;
    if (token == null) return;
    final force = await showDialog<bool>(
      context: context,
      barrierColor: AppGlass.barrier,
      builder: (dialogContext) => GlassDialogSurface(
        borderRadius: BorderRadius.circular(16),
        child: AlertDialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(
            AppLocalizations.of(context)!.providerUsageResetExhaustedTitle,
          ),
          content: Text(
            AppLocalizations.of(context)!.providerUsageResetExhaustedBody(
              result.message,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(AppLocalizations.of(context)!.providerUsageCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(AppLocalizations.of(context)!.providerUsageResetAnyway),
            ),
          ],
        ),
      ),
    );
    if (force == true && context.mounted) {
      await cubit.reset(
        instanceId: instanceId,
        agent: agent,
        confirmationToken: token,
        creditId: creditId,
      );
    }
  }

  String _relativeExpiry(AppLocalizations l10n, DateTime local) {
    final delta = local.difference(DateTime.now());
    if (delta.isNegative) return l10n.providerUsageResetCreditExpired;
    if (delta.inMinutes < 1) return l10n.providerUsageResetCreditExpiresInMoment;
    if (delta.inHours < 1) {
      return l10n.providerUsageResetCreditExpiresInMinutes(delta.inMinutes);
    }
    if (delta.inHours < 24) {
      return l10n.providerUsageResetCreditExpiresInHours(delta.inHours);
    }
    final days = delta.inDays;
    final hours = delta.inHours % 24;
    if (hours == 0) return l10n.providerUsageResetCreditExpiresInDays(days);
    return l10n.providerUsageResetCreditExpiresInDaysHours(days, hours);
  }
}

class _AttentionRow extends StatelessWidget {
  const _AttentionRow({
    required this.instanceId,
    required this.result,
    required this.hasStaleSnapshot,
    required this.isApiKeyAuth,
    required this.onRetry,
    this.suppressReconnectAction = false,
    this.onReconnect,
    this.onUpdateCredential,
  });

  final String instanceId;
  final ProviderUsageResultDto result;
  final bool hasStaleSnapshot;
  final bool isApiKeyAuth;
  final VoidCallback onRetry;
  final bool suppressReconnectAction;
  final VoidCallback? onReconnect;
  final VoidCallback? onUpdateCredential;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final needsAuth = result.status == 'auth_required';
    final useApiKey = needsAuth && isApiKeyAuth && onUpdateCredential != null;
    final useReconnect = needsAuth && !isApiKeyAuth && onReconnect != null;
    final action = useApiKey ? onUpdateCredential! : (useReconnect ? onReconnect! : onRetry);
    final label = useApiKey
        ? l10n.providerUsageUpdateApiKey
        : (useReconnect ? l10n.providerUsageReconnect : l10n.providerUsageRetry);
    final message = switch (result.status) {
      'auth_required' => isApiKeyAuth ? l10n.providerUsageApiKeyRequired : l10n.providerUsageAuthRequired,
      'unavailable' => l10n.providerUsageUnavailable,
      'failed' => l10n.providerUsageFailed,
      _ => l10n.providerUsageUnavailable,
    };
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Icon(
            needsAuth ? Icons.lock_outline : Icons.error_outline,
            size: 16,
            color: needsAuth
                ? (theme.brightness == Brightness.dark ? const Color(0xFFF0B95A) : const Color(0xFFB45309))
                : theme.colorScheme.error,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              message,
              key: Key('provider_usage_panel_message_$instanceId'),
              style: TextStyle(
                fontSize: 12,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          // Suppress only the reconnect duplicate: the host (Manage card)
          // already offers the one relink way out for this ended sign-in.
          if (!(suppressReconnectAction && useReconnect))
            TextButton(
              key: Key(
                useApiKey
                    ? 'provider_usage_panel_api_key_$instanceId'
                    : (useReconnect
                          ? 'provider_usage_panel_reconnect_$instanceId'
                          : 'provider_usage_panel_retry_$instanceId'),
              ),
              onPressed: action,
              child: Text(label),
            ),
        ],
      ),
    );
  }
}

String _resetResultMessage(
  AppLocalizations l10n,
  ProviderUsageResetResultDto result,
) {
  final message = result.message.trim();
  if (message.isNotEmpty) return message;
  return switch (result.status) {
    'unsupported' => l10n.providerUsageResetUnsupported,
    'reset' => l10n.providerUsageResetCompleted,
    _ => l10n.providerUsageResetFailed,
  };
}
