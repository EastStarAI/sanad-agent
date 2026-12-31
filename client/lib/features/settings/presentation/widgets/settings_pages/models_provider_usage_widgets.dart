import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/provider_usage_panel.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import 'models_page_widgets.dart';

/// The one effective auth state shared by a row's attention line and its
/// action button: the page projection says needs-auth, or the usage answer
/// says auth_required (with or without a retained snapshot).
bool providerUsageAuthRequired(
  ProviderPageProviderDto provider,
  ProviderUsageEntry? entry,
) {
  return provider.state == 'needs_auth' || providerUsageAnswerAuthRequired(entry);
}

/// The usage verdict alone, independent of the stored connection lifecycle.
bool providerUsageAnswerAuthRequired(ProviderUsageEntry? entry) {
  final attention =
      entry?.attentionResult ?? (entry?.phase == ProviderUsagePhase.needsAttention ? entry!.result : null);
  return attention?.status == 'auth_required';
}

/// The sentence above the providers card, shown only while at least one
/// visible row renders usage windows.
class ProviderUsageRemainingNote extends StatelessWidget {
  const ProviderUsageRemainingNote({
    super.key,
    required this.cubit,
    required this.deviceId,
    required this.instanceIds,
  });

  final ProviderUsageCubit cubit;
  final String deviceId;
  final List<String> instanceIds;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    return BlocSelector<ProviderUsageCubit, ProviderUsageState, bool>(
      bloc: cubit,
      selector: (state) => instanceIds.any(
        (id) => (state.entry(deviceId, id)?.result?.snapshot?.windows.isNotEmpty) == true,
      ),
      builder: (context, show) {
        if (!show) return const SizedBox.shrink();
        return Padding(
          key: ModelsPageKeys.usageNote,
          padding: const EdgeInsetsDirectional.only(start: 4, end: 4, bottom: 8),
          child: Text(
            l10n.modelsUsageRemainingNote,
            style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurfaceVariant),
          ),
        );
      },
    );
  }
}

/// The shared Manage-page window lines for one provider row's visible
/// snapshot, or nothing (no empty space) when there is none.
class ProviderRowUsageWindows extends StatelessWidget {
  const ProviderRowUsageWindows({
    super.key,
    required this.providerId,
    required this.entry,
  });

  final String providerId;
  final ProviderUsageEntry? entry;

  @override
  Widget build(BuildContext context) {
    final result = entry?.result;
    final snapshot = result != null && result.isAvailable ? result.snapshot : null;
    if (snapshot == null || snapshot.windows.isEmpty) {
      return SizedBox(key: ModelsPageKeys.providerUsage(providerId));
    }
    return SizedBox(
      key: ModelsPageKeys.providerUsage(providerId),
      child: Padding(
        padding: const EdgeInsets.only(top: 9),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final window in snapshot.windows) ProviderUsageWindowRow(instanceId: providerId, window: window),
          ],
        ),
      ),
    );
  }
}

/// One attention line under a provider row's marks: sign-in ended (red, the
/// row action is Relink), setup incomplete (amber, the row action is
/// Complete), or usage could not be loaded with a blue retry. Nothing
/// otherwise.
class ProviderRowAttentionLine extends StatelessWidget {
  const ProviderRowAttentionLine({
    super.key,
    required this.provider,
    required this.entry,
    this.onRetry,
  });

  final ProviderPageProviderDto provider;
  final ProviderUsageEntry? entry;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    if (provider.isBuiltIn) return const SizedBox.shrink();
    final attention =
        entry?.attentionResult ?? (entry?.phase == ProviderUsagePhase.needsAttention ? entry!.result : null);
    final isAuth = providerUsageAuthRequired(provider, entry);
    final isDraft = provider.state == 'draft';
    final isFailed =
        !isAuth && !isDraft && attention != null && (attention.status == 'failed' || attention.status == 'unavailable');
    if (!isAuth && !isDraft && !isFailed) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final key = ModelsPageKeys.providerAttention(provider.id);
    Widget line({required IconData icon, required Color color, required String label}) {
      return Padding(
        key: key,
        padding: const EdgeInsets.only(top: 7),
        child: Row(
          children: [
            Icon(icon, size: 17, color: color),
            const SizedBox(width: 6),
            Flexible(
              child: Text(label, style: TextStyle(fontSize: 12.5, color: color)),
            ),
          ],
        ),
      );
    }

    if (isAuth) {
      return line(
        icon: Icons.error_outline,
        color: dark ? const Color(0xFFFB7185) : theme.colorScheme.error,
        label: l10n.modelsUsageSignInEnded,
      );
    }
    if (isDraft) {
      return line(
        icon: Icons.pending_outlined,
        color: dark ? const Color(0xFFF0B95A) : const Color(0xFFB45309),
        label: l10n.modelsUsageSetupIncomplete,
      );
    }
    final grey = theme.colorScheme.onSurfaceVariant;
    return Padding(
      key: key,
      padding: const EdgeInsets.only(top: 7),
      child: Row(
        children: [
          Icon(Icons.refresh, size: 16, color: grey),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              l10n.modelsUsageLoadFailed,
              style: TextStyle(fontSize: 12.5, color: grey),
            ),
          ),
          TextButton(
            key: ModelsPageKeys.providerUsageRetry(provider.id),
            style: TextButton.styleFrom(
              foregroundColor: dark ? const Color(0xFF93C5FD) : theme.colorScheme.primary,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              textStyle: theme.textTheme.labelLarge?.copyWith(fontSize: 12.5),
            ),
            onPressed: onRetry,
            child: Text(l10n.modelsUsageRetry),
          ),
        ],
      ),
    );
  }
}
