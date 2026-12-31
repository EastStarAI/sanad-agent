import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_state.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_widgets.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/provider_discovery_notice.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

/// Plan 746c step 3: the connected provider's chat model, then one Use row per
/// executable task it serves. Nothing else changes; Done only commits.
class AddProviderDoneView extends StatefulWidget {
  const AddProviderDoneView({
    super.key,
    required this.cubit,
    required this.template,
    required this.instance,
    required this.tasks,
    required this.chatInUse,
    required this.onUseChat,
    required this.onDone,
    required this.onManualModelSaved,
    required this.onReloadModels,
    this.modelFailed = false,
    this.loadingModels = false,
    this.supportsDictationSourceSelection = false,
    this.transcriptionInUse = false,
    this.onUseTranscription,
  });

  final ProviderSetupCubit cubit;
  final ProviderTemplateDto template;
  final ProviderInstanceDto instance;
  final List<ProviderPageTaskDto> tasks;
  final bool chatInUse;
  final Future<bool> Function() onUseChat;
  final Future<void> Function() onDone;
  final VoidCallback onManualModelSaved;
  final Future<void> Function() onReloadModels;
  final bool modelFailed;
  final bool loadingModels;

  /// Task 1277: whether the answering Agent accepts
  /// `selectTranscriptionSource`. Without it (an older Agent) no
  /// transcription row is shown.
  final bool supportsDictationSourceSelection;

  /// Whether this connection is already the transcription source in use.
  final bool transcriptionInUse;

  /// Sends `selectTranscriptionSource` for this connection; null hides the
  /// transcription row.
  final Future<bool> Function(String providerInstanceId, String mode)? onUseTranscription;

  @override
  State<AddProviderDoneView> createState() => _AddProviderDoneViewState();
}

class _AddProviderDoneViewState extends State<AddProviderDoneView> {
  late final TextEditingController _manualController;
  String? _manualError;
  String? _useError;

  @override
  void initState() {
    super.initState();
    final initial = widget.instance.defaultModel ?? widget.cubit.state.selectedModel ?? '';
    _manualController = TextEditingController(text: initial);
  }

  @override
  void dispose() {
    _manualController.dispose();
    super.dispose();
  }

  String get _providerLabel => widget.instance.displayName;

  String _currentValueFor(
    AppLocalizations l10n,
    ProviderPageTaskDto? task,
  ) {
    if (task == null || task.state != 'chosen') {
      return l10n.modelsNotChosenYet;
    }
    final model = task.modelName?.trim();
    if (model != null && model.isNotEmpty) return model;
    final raw = task.model?.trim();
    if (raw != null && raw.isNotEmpty) return raw;
    final provider = task.providerName?.trim();
    if (provider != null && provider.isNotEmpty) return provider;
    return l10n.modelsNotChosenYet;
  }

  List<String> _executableAbilities() {
    if (widget.template.abilities.isEmpty) return const ['chat'];
    return [
      for (final ability in widget.template.abilities)
        if (ability.executable && ability.ability == 'chat') ability.ability,
    ];
  }

  /// Task 1277: an older Agent declares no abilities and reads as chat; a
  /// declared list without chat (Deepgram) has no chat model step.
  bool get _declaresChat =>
      widget.template.abilities.isEmpty || widget.template.abilities.any((a) => a.ability == 'chat');

  /// The transcription wire this template is bound to (`batch`/`streaming`),
  /// as declared by the Agent; null when none is bound.
  String? get _transcriptionWire {
    for (final ability in widget.template.abilities) {
      if (ability.ability == 'transcription') return ability.wire;
    }
    return null;
  }

  bool get _showTranscription =>
      widget.supportsDictationSourceSelection && _transcriptionWire != null && widget.onUseTranscription != null;

  Future<void> _useTranscription() async {
    final send = widget.onUseTranscription;
    final wire = _transcriptionWire;
    if (send == null || wire == null) return;
    if (mounted) setState(() => _useError = null);
    final ok = await send(widget.instance.id, wire);
    if (!mounted) return;
    if (!ok) {
      setState(
        () => _useError = AppLocalizations.of(context)!.addProviderSaveFailed,
      );
    }
  }

  Widget _useButton(String keyName, VoidCallback? onPressed) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 160),
    child: OutlinedButton(
      key: Key(keyName),
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 36),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        foregroundColor: context.ap.text,
        side: BorderSide(color: context.ap.fieldBorder),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
      ),
      child: Text(
        AppLocalizations.of(context)!.addProviderUseNamed(_providerLabel),
        overflow: TextOverflow.ellipsis,
      ),
    ),
  );

  Future<void> _pickModel() async {
    final l10n = AppLocalizations.of(context)!;
    final state = widget.cubit.state;
    final models = <String>{
      ...?state.modelOptions?.models,
      ...widget.template.fallbackModels,
    }.toList(growable: false);
    final selected = await showDialog<String>(
      context: context,
      barrierColor: AppGlass.barrier,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        return Dialog(
          key: const Key('add_provider_model_picker'),
          backgroundColor: Colors.transparent,
          elevation: 0,
          child: GlassDialogSurface(
            borderRadius: BorderRadius.circular(16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380, maxHeight: 460),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            l10n.addProviderChatModelPicker,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              color: dialogContext.ap.text,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: l10n.close,
                          onPressed: () => Navigator.of(dialogContext).pop(),
                          icon: const Icon(Icons.close),
                          color: dialogContext.ap.muted,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (models.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 18),
                        child: Text(
                          l10n.addProviderModelListFailed,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 12.5,
                            color: dialogContext.ap.muted,
                          ),
                        ),
                      )
                    else
                      Flexible(
                        child: SingleChildScrollView(
                          child: Column(
                            children: [
                              for (var i = 0; i < models.length; i++)
                                AddProviderRow(
                                  key: Key('add_provider_model_option_${models[i]}'),
                                  title: models[i],
                                  divider: i > 0,
                                  onTap: () => Navigator.of(dialogContext).pop(models[i]),
                                ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
    if (selected != null && selected.isNotEmpty) {
      widget.cubit.selectModel(selected);
      if (mounted) setState(() {});
    }
  }

  Future<void> _useManualModel() async {
    final l10n = AppLocalizations.of(context)!;
    if (!mounted) return;
    final name = _manualController.text.trim();
    if (name.isEmpty) {
      setState(() => _manualError = l10n.addProviderModelNameRequired);
      return;
    }
    setState(() {
      _manualError = null;
      _useError = null;
    });
    widget.cubit.selectModel(name);
    final saved = await widget.cubit.confirmModel();
    if (!mounted) return;
    if (saved) {
      widget.onManualModelSaved();
    } else {
      setState(() => _useError = l10n.addProviderSaveFailed);
    }
  }

  Future<void> _useChat() async {
    if (mounted) setState(() => _useError = null);
    final ok = await widget.onUseChat();
    if (!mounted) return;
    if (!ok) {
      setState(() => _useError = AppLocalizations.of(context)!.addProviderSaveFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return BlocBuilder<ProviderSetupCubit, ProviderSetupState>(
      builder: (context, state) {
        final saving = state.operation == ProviderSetupOperation.savingModel;
        if (widget.modelFailed) {
          return _buildModelFailure(context, l10n, state, saving);
        }
        final selectedModel = state.selectedModel?.trim().isNotEmpty == true
            ? state.selectedModel!.trim()
            : (widget.instance.defaultModel ?? '');
        final chatTask = widget.tasks.where((task) => task.ability == 'chat').firstOrNull;
        final transcriptionTask = widget.tasks.where((task) => task.ability == 'transcription').firstOrNull;
        final rows = <Widget>[];
        final abilities = _executableAbilities();
        if (_declaresChat) {
          for (var i = 0; i < abilities.length; i++) {
            final ability = abilities[i];
            final inUse = widget.chatInUse && ability == 'chat';
            rows.add(
              AddProviderRow(
                key: const Key('add_provider_done_chat_row'),
                title: l10n.modelsTaskChat,
                subtitle: inUse
                    ? l10n.addProviderInUse
                    : l10n.addProviderNow(
                        _currentValueFor(l10n, chatTask),
                      ),
                divider: i > 0,
                trailing: inUse
                    ? null
                    : _useButton(
                        'add_provider_use_chat',
                        saving ? null : () => unawaited(_useChat()),
                      ),
              ),
            );
          }
        }
        // Task 1277 (card 801 contract, sheet itself is not here): beside
        // the chat row — or alone for a transcription-only provider — one
        // row naming the source in use, with a Use button that sends
        // selectTranscriptionSource. An Agent without the capability
        // (_showTranscription false) shows no such row.
        if (_showTranscription) {
          rows.add(_transcriptionRow(l10n, transcriptionTask, saving: saving, divider: rows.isNotEmpty));
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_declaresChat) ...[
              AddProviderGroupLabel(l10n.addProviderChatModelAt(_providerLabel)),
              AddProviderCard(
                children: [
                  AddProviderRow(
                    key: const Key('add_provider_done_model_row'),
                    title: selectedModel,
                    trailing: const AddProviderChevron(),
                    onTap: saving ? null : () => unawaited(_pickModel()),
                  ),
                ],
              ),
            ],
            if (rows.isNotEmpty) ...[
              AddProviderGroupLabel(l10n.addProviderUseNowQuestion),
              AddProviderCard(children: rows),
            ],
            // 1282 review: with no chat model chosen yet, Done itself takes
            // the shown model for chat, so the "nothing changes unless you
            // press" sentence would be false there and is not shown.
            if (!_declaresChat || (chatTask != null && chatTask.state == 'chosen'))
              AddProviderNote(
                _showTranscription ? l10n.addProviderDoneNoteTranscription(_providerLabel) : l10n.addProviderDoneNote,
                top: 8,
              ),
            if (_useError != null || state.error != null)
              AddProviderMessageRow(
                icon: Icons.error_outline,
                text: _useError ?? l10n.addProviderSaveFailed,
                color: context.ap.error,
                top: 12,
              ),
            const SizedBox(height: 16),
            AddProviderPrimaryButton(
              buttonKey: const Key('add_provider_done_button'),
              label: l10n.addProviderDone,
              onPressed: saving ? null : () => unawaited(widget.onDone()),
            ),
          ],
        );
      },
    );
  }

  // Review 1281 points 2+6: the one transcription row, shared by the
  // normal last step and the failure screen beside the chat retry.
  Widget _transcriptionRow(
    AppLocalizations l10n,
    ProviderPageTaskDto? transcriptionTask, {
    required bool saving,
    bool divider = false,
  }) {
    return AddProviderRow(
      key: const Key('add_provider_done_transcription_row'),
      title: l10n.modelsTaskTranscription,
      subtitle: widget.transcriptionInUse
          ? l10n.addProviderInUse
          : l10n.addProviderNow(_currentValueFor(l10n, transcriptionTask)),
      divider: divider,
      trailing: widget.transcriptionInUse
          ? null
          : _useButton(
              'add_provider_use_transcription',
              saving ? null : () => unawaited(_useTranscription()),
            ),
    );
  }

  Widget _buildModelFailure(
    BuildContext context,
    AppLocalizations l10n,
    ProviderSetupState state,
    bool saving,
  ) {
    final busy = saving || widget.loadingModels;
    final recorded = state.verificationFailure;
    final transcriptionTask = widget.tasks.where((task) => task.ability == 'transcription').firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AddProviderMessageRow(
          icon: Icons.warning_amber_rounded,
          // Review 1281 point 2: a transcription-only failure speaks its
          // recorded cause in the shared discovery words (network vs
          // server error); chat keeps the model-list sentence.
          text: !_declaresChat && recorded != null
              ? ProviderDiscoveryNotice.messageForFailure(l10n, recorded)
              : l10n.addProviderModelListFailed,
          color: context.ap.warning,
          top: 8,
        ),
        if (widget.loadingModels)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
            child: LinearProgressIndicator(
              key: const Key('add_provider_model_reload_progress'),
              minHeight: 3,
              color: context.ap.primary,
              backgroundColor: context.ap.field,
            ),
          ),
        if (_declaresChat)
          AddProviderLabeledField(
            label: l10n.addProviderModelManualLabel,
            error: _manualError,
            child: AddProviderInput(
              fieldKey: const Key('add_provider_manual_model_field'),
              controller: _manualController,
              dirLtr: true,
              enabled: !busy,
              error: _manualError != null,
              onChanged: (_) {
                if (_manualError != null) setState(() => _manualError = null);
              },
            ),
          ),
        AddProviderLinkRow(
          keyName: 'add_provider_reload_models',
          icon: Icons.refresh,
          text: l10n.addProviderReloadModels,
          onTap: busy ? null : () => unawaited(widget.onReloadModels()),
        ),
        if (_useError != null || state.error != null)
          AddProviderMessageRow(
            icon: Icons.error_outline,
            text: _useError ?? l10n.addProviderSaveFailed,
            color: context.ap.error,
            top: 12,
          ),
        if (_declaresChat) ...[
          const SizedBox(height: 16),
          AddProviderPrimaryButton(
            buttonKey: const Key('add_provider_use_manual_model'),
            label: l10n.addProviderUseThisModel,
            onPressed: busy ? null : () => unawaited(_useManualModel()),
          ),
        ],
        // Review 1281 point 6: the voice action stays available beside the
        // chat retry/manual controls; neither Use touches the other's
        // assignment.
        if (_showTranscription) ...[
          AddProviderGroupLabel(l10n.addProviderUseNowQuestion),
          AddProviderCard(
            children: [
              _transcriptionRow(l10n, transcriptionTask, saving: saving || !_declaresChat),
            ],
          ),
        ],
      ],
    );
  }
}
