import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/utils/device_ui_mapper.dart';
import 'package:sanad_client/features/devices/presentation/widgets/local_agent_lifecycle_notice.dart';
import 'package:sanad_client/features/settings/data/device_agent_update_flow.dart';
import 'package:sanad_client/features/settings/data/device_control_client.dart';
import 'package:sanad_client/features/settings/data/device_settings_client.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/toast_utils.dart';

import '../settings_widgets.dart';
import 'agent_restart_confirmation_dialog.dart';
import 'device_rename_dialog.dart';
import '../dictation_settings_card.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';

class DeviceOverviewPage extends StatefulWidget {
  const DeviceOverviewPage({
    super.key,
    required this.device,
    required this.isActive,
    this.focusWebSearchRequest = 0,
    this.onOpenToolGroups,
  });
  final DeviceConfig device;
  final bool isActive;

  /// Incremented by Settings when another page hands off to Web Search.
  final int focusWebSearchRequest;

  /// Opens the Tools tab, which owns the single computer-use control.
  final VoidCallback? onOpenToolGroups;

  static const webSearchCardKey = Key('device_overview_web_search_card');

  @override
  State<DeviceOverviewPage> createState() => _DeviceOverviewPageState();
}

class _DeviceOverviewPageState extends State<DeviceOverviewPage> {
  static const _knownWebSearchProviders = {'ddg', 'serper'};

  final _client = getIt<DeviceSettingsClient>();
  final _runtimeClient = getIt<DeviceControlClient>();
  late final DeviceAgentUpdateFlow _updateFlow = getIt.isRegistered<DeviceAgentUpdateFlow>()
      ? getIt<DeviceAgentUpdateFlow>()
      : DeviceAgentUpdateFlow(_runtimeClient);
  final _coordinator = getIt<DeviceConnectionCoordinator>();
  final _serperKeyController = TextEditingController();
  final _webSearchCardKey = GlobalKey(
    debugLabel: 'device_overview_web_search_card',
  );
  int _handledWebSearchRequest = 0;
  bool _webSearchScrollScheduled = false;
  DeviceSettingsSnapshot? _settings;
  DeviceUpdateCheckSnapshot? _updateCheck;
  String? _error;
  String? _runtimeStatus;
  bool _saving = false;
  bool _runtimeBusy = false;
  DeviceAgentUpdateOutcome? _syncedOutcome;

  @override
  void initState() {
    super.initState();
    _updateFlow.addListener(_onFlowChanged);
    // An outcome the flow retained from before this page presented the
    // device is history, not news: seed it as already synced so only
    // outcomes completed from now on are applied. A run already in flight
    // cleared its retained outcome when it started, so it still syncs.
    _syncedOutcome = _updateFlow.lastOutcomeFor(widget.device.id);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(DeviceOverviewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.device.id != widget.device.id) {
      _updateCheck = null;
      _runtimeStatus = null;
      _syncedOutcome = _updateFlow.lastOutcomeFor(widget.device.id);
      _handledWebSearchRequest = 0;
      unawaited(_load());
    } else if (oldWidget.focusWebSearchRequest != widget.focusWebSearchRequest) {
      _scheduleWebSearchReveal();
    }
  }

  void _scheduleWebSearchReveal() {
    final request = widget.focusWebSearchRequest;
    if (request <= _handledWebSearchRequest || _webSearchScrollScheduled) {
      return;
    }
    _webSearchScrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _webSearchScrollScheduled = false;
      if (!mounted || request <= _handledWebSearchRequest) return;
      final target = _webSearchCardKey.currentContext;
      if (target == null) return;
      _handledWebSearchRequest = request;
      unawaited(Scrollable.ensureVisible(target, alignment: 0.08));
    });
  }

  @override
  void dispose() {
    _updateFlow.removeListener(_onFlowChanged);
    _serperKeyController.dispose();
    super.dispose();
  }

  /// The shared flow owns update runs; this page only listens. A finished
  /// outcome is applied once, and only ever for the device presented here.
  void _onFlowChanged() {
    if (!mounted) return;
    final outcome = _updateFlow.lastOutcomeFor(widget.device.id);
    if (outcome != null && !identical(outcome, _syncedOutcome)) {
      _syncedOutcome = outcome;
      setState(() => _applyOutcome(outcome));
    } else {
      setState(() {});
    }
  }

  void _applyOutcome(DeviceAgentUpdateOutcome outcome) {
    if (outcome.deviceId != widget.device.id) return;
    if (outcome.appliedVersion != null) {
      _updateCheck = null;
      _runtimeStatus = 'Updated to ${outcome.appliedVersion}.';
    } else if (outcome.check != null) {
      _updateCheck = outcome.check;
      _runtimeStatus = _checkStatusLabel(outcome.check!);
    } else {
      _runtimeStatus = null;
    }
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() => _error = null);
    try {
      final value = await _client.load(widget.device);
      if (!mounted) return;
      setState(() => _settings = value);
      _scheduleWebSearchReveal();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  Future<void> _checkForAgentUpdates() async {
    if (_runtimeBusy || _updateFlow.isRunningFor(widget.device.id) || !widget.device.isOnline) return;
    setState(() {
      _runtimeBusy = true;
      _runtimeStatus = AppLocalizations.of(context)!.checkingForUpdates;
      _error = null;
    });
    try {
      final result = await _updateFlow.check(widget.device);
      if (!mounted) return;
      setState(() {
        _updateCheck = result;
        _runtimeStatus = _checkStatusLabel(result);
      });
    } catch (error) {
      if (mounted) {
        setState(() => _runtimeStatus = null);
        ToastUtils.showError(context, error.toString());
      }
    } finally {
      if (mounted) setState(() => _runtimeBusy = false);
    }
  }

  Future<void> _applyAgentUpdate() async {
    if (_runtimeBusy || _updateFlow.isRunningFor(widget.device.id) || !widget.device.isOnline) return;
    final originDeviceId = widget.device.id;
    setState(() => _error = null);
    final outcome = await _updateFlow.update(
      context: context,
      device: widget.device,
      inventory: context.read<DeviceCubit>().agentRepository,
      knownCheck: _updateCheck,
    );
    if (!mounted || outcome.deviceId != originDeviceId || widget.device.id != originDeviceId) return;
    if (identical(outcome, _syncedOutcome)) return;
    _syncedOutcome = outcome;
    setState(() => _applyOutcome(outcome));
  }

  Future<void> _restartRemoteAgent() async {
    if (_runtimeBusy || !widget.device.isOnline) return;
    final mode = await showDialog<AgentRestartMode>(
      context: context,
      builder: (context) => AgentRestartConfirmationDialog(
        deviceName: widget.device.name,
      ),
    );
    if (mode == null || !mounted) return;
    final force = mode == AgentRestartMode.force;

    setState(() {
      _runtimeBusy = true;
      _runtimeStatus = force ? 'Force restarting agent…' : 'Restarting agent…';
    });
    try {
      await _runtimeClient.restartAgent(widget.device, force: force);
      await _runtimeClient.waitForReconnect(
        inventory: context.read<DeviceCubit>().agentRepository,
        deviceId: widget.device.id,
      );
      if (!mounted) return;
      setState(() => _runtimeStatus = 'Agent is online again.');
      ToastUtils.showSuccess(context, 'Agent restarted.');
    } catch (error) {
      if (mounted) ToastUtils.showError(context, error.toString());
    } finally {
      if (mounted) setState(() => _runtimeBusy = false);
    }
  }

  String _agentVersionValue({
    required AppLocalizations l10n,
    String? capabilityVersion,
  }) {
    final metadataVersion = widget.device.metadata?['version']?.toString().trim();
    if (metadataVersion != null && metadataVersion.isNotEmpty) {
      return metadataVersion;
    }
    final updateVersion = _updateCheck?.currentVersion.trim();
    if (updateVersion != null && updateVersion.isNotEmpty) {
      return updateVersion;
    }
    final reportedVersion = capabilityVersion?.trim();
    if (reportedVersion != null && reportedVersion.isNotEmpty) {
      return reportedVersion;
    }
    return l10n.deviceAgentVersionUnknown;
  }

  String _checkStatusLabel(DeviceUpdateCheckSnapshot result) {
    if (result.sourceManaged) {
      return result.message ?? 'This agent runs from source.';
    }
    if (result.updateAvailable) {
      return 'Update available: ${result.currentVersion} → ${result.availableVersion}.';
    }
    if (result.upToDate) {
      return 'Up to date (${result.currentVersion}).';
    }
    return result.message ?? 'Update check finished (${result.status}).';
  }

  Future<void> _update(Map<String, dynamic> changes) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final value = await _client.update(widget.device, changes);
      if (!mounted) return;
      setState(() => _settings = value);
      if (value.restartRequired) {
        ToastUtils.showSuccess(
          context,
          'Setting saved. The agent is restarting…',
        );
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final settings = _settings;
    final route = _coordinator.resolve(widget.device).scope;
    final updateBusy = _updateFlow.isRunningFor(widget.device.id);
    final updatePhase = _updateFlow.phaseFor(widget.device.id);
    // While a run is active its phase text owns the status line; with no
    // phase yet (dialog open on a cached check) the previous status stays.
    final phaseStatusText = updateBusy
        ? updatePhase == DeviceAgentUpdatePhase.applying
              ? 'Applying update…'
              : updatePhase == DeviceAgentUpdatePhase.checking
              ? l10n.checkingForUpdates
              : null
        : null;
    final statusText = phaseStatusText ?? _runtimeStatus;
    return PageFrame(
      title: widget.device.name,
      subtitle: l10n.deviceOverviewSubtitle,
      child: Column(
        children: [
          SettingsCard(
            child: Column(
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    backgroundColor: widget.device.iconBackground(context),
                    child: widget.device.buildIcon(context, size: 16),
                  ),
                  title: DeviceNameEditor(
                    device: widget.device,
                    onRename: (name) => context.read<DeviceCubit>().renameAgent(
                      widget.device,
                      name,
                    ),
                  ),
                  subtitle: Text(
                    l10n.deviceRouteSummary(
                      widget.device.isOnline ? l10n.online : l10n.offline,
                      route == ConnectionScope.local ? l10n.deviceLocalConnection : l10n.deviceSanadGateway,
                    ),
                  ),
                  trailing: widget.isActive
                      ? Chip(
                          key: const Key('device_active_chip'),
                          label: Text(l10n.active),
                        )
                      : FilledButton.tonal(
                          key: const Key('device_set_active_btn'),
                          onPressed: () => context.read<DeviceCubit>().setActiveAgent(widget.device.id),
                          child: Text(l10n.deviceSetActive),
                        ),
                ),
                const Divider(),
                DetailRow(
                  label: l10n.deviceDeviceId,
                  value: widget.device.hardwareId ?? widget.device.id,
                ),
                BlocSelector<DeviceCapabilitiesCubit, DeviceCapabilitiesState, String?>(
                  selector: (state) => state.getForAgent(widget.device.id).agentVersion,
                  builder: (context, capabilityVersion) => DetailRow(
                    key: const Key('device_agent_version_row'),
                    label: l10n.deviceAgentVersion,
                    value: _agentVersionValue(
                      l10n: l10n,
                      capabilityVersion: capabilityVersion,
                    ),
                  ),
                ),
                DetailRow(
                  label: l10n.deviceCurrentRoute,
                  value: route == ConnectionScope.local ? l10n.deviceRouteLocal : l10n.deviceRouteCloud,
                ),
                if (route == ConnectionScope.local) LocalAgentLifecycleNotice(coordinator: _coordinator),
                if (statusText != null) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      statusText,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.end,
                  children: [
                    OutlinedButton.icon(
                      key: const Key('device_check_updates_button'),
                      onPressed: !widget.device.isOnline || _runtimeBusy || updateBusy ? null : _checkForAgentUpdates,
                      icon: const Icon(Icons.system_update_alt),
                      label: Text(l10n.deviceCheckForUpdates),
                    ),
                    OutlinedButton.icon(
                      key: const Key('device_apply_update_button'),
                      onPressed: !widget.device.isOnline || _runtimeBusy || updateBusy ? null : _applyAgentUpdate,
                      icon: const Icon(Icons.upgrade),
                      label: Text(l10n.deviceUpdateTitle),
                    ),
                    OutlinedButton.icon(
                      key: const Key('device_restart_agent_button'),
                      onPressed: !widget.device.isOnline || _runtimeBusy || updateBusy ? null : _restartRemoteAgent,
                      icon: const Icon(Icons.restart_alt),
                      label: Text(l10n.deviceRestartAgent),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          if (settings == null && _error == null) const LinearProgressIndicator(),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: MaterialBanner(
                content: Text(_error!),
                actions: [
                  TextButton(onPressed: _load, child: Text(l10n.retry)),
                ],
              ),
            ),
          if (settings != null) ...[
            SettingsCard(
              child: Column(
                children: [
                  if (route == ConnectionScope.local)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(l10n.deviceCloudConnection),
                      subtitle: Text(
                        settings.cloudConnection.managedExternally
                            ? l10n.deviceManagedByEnvironment
                            : l10n.deviceGatewayBody,
                      ),
                      value: settings.cloudConnection.enabled,
                      onChanged: _saving || settings.cloudConnection.managedExternally
                          ? null
                          : (value) => _update({'cloud_connection_enabled': value}),
                    ),
                  // Computer use has exactly one writable control: the Tools tab
                  // group row. This page states the state and hands off.
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(l10n.deviceComputerUse),
                    subtitle: Text(
                      settings.computerUsePermissionsGranted
                          ? (settings.computerUse.enabled
                                ? l10n.capabilitiesComputerUseStatusEnabled
                                : l10n.capabilitiesComputerUseStatusDisabled)
                          : l10n.devicePermissionsRequired,
                    ),
                    trailing: TextButton(
                      key: const Key('device_overview_open_tool_groups'),
                      onPressed: widget.onOpenToolGroups,
                      child: Text(l10n.capabilitiesComputerUseOpenTools),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            KeyedSubtree(
              key: _webSearchCardKey,
              child: SettingsCard(
                key: DeviceOverviewPage.webSearchCardKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.deviceWebSearch,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      // Guard against providers the client does not yet know about
                      // (e.g. the agent reports 'brave' but the client build only
                      // ships ddg/serper). Dropping the unknown initialValue keeps
                      // the dropdown usable instead of tripping Flutter's
                      // "exactly one item" assertion.
                      initialValue:
                          _knownWebSearchProviders.contains(
                            settings.webSearchProvider,
                          )
                          ? settings.webSearchProvider
                          : null,
                      decoration: InputDecoration(
                        labelText: l10n.deviceSearchProvider,
                        border: const OutlineInputBorder(),
                      ),
                      items: [
                        DropdownMenuItem(
                          value: 'ddg',
                          child: Text(l10n.deviceSearchDuckDuckGo),
                        ),
                        DropdownMenuItem(
                          value: 'serper',
                          child: Text(l10n.deviceSearchSerper),
                        ),
                      ],
                      onChanged: _saving || settings.webSearchProviderManagedExternally
                          ? null
                          : (value) {
                              if (value != null) {
                                unawaited(
                                  _update({'web_search_provider': value}),
                                );
                              }
                            },
                    ),
                    if (settings.webSearchProvider == 'serper') ...[
                      const SizedBox(height: 12),
                      TextField(
                        cursorOpacityAnimates: ActivityAnimationPolicy.allowCaretOpacityAnimation,
                        controller: _serperKeyController,
                        onChanged: (_) => setState(() {}),
                        obscureText: true,
                        enabled: !_saving && !settings.serperKeyManagedExternally,
                        decoration: InputDecoration(
                          labelText: l10n.deviceSerperKey,
                          hintText: settings.serperConfigured ? l10n.deviceSerperConfigured : l10n.deviceSerperEnterKey,
                          border: const OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          if (settings.serperConfigured)
                            TextButton(
                              onPressed: _saving || settings.serperKeyManagedExternally
                                  ? null
                                  : () => _update({'serper_api_key': ''}),
                              child: Text(l10n.deviceClearKey),
                            ),
                          const SizedBox(width: 8),
                          FilledButton(
                            onPressed:
                                _saving ||
                                    settings.serperKeyManagedExternally ||
                                    _serperKeyController.text.trim().isEmpty
                                ? null
                                : () => _update({
                                    'serper_api_key': _serperKeyController.text.trim(),
                                  }),
                            child: Text(l10n.deviceSaveKey),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (settings.dictation != null) ...[
              const SizedBox(height: 16),
              DictationSettingsCard(
                device: widget.device,
                dictation: settings.dictation!,
                enabled: !_saving && !settings.dictation!.managedExternally,
                onToggle: (value) => _update({'dictation_enabled': value}),
              ),
            ],
          ],
          const SizedBox(height: 24),
          SettingsCard(
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                l10n.deviceDangerZone,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(l10n.deviceRemoveBody),
              trailing: OutlinedButton(
                onPressed: () => _confirmDelete(context),
                child: Text(l10n.deviceRemoveDevice),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDelete(BuildContext context) async {
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.deviceRemoveTitle),
        content: Text(l10n.deviceRemoveConfirmBody(widget.device.name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.remove),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      context.read<DeviceCubit>().deleteAgent(widget.device.id);
    }
  }
}
