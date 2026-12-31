import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_test_result_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_state.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';
import 'package:sanad_client/features/provider_setup/data/models/auth_session_dto.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_done_view.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_widgets.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/device_code_auth_view.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/loopback_auth_view.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/provider_discovery_notice.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/provider_instance_test_notice.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/provider_usage_panel.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import 'provider_manage_dialogs.dart';
import 'provider_manage_keys.dart';
import 'provider_manage_widgets.dart';

export 'provider_manage_keys.dart';

/// Opens one provider's manage page: connection, usage, settings, test and
/// delete. Every change saves at once through the existing provider clients.
class ProviderManagePage extends StatefulWidget {
  const ProviderManagePage({
    super.key,
    required this.device,
    required this.providerId,
    this.initialName,
    this.setupClient,
    this.usageCubit,
  });

  final DeviceConfig device;
  final String providerId;
  final String? initialName;
  final ProviderSetupClient? setupClient;
  final ProviderUsageCubit? usageCubit;

  @override
  State<ProviderManagePage> createState() => _ProviderManagePageState();
}

class _ProviderManagePageState extends State<ProviderManagePage> {
  late final ProviderSetupClient _client;
  late final ProviderUsageCubit _usageCubit;
  late final bool _ownsUsageCubit;
  ProviderInstanceDto? _instance;
  List<ProviderInstanceDto> _instances = const [];
  List<ProviderTemplateDto> _templates = const [];
  bool _loading = true;
  bool _loadFailed = false;
  bool _savingChat = false;
  bool _savingFailover = false;
  bool _savingAddress = false;
  bool _savingModel = false;
  bool _testing = false;
  bool _chatUnassigned = false;
  String? _actionError;
  String? _testError;
  ProviderInstanceTestResultDto? _testResult;

  @override
  void initState() {
    super.initState();
    _client = widget.setupClient ?? getIt<ProviderSetupClient>();
    final supplied = widget.usageCubit;
    if (supplied != null) {
      _usageCubit = supplied;
      _ownsUsageCubit = false;
    } else if (getIt.isRegistered<ProviderUsageCubit>()) {
      _usageCubit = getIt<ProviderUsageCubit>();
      _ownsUsageCubit = false;
    } else {
      _usageCubit = ProviderUsageCubit(
        client: _client,
        localDeviceId: widget.device.id,
      );
      _ownsUsageCubit = true;
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    if (_ownsUsageCubit) unawaited(_usageCubit.close());
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadFailed = false;
      _actionError = null;
    });
    try {
      final instances = await _client.listInstances(agent: widget.device);
      List<ProviderTemplateDto> templates = const [];
      try {
        templates = await _client.listTemplates(agent: widget.device);
      } catch (_) {
        templates = const [];
      }
      final match = instances.where((candidate) => candidate.id == widget.providerId).firstOrNull;
      if (!mounted) return;
      setState(() {
        _loading = false;
        _instances = instances;
        _templates = templates;
        _instance = match;
        _loadFailed = match == null;
      });
      if (match != null) {
        unawaited(
          _usageCubit.ensureInstanceUsage(
            agent: widget.device,
            instanceId: widget.providerId,
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _loadFailed = true;
        });
      }
    }
  }

  Future<void> _refreshInstance({ProviderInstanceDto? fallback}) async {
    try {
      final instances = await _client.listInstances(agent: widget.device);
      final match = instances.where((candidate) => candidate.id == widget.providerId).firstOrNull;
      if (!mounted) return;
      setState(() {
        _instances = instances;
        if (match != null) _instance = match;
      });
    } catch (_) {
      if (fallback != null && mounted) {
        setState(() => _instance = fallback);
      }
    }
  }

  String _saveErrorText(Object error) {
    final l10n = AppLocalizations.of(context)!;
    var raw = error.toString().trim();
    const prefix = 'Bad state: ';
    if (raw.startsWith(prefix)) raw = raw.substring(prefix.length).trim();
    if (raw.isEmpty) return l10n.providerManageSaveFailed;
    return l10n.providerManageSaveFailedCause(raw);
  }

  ProviderInstanceDto _copyInstance(
    ProviderInstanceDto instance, {
    Map<String, dynamic>? overrides,
  }) {
    return ProviderInstanceDto.fromJson({
      ...instance.toJson(),
      ...?overrides,
    });
  }

  ProviderInstanceDto _withCredential(
    ProviderInstanceDto updated,
    ProviderInstanceDto previous, {
    bool keyRemoved = false,
  }) {
    if (keyRemoved) {
      final credential = previous.credential == null
          ? null
          : <String, dynamic>{
              ...previous.credential!.toJson(),
              'configured': false,
              'status': 'missing',
            };
      credential?.remove('masked_key_hint');
      return ProviderInstanceDto.fromJson({
        ...updated.toJson(),
        if (credential != null) 'credential': credential,
      });
    }
    return ProviderInstanceDto.fromJson({
      ...updated.toJson(),
      if (previous.credential != null) 'credential': previous.credential!.toJson(),
    });
  }

  Future<void> _rename() async {
    final instance = _instance;
    if (instance == null) return;
    final name = await showProviderRenameDialog(
      context,
      initialName: instance.displayName,
    );
    if (name == null || !mounted || name == instance.displayName) return;
    try {
      final updated = await _client.renameInstance(
        providerInstanceId: instance.id,
        displayName: name,
        agent: widget.device,
      );
      if (!mounted) return;
      setState(() {
        _instance = _withCredential(updated, instance);
        _actionError = null;
      });
      await _refreshInstance(fallback: _instance);
    } catch (error) {
      if (mounted) setState(() => _actionError = _saveErrorText(error));
    }
  }

  Future<void> _openKeyDialog() async {
    final instance = _instance;
    if (instance == null) return;
    final hasSecret = instance.credential?.hasSecret == true;
    final result = await showProviderKeyDialog(
      context,
      hasSecret: hasSecret,
      canRemove: hasSecret,
    );
    if (result == null || !mounted) return;
    try {
      if (result.remove) {
        await _client.updateCredential(
          providerInstanceId: instance.id,
          action: 'remove',
          agent: widget.device,
        );
        if (mounted) setState(() => _actionError = null);
        await _refreshInstance();
        return;
      }
      await _client.updateCredential(
        providerInstanceId: instance.id,
        action: 'replace',
        apiKey: result.apiKey,
        agent: widget.device,
      );
      if (mounted) setState(() => _actionError = null);
      await _refreshInstance();
      if (mounted) await _testConnection();
    } catch (error) {
      if (mounted) setState(() => _actionError = _saveErrorText(error));
    }
  }

  bool get _canEditAddressTogether =>
      _templates.isNotEmpty && _templates.every((t) => t.supportsCombinedAddressCredentialUpdate);

  Future<void> _editAddress() async {
    final instance = _instance;
    if (instance == null || _savingAddress) return;
    // Fail closed: an Agent that never announced combined address/credential
    // writes would ignore the credential fields and keep the old key.
    if (!_canEditAddressTogether) return;
    final result = await showProviderAddressDialog(
      context,
      initialAddress: instance.baseUrl ?? '',
      hasStoredKey: instance.credential?.hasSecret == true,
    );
    if (result == null || !mounted) return;
    final sameAddress = result.baseUrl.trim() == (instance.baseUrl ?? '');
    if (sameAddress && result.apiKey == null && !result.removeKey) return;
    setState(() {
      _savingAddress = true;
      _actionError = null;
    });
    try {
      final updated = await _client.updateInstanceWithCredential(
        providerInstanceId: instance.id,
        baseUrl: result.baseUrl.trim(),
        apiKey: result.apiKey,
        credentialAction: result.removeKey ? 'remove' : (result.apiKey != null ? 'replace' : null),
        agent: widget.device,
      );
      if (!mounted) return;
      setState(() {
        _savingAddress = false;
        _instance = _withCredential(
          updated,
          instance,
          keyRemoved: result.removeKey,
        );
      });
      await _refreshInstance(fallback: _instance);
    } catch (error) {
      if (mounted) {
        setState(() {
          _savingAddress = false;
          _actionError = _saveErrorText(error);
        });
      }
    }
  }

  Future<void> _onChatToggle(bool value) async {
    final instance = _instance;
    if (instance == null || _savingChat) return;
    if (!value && instance.isDefault) {
      final choices = _instances
          .where(
            (other) => other.id != instance.id && other.chatEnabled && other.runtimeReady,
          )
          .toList(growable: false);
      final choice = await showChatReplacementDialog(
        context,
        choices: choices,
      );
      if (choice == null || !mounted) return;
      await _setChatEnabled(false, replacementId: choice.replacementId);
      return;
    }
    await _setChatEnabled(value, replacementId: null);
  }

  Future<void> _setChatEnabled(
    bool enabled, {
    required String? replacementId,
  }) async {
    final instance = _instance;
    if (instance == null) return;
    setState(() {
      _savingChat = true;
      _actionError = null;
    });
    try {
      final result = await _client.setAbility(
        providerInstanceId: instance.id,
        ability: 'chat',
        enabled: enabled,
        replacementInstanceId: replacementId,
        agent: widget.device,
      );
      if (result.isRefused) {
        throw StateError(result.error ?? result.errorCode!);
      }
      if (!mounted) return;
      setState(() {
        _savingChat = false;
        _chatUnassigned = result.chatUnassigned;
      });
      final projected = result.instance;
      final fallback = projected == null ? null : _withCredential(projected, instance);
      await _refreshInstance(fallback: fallback);
    } catch (error) {
      if (mounted) {
        setState(() {
          _savingChat = false;
          _actionError = _saveErrorText(error);
        });
      }
    }
  }

  Future<void> _setFailover(bool value) async {
    final previous = _instance;
    if (previous == null || _savingFailover) return;
    final optimistic = _copyInstance(
      previous,
      overrides: {'allow_auto_failover': value},
    );
    setState(() {
      _savingFailover = true;
      _actionError = null;
      _instance = optimistic;
    });
    try {
      final updated = await _client.updateInstance(
        providerInstanceId: previous.id,
        allowAutoFailover: value,
        agent: widget.device,
      );
      if (!mounted) return;
      setState(() {
        _savingFailover = false;
        _instance = _withCredential(updated, previous);
      });
      await _refreshInstance(fallback: _instance);
    } catch (error) {
      if (mounted) {
        setState(() {
          _savingFailover = false;
          _instance = previous;
          _actionError = _saveErrorText(error);
        });
      }
    }
  }

  Future<void> _testConnection() async {
    if (_testing) return;
    setState(() {
      _testing = true;
      _testError = null;
      _actionError = null;
    });
    try {
      final payload = await _client.testInstanceConnection(
        providerInstanceId: widget.providerId,
        probe: true,
        agent: widget.device,
      );
      final result = ProviderInstanceTestResultDto.fromJson(payload);
      if (!mounted) return;
      setState(() {
        _testing = false;
        _testResult = result;
      });
      // The test result carries no instance projection, so always refresh
      // from the provider list: that is what brings back the account line
      // (and connection status) after the test. Refreshing does not clear
      // the test result shown above.
      await _refreshInstance();
    } catch (_) {
      if (mounted) {
        setState(() {
          _testing = false;
          _testError = AppLocalizations.of(context)!.providerManageTestFailed;
        });
      }
    }
  }

  /// One failed-test line: the reason alone, nothing wrapped around it.
  String _testFailureLine(
    AppLocalizations l10n,
    ProviderInstanceTestResultDto result,
  ) {
    final failure = result.failure;
    if (failure == null) return l10n.providerDiscoveryUnknown;
    return ProviderDiscoveryNotice.messageForFailure(l10n, failure);
  }

  Future<void> _delete() async {
    final instance = _instance;
    if (instance == null) return;
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.providerSetupDeleteProviderTitle),
        content: Text(
          _instances.length == 1
              ? l10n.providerManageDeleteLastOnlyBody(instance.displayName)
              : instance.isDefault
              ? l10n.providerSetupDeleteDefaultBody
              : l10n.providerSetupDeleteNamedBody(instance.displayName),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: ProviderManageKeys.deleteConfirm,
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await _client.removeInstance(
        providerInstanceId: instance.id,
        agent: widget.device,
      );
      _usageCubit.onInstanceRemoved(
        agent: widget.device,
        instanceId: instance.id,
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) setState(() => _actionError = _saveErrorText(error));
    }
  }

  Future<void> _openModelPicker() async {
    final instance = _instance;
    if (instance == null || _savingModel) return;
    setState(() {
      _savingModel = true;
      _actionError = null;
    });
    final cubit = ProviderSetupCubit(
      client: _client,
      agent: widget.device,
      showReadyState: false,
    );
    try {
      await cubit.load();
      final latest = cubit.state.instances.where((candidate) => candidate.id == instance.id).firstOrNull;
      if (latest == null) {
        throw StateError('Provider instance not found.');
      }
      cubit.selectInstanceForEdit(latest);
      await cubit.changeSelectedInstanceModel();
      if (!mounted) return;
      await _showModelDialog(cubit);
    } catch (error) {
      if (mounted) setState(() => _actionError = _saveErrorText(error));
    } finally {
      await cubit.close();
      if (mounted) setState(() => _savingModel = false);
    }
    if (mounted) await _refreshInstance();
  }

  Future<void> _reconnect() async {
    final instance = _instance;
    if (instance == null) return;
    final before = instance;
    final cubit = ProviderSetupCubit(
      client: _client,
      agent: widget.device,
      showReadyState: false,
    );
    try {
      await cubit.load();
      final latest = cubit.state.instances.where((candidate) => candidate.id == instance.id).firstOrNull ?? instance;
      cubit.selectInstanceForEdit(latest);
      await cubit.reconnectInstance(latest);
      if (!mounted) return;
      await _showRelinkDialog(cubit);
    } catch (error) {
      if (mounted) setState(() => _actionError = _saveErrorText(error));
    } finally {
      await cubit.close();
    }
    if (!mounted) return;
    await _refreshInstance();
    if (!mounted) return;
    // A confirmed relink changed the account behind this instance: retire
    // its cached usage (and any in-flight pre-relink answer) so the panel
    // and the list read the new account instead of the old percentage
    // beside a stale sign-in-ended line. A canceled dialog changes
    // nothing and stays cheap.
    final after = _instance;
    if (after != null &&
        after.status == 'ready' &&
        (before.status != 'ready' || after.credentialRevision != before.credentialRevision)) {
      _usageCubit.invalidateInstance(
        agent: widget.device,
        instanceId: widget.providerId,
      );
      unawaited(
        _usageCubit.ensureInstanceUsage(
          agent: widget.device,
          instanceId: widget.providerId,
        ),
      );
    }
  }

  /// Task 1282 relink: the device-code (or loopback) view inside a dialog
  /// over this same connection. Approval closes it at once — the instance
  /// keeps its id, its order and its default; no model step runs. Closing
  /// by hand cancels the running sign-in first.
  Future<void> _showRelinkDialog(ProviderSetupCubit cubit) {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final l10n = AppLocalizations.of(dialogContext)!;
        void pop() {
          if (Navigator.of(dialogContext).canPop()) {
            Navigator.pop(dialogContext);
          }
        }

        void close() {
          unawaited(cubit.cancelAuth());
          pop();
        }

        return Dialog(
          key: const Key('provider_manage_setup_dialog'),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720, maxHeight: 640),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: BlocProvider<ProviderSetupCubit>.value(
                value: cubit,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: IconButton(
                        key: const Key('provider_manage_setup_close'),
                        tooltip: l10n.close,
                        icon: const Icon(Icons.close),
                        onPressed: close,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: BlocListener<ProviderSetupCubit, ProviderSetupState>(
                        bloc: cubit,
                        listenWhen: (previous, next) =>
                            previous.authPollStatus != AuthPollStatus.approved &&
                            next.authPollStatus == AuthPollStatus.approved,
                        listener: (_, _) => pop(),
                        child: BlocBuilder<ProviderSetupCubit, ProviderSetupState>(
                          bloc: cubit,
                          builder: (context, state) {
                            if (state.status == ProviderSetupStatus.loopback) {
                              return LoopbackAuthView(onClose: close);
                            }
                            return DeviceCodeAuthView(onClose: close);
                          },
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
  }

  /// Task 1282 model change: the Add provider steps' last step over the
  /// existing connection. Done saves the chosen model only; Use also makes
  /// this connection the chat default, exactly as in the steps.
  Future<void> _showModelDialog(ProviderSetupCubit cubit) {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return Dialog(
          key: const Key('provider_manage_setup_dialog'),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720, maxHeight: 640),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: BlocProvider<ProviderSetupCubit>.value(
                value: cubit,
                child: BlocBuilder<ProviderSetupCubit, ProviderSetupState>(
                  bloc: cubit,
                  builder: (context, state) {
                    final instance = state.selectedInstance;
                    final template = state.selectedTemplate;
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AddProviderHeader(
                          title: instance?.displayName ?? '',
                          success: true,
                          onClose: () => Navigator.pop(dialogContext),
                        ),
                        const SizedBox(height: 8),
                        Expanded(
                          child: SingleChildScrollView(
                            child: instance == null || template == null
                                ? const Padding(
                                    padding: EdgeInsets.symmetric(vertical: 48),
                                    child: Center(child: AppProgressIndicator()),
                                  )
                                : AddProviderDoneView(
                                    cubit: cubit,
                                    template: template,
                                    instance: instance,
                                    tasks: ProviderPageDto.chatOnlyFromInstances(
                                      state.instances.isEmpty ? _instances : state.instances,
                                    ).tasks,
                                    chatInUse: state.instances.any(
                                      (candidate) => candidate.id == instance.id && candidate.isDefault,
                                    ),
                                    modelFailed:
                                        state.modelDiscoveryStatus == ModelDiscoveryStatus.failed ||
                                        state.modelDiscoveryStatus == ModelDiscoveryStatus.manual,
                                    loadingModels: state.modelDiscoveryStatus == ModelDiscoveryStatus.loading,
                                    onUseChat: () async {
                                      final selected = cubit.state.selectedModel?.trim();
                                      if (selected != null &&
                                          selected.isNotEmpty &&
                                          instance.defaultModel?.trim() != selected &&
                                          !await cubit.confirmModel(
                                            finishSetup: false,
                                          )) {
                                        return false;
                                      }
                                      return cubit.assignChatDefault(
                                        instance.id,
                                      );
                                    },
                                    onDone: () async {
                                      final selected = cubit.state.selectedModel?.trim();
                                      if (selected != null &&
                                          selected.isNotEmpty &&
                                          instance.defaultModel?.trim() != selected &&
                                          !await cubit.confirmModel(
                                            finishSetup: false,
                                          )) {
                                        return;
                                      }
                                      if (dialogContext.mounted) {
                                        Navigator.pop(dialogContext);
                                      }
                                    },
                                    onManualModelSaved: () {},
                                    onReloadModels: () => cubit.refreshModels(),
                                  ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  bool _isAccount(ProviderInstanceDto instance) {
    return instance.authMethod == 'device_code' ||
        instance.authMethod == 'loopback' ||
        instance.authMethod == 'external';
  }

  bool _isAddressShape(ProviderInstanceDto instance) {
    if (instance.templateId == 'custom' || instance.authMethod == 'none') {
      return true;
    }
    for (final template in _templates) {
      if (template.name == instance.templateId || template.aliases.contains(instance.templateId)) {
        return template.authFlow == 'custom_endpoint' || template.apiKeyRequirement == 'optional';
      }
    }
    return instance.templateId == 'ollama' || instance.templateId == 'lmstudio' || instance.templateId == 'llama.cpp';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Scaffold(
      key: ProviderManageKeys.page,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: SafeArea(
        child: BlocProvider.value(
          value: _usageCubit,
          child: BlocBuilder<ProviderUsageCubit, ProviderUsageState>(
            bloc: _usageCubit,
            builder: (context, usageState) => SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 30),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ManageHeader(
                    title: _instance?.displayName ?? widget.initialName ?? '',
                    onBack: () => Navigator.of(context).pop(true),
                    onRename: _rename,
                    renameEnabled: _instance != null,
                  ),
                  const SizedBox(height: 4),
                  if (_loading)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 60),
                      child: Center(
                        child: AppProgressIndicator(
                          key: ProviderManageKeys.loading,
                        ),
                      ),
                    )
                  else if (_loadFailed || _instance == null)
                    _errorState(l10n)
                  else
                    _content(context, l10n, usageState),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _errorState(AppLocalizations l10n) {
    return ManageCard(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              l10n.providerManageLoadFailed,
              key: ProviderManageKeys.loadError,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              key: ProviderManageKeys.retry,
              style: manageSmallButtonStyle(context),
              onPressed: () => unawaited(_load()),
              child: Text(l10n.retry),
            ),
          ],
        ),
      ),
    );
  }

  Widget _content(
    BuildContext context,
    AppLocalizations l10n,
    ProviderUsageState usageState,
  ) {
    final instance = _instance!;
    final account = _isAccount(instance);
    final addressShape = _isAddressShape(instance);
    final ready = instance.status == 'ready';
    final planName = usageState.entry(widget.device.id, widget.providerId)?.result?.snapshot?.planName;
    final statusTitle = ready
        ? (account && planName != null && planName.isNotEmpty
              ? l10n.providerManageConnectedPlan(planName)
              : l10n.modelsStateConnected)
        : (instance.status == 'needs_auth' ? l10n.modelsStateSignIn : l10n.modelsStateNotConnected);
    final String statusDetail;
    if (ready) {
      statusDetail = account
          ? (instance.credential?.accountLabel ?? instance.credential?.accountName ?? '')
          : l10n.providerManageKeyStored;
    } else if (instance.discoveryError != null) {
      statusDetail = ProviderDiscoveryNotice.messageForFailure(
        l10n,
        instance.discoveryError!,
      );
    } else {
      statusDetail = instance.status == 'needs_auth'
          ? l10n.providerUsageAuthRequired
          : l10n.providerManageLastCheckFailed;
    }
    final showFailureNote = instance.discoveryError != null || instance.modelCache?.isUnverifiedFallback == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ManageConnectionCard(
          instance: instance,
          ready: ready,
          statusTitle: statusTitle,
          statusDetail: statusDetail,
          account: account,
          addressShape: addressShape,
          onReconnect: _reconnect,
          onKey: _openKeyDialog,
          onEditAddress: _editAddress,
          savingAddress: _savingAddress,
          canEditAddress: _canEditAddressTogether,
          addressEditUnavailableReason: l10n.providerManageAddressEditUnavailable,
        ),
        if (showFailureNote)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
            child: Text(
              l10n.providerManageLastCheckFailed,
              key: ProviderManageKeys.failureNote,
              style: TextStyle(
                fontSize: 12.5,
                color: manageWarningColor(context),
              ),
            ),
          ),
        ProviderUsagePanel(
          agent: widget.device,
          instanceId: widget.providerId,
          cubit: _usageCubit,
          isApiKeyAuth: !account,
          onReconnect: account ? _reconnect : null,
          onUpdateCredential: account ? null : _openKeyDialog,
        ),
        // Task 1277: a transcription-only connection has an empty settings
        // section; its heading goes with it.
        if (!instance.isTranscriptionOnly)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
            child: Text(
              l10n.providerManageSettings,
              style: TextStyle(
                fontSize: 12.5,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ManageSettingsCard(
          instance: instance,
          chatUnassigned: _chatUnassigned,
          savingChat: _savingChat,
          savingFailover: _savingFailover,
          savingModel: _savingModel,
          onChatToggle: (value) => unawaited(_onChatToggle(value)),
          onDefaultModel: () => unawaited(_openModelPicker()),
          onFailover: (value) => unawaited(_setFailover(value)),
        ),
        if (_actionError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
            child: Text(
              _actionError!,
              key: ProviderManageKeys.saveError,
              style: TextStyle(
                fontSize: 12.5,
                color: manageErrorColor(context),
              ),
            ),
          ),
        if (_testing)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
            child: Row(
              children: [
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: AppProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Text(
                  l10n.providerManageTesting,
                  style: const TextStyle(fontSize: 12.5),
                ),
              ],
            ),
          )
        else if (_testError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
            child: Text(
              _testError!,
              key: ProviderManageKeys.testError,
              style: TextStyle(
                fontSize: 12.5,
                color: manageErrorColor(context),
              ),
            ),
          )
        else if (_testResult != null && _testResult!.success)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Icon(
                    Icons.check,
                    size: 17,
                    color: manageSuccessColor(context),
                  ),
                ),
                Expanded(
                  child: ProviderInstanceTestNotice(
                    instanceId: widget.providerId,
                    result: _testResult!,
                  ),
                ),
              ],
            ),
          )
        else if (_testResult != null)
          // A failed test is one short amber line where the green success
          // line sits — no box — carrying the localized reason.
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
            child: Text(
              _testFailureLine(l10n, _testResult!),
              key: ProviderManageKeys.testFailure,
              style: TextStyle(
                fontSize: 12.5,
                color: manageWarningColor(context),
                height: 1.35,
              ),
            ),
          ),
        const SizedBox(height: 16),
        ManageActionButtons(
          testing: _testing,
          onTest: () => unawaited(_testConnection()),
          onDelete: () => unawaited(_delete()),
        ),
      ],
    );
  }
}
