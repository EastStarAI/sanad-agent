import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';
import 'package:sanad_client/features/dictation/presentation/dictation_model_text.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import 'models_change_shell.dart';
import 'models_dictation_rows.dart';

/// Opens the transcription Change sheet and reports whether the choice changed.
Future<bool> showTranscriptionChangeSheet(
  BuildContext context, {
  required DeviceConfig device,
  required DictationCubit cubit,
  List<ProviderPageProviderDto> providers = const [],
  bool showGroqAddKey = false,
  VoidCallback? onAddGroqKey,
  bool showDeepgramAddKey = false,
  VoidCallback? onAddDeepgramKey,
}) async {
  final changed = await showModelsChangeSurface<bool>(
    context,
    kind: 'transcription',
    builder: (sheetContext, isSheet) => _TranscriptionChangeSheet(
      device: device,
      cubit: cubit,
      isSheet: isSheet,
      providers: providers,
      showGroqAddKey: showGroqAddKey,
      onAddGroqKey: onAddGroqKey,
      showDeepgramAddKey: showDeepgramAddKey,
      onAddDeepgramKey: onAddDeepgramKey,
    ),
  );
  return changed ?? false;
}

class _TranscriptionChangeSheet extends StatefulWidget {
  const _TranscriptionChangeSheet({
    required this.device,
    required this.cubit,
    required this.isSheet,
    required this.providers,
    required this.showGroqAddKey,
    required this.onAddGroqKey,
    required this.showDeepgramAddKey,
    required this.onAddDeepgramKey,
  });

  final DeviceConfig device;
  final DictationCubit cubit;
  final bool isSheet;

  /// Connected providers the Agent can use for transcription.
  final List<ProviderPageProviderDto> providers;

  /// No Groq connection yet: offer adding one instead of a choice.
  final bool showGroqAddKey;
  final VoidCallback? onAddGroqKey;

  /// No Deepgram connection yet: offer adding one instead of a choice.
  final bool showDeepgramAddKey;
  final VoidCallback? onAddDeepgramKey;

  @override
  State<_TranscriptionChangeSheet> createState() => _TranscriptionChangeSheetState();
}

class _TranscriptionChangeSheetState extends State<_TranscriptionChangeSheet> {
  StreamSubscription<Map<String, dynamic>>? _events;
  String? _pendingSelectId;
  String? _pendingSourceId;
  String? _error;

  /// True once this sheet's own device has held an open transport: losing
  /// it afterwards ends a pending save, but the wait for the first open
  /// (right after a tap) must not read as a loss.
  bool _sawOwnTransportOpen = false;

  /// Bounds every pending save: an answer, a lost transport, or this
  /// timeout (the cubit's status-reply bound) ends it, so taps never stay
  /// blocked behind a reply that will not come.
  Timer? _pendingTimer;

  @override
  void initState() {
    super.initState();
    _events = widget.cubit.lifecycleEvents.listen(_onEvent);
    unawaited(widget.cubit.refreshStatus(widget.device));
  }

  @override
  void dispose() {
    _pendingTimer?.cancel();
    unawaited(_events?.cancel());
    super.dispose();
  }

  void _armPendingTimeout() {
    _pendingTimer?.cancel();
    _pendingTimer = Timer(DictationCubit.statusReplyTimeout, _onPendingTimeout);
  }

  void _clearPendingTimer() {
    _pendingTimer?.cancel();
    _pendingTimer = null;
  }

  void _onPendingTimeout() {
    if (!mounted) return;
    if (_pendingSelectId == null && _pendingSourceId == null) return;
    final l10n = AppLocalizations.of(context)!;
    setState(() {
      _pendingSelectId = null;
      _pendingSourceId = null;
      _error = dictationReasonLabel(l10n, 'timeout');
    });
  }

  /// The projection now belongs to another inspected device: this sheet's
  /// answers can no longer arrive here, so it closes instead of consuming
  /// the other device's replies. A lost own transport ends the pending
  /// save with the usual sheet error rather than an endless wait.
  void _onState(BuildContext context, DictationState state) {
    if (!mounted) return;
    final projected = widget.cubit.sourceDeviceId;
    if (projected != null && projected != widget.device.id) {
      Navigator.of(context).pop(false);
      return;
    }
    if (widget.cubit.transportOpenFor(widget.device.id)) {
      _sawOwnTransportOpen = true;
      return;
    }
    if (_sawOwnTransportOpen &&
        (_pendingSelectId != null || _pendingSourceId != null)) {
      _clearPendingTimer();
      final l10n = AppLocalizations.of(context)!;
      setState(() {
        _pendingSelectId = null;
        _pendingSourceId = null;
        _error = dictationReasonLabel(l10n, 'connect_failed');
      });
    }
  }

  void _onEvent(Map<String, dynamic> event) {
    if (_pendingSelectId == null && _pendingSourceId == null) return;
    if (!mounted) return;
    // Only this sheet's own device may answer it.
    final projected = widget.cubit.sourceDeviceId;
    if (projected != null && projected != widget.device.id) return;
    final name = event['event'];
    if (name == 'dictation_error') {
      final code = event['code']?.toString() ?? '';
      final l10n = AppLocalizations.of(context)!;
      _clearPendingTimer();
      setState(() {
        _pendingSelectId = null;
        _pendingSourceId = null;
        _error =
            dictationChannelRefusalLabel(l10n, code) ??
            dictationReasonLabel(l10n, code, model: widget.cubit.state.model);
      });
      return;
    }
    if (name != 'stt_status') return;
    final pendingSource = _pendingSourceId;
    if (pendingSource != null) {
      final source = event['source'];
      if (source is Map &&
          source['source']?.toString() == 'cloud' &&
          source['provider_id']?.toString() == pendingSource) {
        Navigator.of(context).pop(true);
      }
      return;
    }
    if (event['selected']?.toString() == _pendingSelectId) {
      Navigator.of(context).pop(true);
    }
  }

  void _select(DictationModelOption option) {
    if (_pendingSelectId != null || _pendingSourceId != null) return;
    setState(() {
      _pendingSelectId = option.id;
      _pendingSourceId = null;
      _error = null;
    });
    _armPendingTimeout();
    unawaited(widget.cubit.selectModel(option.id, device: widget.device));
  }

  void _selectSource(String providerId, {String? mode}) {
    if (_pendingSelectId != null || _pendingSourceId != null) return;
    setState(() {
      _pendingSourceId = providerId;
      _pendingSelectId = null;
      _error = null;
    });
    _armPendingTimeout();
    unawaited(
      widget.cubit.selectTranscriptionSource(
        device: widget.device,
        providerId: providerId,
        mode: mode,
      ),
    );
  }

  void _addGroqKey() => _addKey(widget.onAddGroqKey);

  void _addDeepgramKey() => _addKey(widget.onAddDeepgramKey);

  void _addKey(VoidCallback? callback) {
    Navigator.of(context).pop(false);
    if (callback == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => callback());
  }

  Widget _providerRow(
    BuildContext context,
    ProviderPageProviderDto provider,
  ) {
    final l10n = AppLocalizations.of(context)!;
    final source = widget.cubit.state.model.source;
    final used = source != null && source.isCloud && source.providerId == provider.id;
    final modeText = provider.templateId == 'deepgram'
        ? l10n.addProviderStreamingTranscriptionSubtitle
        : l10n.modelsChangeTranscriptionBatch;
    final subtitle = used ? [l10n.modelsChangeUsedNow, modeText].join(' · ') : modeText;
    return ModelsChangeRow(
      key: ModelsChangeKeys.transcriptionSource(provider.id),
      title: provider.name,
      subtitle: subtitle,
      selected: used,
      trailing: used
          ? const ModelsChangeCheckMark()
          : ModelsChangeChip(
              label: l10n.modelsChangeTranscriptionConnected,
              kind: ModelsChangeChipKind.neutral,
            ),
      onTap: used
          ? null
          : () => _selectSource(
              provider.id,
              mode: provider.templateId == 'deepgram' ? 'streaming' : null,
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return BlocListener<DictationCubit, DictationState>(
      bloc: widget.cubit,
      listener: _onState,
      child: BlocBuilder<DictationCubit, DictationState>(
      bloc: widget.cubit,
      builder: (context, state) {
        final colors = ModelsChangeColors.of(context);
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
                dictationReasonLabel(l10n, state.errorCode!, model: state.model),
            onRetry: () => unawaited(widget.cubit.refreshStatus(widget.device)),
          );
        } else if (model.models.isEmpty && model.fetchedAt == null) {
          body = const ModelsChangeLoading();
        } else if (options.isEmpty) {
          body = Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(
              channelReason ?? l10n.dictationModelRequired,
              key: const Key('dictation_sheet_channel_reason'),
              style: TextStyle(
                color: colors.muted,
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
                      // A cloud or invalid source uses no local model.
                      used: (model.source == null || model.source!.isInternal) && model.selectedModelId == option.id,
                      installing: model.installingModelId == option.id,
                      installBusy: model.installingModelId != null && model.installingModelId != option.id,
                      progress: model.installingModelId == option.id ? model.downloadProgress : null,
                      eta: model.installingModelId == option.id ? model.installEta : null,
                      phase: model.installingModelId == option.id ? model.installingPhase : null,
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
                  style: TextStyle(
                    color: colors.muted,
                    fontSize: 12.5,
                    height: 1.7,
                  ),
                ),
              ),
              if (widget.cubit.sourceSelectionSupportedFor(widget.device.id)) ...[
                const SizedBox(height: 16),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    l10n.modelsChangeWithYourKey,
                    key: const Key('models_change_transcription_with_your_key'),
                    style: TextStyle(
                      color: colors.muted,
                      fontSize: 12.5,
                      height: 1.5,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                ModelsChangeBox(
                  children: [
                    for (final provider in widget.providers) _providerRow(context, provider),
                    if (widget.showGroqAddKey)
                      ModelsChangeRow(
                        key: ModelsChangeKeys.transcriptionSource('groq-add-key'),
                        title: 'Groq',
                        subtitle: l10n.modelsChangeTranscriptionBatch,
                        trailing: ModelsChangeActionButton(
                          key: ModelsChangeKeys.transcriptionGroqAddKey,
                          label: l10n.modelsChangeSearchAddKey,
                          onPressed: _addGroqKey,
                        ),
                      ),
                    if (widget.showDeepgramAddKey)
                      ModelsChangeRow(
                        key: ModelsChangeKeys.transcriptionSource('deepgram-add-key'),
                        title: 'Deepgram',
                        subtitle: l10n.addProviderStreamingTranscriptionSubtitle,
                        trailing: ModelsChangeActionButton(
                          key: ModelsChangeKeys.transcriptionDeepgramAddKey,
                          label: l10n.modelsChangeSearchAddKey,
                          onPressed: _addDeepgramKey,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    l10n.modelsChangeTranscriptionCloudNote,
                    style: TextStyle(
                      color: colors.muted,
                      fontSize: 12.5,
                      height: 1.7,
                    ),
                  ),
                ),
              ],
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
      ),
    );
  }
}
