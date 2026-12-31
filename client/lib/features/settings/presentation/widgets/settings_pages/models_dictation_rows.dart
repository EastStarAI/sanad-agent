import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/features/conversations/presentation/utils/numbered_label.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';
import 'package:sanad_client/features/dictation/presentation/dictation_model_text.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import 'models_change_shell.dart';

/// One dictation model row shared by the transcription Change sheet and the
/// Sanad models page: installed rows select or offer delete, downloadable rows
/// offer Download with the daemon's progress and Cancel while installing.
class DictationModelRow extends StatelessWidget {
  const DictationModelRow({
    super.key,
    required this.option,
    required this.used,
    this.onSelect,
    this.onDownload,
    this.onCancel,
    this.installing = false,
    this.installBusy = false,
    this.progress,
    this.eta,
    this.phase,
    this.usedMarkerKey,
    this.trailing,
  });

  final DictationModelOption option;
  final bool used;
  final VoidCallback? onSelect;
  final VoidCallback? onDownload;
  final VoidCallback? onCancel;
  final bool installing;
  final bool installBusy;
  final double? progress;
  final Duration? eta;

  /// `downloading`, `verifying`, or `activating` while this row installs.
  final String? phase;
  final Key? usedMarkerKey;

  /// Trailing control for an installed, not-used row (for example delete).
  final Widget? trailing;

  String _title(AppLocalizations l10n) => dictationModelTitle(
    l10n,
    id: option.id,
    name: option.name,
    labelCode: option.labelCode,
  );

  Widget _installTrailing(BuildContext context) {
    final colors = ModelsChangeColors.of(context);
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
              ? AppLocalizations.of(context)!.dictationDownloading
              : percentLabel((progress! * 100).round()),
          key: const Key('dictation_download_percent'),
          style: TextStyle(
            color: colors.muted,
            fontSize: 11.5,
          ),
        ),
      ],
    );
  }

  Widget? _trailing(BuildContext context, AppLocalizations l10n) {
    if (installing) return _installTrailing(context);
    if (used) {
      return ModelsChangeCheckMark(key: usedMarkerKey);
    }
    if (trailing != null) return trailing;
    if (!option.installed && option.hosted) {
      return ModelsChangeActionButton(
        key: Key('dictation_download_${option.id}'),
        label: l10n.dictationDownload,
        icon: Symbols.download,
        // The daemon installs one model at a time.
        onPressed: installBusy ? null : onDownload,
      );
    }
    return null;
  }

  String _installDetail(AppLocalizations l10n) {
    final phaseLabel = switch (phase) {
      'verifying' => l10n.dictationDownloadVerifying,
      'activating' => l10n.dictationDownloadFinishing,
      _ => null,
    };
    final etaLabel = switch (eta) {
      final Duration remaining? when remaining.inMinutes >= 1 => l10n.dictationDownloadEtaMinutes(
        '${remaining.inMinutes}',
      ),
      final Duration remaining? => l10n.dictationDownloadEtaSeconds('${remaining.inSeconds}'),
      _ => null,
    };
    return phaseLabel ?? etaLabel ?? '';
  }

  @override
  Widget build(BuildContext context) {
    final colors = ModelsChangeColors.of(context);
    final l10n = AppLocalizations.of(context)!;
    final size = modelsChangeByteLabel(l10n, option.sizeBytes);
    final usedText = [
      l10n.modelsChangeUsedNow,
      if (size != null) size,
    ].join(' · ');
    final subtitle = used ? usedText : (size ?? '');
    final row = ModelsChangeRow(
      title: _title(l10n),
      subtitle: subtitle.isEmpty ? null : subtitle,
      selected: used,
      trailing: _trailing(context, l10n),
      onTap: !installing && option.installed && !used ? onSelect : null,
    );
    if (!installing) return row;
    final detail = _installDetail(l10n);
    final caption = [
      if (size != null) size,
      if (detail.isNotEmpty) detail,
    ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row,
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (progress != null) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    key: const Key('dictation_download_progress'),
                    value: progress,
                    minHeight: 4,
                    color: colors.primary,
                    backgroundColor: colors.progressTrack,
                  ),
                ),
                const SizedBox(height: 6),
              ],
              Row(
                children: [
                  Expanded(
                    child: Text(
                      caption,
                      key: Key('dictation_download_eta_${option.id}'),
                      style: TextStyle(
                        color: colors.muted,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                  TextButton(
                    key: Key('dictation_cancel_download_${option.id}'),
                    onPressed: onCancel,
                    child: Text(l10n.dictationCancelDownload),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Installed options first with the used one on top, then downloadable ones.
List<DictationModelOption> modelsChangeOrderedDictationModels(
  DictationModelStatus status,
) {
  final installed = status.models.where((m) => m.installed).toList();
  final used = installed.where((m) => m.id == status.selectedModelId).toList();
  final restInstalled = installed.where((m) => m.id != status.selectedModelId).toList();
  final downloadable = status.models.where((m) => !m.installed && m.hosted).toList();
  return [...used, ...restInstalled, ...downloadable];
}
