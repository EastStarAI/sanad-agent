import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_readiness_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_state.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_connect_view.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_done_view.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_pick_view.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_widgets.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/device_code_auth_view.dart'
    show VerificationPageLauncher;
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';
import 'package:sanad_client/shared/widgets/picker/picker_window.dart';

/// Plan 746c: the three-step Add provider surface. Phone shows it as a bottom
/// sheet and desktop as a small centered window; both host this one flow.
class AddProviderFlow extends StatefulWidget {
  const AddProviderFlow({
    super.key,
    required this.cubit,
    required this.deviceName,
    required this.tasks,
    this.autoLoad = true,
    this.showGrab = false,
    this.verificationLauncher,
    this.onCompleted,
    this.onClose,
    this.initialTemplateId,
    this.hidePickHeader = false,
    this.hidePickClose = false,
    this.onHeaderClose,
    this.onPickStepChanged,
    this.supportsDictationSourceSelection = false,
    this.onUseTranscriptionSource,
    this.initialAbility,
  });

  final ProviderSetupCubit cubit;
  final String deviceName;
  final List<ProviderPageTaskDto> tasks;
  final bool autoLoad;
  final bool showGrab;
  final VerificationPageLauncher? verificationLauncher;
  final VoidCallback? onCompleted;
  final VoidCallback? onClose;

  /// Template to open the flow on once the catalog loads (for example Groq
  /// from the transcription sheet's Add key row); null opens the picker.
  final String? initialTemplateId;

  /// 1282 review: a host that renders its own header on the pick step (the
  /// phone gate) hides this flow's pick header entirely; later steps keep
  /// the step header.
  final bool hidePickHeader;

  /// 1282 review: hide the pick step's close button (desktop first start:
  /// closing there would lead nowhere).
  final bool hidePickClose;

  /// Replaces the header close on every shown header. The flow first
  /// waits for any pending commit to settle, then calls this with whether
  /// the attempt committed (the gate routes committed chat through
  /// readiness and everything else through its skip).
  final Future<void> Function(bool committed)? onHeaderClose;

  /// Reports pick-step transitions so a host can swap its own header.
  final ValueChanged<bool>? onPickStepChanged;

  /// Task 1277: whether the answering Agent accepts
  /// `selectTranscriptionSource`; without it the last step shows no
  /// transcription row.
  final bool supportsDictationSourceSelection;

  /// Sends `selectTranscriptionSource` for one connection (task 1277).
  final Future<bool> Function(String providerInstanceId, String mode)? onUseTranscriptionSource;

  /// Ability filter the pick step opens on (an existing filter id).
  final String? initialAbility;

  @override
  State<AddProviderFlow> createState() => _AddProviderFlowState();
}

class _AddProviderFlowState extends State<AddProviderFlow> {
  ProviderTemplateDto? _template;
  bool _modelFailureSeen = false;
  bool _manualModelSaved = false;
  bool _usedChat = false;
  bool _usedTranscription = false;
  bool _completed = false;
  bool _closing = false;
  bool _initialTemplatePicked = false;
  bool _deleteFailed = false;
  bool _doneFailed = false;
  bool _guardScheduled = false;
  bool _initialFrameScheduled = false;
  bool _pulledDown = false;
  bool _leaving = false;
  ModalRoute<dynamic>? _dismissRoute;
  LocalHistoryEntry? _dismissGuard;
  Future<void>? _commitInFlight;

  @override
  void initState() {
    super.initState();
    widget.onPickStepChanged?.call(true);
    if (widget.autoLoad &&
        widget.cubit.state.templates.isEmpty &&
        widget.cubit.state.status != ProviderSetupStatus.loading) {
      unawaited(widget.cubit.load(forcePicker: true));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _dismissRoute = ModalRoute.of(context);
    if (!_initialFrameScheduled) {
      _initialFrameScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        // The remembered snapshot is emitted from load() in initState before
        // the BlocConsumer listens, so apply the initial template once to the
        // state already present after the first frame too.
        _applyInitialTemplate(widget.cubit.state);
        _syncDismissGuard();
      });
    }
  }

  @override
  void dispose() {
    final guard = _dismissGuard;
    _dismissGuard = null;
    if (guard != null) guard.remove();
    super.dispose();
  }

  bool get _hasDismissProtection =>
      !_leaving &&
      (_template != null ||
          _deleteFailed ||
          _commitInFlight != null ||
          widget.cubit.state.provisionalInstanceId != null);

  void _syncDismissGuard() {
    if (!mounted) return;
    if (_hasDismissProtection) {
      _armDismissGuard();
    } else {
      _disarmDismissGuard();
    }
  }

  void _scheduleGuardSync() {
    if (_guardScheduled) return;
    _guardScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _guardScheduled = false;
      if (mounted) _syncDismissGuard();
    });
  }

  void _disarmDismissGuard() {
    final guard = _dismissGuard;
    _dismissGuard = null;
    if (guard != null) guard.remove();
  }

  void _bringSheetBack() {
    _pulledDown = false;
    // ignore: invalid_use_of_protected_member
    final controller = _dismissRoute?.controller;
    if (controller == null) return;
    if (controller.value < 1.0) controller.forward();
  }

  /// One local history entry stands between the route and every dismissal way
  /// (pull-down, barrier tap, system back) so all of them run `_close` instead
  /// of popping the sheet directly; a drag closes through `Navigator.pop`,
  /// which bypasses `PopScope`, so the route itself refuses the pop into here.
  /// It is armed only while there is an attempt or commit to protect.
  void _armDismissGuard() {
    if (!mounted || _dismissGuard != null || !_hasDismissProtection) return;
    final route = _dismissRoute ??= ModalRoute.of(context);
    if (route == null) return;
    late final LocalHistoryEntry entry;
    entry = LocalHistoryEntry(
      impliesAppBarDismissal: false,
      onRemove: () {
        if (!identical(_dismissGuard, entry)) return;
        _dismissGuard = null;
        _pulledDown = true;
        // A sheet drag has already flung its route animation down before it
        // asks to pop. Bring it back only when the close path must keep the
        // sheet open (a commit is running, or cleanup later fails); a
        // successful close lets the drag finish going down without a bounce.
        if (_commitInFlight != null) _bringSheetBack();
        // Keep the route guarded for every repeated dismissal while the
        // attempt or commit is still there; a later _close() call returning
        // early must not leave the sheet with no guard left.
        _armDismissGuard();
        unawaited(_close());
      },
    );
    _dismissGuard = entry;
    route.addLocalHistoryEntry(entry);
  }

  void _releaseGuardAndLeave() {
    _leaving = true;
    _pulledDown = false;
    _disarmDismissGuard();
    WidgetsBinding.instance.addPostFrameCallback((_) => _leave());
  }

  void _applyInitialTemplate(ProviderSetupState state) {
    final initialId = widget.initialTemplateId;
    if (_initialTemplatePicked || initialId == null || _template != null) {
      return;
    }
    for (final template in state.templates) {
      if (template.name == initialId) {
        _initialTemplatePicked = true;
        _pickTemplate(template);
        break;
      }
    }
  }

  void _onStateChanged(BuildContext context, ProviderSetupState next) {
    _applyInitialTemplate(next);
    if (next.provisionalDeleteFailed && !_deleteFailed && mounted) {
      setState(() => _deleteFailed = true);
    }
    _scheduleGuardSync();
    if (next.status != ProviderSetupStatus.modelSelection) return;
    if (next.modelDiscoveryStatus == ModelDiscoveryStatus.failed ||
        next.modelDiscoveryStatus == ModelDiscoveryStatus.manual) {
      if (!_modelFailureSeen) {
        setState(() => _modelFailureSeen = true);
      }
    } else if (next.modelDiscoveryStatus == ModelDiscoveryStatus.loaded) {
      if (_modelFailureSeen || _manualModelSaved) {
        setState(() {
          _modelFailureSeen = false;
          _manualModelSaved = false;
        });
      }
    }
  }

  void _pickTemplate(ProviderTemplateDto template) {
    if (_closing) return;
    setState(() {
      _template = template;
      _modelFailureSeen = false;
      _manualModelSaved = false;
      _usedChat = false;
      _usedTranscription = false;
      _doneFailed = false;
    });
    widget.onPickStepChanged?.call(false);
    _scheduleGuardSync();
    final cubit = widget.cubit;
    cubit.clearVerificationError();
    cubit.selectTemplate(template);
    final kind = addProviderConnectKindOf(template);
    if (kind == AddProviderConnectKind.deviceCode || kind == AddProviderConnectKind.loopback) {
      final suggested = addProviderSuggestedName(
        template,
        cubit.state.instances,
      );
      unawaited(
        startAddProviderOAuth(
          cubit: cubit,
          template: template,
          displayName: suggested,
        ),
      );
    }
  }

  Future<void> _backToPick() async {
    if (_closing || widget.cubit.state.status == ProviderSetupStatus.modelSelection) {
      return;
    }
    _closing = true;
    // Ends the attempt synchronously inside the cubit, so every late answer
    // (create, key test, sign-in start/poll, model list) becomes inert.
    final ok = await widget.cubit.cleanupProvisional();
    _closing = false;
    if (!mounted) return;
    if (!ok) {
      setState(() => _deleteFailed = true);
      return;
    }
    setState(() {
      _template = null;
      _modelFailureSeen = false;
      _manualModelSaved = false;
      _usedChat = false;
      _usedTranscription = false;
      _deleteFailed = false;
      _doneFailed = false;
    });
    widget.onPickStepChanged?.call(true);
    _syncDismissGuard();
  }

  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    _syncDismissGuard();
    // A running commit (Use or Done) settles first; success keeps the
    // provider, its key and the assignment.
    final commit = _commitInFlight;
    if (commit != null) {
      if (_pulledDown) _bringSheetBack();
      await commit;
    }
    if (!mounted) return;
    if (_completed || _usedChat || _usedTranscription) {
      _releaseGuardAndLeave();
      return;
    }
    final ok = await widget.cubit.cleanupProvisional();
    if (!mounted) return;
    if (!ok) {
      _closing = false;
      if (_pulledDown) _bringSheetBack();
      setState(() => _deleteFailed = true);
      _syncDismissGuard();
      return;
    }
    _releaseGuardAndLeave();
  }

  Future<void> _headerClose() async {
    final handler = widget.onHeaderClose;
    if (handler == null) {
      await _close();
      return;
    }
    if (_closing) return;
    _closing = true;
    final commit = _commitInFlight;
    if (commit != null) await commit;
    _closing = false;
    if (!mounted) return;
    await handler(_completed || _usedChat || _usedTranscription);
  }

  void _leave() {
    if (!mounted) return;
    final onClose = widget.onClose;
    if (onClose != null) {
      onClose();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  bool _chatInUse(ProviderSetupState state) {
    if (_usedChat) return true;
    final instance = state.selectedInstance;
    if (instance == null) return false;
    final chat = widget.tasks.where((task) => task.ability == 'chat').firstOrNull;
    return chat != null && chat.providerInstanceId == instance.id;
  }

  Future<bool> _useChat() async {
    if (_closing || _commitInFlight != null) return false;
    final running = _useChatNow();
    _commitInFlight = running;
    try {
      return await running;
    } finally {
      if (identical(_commitInFlight, running)) _commitInFlight = null;
    }
  }

  Future<bool> _useChatNow() async {
    final cubit = widget.cubit;
    final state = cubit.state;
    if (state.operation == ProviderSetupOperation.savingModel) return false;
    final instance = state.selectedInstance;
    if (instance == null) return false;
    final selected = state.selectedModel?.trim();
    if (selected != null && selected.isNotEmpty && instance.defaultModel?.trim() != selected) {
      final saved = await cubit.confirmModel();
      if (!saved) return false;
    }
    final ok = await cubit.assignChatDefault(instance.id);
    if (ok && mounted) {
      setState(() {
        _usedChat = true;
        _completed = true;
      });
    }
    return ok;
  }

  Future<void> _finish() async {
    if (_closing || _commitInFlight != null) return;
    final running = _finishNow();
    _commitInFlight = running;
    try {
      await running;
    } finally {
      if (identical(_commitInFlight, running)) _commitInFlight = null;
    }
  }

  bool _declaresChat(ProviderTemplateDto template) =>
      template.abilities.isEmpty || template.abilities.any((a) => a.ability == 'chat');

  bool _transcriptionInUse(ProviderSetupState state) {
    if (_usedTranscription) return true;
    final instance = state.selectedInstance;
    if (instance == null) return false;
    final task = widget.tasks.where((task) => task.ability == 'transcription').firstOrNull;
    return task != null && task.providerInstanceId == instance.id;
  }

  // Review 1281 point 4: transcription Use rides the same close/commit
  // lifecycle as chat Use — one send in flight, and _close waits for it
  // before any cleanup can delete the connection being selected.
  Future<bool> _useTranscription(String providerInstanceId, String mode) async {
    if (_closing || _commitInFlight != null) return false;
    final running = _useTranscriptionNow(providerInstanceId, mode);
    _commitInFlight = running;
    try {
      return await running;
    } finally {
      if (identical(_commitInFlight, running)) _commitInFlight = null;
    }
  }

  Future<bool> _useTranscriptionNow(String providerInstanceId, String mode) async {
    final send = widget.onUseTranscriptionSource;
    if (send == null || _closing) return false;
    final ok = await send(providerInstanceId, mode);
    if (ok && mounted) {
      setState(() {
        _usedTranscription = true;
        _completed = true;
      });
    }
    return ok;
  }

  Future<void> _finishNow() async {
    final cubit = widget.cubit;
    final state = cubit.state;
    if (state.operation == ProviderSetupOperation.savingModel) return;
    final instance = state.selectedInstance;
    if (instance == null) return;
    // Task 1277: a transcription-only provider has no chat model to save
    // and Done changes nothing — never a chat default assignment.
    final finishTemplate = _template ?? widget.cubit.state.selectedTemplate;
    if (finishTemplate != null && !_declaresChat(finishTemplate)) {
      if (!mounted) return;
      setState(() => _completed = true);
      widget.onCompleted?.call();
      _releaseGuardAndLeave();
      return;
    }
    final selected = state.selectedModel?.trim();
    if (selected != null && selected.isNotEmpty && instance.defaultModel?.trim() != selected) {
      final saved = await cubit.confirmModel();
      if (!saved) return;
    }
    if (!_usedChat) {
      // 1282 review: with no chat model chosen yet, Done takes the shown
      // model for chat through the same call as Use — one assign send, and
      // a failure stays on this step with the error visible for a retry.
      // When a chat model is already chosen, Done keeps the approved
      // behavior: it assigns only when this device has no chat default.
      final chatTask = widget.tasks.where((task) => task.ability == 'chat').firstOrNull;
      final chatNotChosen = chatTask == null || chatTask.state != 'chosen';
      if (chatNotChosen) {
        final ok = await _useChatNow();
        if (!ok) {
          if (mounted) setState(() => _doneFailed = true);
          return;
        }
        if (mounted) setState(() => _doneFailed = false);
      } else {
        final assigned = await cubit.assignChatDefaultIfSlotEmpty(instance.id);
        if (assigned == null) return;
      }
    }
    if (!mounted) return;
    setState(() => _completed = true);
    widget.onCompleted?.call();
    _releaseGuardAndLeave();
  }

  Future<void> _reloadModels() async {
    if (widget.cubit.state.modelDiscoveryStatus == ModelDiscoveryStatus.loading) {
      return;
    }
    setState(() {
      _modelFailureSeen = true;
      _manualModelSaved = false;
    });
    await widget.cubit.refreshModels();
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider<ProviderSetupCubit>.value(
      value: widget.cubit,
      child: BlocConsumer<ProviderSetupCubit, ProviderSetupState>(
          listener: _onStateChanged,
          builder: (context, state) {
            final l10n = AppLocalizations.of(context)!;
            final template = _template;
            final inModelStep = template != null && state.status == ProviderSetupStatus.modelSelection;
            final headerTitle = template == null
                ? l10n.modelsAddProvider
                : inModelStep
                ? l10n.addProviderConnectedTitle(
                    state.selectedInstance?.displayName ?? addProviderTemplateName(template),
                  )
                : template.name == 'custom'
                ? l10n.addProviderOtherAddressTitle
                : l10n.providerSetupAddTitle(addProviderTemplateName(template));
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.showGrab)
                  Center(
                    child: Container(
                      width: 38,
                      height: 4,
                      margin: const EdgeInsets.only(top: 2, bottom: 10),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.outlineVariant,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                if (!(template == null && widget.hidePickHeader)) ...[
                  AddProviderHeader(
                    title: headerTitle,
                    success: inModelStep,
                    onBack: template == null || inModelStep ? null : _backToPick,
                    onClose: () => unawaited(_headerClose()),
                    showClose: !(template == null && widget.hidePickClose),
                  ),
                  const SizedBox(height: 10),
                ],
                if (_deleteFailed) ...[
                  AddProviderMessageRow(
                    key: const Key('add_provider_delete_failed'),
                    icon: Icons.error_outline,
                    text: l10n.addProviderDeleteFailed,
                    color: context.ap.error,
                    top: 0,
                  ),
                  const SizedBox(height: 8),
                ],
                if (_doneFailed) ...[
                  AddProviderMessageRow(
                    key: const Key('add_provider_done_failed'),
                    icon: Icons.error_outline,
                    text: l10n.addProviderSaveFailed,
                    color: context.ap.error,
                    top: 0,
                  ),
                  const SizedBox(height: 8),
                ],
                Flexible(
                  child: SingleChildScrollView(
                    child: _buildBody(context, l10n, state, template),
                  ),
                ),
              ],
            );
          },
        ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    AppLocalizations l10n,
    ProviderSetupState state,
    ProviderTemplateDto? template,
  ) {
    if (template == null) {
      if (state.templates.isEmpty && state.status == ProviderSetupStatus.loading) {
        return const Padding(
          key: Key('add_provider_loading'),
          padding: EdgeInsets.symmetric(vertical: 48),
          child: Center(child: CircularProgressIndicator()),
        );
      }
      if (state.templates.isEmpty && state.status == ProviderSetupStatus.error) {
        return Padding(
          key: const Key('add_provider_load_error'),
          padding: const EdgeInsets.symmetric(vertical: 32),
          child: Column(
            children: [
              Text(
                l10n.providerSetupSomethingWentWrong,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: context.ap.text,
                ),
              ),
              const SizedBox(height: 12),
              AddProviderPrimaryButton(
                buttonKey: const Key('add_provider_retry'),
                label: l10n.retry,
                onPressed: () => unawaited(widget.cubit.load(forcePicker: true)),
              ),
            ],
          ),
        );
      }
      return AddProviderPickView(
        templates: state.templates,
        instances: state.instances,
        onSelect: _pickTemplate,
        initialAbility: widget.initialAbility,
      );
    }
    if (state.status != ProviderSetupStatus.modelSelection) {
      return AddProviderConnectView(
        key: ValueKey('add_provider_connect_${template.name}'),
        cubit: widget.cubit,
        template: template,
        instances: state.instances,
        deviceName: widget.deviceName,
        verificationLauncher: widget.verificationLauncher,
      );
    }
    final instance = state.selectedInstance;
    if (instance == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 48),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final discovery = state.modelDiscoveryStatus;
    if (discovery == ModelDiscoveryStatus.loading && !_modelFailureSeen) {
      return Padding(
        key: const Key('add_provider_model_loading'),
        padding: const EdgeInsets.symmetric(vertical: 44),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 14),
            Text(
              l10n.providerSetupLoadingModels,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontSize: 12.5,
                color: context.glassMuted,
              ),
            ),
          ],
        ),
      );
    }
    // Review 1281 points 2+6: the failure screen also serves a
    // transcription-only template whose key check recorded a
    // non-definitive cause (its discovery status is failed then).
    final modelFailed = !_manualModelSaved && (_modelFailureSeen || discovery == ModelDiscoveryStatus.failed);
    return AddProviderDoneView(
      cubit: widget.cubit,
      template: template,
      instance: instance,
      tasks: widget.tasks,
      chatInUse: _chatInUse(state),
      supportsDictationSourceSelection: widget.supportsDictationSourceSelection,
      transcriptionInUse: _transcriptionInUse(state),
      onUseTranscription: widget.onUseTranscriptionSource == null ? null : _useTranscription,
      modelFailed: modelFailed,
      loadingModels: modelFailed && discovery == ModelDiscoveryStatus.loading,
      onUseChat: _useChat,
      onDone: _finish,
      onManualModelSaved: () {
        if (mounted) setState(() => _manualModelSaved = true);
      },
      onReloadModels: _reloadModels,
    );
  }
}

/// Task 1282 first-start completion, three answers (1283 review): ready,
/// authoritatively not ready, or no answer at all. Only the middle one may
/// restart the steps; no answer keeps the finished step so a brief
/// disconnect after saving can never strand a new user on the picker.
enum FirstStartChatOutcome { ready, notReady, noAnswer }

class FirstStartChatVerdict {
  const FirstStartChatVerdict(this.outcome, [this.readiness]);
  const FirstStartChatVerdict.ready(this.readiness) : outcome = FirstStartChatOutcome.ready;
  const FirstStartChatVerdict.notReady() : outcome = FirstStartChatOutcome.notReady, readiness = null;
  const FirstStartChatVerdict.noAnswer() : outcome = FirstStartChatOutcome.noAnswer, readiness = null;

  final FirstStartChatOutcome outcome;

  /// The authoritative readiness answer; present only when ready.
  final ProviderReadinessDto? readiness;
}

/// The authoritative readiness answer plus, when the Agent declares
/// abilities, a ready chat connection. An older Agent declares none and
/// its `runtime_ready` verdict stands, so first start can never dead-end
/// on an Agent that predates abilities; a transcription-only connection
/// never satisfies it. A failed instance list falls back to that same
/// verdict rather than trapping the user. A failed readiness request is
/// `noAnswer`, never conflated with an authoritative not-ready.
Future<FirstStartChatVerdict> firstStartChatReadiness(
  ProviderSetupClient client, {
  DeviceConfig? agent,
}) async {
  final ProviderReadinessDto readiness;
  try {
    readiness = await client.runtimeCheck(agent: agent);
  } catch (_) {
    return const FirstStartChatVerdict.noAnswer();
  }
  if (!readiness.runtimeReady) return const FirstStartChatVerdict.notReady();
  final List<ProviderInstanceDto> instances;
  try {
    instances = await client.listInstances(agent: agent);
  } catch (_) {
    return FirstStartChatVerdict.ready(readiness);
  }
  if (!instances.any((instance) => instance.supportsAbilities)) {
    return FirstStartChatVerdict.ready(readiness);
  }
  final chatReady = instances.any(
    (instance) => instance.status == 'ready' && instance.chatEnabled,
  );
  return chatReady ? FirstStartChatVerdict.ready(readiness) : const FirstStartChatVerdict.notReady();
}

/// The single owner of first-start completion for both hosts (desktop
/// onboarding, phone gate): one verification in flight at a time, and a
/// finished step that got no answer stays pending until the reconnect or
/// the step's own Done button asks again — never a second connection.
class FirstStartCompletionOwner {
  FirstStartCompletionOwner({required this.client, this.agent});

  final ProviderSetupClient client;
  final DeviceConfig? agent;
  bool _verifying = false;
  bool _awaitingAnswer = false;

  bool get hasUnansweredStep => _awaitingAnswer;

  Future<FirstStartChatVerdict> verify() async {
    if (_verifying) {
      _awaitingAnswer = true;
      return const FirstStartChatVerdict.noAnswer();
    }
    _verifying = true;
    try {
      final verdict = await firstStartChatReadiness(client, agent: agent);
      _awaitingAnswer = verdict.outcome == FirstStartChatOutcome.noAnswer;
      return verdict;
    } finally {
      _verifying = false;
    }
  }

  /// After a reconnect: re-ask only when a finished step is still waiting
  /// for an answer; otherwise there is nothing to do.
  Future<FirstStartChatVerdict?> retryIfAwaitingAnswer() async {
    if (!_awaitingAnswer || _verifying) return null;
    return verify();
  }
}

/// Opens the three-step Add provider surface: a phone bottom sheet or a small
/// centered desktop window, chosen from the available width at call time.
Future<void> showAddProviderSheet({
  required BuildContext context,
  required ProviderSetupCubit cubit,
  required String deviceName,
  required List<ProviderPageTaskDto> tasks,
  VerificationPageLauncher? verificationLauncher,
  VoidCallback? onCompleted,
  String? initialTemplateId,
  String? initialAbility,
  bool supportsDictationSourceSelection = false,
  Future<bool> Function(String providerInstanceId, String mode)? onUseTranscriptionSource,
}) async {
  final screenWidth = MediaQuery.sizeOf(context).width;
  final isPhone = screenWidth < 600;
  if (isPhone) {
    await showPickerWindow<void>(
      context,
      builder: (sheetContext, isSheet) => PickerWindow(
        key: const Key('add_provider_sheet'),
        isSheet: isSheet,
        fitContent: true,
        content: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
          child: AddProviderFlow(
            cubit: cubit,
            deviceName: deviceName,
            tasks: tasks,
            verificationLauncher: verificationLauncher,
            onCompleted: onCompleted,
            initialTemplateId: initialTemplateId,
            initialAbility: initialAbility,
            supportsDictationSourceSelection: supportsDictationSourceSelection,
            onUseTranscriptionSource: onUseTranscriptionSource,
          ),
        ),
      ),
    );
    return;
  }
  await showDialog<void>(
    context: context,
    barrierColor: AppGlass.barrier,
    barrierDismissible: true,
    builder: (dialogContext) {
      return Dialog(
        key: const Key('add_provider_dialog'),
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.all(24),
        child: Builder(
          builder: (context) {
            final maxHeight = (MediaQuery.sizeOf(context).height - 64).clamp(
              280.0,
              840.0,
            );
            return GlassDialogSurface(
              borderRadius: BorderRadius.circular(16),
              child: Container(
                key: const Key('add_provider_dialog_panel'),
                width: 480,
                constraints: BoxConstraints(maxHeight: maxHeight),
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: AddProviderFlow(
                    cubit: cubit,
                    deviceName: deviceName,
                    tasks: tasks,
                    verificationLauncher: verificationLauncher,
                    onCompleted: onCompleted,
                    initialTemplateId: initialTemplateId,
                    initialAbility: initialAbility,
                    supportsDictationSourceSelection: supportsDictationSourceSelection,
                    onUseTranscriptionSource: onUseTranscriptionSource,
                  ),
                ),
              ),
            );
          },
        ),
      );
    },
  );
}
