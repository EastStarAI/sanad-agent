import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/provider_setup_flow.dart';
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
  ProviderPageDto? _page;
  DeviceSettingsSnapshot? _settings;
  bool _loading = true;
  bool _offline = false;
  bool _isOlderAgent = false;
  bool _settingsLoading = true;
  bool _settingsError = false;
  bool _savingFailover = false;
  String _activeFilter = 'all';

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

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _offline = false;
        _settingsLoading = true;
        _settingsError = false;
      });
    }
    final pageFuture = _readPage();
    final settingsFuture = _readSettings();
    final snapshot = await pageFuture;
    if (!mounted) return;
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
    if (!mounted) return;
    setState(() {
      _settingsLoading = false;
      _settingsError = settings == null;
      if (settings != null) _settings = settings;
    });
  }

  Future<ProviderPageSnapshot?> _readPage() async {
    try {
      return await _pageClient.load(widget.device);
    } catch (_) {
      return null;
    }
  }

  Future<DeviceSettingsSnapshot?> _readSettings() async {
    try {
      return await _settingsClient.load(widget.device);
    } catch (_) {
      return null;
    }
  }

  Future<void> _toggleFailover(bool enabled) async {
    if (_savingFailover) return;
    setState(() => _savingFailover = true);
    try {
      final value = await _settingsClient.update(widget.device, {
        'provider_auto_failover_enabled': enabled,
      });
      if (mounted) {
        setState(() {
          _settings = value;
          _settingsError = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _settingsError = true);
    } finally {
      if (mounted) setState(() => _savingFailover = false);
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
          usageCubit: widget.usageCubit,
        ),
      ),
    );
    if (mounted) await _load();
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
        (ability) =>
            ability.ability == 'chat' &&
            ability.enabled &&
            ability.executable,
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
    final filters = _isOlderAgent
        ? const ['all', 'chat']
        : const ['all', ...modelsPageFilterAbilities];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ModelsTasksSection(
          tasks: page.tasks,
          onOpenChat: () => unawaited(_openChatChangeSheet()),
          onOpenTranscription: () =>
              unawaited(_openTranscriptionChangeSheet()),
          onOpenSearch: () => unawaited(_openSearchChangeSheet()),
        ),
        const SizedBox(height: 24),
        ModelsProvidersSection(
          providers: page.providers,
          activeFilter: _activeFilter,
          availableFilters: filters,
          onFilterChanged: (filter) => setState(() => _activeFilter = filter),
          onAddProvider: () =>
              unawaited(_openProviderFlow(forcePicker: true)),
          onModels: () => unawaited(_openSanadModelsPage()),
          onManage: (provider) =>
              unawaited(_openProviderManage(provider)),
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
