import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/features/conversations/presentation/utils/numbered_label.dart';
import 'package:sanad_client/features/read_aloud/domain/read_aloud_catalogue.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';

import 'models_change_shell.dart';

/// The one localized sentence for one voice-package failure code; the raw
/// code and the Agent's English message never reach the page.
String readAloudPackageLabel(AppLocalizations l10n, String? code) => switch (code) {
  'download_failed' => l10n.modelsReadAloudPackageDownloadFailed,
  'storage_full' => l10n.modelsReadAloudPackageStorageFull,
  'checksum_mismatch' || 'extract_failed' => l10n.modelsReadAloudPackageDamaged,
  'busy' => l10n.modelsReadAloudPackageBusy,
  'unsupported_platform' || 'not_hosted' => l10n.modelsReadAloudPackageUnsupported,
  _ => l10n.modelsReadAloudPackageFailed,
};

/// The built-in provider and its local voice package, in the shared picker list.
class ReadAloudLocalGroup {
  const ReadAloudLocalGroup({
    required this.local,
    required this.query,
    required this.selected,
    required this.isExpanded,
    required this.voiceTitle,
    required this.modelRow,
    required this.voiceRow,
    this.install,
    this.packageErrorCode,
    this.oldAgent = false,
    this.onDownload,
    this.onCancel,
  });

  final ReadAloudLocal local;
  final String query;
  final bool selected;
  final bool Function(ReadAloudModel) isExpanded;
  final String Function(ReadAloudVoice) voiceTitle;
  final Widget Function(ReadAloudModel, List<ReadAloudVoice>, bool expanded) modelRow;
  final Widget Function(ReadAloudModel, ReadAloudVoice) voiceRow;

  /// The live install the window follows, when one runs on this device.
  final ReadAloudInstall? install;

  /// The last package failure code, when the row must offer a retry.
  final String? packageErrorCode;

  /// The Agent answered no package action: keep the coming-soon row.
  final bool oldAgent;
  final VoidCallback? onDownload;
  final VoidCallback? onCancel;

  Widget? build(AppLocalizations l10n) {
    final model = local.models.firstOrNull;
    if (model == null) return null;
    bool matches(String text) => text.toLowerCase().contains(query);
    final modelMatches = [
      l10n.modelsProviderSanad,
      'local',
      l10n.modelsReadAloudEgyptianVoice,
      model.name,
      model.id,
    ].any(matches);
    if (!local.installed && !modelMatches) return null;
    final voices = local.voices;
    final matching = modelMatches
        ? voices
        : voices.where((voice) => [voice.id, voice.name, voiceTitle(voice)].any(matches)).toList();
    if (!modelMatches && matching.isEmpty) return null;
    final expanded = voices.length > 1 && (isExpanded(model) || !modelMatches);
    return SliverPickerGroup(
      key: ModelsChangeKeys.readAloudProvider('local'),
      headerName: l10n.modelsProviderSanad,
      headerIcon: const SanadProviderIcon(),
      headerSelected: local.installed && selected,
      headerCountLabel: '${local.models.length}',
      itemCount: 1 + (local.installed && expanded ? matching.length : 0),
      itemBuilder: (context, index) {
        if (!local.installed) return _packageRow(l10n);
        return index == 0 ? modelRow(model, voices, expanded) : voiceRow(model, matching[index - 1]);
      },
    );
  }

  /// One row for the package that is not installed yet, in the states the
  /// dictation model rows carry: downloading (percent, size, bar, cancel),
  /// failed (one sentence and try again), unsupported (reason only), an
  /// older Agent (coming soon), or ready to download (size and button).
  Widget _packageRow(AppLocalizations l10n) {
    final size = modelsChangeByteLabel(l10n, local.downloadBytes);
    if (install case final running?) {
      final total = running.totalBytes > 0 ? running.totalBytes : (local.downloadBytes ?? 0);
      final progress = total > 0 ? (running.receivedBytes / total).clamp(0.0, 1.0) : running.progress;
      final phaseText = switch (running.phase) {
        'verifying' || 'extracting' => l10n.dictationDownloadVerifying,
        'activating' => l10n.dictationDownloadFinishing,
        _ => null,
      };
      final subtitle =
          phaseText ??
          (total > 0
              ? l10n.dictationDownloadProgressOf(
                  (running.receivedBytes / (1024 * 1024)).toStringAsFixed(0),
                  (total / (1024 * 1024)).toStringAsFixed(0),
                )
              : [
                  if (progress != null) percentLabel((progress * 100).round()),
                  ?size,
                ].join(' · '));
      return PickerRow(
        key: ModelsChangeKeys.readAloudLocalRow,
        title: l10n.modelsReadAloudEgyptianVoice,
        subtitle: subtitle.isEmpty ? null : subtitle,
        progress: progress,
        trailing: IconButton(
          key: ModelsChangeKeys.readAloudLocalCancel,
          tooltip: l10n.dictationCancelDownload,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 44, height: 44),
          onPressed: onCancel,
          icon: const Icon(Symbols.close, size: 20),
        ),
      );
    }
    if (packageErrorCode case final code?) {
      final unsupported = code == 'unsupported_platform' || code == 'not_hosted';
      return PickerRow(
        key: ModelsChangeKeys.readAloudLocalRow,
        title: l10n.modelsReadAloudEgyptianVoice,
        subtitle: readAloudPackageLabel(l10n, code),
        trailing: unsupported
            ? null
            : ModelsChangeActionButton(
                key: ModelsChangeKeys.readAloudLocalDownload,
                label: l10n.retry,
                onPressed: onDownload,
              ),
      );
    }
    if (oldAgent) {
      return PickerRow(
        key: ModelsChangeKeys.readAloudLocalRow,
        title: l10n.modelsReadAloudEgyptianVoice,
        subtitle: [?size, l10n.modelsComingSoon].join(' · '),
      );
    }
    // No catalog row for this device: the Agent states no packed size.
    if (local.downloadBytes == null || local.downloadBytes == 0) {
      return PickerRow(
        key: ModelsChangeKeys.readAloudLocalRow,
        title: l10n.modelsReadAloudEgyptianVoice,
        subtitle: l10n.modelsReadAloudPackageUnsupported,
      );
    }
    return PickerRow(
      key: ModelsChangeKeys.readAloudLocalRow,
      title: l10n.modelsReadAloudEgyptianVoice,
      subtitle: [?size, l10n.modelsReadAloudVoiceCount(local.voices.length)].join(' · '),
      trailing: IconButton(
        key: ModelsChangeKeys.readAloudLocalDownload,
        tooltip: l10n.dictationDownload,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 44, height: 44),
        onPressed: onDownload,
        icon: const Icon(Symbols.download, size: 20),
      ),
    );
  }
}
