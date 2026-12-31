import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';
import 'package:sanad_client/features/dictation/presentation/dictation_model_text.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import 'models_change_shell.dart';
import 'models_dictation_rows.dart';

/// Opens the transcription Change sheet and reports whether the choice changed.
Future<bool> showTranscriptionChangeSheet(
  BuildContext context, {
  required DeviceConfig device,
  required DictationCubit cubit,
}) async {
  final changed = await showModelsChangeSurface<bool>(
    context,
    kind: 'transcription',
    builder: (sheetContext, isSheet) => _TranscriptionChangeSheet(
      device: device,
      cubit: cubit,
      isSheet: isSheet,
    ),
  );
  return changed ?? false;
}

class _TranscriptionChangeSheet extends StatefulWidget {
  const _TranscriptionChangeSheet({
    required this.device,
    required this.cubit,
    required this.isSheet,
  });

  final DeviceConfig device;
  final DictationCubit cubit;
  final bool isSheet;

  @override
  State<_TranscriptionChangeSheet> createState() =>
      _TranscriptionChangeSheetState();
}

class _TranscriptionChangeSheetState extends State<_TranscriptionChangeSheet> {
  StreamSubscription<Map<String, dynamic>>? _events;
  String? _pendingSelectId;
  String? _error;

  @override
  void initState() {
    super.initState();
    _events = widget.cubit.lifecycleEvents.listen(_onEvent);
    unawaited(widget.cubit.refreshStatus(widget.device));
  }

  @override
  void dispose() {
    unawaited(_events?.cancel());
    super.dispose();
  }

  void _onEvent(Map<String, dynamic> event) {
    final pending = _pendingSelectId;
    if (pending == null || !mounted) return;
    final name = event['event'];
    if (name == 'dictation_error') {
      final code = event['code']?.toString() ?? '';
      final l10n = AppLocalizations.of(context)!;
      setState(() {
        _pendingSelectId = null;
        _error =
            dictationChannelRefusalLabel(l10n, code) ??
            dictationReasonLabel(l10n, code);
      });
      return;
    }
    if (name == 'stt_status' && event['selected']?.toString() == pending) {
      Navigator.of(context).pop(true);
    }
  }

  void _select(DictationModelOption option) {
    if (_pendingSelectId != null) return;
    setState(() {
      _pendingSelectId = option.id;
      _error = null;
    });
    unawaited(widget.cubit.selectModel(option.id, device: widget.device));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return BlocBuilder<DictationCubit, DictationState>(
      bloc: widget.cubit,
      builder: (context, state) {
        final model = state.model;
        final options = modelsChangeOrderedDictationModels(model);
        final channelReason = dictationChannelRefusalLabel(
          l10n,
          state.errorCode,
        );
        final Widget body;
        if (model.models.isEmpty && state.errorCode != null) {
          body = ModelsChangeRetryCard(
            message:
                channelReason ??
                dictationReasonLabel(l10n, state.errorCode!),
            onRetry: () =>
                unawaited(widget.cubit.refreshStatus(widget.device)),
          );
        } else if (model.models.isEmpty && model.fetchedAt == null) {
          body = const ModelsChangeLoading();
        } else if (options.isEmpty) {
          body = Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(
              channelReason ?? l10n.dictationModelRequired,
              key: const Key('dictation_sheet_channel_reason'),
              style: const TextStyle(
                color: ModelsChangeColors.muted,
                fontSize: 13,
                height: 1.5,
              ),
            ),
          );
        } else {
          body = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ModelsChangeSectionHeader(
                chip: ModelsChangeChip(
                  label: l10n.modelsPlaceInsideSanad,
                  kind: ModelsChangeChipKind.insideSanad,
                ),
              ),
              ModelsChangeBox(
                children: [
                  for (final option in options)
                    DictationModelRow(
                      key: ModelsChangeKeys.transcriptionOption(option.id),
                      option: option,
                      used: model.selectedModelId == option.id,
                      installing: model.installingModelId == option.id,
                      installBusy:
                          model.installingModelId != null &&
                          model.installingModelId != option.id,
                      progress: model.installingModelId == option.id
                          ? model.downloadProgress
                          : null,
                      eta: model.installingModelId == option.id
                          ? model.installEta
                          : null,
                      phase: model.installingModelId == option.id
                          ? model.installingPhase
                          : null,
                      onSelect: () => _select(option),
                      onDownload: () => unawaited(
                        widget.cubit.installModel(
                          option.id,
                          device: widget.device,
                        ),
                      ),
                      onCancel: () => unawaited(
                        widget.cubit.cancelInstallModel(
                          device: widget.device,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  l10n.modelsChangeAudioNeverLeaves,
                  style: const TextStyle(
                    color: ModelsChangeColors.muted,
                    fontSize: 12.5,
                    height: 1.7,
                  ),
                ),
              ),
              // Reserved: providers used with the user's own key ("with your
              // key") belong to their own command; nothing renders here yet.
            ],
          );
        }

        return ModelsChangeLayout(
          isSheet: widget.isSheet,
          title: l10n.modelsTaskTranscription,
          children: [
            if (_error != null) ...[
              const SizedBox(height: 10),
              ModelsChangeErrorText(message: _error!),
            ],
            body,
          ],
        );
      },
    );
  }
}
