import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_flow.dart';
import 'package:sanad_client/features/settings/data/device_settings_client.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';
import 'package:sanad_client/features/settings/data/provider_page_client.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../settings_widgets.dart';
import 'models_chat_change_sheet.dart';
import 'models_page_widgets.dart';
import 'models_search_change_sheet.dart';
import 'models_transcription_change_sheet.dart';
import 'provider_manage_page.dart';
import 'sanad_models_page.dart';

class ProvidersPage extends StatefulWidget {
  const ProvidersPage({
    super.key,
    required this.device,
    this.pageClient,
    this.settingsClient,
    this.providerSetupClient,
    this.usageCubit,
  });

  final DeviceConfig device;
  final ProviderPageClient? pageClient;
  final DeviceSettingsClient? settingsClient;
  final ProviderSetupClient? providerSetupClient;
  final ProviderUsageCubit? usageCubit;

  @override
  State<ProvidersPage> createState() => _ProvidersPageState();
}

class _ProvidersPageState extends State<ProvidersPage> {
  late final ProviderPageClient _pageClient;
  late final DeviceSettingsClient _settingsClient;
  late final ProviderUsageCubit? _usageCubit;
  late final bool _ownsUsageCubit;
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

  /// False while another route (Manage, a sheet) covers this page: the
  /// list must not start deferred usage reads from underneath it. Reads
  /// resume on the next load, which every covering route's return runs.
  bool get _routeVisible => mounted && (ModalRoute.of(context)?.isCurrent ?? true);

  Future<void> _dispatchUsage() async {
    final cubit = _usageCubit;
    final page = _page;
    if (cubit == null || page == null) return;
    await cubit.onInstancesLoaded(
      agent: widget.device,
      instanceIds: [
        for (final provider in page.providers)
          if (provider.isInstance) provider.id,
      ],
      canDispatch: () => _routeVisible,
    );
  }

  @override
  void initState() {
    super.initState();
    _pageClient = widget.pageClient ?? getIt<ProviderPageClient>();
    _settingsClient = widget.settingsClient ?? getIt<DeviceSettingsClient>();
    // One usage owner for this page and the Manage pages it opens, so a
    // cached snapshot shows at once and a relink/delete is seen on return.
    final supplied = widget.usageCubit;
    if (supplied != null) {
      _usageCubit = supplied;
      _ownsUsageCubit = false;
    } else if (getIt.isRegistered<ProviderUsageCubit>()) {
      _usageCubit = getIt<ProviderUsageCubit>();
      _ownsUsageCubit = false;
    } else if (widget.providerSetupClient != null || getIt.isRegistered<ProviderSetupClient>()) {
      _usageCubit = ProviderUsageCubit(
        client: widget.providerSetupClient ?? getIt<ProviderSetupClient>(),
        localDeviceId: widget.device.id,
      );
      _ownsUsageCubit = true;
    } else {
      _usageCubit = null;
      _ownsUsageCubit = false;
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    if (_ownsUsageCubit) unawaited(_usageCubit!.close());
    super.dispose();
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
      _page = snapshot == null ? null : (snapshot.page ?? ProviderPageDto.chatOnlyFromInstances(snapshot.instances));
      _activeFilter = 'all';
    });
    // Usage loads after the page itself, through the cubit owner only:
    // one request per supported provider for this opening, and the fan-out
    // waits while this page's route is covered. Returning from a pushed
    // page re-runs this load, which resumes rows never asked; already
    // failed rows are not silently retried (see the cubit).
    if (snapshot != null) {
      unawaited(_dispatchUsage());
    }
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

  Future<void> _openProviderManage(ProviderPageProviderDto provider) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ProviderManagePage(
          device: widget.device,
          providerId: provider.id,
          initialName: provider.name,
          setupClient: widget.providerSetupClient,
          usageCubit: _usageCubit ?? widget.usageCubit,
        ),
      ),
    );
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
      // Task 1277: the transcription row appears only when this Agent
      // advertises selectTranscriptionSource; the send rides the existing
      // dictation cubit for this device.
      final dictation = context.read<DictationCubit>();
      // Unregistered only in bare test harnesses; the app registers the
      // store at startup. Absent advertisement reads as unsupported.
      final supportsSelection = getIt.isRegistered<DeviceCapabilitiesStore>()
          ? getIt<DeviceCapabilitiesStore>().getForAgent(device.id).supportsDictationSourceSelection
          : false;
      await showAddProviderSheet(
        context: context,
        cubit: cubit,
        deviceName: device.name,
        tasks: tasks,
        supportsDictationSourceSelection: supportsSelection,
        onUseTranscriptionSource: (providerId, mode) =>
            dictation.selectTranscriptionSource(
              device: device,
              providerId: providerId,
              mode: mode,
            ),
      );
    } finally {
      await cubit.close();
    }
    if (mounted) await _load();
  }

  ProviderPageTaskDto? _taskFor(ProviderPageDto page, String ability) {
    for (final task in page.tasks) {
      if (task.ability == ability) return task;
    }
    return null;
  }

  List<ChatUsableProvider> _usableChatProviders(ProviderPageDto page) {
    final usable = <ChatUsableProvider>[];
    for (final provider in page.providers) {
      if (!provider.isInstance) continue;
      if (provider.state != 'ready' || !provider.chatEnabled) continue;
      final chatReady = provider.abilities.any(
        (ability) => ability.ability == 'chat' && ability.enabled && ability.executable,
      );
      if (!chatReady) continue;
      usable.add(
        ChatUsableProvider(
          id: provider.id,
          name: provider.name,
          place: provider.place,
        ),
      );
    }
    return usable;
  }

  Future<void> _openChatChangeSheet() async {
    final page = _page;
    if (page == null) return;
    final chatTask = _taskFor(page, 'chat');
    final client = widget.providerSetupClient ?? getIt<ProviderSetupClient>();
    final changed = await showChatChangeSheet(
      context,
      device: widget.device,
      client: client,
      providers: _usableChatProviders(page),
      currentProviderId: chatTask?.providerInstanceId,
      currentModel: chatTask?.model,
    );
    if (changed && mounted) await _load();
  }

  Future<void> _openTranscriptionChangeSheet() async {
    final cubit = context.read<DictationCubit>();
    final changed = await showTranscriptionChangeSheet(
      context,
      device: widget.device,
      cubit: cubit,
    );
    if (changed && mounted) await _load();
  }

  Future<void> _openSearchChangeSheet() async {
    final changed = await showSearchChangeSheet(
      context,
      device: widget.device,
      client: _settingsClient,
    );
    if (changed && mounted) await _load();
  }

  Future<void> _openSanadModelsPage() async {
    final cubit = context.read<DictationCubit>();
    await showSanadModelsPage(context, device: widget.device, cubit: cubit);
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
    final filters = _isOlderAgent ? const ['all', 'chat'] : const ['all', ...modelsPageFilterAbilities];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ModelsTasksSection(
          tasks: page.tasks,
          onOpenChat: () => unawaited(_openChatChangeSheet()),
          onOpenTranscription: () => unawaited(_openTranscriptionChangeSheet()),
          onOpenSearch: () => unawaited(_openSearchChangeSheet()),
        ),
        const SizedBox(height: 24),
        ModelsProvidersSection(
          device: widget.device,
          usageCubit: _usageCubit,
          providers: page.providers,
          activeFilter: _activeFilter,
          availableFilters: filters,
          onFilterChanged: (filter) => setState(() => _activeFilter = filter),
          onAddProvider: () => unawaited(_openAddProviderSheet()),
          onModels: () => unawaited(_openSanadModelsPage()),
          onManage: (provider) => unawaited(_openProviderManage(provider)),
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
        return SettingsCard.modelsPage(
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
      return const SettingsCard.modelsPage(
        child: LinearProgressIndicator(),
      );
    }
    final failover = settings.providerAutoFailover;
    return SettingsCard.modelsPage(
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
