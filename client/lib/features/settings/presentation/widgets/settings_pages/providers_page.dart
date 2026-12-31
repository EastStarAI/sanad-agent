import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/dictation/presentation/widgets/dictation_model_sheet.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/provider_setup_flow.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_flow.dart';
import 'package:sanad_client/features/settings/data/device_settings_client.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';
import 'package:sanad_client/features/settings/data/provider_page_client.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../settings_widgets.dart';
import 'models_page_widgets.dart';

class ProvidersPage extends StatefulWidget {
  const ProvidersPage({
    super.key,
    required this.device,
    this.pageClient,
    this.settingsClient,
    this.providerSetupClient,
    this.usageCubit,
    this.onOpenWebSearch,
  });

  final DeviceConfig device;
  final ProviderPageClient? pageClient;
  final DeviceSettingsClient? settingsClient;
  final ProviderSetupClient? providerSetupClient;
  final ProviderUsageCubit? usageCubit;
  final VoidCallback? onOpenWebSearch;

  @override
  State<ProvidersPage> createState() => _ProvidersPageState();
}

class _ProvidersPageState extends State<ProvidersPage> {
  late final ProviderPageClient _pageClient;
  late final DeviceSettingsClient _settingsClient;
  ProviderPageDto? _page;
  DeviceSettingsSnapshot? _settings;
  bool _loading = true;
  bool _offline = false;
  bool _isOlderAgent = false;
  bool _settingsLoading = true;
  bool _settingsError = false;
  bool _savingFailover = false;
  String _activeFilter = 'all';
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _pageClient = widget.pageClient ?? getIt<ProviderPageClient>();
    _settingsClient = widget.settingsClient ?? getIt<DeviceSettingsClient>();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant ProvidersPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.device.id != widget.device.id) {
      unawaited(_load());
    }
  }

  bool _isCurrentLoad(int generation, DeviceConfig device) =>
      mounted && generation == _loadGeneration && widget.device.id == device.id;

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    final device = widget.device;
    if (mounted) {
      setState(() {
        _loading = true;
        _offline = false;
        _settingsLoading = true;
        _settingsError = false;
      });
    }
    final pageFuture = _readPage(device);
    final settingsFuture = _readSettings(device);
    final snapshot = await pageFuture;
    if (!_isCurrentLoad(generation, device)) return;
    setState(() {
      _loading = false;
      _offline = snapshot == null;
      _isOlderAgent = snapshot != null && snapshot.page == null;
      _page = snapshot == null
          ? null
          : (snapshot.page ??
                ProviderPageDto.chatOnlyFromInstances(snapshot.instances));
      _activeFilter = 'all';
    });
    final settings = await settingsFuture;
    if (!_isCurrentLoad(generation, device)) return;
    setState(() {
      _settingsLoading = false;
      _settingsError = settings == null;
      if (settings != null) _settings = settings;
    });
  }

  Future<ProviderPageSnapshot?> _readPage(DeviceConfig device) async {
    try {
      return await _pageClient.load(device);
    } catch (_) {
      return null;
    }
  }

  Future<DeviceSettingsSnapshot?> _readSettings(DeviceConfig device) async {
    try {
      return await _settingsClient.load(device);
    } catch (_) {
      return null;
    }
  }

  Future<void> _toggleFailover(bool enabled) async {
    if (_savingFailover) return;
    final device = widget.device;
    final generation = _loadGeneration;
    setState(() => _savingFailover = true);
    try {
      final value = await _settingsClient.update(device, {
        'provider_auto_failover_enabled': enabled,
      });
      if (_isCurrentLoad(generation, device)) {
        setState(() {
          _settings = value;
          _settingsError = false;
        });
      }
    } catch (_) {
      if (_isCurrentLoad(generation, device)) setState(() => _settingsError = true);
    } finally {
      if (_isCurrentLoad(generation, device)) setState(() => _savingFailover = false);
    }
  }

  Future<void> _openProviderFlow({
    String? instanceId,
    bool forcePicker = false,
  }) async {
    final client =
        widget.providerSetupClient ?? getIt<ProviderSetupClient>();
    final cubit = ProviderSetupCubit(
      client: client,
      agent: widget.device,
      showReadyState: false,
    );
    try {
      await cubit.load(forcePicker: forcePicker);
      if (instanceId != null) {
        for (final instance in cubit.state.instances) {
          if (instance.id == instanceId) {
            cubit.selectInstanceForEdit(instance);
            break;
          }
        }
      }
      if (!mounted) return;
      final usage =
          widget.usageCubit ??
          (getIt.isRegistered<ProviderUsageCubit>()
              ? getIt<ProviderUsageCubit>()
              : null);
      await showDialog<void>(
        context: context,
        builder: (dialogContext) {
          final l10n = AppLocalizations.of(dialogContext)!;
          return Dialog(
            key: const Key('models_provider_flow_dialog'),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: 780,
                maxHeight: 680,
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: IconButton(
                        key: const Key('models_provider_flow_close'),
                        tooltip: l10n.close,
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.of(dialogContext).pop(),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: ProviderSetupFlow(
                        device: widget.device,
                        showReadyState: false,
                        autoLoad: false,
                        cubit: cubit,
                        client: client,
                        usageCubit: usage,
                        globalAutoFailoverEnabled:
                            _settings?.providerAutoFailover.enabled ?? true,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    } finally {
      await cubit.close();
    }
    if (mounted) await _load();
  }

  Future<void> _openAddProviderSheet() async {
    final client = widget.providerSetupClient ?? getIt<ProviderSetupClient>();
    final device = widget.device;
    final tasks = _page?.tasks ?? const <ProviderPageTaskDto>[];
    final cubit = ProviderSetupCubit(
      client: client,
      agent: device,
      showReadyState: false,
      addFlow: true,
    );
    try {
      if (!mounted) return;
      await showAddProviderSheet(
        context: context,
        cubit: cubit,
        deviceName: device.name,
        tasks: tasks,
      );
    } finally {
      await cubit.close();
    }
    if (mounted) await _load();
  }

  Future<void> _openDictationSheet() async {
    await DictationModelSheet.show(context, device: widget.device);
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return PageFrame(
      title: l10n.providersTitle,
      subtitle: l10n.modelsAndProvidersCaption(widget.device.name),
      child: _buildBody(context, l10n),
    );
  }

  Widget _buildBody(BuildContext context, AppLocalizations l10n) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 60),
        child: Center(
          child: CircularProgressIndicator(key: ModelsPageKeys.loading),
        ),
      );
    }
    if (_offline || _page == null) {
      return SettingsCard(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              l10n.modelsLoadError,
              key: ModelsPageKeys.offline,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              key: ModelsPageKeys.retry,
              onPressed: () => unawaited(_load()),
              child: Text(l10n.retry),
            ),
          ],
        ),
      );
    }
    final page = _page!;
    final filters = _isOlderAgent
        ? const ['all', 'chat']
        : const ['all', ...modelsPageFilterAbilities];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ModelsTasksSection(
          tasks: page.tasks,
          onOpenChat: () => unawaited(_openProviderFlow()),
          onOpenTranscription: () => unawaited(_openDictationSheet()),
          onOpenSearch: () => widget.onOpenWebSearch?.call(),
        ),
        const SizedBox(height: 24),
        ModelsProvidersSection(
          providers: page.providers,
          activeFilter: _activeFilter,
          availableFilters: filters,
          onFilterChanged: (filter) => setState(() => _activeFilter = filter),
          onAddProvider: () => unawaited(_openAddProviderSheet()),
          onModels: () => unawaited(_openDictationSheet()),
          onManage: (provider) =>
              unawaited(_openProviderFlow(instanceId: provider.id)),
        ),
        const SizedBox(height: 20),
        _buildFailoverCard(context, l10n),
      ],
    );
  }

  Widget _buildFailoverCard(BuildContext context, AppLocalizations l10n) {
    final settings = _settings;
    if (settings == null) {
      if (_settingsError && !_settingsLoading) {
        return SettingsCard(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                l10n.modelsFailoverLoadError,
                key: const Key('models_failover_error'),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => unawaited(_load()),
                child: Text(l10n.retry),
              ),
            ],
          ),
        );
      }
      return const SettingsCard(
        child: LinearProgressIndicator(),
      );
    }
    final failover = settings.providerAutoFailover;
    return SettingsCard(
      child: SwitchListTile(
        key: const Key('models_auto_failover_switch'),
        contentPadding: EdgeInsets.zero,
        title: Text(l10n.providersAutoFailover),
        subtitle: Text(l10n.providersAutoFailoverBody),
        value: failover.enabled,
        onChanged: failover.managedExternally || _savingFailover
            ? null
            : (enabled) => unawaited(_toggleFailover(enabled)),
      ),
    );
  }
}
