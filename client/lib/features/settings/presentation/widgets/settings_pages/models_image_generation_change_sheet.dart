import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/model_brand_icon.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';
import 'package:sanad_client/features/settings/data/device_settings_client.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';
import 'package:sanad_client/features/settings/data/provider_page_client.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';

import 'models_change_shell.dart';

/// Opens the image generation picker window and reports whether the choice
/// changed. One group per connected provider that can make pictures: its
/// brand header, then its model row. The window opens on the candidates
/// the caller already holds for this device and re-reads quietly behind
/// the progress line; a failed quiet read keeps the rows on screen.
Future<bool> showImageGenerationChangeSheet(
  BuildContext context, {
  required DeviceConfig device,
  required DeviceSettingsClient client,
  required List<ProviderPageImageCandidateDto> candidates,
  ProviderPageClient? pageClient,
  ProviderUsageCubit? usageCubit,
  VoidCallback? onAddProvider,
  VoidCallback? onOpenProviderSettings,
}) async {
  final changed = await showPickerWindow<bool>(
    context,
    builder: (sheetContext, isSheet) => KeyedSubtree(
      key: ModelsChangeKeys.sheet('image_generation'),
      child: _ImageGenerationPicker(
        device: device,
        client: client,
        pageClient: pageClient,
        usageCubit: usageCubit,
        isSheet: isSheet,
        candidates: candidates,
        onAddProvider: onAddProvider,
        onOpenProviderSettings: onOpenProviderSettings,
      ),
    ),
  );
  return changed ?? false;
}

class _ImageGenerationPicker extends StatefulWidget {
  const _ImageGenerationPicker({
    required this.device,
    required this.client,
    required this.pageClient,
    required this.usageCubit,
    required this.isSheet,
    required this.candidates,
    required this.onAddProvider,
    required this.onOpenProviderSettings,
  });

  final DeviceConfig device;
  final DeviceSettingsClient client;
  final ProviderPageClient? pageClient;
  final ProviderUsageCubit? usageCubit;
  final bool isSheet;

  /// The last answer for this device, held by the caller (the page).
  final List<ProviderPageImageCandidateDto> candidates;
  final VoidCallback? onAddProvider;
  final VoidCallback? onOpenProviderSettings;

  @override
  State<_ImageGenerationPicker> createState() => _ImageGenerationPickerState();
}

class _ImageGenerationPickerState extends State<_ImageGenerationPicker> {
  late List<ProviderPageImageCandidateDto> _candidates;
  bool _hasAnswer = false;
  bool _loadFailed = false;
  bool _updating = false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // The per-device answer ProviderPageClient keeps opens the window at
    // once; the caller's candidates are only the fallback.
    final cached = widget.pageClient?.cachedSnapshotFor(widget.device)?.page?.imageCandidates;
    _candidates = cached ?? widget.candidates;
    _hasAnswer = cached != null || widget.candidates.isNotEmpty;
    if (widget.pageClient != null) unawaited(_reload());
  }

  Future<void> _reload() async {
    final pageClient = widget.pageClient;
    if (pageClient == null || _updating) return;
    setState(() {
      _updating = true;
      _loadFailed = false;
    });
    try {
      final snapshot = await pageClient.load(widget.device);
      final fresh = snapshot.page?.imageCandidates;
      if (!mounted || fresh == null) return;
      setState(() {
        _candidates = fresh;
        _hasAnswer = true;
      });
    } catch (_) {
      if (!mounted) return;
      // A failed quiet read keeps the list already on screen; the retry
      // card is only for a device whose answer was never read.
      setState(() => _loadFailed = !_hasAnswer);
    } finally {
      if (mounted) setState(() => _updating = false);
    }
  }

  Future<void> _choose(String instanceId) async {
    if (_saving) return;
    final l10n = AppLocalizations.of(context)!;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.client.update(widget.device, {
        'image_generation_provider': instanceId,
      });
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = l10n.modelsChangeSaveFailed;
      });
    }
  }

  void _popThen(VoidCallback? callback) {
    Navigator.of(context).pop(false);
    if (callback == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => callback());
  }

  String _subtitle(AppLocalizations l10n, ProviderPageImageCandidateDto candidate) {
    if (!candidate.ready) {
      return switch (candidate.reason) {
        'sign_in_expired' => l10n.modelsImageSignInExpired,
        'sign_in_required' => l10n.modelsImageSignInRequired,
        'key_missing' => l10n.modelsImageKeyMissing,
        'address_changed' => l10n.modelsImageAddressChanged,
        _ => l10n.modelsImageNotReady,
      };
    }
    return candidate.templateId == 'openai-codex' ? l10n.modelsChangeImageChatGpt : l10n.modelsChangeImageApiKey;
  }

  Widget _brandIcon(ProviderPageImageCandidateDto candidate) => ModelBrandIcon(
    providerId: candidate.templateId ?? candidate.providerInstanceId,
    displayName: candidate.providerName,
    size: 18,
  );

  /// The usage ring (and its refresh) only for a provider that reports
  /// usage; every other header shows nothing there, as designed.
  Widget? _usageSlot(ProviderPageImageCandidateDto candidate) {
    final cubit = widget.usageCubit;
    if (cubit == null) return null;
    return BlocBuilder<ProviderUsageCubit, ProviderUsageState>(
      bloc: cubit,
      builder: (context, state) {
        final deviceId = widget.device.id;
        final entry = state.entry(deviceId, candidate.providerInstanceId);
        if (!state.support.supports(deviceId, candidate.providerInstanceId) ||
            entry == null ||
            entry.phase == ProviderUsagePhase.hidden) {
          return const SizedBox.shrink();
        }
        double? progress;
        final windows = entry.result?.snapshot?.windows;
        if (entry.hasVisibleSnapshot && windows != null) {
          var used = 0.0;
          for (final window in windows) {
            final p =
                (window.usedPercent ?? (window.remainingPercent != null ? 100.0 - window.remainingPercent! : 0.0)) /
                100.0;
            if (p > used) used = p;
          }
          progress = used.clamp(0.0, 1.0);
        }
        final loading = entry.phase == ProviderUsagePhase.loading || entry.backgroundRefreshing;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            PickerUsageRing(value: progress),
            const SizedBox(width: 6),
            IconButton(
              icon: loading
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: AppProgressIndicator(strokeWidth: 1.5),
                    )
                  : const Icon(Icons.refresh, size: 18),
              onPressed: loading
                  ? null
                  : () => cubit.refresh(instanceId: candidate.providerInstanceId, agent: widget.device),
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

  Widget _row(AppLocalizations l10n, ProviderPageImageCandidateDto candidate, {required bool hasModel}) {
    final model = candidate.model?.trim();
    return PickerRow(
      key: ModelsChangeKeys.imageOption(candidate.providerInstanceId),
      title: hasModel ? model! : candidate.providerName,
      subtitle: _subtitle(l10n, candidate),
      leading: hasModel ? null : _brandIcon(candidate),
      selected: candidate.selected,
      enabled: candidate.ready,
      onTap: _saving || !candidate.ready ? null : () => unawaited(_choose(candidate.providerInstanceId)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    return PickerWindow(
      title: Text(l10n.modelsTaskImageGeneration),
      isSheet: widget.isSheet,
      fitContent: true,
      isUpdating: _updating,
      onRefresh: widget.pageClient == null ? null : () => unawaited(_reload()),
      refreshTooltip: l10n.pickerRefresh,
      // The gear opens the Models and Providers page of this device through
      // the caller; opened from that page it only closes the window.
      onSettings: () => _popThen(widget.onOpenProviderSettings),
      settingsTooltip: l10n.pickerProviderSettings,
      slivers: [
        if (_error != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: ModelsChangeErrorText(message: _error!),
            ),
          ),
        for (final candidate in _candidates)
          SliverPickerGroup(
            headerName: candidate.model?.trim().isNotEmpty == true ? candidate.providerName : null,
            headerIcon: _brandIcon(candidate),
            headerSelected: candidate.selected,
            headerErrorSlot: candidate.ready
                ? null
                : Icon(Icons.error_outline, size: 14, color: theme.colorScheme.error),
            headerUsageSlot: _usageSlot(candidate),
            headerCountLabel: candidate.model?.trim().isNotEmpty == true ? '1' : null,
            itemCount: 1,
            itemBuilder: (context, index) => _row(
              l10n,
              candidate,
              hasModel: candidate.model?.trim().isNotEmpty == true,
            ),
          ),
        if (_loadFailed && _candidates.isEmpty)
          SliverToBoxAdapter(
            child: ModelsChangeRetryCard(
              message: l10n.modelsChangeLoadError,
              onRetry: () => unawaited(_reload()),
            ),
          )
        else if (_candidates.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
              child: Text(
                l10n.modelsChangeImageEmpty,
                key: ModelsChangeKeys.noProviders,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        if (widget.onAddProvider != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: ModelsChangeActionButton(
                  key: ModelsChangeKeys.imageAddProvider,
                  label: l10n.modelsChangeImageAddProvider,
                  onPressed: _saving ? null : () => _popThen(widget.onAddProvider),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
