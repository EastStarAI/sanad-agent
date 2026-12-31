import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';
import 'package:sanad_client/features/dictation/presentation/dictation_model_text.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import 'models_change_shell.dart';
import 'models_dictation_rows.dart';

/// Opens the Sanad models page: a full page on the phone, a centered window on
/// desktop, with the used installed model marked and other hosted ones
/// deletable after confirmation.
Future<void> showSanadModelsPage(
  BuildContext context, {
  required DeviceConfig device,
  required DictationCubit cubit,
}) async {
  final compact =
      MediaQuery.sizeOf(context).width < kModelsChangePhoneBreakpoint;
  if (compact) {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) =>
            _SanadModelsSurface(device: device, cubit: cubit, isPage: true),
      ),
    );
    return;
  }
  await showDialog<void>(
    context: context,
    barrierColor: const Color(0xAA000000),
    builder: (dialogContext) => Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.all(24),
      child: Container(
        key: ModelsChangeKeys.sanadModelsPage,
        width: 480,
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.85,
        ),
        decoration: BoxDecoration(
          color: ModelsChangeColors.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: ModelsChangeColors.border),
        ),
        child: _SanadModelsSurface(
          device: device,
          cubit: cubit,
          isPage: false,
        ),
      ),
    ),
  );
}

class _SanadModelsSurface extends StatefulWidget {
  const _SanadModelsSurface({
    required this.device,
    required this.cubit,
    required this.isPage,
  });

  final DeviceConfig device;
  final DictationCubit cubit;
  final bool isPage;

  @override
  State<_SanadModelsSurface> createState() => _SanadModelsSurfaceState();
}

class _SanadModelsSurfaceState extends State<_SanadModelsSurface> {
  StreamSubscription<Map<String, dynamic>>? _events;
  String? _pendingDeleteId;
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
    if (!mounted) return;
    final name = event['event'];
    if (name == 'dictation_error') {
      if (_pendingDeleteId == null) return;
      final code = event['code'] == 'unavailable'
          ? event['reason']?.toString()
          : event['code']?.toString();
      final l10n = AppLocalizations.of(context)!;
      setState(() {
        _pendingDeleteId = null;
        _error = code == 'model_in_use'
            ? l10n.modelsSanadDeleteInUse
            : l10n.modelsSanadDeleteFailed;
      });
      return;
    }
    if (name == 'stt_status') {
      final pending = _pendingDeleteId;
      if (pending == null) return;
      final raw = event['models'];
      final stillPresent =
          raw is List &&
          raw.any((entry) => entry is Map && entry['id']?.toString() == pending);
      if (stillPresent) return;
      setState(() {
        _pendingDeleteId = null;
        _error = null;
      });
    }
  }

  Future<void> _confirmAndDelete(DictationModelOption option) async {
    final l10n = AppLocalizations.of(context)!;
    final title = dictationModelTitle(
      l10n,
      id: option.id,
      name: option.name,
      labelCode: option.labelCode,
    );
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: ModelsChangeColors.box,
        title: Text(l10n.modelsSanadDeleteTitle),
        content: Text(l10n.modelsSanadDeleteConfirm(title)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.cancel),
          ),
          TextButton(
            key: ModelsChangeKeys.sanadConfirmDelete,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _pendingDeleteId = option.id;
      _error = null;
    });
    unawaited(widget.cubit.deleteModel(option.id, device: widget.device));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return BlocBuilder<DictationCubit, DictationState>(
      bloc: widget.cubit,
      builder: (context, state) {
        final model = state.model;
        final channelReason = dictationChannelRefusalLabel(
          l10n,
          state.errorCode,
        );
        final installed = model.models.where((m) => m.installed).toList();
        final used = installed
            .where((m) => m.id == model.selectedModelId)
            .toList();
        final otherInstalled = installed
            .where((m) => m.id != model.selectedModelId)
            .toList();
        final downloadable = model.models
            .where((m) => !m.installed && m.hosted)
            .toList();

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
        } else if (installed.isEmpty && downloadable.isEmpty) {
          body = Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Text(
              channelReason ?? l10n.dictationModelRequired,
              key: const Key('models_sanad_empty'),
              textAlign: TextAlign.center,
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
              if (installed.isNotEmpty) ...[
                ModelsChangeSectionHeader(
                  title: Text(
                    l10n.modelsSanadInstalled,
                    style: sectionStyle,
                  ),
                ),
                ModelsChangeBox(
                  children: [
                    for (final option in [...used, ...otherInstalled])
                      DictationModelRow(
                        key: ModelsChangeKeys.sanadRow(option.id),
                        option: option,
                        used: option.id == model.selectedModelId,
                        usedMarkerKey: option.id == model.selectedModelId
                            ? ModelsChangeKeys.sanadUsed(option.id)
                            : null,
                        trailing:
                            option.hosted && option.id != model.selectedModelId
                            ? IconButton(
                                key: ModelsChangeKeys.sanadDelete(option.id),
                                tooltip: l10n.delete,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints.tightFor(
                                  width: 24,
                                  height: 36,
                                ),
                                onPressed: _pendingDeleteId != null
                                    ? null
                                    : () => unawaited(
                                        _confirmAndDelete(option),
                                      ),
                                icon: const Icon(
                                  Symbols.delete,
                                  size: 20,
                                  color: ModelsChangeColors.muted,
                                ),
                              )
                            : null,
                      ),
                  ],
                ),
              ],
              if (downloadable.isNotEmpty) ...[
                ModelsChangeSectionHeader(
                  title: Text(
                    l10n.modelsSanadAvailable,
                    style: sectionStyle,
                  ),
                ),
                ModelsChangeBox(
                  children: [
                    for (final option in downloadable)
                      DictationModelRow(
                        key: ModelsChangeKeys.sanadRow(option.id),
                        option: option,
                        used: false,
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
              ],
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  l10n.modelsSanadNote,
                  style: const TextStyle(
                    color: ModelsChangeColors.muted,
                    fontSize: 12.5,
                    height: 1.7,
                  ),
                ),
              ),
            ],
          );
        }

        final header = Padding(
          padding: EdgeInsets.fromLTRB(
            widget.isPage ? 10 : 18,
            widget.isPage ? 2 : 14,
            widget.isPage ? 16 : 18,
            0,
          ),
          child: SizedBox(
            height: widget.isPage ? 46 : 36,
            child: Row(
              children: [
                IconButton(
                  key: ModelsChangeKeys.sanadBack,
                  tooltip: l10n.close,
                  padding: EdgeInsets.zero,
                  constraints: BoxConstraints.tightFor(
                    width: 34,
                    height: widget.isPage ? 46 : 36,
                  ),
                  onPressed: () => Navigator.of(context).pop(),
                  icon: Icon(
                    rtl ? Symbols.arrow_forward : Symbols.arrow_back,
                    size: 22,
                    color: ModelsChangeColors.muted,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    l10n.modelsSanadPageTitle,
                    style: const TextStyle(
                      color: ModelsChangeColors.text,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      height: 1.6,
                    ),
                  ),
                ),
                ModelsChangeChip(
                  label: l10n.modelsPlaceInsideSanad,
                  kind: ModelsChangeChipKind.insideSanad,
                ),
              ],
            ),
          ),
        );

        final content = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header,
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                child: ModelsChangeErrorText(message: _error!),
              ),
            Flexible(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  widget.isPage ? 16 : 18,
                  0,
                  widget.isPage ? 16 : 18,
                  widget.isPage ? 30 : 18,
                ),
                child: body,
              ),
            ),
          ],
        );

        if (widget.isPage) {
          return Scaffold(
            backgroundColor: ModelsChangeColors.surface,
            body: SafeArea(
              top: false,
              child: KeyedSubtree(
                key: ModelsChangeKeys.sanadModelsPage,
                child: content,
              ),
            ),
          );
        }
        return content;
      },
    );
  }
}

const TextStyle sectionStyle = TextStyle(
  color: ModelsChangeColors.muted,
  fontSize: 12.5,
  height: 1.6,
);
