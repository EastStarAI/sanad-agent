import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/features/conversations/presentation/utils/numbered_label.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/model_brand_icon.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';
import 'package:sanad_client/features/dictation/presentation/dictation_model_text.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/picker/picker_row.dart';

import 'models_change_shell.dart';

/// Connected providers the Agent marks executable for transcription.
List<ProviderPageProviderDto> transcriptionProvidersForPage(
  ProviderPageDto? page,
) {
  if (page == null) return const [];
  final usable = <ProviderPageProviderDto>[];
  for (final provider in page.providers) {
    if (!provider.isInstance) continue;
    final transcription = provider.abilities.any(
      (ability) =>
          ability.ability == 'transcription' &&
          ability.enabled &&
          ability.executable,
    );
    if (transcription) usable.add(provider);
  }
  return usable;
}

/// The transcription model the Agent reports for one cloud provider, falling
/// back to the provider name when no model is reported.
String transcriptionProviderModelName(
  ProviderPageProviderDto provider, {
  ProviderPageDto? page,
}) {
  final normalizedId = provider.id.trim();
  if (page != null && normalizedId.isNotEmpty) {
    for (final task in page.tasks) {
      if (task.ability != 'transcription' ||
          task.providerInstanceId != normalizedId) {
        continue;
      }
      final name = task.modelName?.trim() ?? '';
      if (name.isNotEmpty) return name;
      final model = task.model?.trim() ?? '';
      if (model.isNotEmpty) return model;
    }
  }
  for (final ability in provider.abilities) {
    if (ability.ability != 'transcription') continue;
    final model = ability.defaultModel?.trim() ?? '';
    if (model.isNotEmpty) return model;
  }
  return provider.name;
}

/// Installed models first with the used one on top, then downloadable hosted
/// ones, then rows the daemon lists but does not host.
List<DictationModelOption> modelsTranscriptionOrdered(
  DictationModelStatus status,
) {
  final installed = status.models.where((m) => m.installed).toList();
  final used = installed.where((m) => m.id == status.selectedModelId).toList();
  final restInstalled = installed.where((m) => m.id != status.selectedModelId).toList();
  final downloadable = status.models.where((m) => !m.installed && m.hosted).toList();
  final notHosted = status.models.where((m) => !m.installed && !m.hosted).toList();
  return [...used, ...restInstalled, ...downloadable, ...notHosted];
}

String? modelsTranscriptionByteLabel(AppLocalizations l10n, int? bytes) {
  if (bytes == null || bytes <= 0) return null;
  const mb = 1024 * 1024;
  final value = bytes / mb;
  return value >= 1024
      ? l10n.dictationModelSizeGb((value / 1024).toStringAsFixed(1))
      : l10n.dictationModelSizeMb(value.toStringAsFixed(0));
}

/// The provider mark of one transcription provider group: the Sanad mark for
/// the local group, the provider brand mark for cloud groups, and the sound
/// wave mark for Deepgram which ships no brand vector here.
class TranscriptionProviderIcon extends StatelessWidget {
  const TranscriptionProviderIcon({
    super.key,
    this.providerId = '',
    this.displayName = '',
    this.local = false,
  });

  final String providerId;
  final String displayName;
  final bool local;

  @override
  Widget build(BuildContext context) {
    if (local) {
      return Image.asset(
        'assets/sanad_mark.png',
        width: 16,
        height: 16,
        fit: BoxFit.contain,
      );
    }
    final template = providerId.toLowerCase();
    if (template == 'deepgram' || displayName.toLowerCase().contains('deepgram')) {
      return Icon(
        Symbols.graphic_eq,
        size: 18,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      );
    }
    return ModelBrandIcon(
      providerId: template.isEmpty ? displayName : template,
      displayName: displayName,
      size: 18,
    );
  }
}

/// One local transcription model row: installed rows select or delete,
/// downloadable rows offer Download with the daemon's progress and Cancel
/// while installing.
class TranscriptionModelRow extends StatelessWidget {
  const TranscriptionModelRow({
    super.key,
    required this.option,
    required this.used,
    required this.marked,
    required this.installing,
    required this.installBusy,
    required this.interactionEnabled,
    required this.progress,
    required this.eta,
    required this.phase,
    required this.canDelete,
    required this.deleteEnabled,
    required this.onSelect,
    required this.onDownload,
    required this.onCancel,
    required this.onDelete,
  });

  final DictationModelOption option;

  /// Current local model for the Use/delete actions, even when the source is
  /// not known yet.
  final bool used;

  /// True only while the daemon reports the internal source: the check mark
  /// and Used-now line appear only for a known choice.
  final bool marked;
  final bool installing;

  /// Another row's install is running, so this row cannot start one.
  final bool installBusy;
  final bool interactionEnabled;
  final double? progress;
  final Duration? eta;

  /// `downloading`, `verifying`, or `activating` while this row installs.
  final String? phase;
  final bool canDelete;
  final bool deleteEnabled;
  final VoidCallback onSelect;
  final VoidCallback onDownload;
  final VoidCallback onCancel;
  final VoidCallback onDelete;

  Widget _installTrailing(BuildContext context, AppLocalizations l10n) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2, value: progress),
        ),
        const SizedBox(width: 6),
        Text(
          progress == null
              ? l10n.dictationDownloading
              : percentLabel((progress! * 100).round()),
          key: const Key('dictation_download_percent'),
          style: theme.textTheme.labelSmall,
        ),
      ],
    );
  }

  Widget? _trailing(BuildContext context, AppLocalizations l10n) {
    if (installing) return _installTrailing(context, l10n);
    if (used) return null;
    if (option.installed) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (canDelete)
            IconButton(
              key: ModelsChangeKeys.sanadDelete(option.id),
              tooltip: l10n.delete,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 32, height: 36),
              onPressed: deleteEnabled ? onDelete : null,
              icon: Icon(
                Symbols.delete,
                size: 20,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          TextButton(
            key: Key('dictation_use_${option.id}'),
            onPressed: interactionEnabled ? onSelect : null,
            child: Text(l10n.dictationUse),
          ),
        ],
      );
    }
    if (option.hosted) {
      return IconButton(
        key: Key('dictation_download_${option.id}'),
        tooltip: l10n.dictationDownload,
        constraints: const BoxConstraints.tightFor(width: 36, height: 36),
        // The daemon installs one model at a time.
        onPressed: installBusy || !interactionEnabled ? null : onDownload,
        icon: const Icon(Symbols.download, size: 20),
      );
    }
    return Text(
      l10n.dictationNotHosted,
      style: Theme.of(context).textTheme.labelSmall?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }

  Widget? _details(BuildContext context, AppLocalizations l10n) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = scheme.onSurfaceVariant;
    final badge = dictationModelBadge(l10n, option.badge);
    final description = option.descriptionFor(Localizations.localeOf(context));
    final size = modelsTranscriptionByteLabel(l10n, option.sizeBytes);
    final children = <Widget>[
      if (badge != null)
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: _BadgeChip(
              key: Key('dictation_badge_${option.id}'),
              label: badge,
              emphasized: option.badge == 'recommended',
            ),
          ),
        ),
      if (description.isNotEmpty)
        Text(
          description,
          key: Key('dictation_model_description_${option.id}'),
          style: theme.textTheme.bodySmall?.copyWith(color: muted),
        ),
      if (size != null || option.speedTier != null || option.isStreaming)
        Row(
          children: [
            if (size != null)
              Text(
                size,
                key: Key('dictation_model_size_${option.id}'),
                style: theme.textTheme.labelSmall?.copyWith(color: muted),
              ),
            if (option.speedTier != null) ...[
              if (size != null) const SizedBox(width: 8),
              _SpeedBars(
                key: Key('dictation_speed_${option.id}'),
                tier: option.speedTier!,
              ),
            ],
            if (option.isStreaming) ...[
              const SizedBox(width: 6),
              Tooltip(
                message: l10n.dictationModeStreaming,
                child: Icon(
                  Symbols.graphic_eq,
                  key: const Key('dictation_mode_streaming_badge'),
                  size: 14,
                  color: scheme.primary,
                ),
              ),
            ],
          ],
        ),
      if (installing) ..._installDetails(context, l10n, size),
    ];
    if (children.isEmpty) return null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }

  List<Widget> _installDetails(
    BuildContext context,
    AppLocalizations l10n,
    String? size,
  ) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final style = theme.textTheme.labelSmall?.copyWith(color: muted);
    final phaseLabel = switch (phase) {
      'verifying' => l10n.dictationDownloadVerifying,
      'activating' => l10n.dictationDownloadFinishing,
      _ => null,
    };
    final etaLabel = switch (eta) {
      final Duration remaining? when remaining.inMinutes >= 1 =>
        l10n.dictationDownloadEtaMinutes('${remaining.inMinutes}'),
      final Duration remaining? => l10n.dictationDownloadEtaSeconds('${remaining.inSeconds}'),
      _ => null,
    };
    final detail = phaseLabel ?? etaLabel;
    final parts = <String>[
      if (size != null) size,
      if (detail != null) detail,
    ];
    return [
      const SizedBox(height: 6),
      if (progress != null) ...[
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            key: const Key('dictation_download_progress'),
            value: progress,
            minHeight: 4,
          ),
        ),
        const SizedBox(height: 4),
      ],
      Row(
        children: [
          Expanded(
            child: parts.isEmpty
                ? const SizedBox.shrink()
                : Text(
                    parts.join(' · '),
                    key: Key('dictation_download_eta_${option.id}'),
                    style: style,
                  ),
          ),
          TextButton(
            key: Key('dictation_cancel_download_${option.id}'),
            onPressed: onCancel,
            child: Text(l10n.dictationCancelDownload),
          ),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final subtitle = (marked && !installing)
        ? [l10n.modelsChangeUsedNow, l10n.modelsStateOnDevice].join(' · ')
        : l10n.modelsStateOnDevice;
    final title = dictationModelTitle(
      l10n,
      id: option.id,
      name: option.name,
      labelCode: option.labelCode,
    );
    final canSelect = option.installed && !used && !installing && interactionEnabled;
    Widget row = PickerRow(
      key: ModelsChangeKeys.transcriptionOption(option.id),
      titleKey: Key('dictation_model_name_${option.id}'),
      title: title,
      subtitle: subtitle,
      details: _details(context, l10n),
      selected: marked && !installing,
      enabled: interactionEnabled || installing,
      trailing: _trailing(context, l10n),
      onTap: canSelect ? onSelect : null,
    );
    row = KeyedSubtree(key: ModelsChangeKeys.sanadRow(option.id), child: row);
    if (used) {
      row = KeyedSubtree(key: ModelsChangeKeys.sanadUsed(option.id), child: row);
    }
    return row;
  }
}

/// One connected cloud transcription provider row: its name, the way text
/// arrives (batch or while speaking), and the chosen mark.
class TranscriptionCloudRow extends StatelessWidget {
  const TranscriptionCloudRow({
    super.key,
    required this.provider,
    required this.used,
    required this.modeLabel,
    required this.onSelect,
    this.title,
  });

  final ProviderPageProviderDto provider;
  final bool used;
  final String modeLabel;
  final VoidCallback onSelect;

  /// Reported transcription model name, or null for the provider name.
  final String? title;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final subtitle = used ? [l10n.modelsChangeUsedNow, modeLabel].join(' · ') : modeLabel;
    return PickerRow(
      key: ModelsChangeKeys.transcriptionSource(provider.id),
      title: title ?? provider.name,
      subtitle: subtitle,
      selected: used,
      onTap: used ? null : onSelect,
    );
  }
}

/// One provider that has no connection yet: the row offers Add key instead of
/// a choice, with the same subtitle that names how its text arrives.
class TranscriptionAddKeyRow extends StatelessWidget {
  const TranscriptionAddKeyRow({
    super.key,
    required this.providerKey,
    required this.buttonKey,
    required this.title,
    required this.modeLabel,
    required this.onAddKey,
  });

  final String providerKey;
  final Key buttonKey;
  final String title;
  final String modeLabel;
  final VoidCallback onAddKey;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return PickerRow(
      key: ModelsChangeKeys.transcriptionSource(providerKey),
      title: title,
      subtitle: modeLabel,
      trailing: OutlinedButton(
        key: buttonKey,
        onPressed: onAddKey,
        child: Text(l10n.modelsChangeSearchAddKey),
      ),
      onTap: onAddKey,
    );
  }
}

/// Muted footer note of the transcription window.
class TranscriptionNote extends StatelessWidget {
  const TranscriptionNote(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Text(
        text,
        style: TextStyle(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          fontSize: 12.5,
          height: 1.7,
        ),
      ),
    );
  }
}

/// The blocked-reason card of the window: the localized verdict, the bounded
/// preparation spinner or repair action, and nothing raw from the daemon.
class TranscriptionBlockedCard extends StatelessWidget {
  const TranscriptionBlockedCard({
    super.key,
    required this.title,
    required this.action,
  });

  final String title;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.25),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.error.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            key: const Key('dictation_blocked_reason'),
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(height: 1.4),
          ),
          action,
        ],
      ),
    );
  }
}

/// A failed load or command: the localized sentence and a Retry action that
/// re-asks the daemon.
class TranscriptionRetryCard extends StatelessWidget {
  const TranscriptionRetryCard({
    super.key,
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            message,
            key: const Key('dictation_sheet_channel_reason'),
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontSize: 13,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 12),
          Center(
            child: ModelsChangeActionButton(
              key: ModelsChangeKeys.retry,
              label: l10n.retry,
              onPressed: onRetry,
            ),
          ),
        ],
      ),
    );
  }
}

/// Empty answered catalog sentence.
class TranscriptionEmptyState extends StatelessWidget {
  const TranscriptionEmptyState({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 20),
      child: Text(
        l10n.dictationModelRequired,
        key: const Key('dictation_sheet_model_required'),
        textAlign: TextAlign.center,
        style: TextStyle(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          fontSize: 13,
          height: 1.5,
        ),
      ),
    );
  }
}

/// A closed-set badge code, rendered as one small chip.
class _BadgeChip extends StatelessWidget {
  const _BadgeChip({
    super.key,
    required this.label,
    required this.emphasized,
  });

  final String label;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final background = emphasized
        ? scheme.primaryContainer
        : scheme.surfaceContainerHighest;
    final foreground = emphasized
        ? scheme.onPrimaryContainer
        : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(color: foreground),
      ),
    );
  }
}

/// Relative decoding speed as four bars, filled up to [tier].
class _SpeedBars extends StatelessWidget {
  const _SpeedBars({super.key, required this.tier});

  final int tier;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;
    final clamped = tier.clamp(1, 4);
    return Semantics(
      label: l10n.dictationSpeedSemantics(clamped),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var bar = 1; bar <= 4; bar++)
            Container(
              width: 3,
              height: 3.0 + bar * 2,
              margin: const EdgeInsetsDirectional.only(end: 2),
              decoration: BoxDecoration(
                color: bar <= clamped
                    ? colorScheme.primary
                    : colorScheme.outlineVariant,
                borderRadius: BorderRadius.circular(1),
              ),
            ),
        ],
      ),
    );
  }
}
