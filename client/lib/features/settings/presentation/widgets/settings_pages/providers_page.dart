import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_flow.dart';
import 'package:sanad_client/features/settings/data/device_settings_client.dart';
import 'package:sanad_client/features/read_aloud/data/read_aloud_client.dart';
import 'package:sanad_client/features/read_aloud/presentation/read_aloud_cubit.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';
import 'package:sanad_client/features/settings/data/provider_page_client.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../settings_widgets.dart';
import 'models_chat_change_sheet.dart';
import 'models_page_widgets.dart';
import 'models_image_generation_change_sheet.dart';
import 'models_read_aloud_change_sheet.dart';
import 'models_search_change_sheet.dart';
import 'models_transcription_picker.dart';
import 'models_transcription_picker_ownership.dart';
import 'models_transcription_rows.dart';
import 'provider_manage_page.dart';

class ProvidersPage extends StatefulWidget {
  const ProvidersPage({
    super.key,
    required this.device,
    this.pageClient,
    this.settingsClient,
    this.providerSetupClient,
    this.usageCubit,
    this.readAloudClient,
    this.readAloudCubit,
  });

  final DeviceConfig device;
  final ProviderPageClient? pageClient;
  final DeviceSettingsClient? settingsClient;
  final ProviderSetupClient? providerSetupClient;
  final ProviderUsageCubit? usageCubit;

  /// Voice catalogue/sample transport for the read-aloud sheet; defaults
  /// to a client over the app connection coordinator.
  final ReadAloudClient? readAloudClient;

  /// The one app-scoped read-aloud owner for voice samples; defaults to
  /// the ambient provider when present.
  final ReadAloudCubit? readAloudCubit;

  @override
  State<ProvidersPage> createState() => _ProvidersPageState();
}

class _ProvidersPageState extends State<ProvidersPage> {
  late final ProviderPageClient _pageClient;
  late final DeviceSettingsClient _settingsClient;
  late final ProviderUsageCubit? _usageCubit;
  late final bool _ownsUsageCubit;
  late final ValueNotifier<DeviceConfig> _deviceScope;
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
  // The device whose page [_page] currently shows. A re-read for this
  // device is quiet: the content on screen (and with it the scroll
  // offset and the filter) stays while the new answer arrives.
  String? _pageDeviceId;
  TranscriptionPickerSession? _transcriptionSession;

  @override
  void initState() {
    super.initState();
    _pageClient = widget.pageClient ?? getIt<ProviderPageClient>();
    _settingsClient = widget.settingsClient ?? getIt<DeviceSettingsClient>();
    _deviceScope = ValueNotifier<DeviceConfig>(widget.device);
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
    _closeTranscriptionSession();
    if (_ownsUsageCubit) unawaited(_usageCubit!.close());
    _deviceScope.dispose();
    super.dispose();
  }

  void _closeTranscriptionSession() {
    final session = _transcriptionSession;
    _transcriptionSession = null;
    session?.close();
  }

  @override
  void didUpdateWidget(covariant ProvidersPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.device.id != widget.device.id) {
      _closeTranscriptionSession();
      _deviceScope.value = widget.device;
      _readAloudCubit?.stopSample();
      unawaited(_load());
    }
    if (!oldWidget.device.isOnline && widget.device.isOnline) {
      // The inspected device just reconnected: ask the transcription
      // status once so the row converges without opening Change.
      DictationCubit? cubit;
      try {
        cubit = context.read<DictationCubit>();
      } on ProviderNotFoundException {
        cubit = null;
      }
      if (cubit != null) {
        final device = widget.device;
        unawaited(
          cubit.refreshStatus(
            device,
            stillCurrent: () => mounted && widget.device.id == device.id,
          ),
        );
      }
    }
  }

  bool _isCurrentLoad(int generation, DeviceConfig device) =>
      mounted && generation == _loadGeneration && widget.device.id == device.id;

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    final device = widget.device;
    // Quiet when this device already has content on screen: keep it
    // mounted (scroll offset, filter and expanded parts survive) and
    // swap the new answer in place. The full loading view is only for
    // a device with no content yet or a device change.
    final quiet = _page != null && _pageDeviceId == device.id;
    if (mounted) {
      setState(() {
        _loading = !quiet;
        _offline = false;
        if (!quiet) _settings = null;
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
      if (snapshot == null) {
        // A failed quiet read keeps the content on screen; without
        // content the existing offline place shows instead.
        if (!quiet) {
          _offline = true;
          _page = null;
        }
      } else {
        _offline = false;
        _isOlderAgent = snapshot.page == null;
        _page = snapshot.page ?? ProviderPageDto.chatOnlyFromInstances(snapshot.instances);
        if (_pageDeviceId != device.id) _activeFilter = 'all';
        _pageDeviceId = device.id;
      }
    });
    // Usage loads after the page itself, through the cubit owner only:
    // one request per supported provider for this opening, covered or
    // not. Returning from a pushed page re-runs this load; already failed
    // rows are not silently retried (see the cubit).
    if (snapshot != null) {
      unawaited(
        _usageCubit?.onInstancesLoaded(
          agent: device,
          instanceIds: [
            for (final provider in _page!.providers)
              if (provider.isInstance) provider.id,
          ],
        ),
      );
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

  Future<void> _openAddProviderSheet({
    String? initialTemplateId,
    String? initialAbility,
  }) async {
    final client = widget.providerSetupClient ?? getIt<ProviderSetupClient>();
    final device = widget.device;
    final tasks = _page?.tasks ?? const <ProviderPageTaskDto>[];
    final cubit = ProviderSetupCubit(
      client: client,
      agent: device,
      addFlow: true,
    );
    try {
      if (!mounted) return;
      // Task 1277: the transcription row appears only when this Agent
      // advertises selectTranscriptionSource; the send rides the existing
      // dictation cubit for this device.
      // Unregistered only in bare test harnesses; the app registers the
      // store at startup. Absent advertisement reads as unsupported, and
      // the dictation cubit (absent in those harnesses) is read only when
      // the row it backs can actually appear.
      final supportsSelection = getIt.isRegistered<DeviceCapabilitiesStore>()
          ? getIt<DeviceCapabilitiesStore>().getForAgent(device.id).supportsDictationSourceSelection
          : false;
      final dictation = supportsSelection ? context.read<DictationCubit>() : null;
      await showAddProviderSheet(
        context: context,
        cubit: cubit,
        deviceName: device.name,
        tasks: tasks,
        initialTemplateId: initialTemplateId,
        initialAbility: initialAbility,
        supportsDictationSourceSelection: supportsSelection,
        onUseTranscriptionSource: dictation == null
            ? null
            : (providerId, mode) => dictation.selectTranscriptionSource(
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
      usageCubit: _usageCubit,
      deviceScope: _deviceScope,
    );
    if (changed && mounted) await _load();
  }

  Future<void> _openTranscriptionChangeSheet() async {
    if (_transcriptionSession != null) return;
    final device = widget.device;
    final cubit = context.read<DictationCubit>();
    final page = _page;
    late final TranscriptionPickerSession session;
    session = TranscriptionPickerSession(
      isStillCurrent: () => mounted && widget.device.id == device.id,
    );
    _transcriptionSession = session;
    final changed = await showTranscriptionPicker(
      context,
      device: device,
      cubit: cubit,
      fromSettings: true,
      pageClient: _pageClient,
      session: session,
      providers: page == null ? null : transcriptionProvidersForPage(page),
      showGroqAddKey:
          !_isOlderAgent &&
          page != null &&
          !page.providers.any((provider) => provider.templateId == 'groq'),
      onAddGroqKey: () => unawaited(
        _openAddProviderSheet(initialTemplateId: 'groq'),
      ),
      showDeepgramAddKey:
          !_isOlderAgent &&
          page != null &&
          !page.providers.any((provider) => provider.templateId == 'deepgram'),
      onAddDeepgramKey: () => unawaited(
        _openAddProviderSheet(initialTemplateId: 'deepgram'),
      ),
    );
    if (identical(_transcriptionSession, session)) _transcriptionSession = null;
    if (changed && mounted && widget.device.id == device.id) await _load();
  }

  Future<void> _openSearchChangeSheet() async {
    final changed = await showSearchChangeSheet(
      context,
      device: widget.device,
      client: _settingsClient,
      // The window is opened from the Models and Providers page itself, so
      // its gear only closes it.
    );
    if (changed && mounted) await _load();
  }

  Future<void> _openImageGenerationChangeSheet() async {
    final page = _page;
    final candidates = page?.imageCandidates ?? const <ProviderPageImageCandidateDto>[];
    final changed = await showImageGenerationChangeSheet(
      context,
      device: widget.device,
      client: _settingsClient,
      candidates: candidates,
      pageClient: _pageClient,
      usageCubit: _usageCubit ?? widget.usageCubit,
      onAddProvider: () => unawaited(_openAddProviderSheet(initialAbility: 'image_generation')),
      // The window is opened from the Models and Providers page itself, so
      // its gear only closes it.
    );
    if (changed && mounted) await _load();
  }

  ReadAloudCubit? get _readAloudCubit => widget.readAloudCubit ?? context.read<ReadAloudCubit?>();

  Future<void> _openReadAloudChangeSheet() async {
    final page = _page;
    final task = page == null ? null : _taskFor(page, 'read_aloud');
    final client = widget.readAloudClient ?? _readAloudCubit?.client ?? getIt<ReadAloudClient>();
    final device = widget.device;
    final changed = await showReadAloudChangeSheet(
      context,
      device: device,
      isCurrent: () => mounted && widget.device.id == device.id,
      client: client,
      cubit: _readAloudCubit,
      fromSettings: true,
      // A layout hint for opening the cached group, never the check mark.
      currentProviderId: task?.providerInstanceId ?? (task?.state == 'chosen' ? 'local' : ''),
      currentModel: task?.modelId ?? task?.model,
      onAddProvider: () => unawaited(_openAddProviderSheet(initialAbility: 'read_aloud')),
    );
    if (changed && mounted && widget.device.id == device.id) await _load();
  }

  Future<void> _openSanadModelsPage() async {
    // The Sanad provider's Models action opens the same one transcription
    // picker window as the task row, where the local catalog is listed first.
    await _openTranscriptionChangeSheet();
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
        // The row reads the dictation Cubit's answered projection first
        // (the same state the sheet and the microphone read); before any
        // answer for this device the Agent page projection owns the row.
        _buildTasksSection(context, page),
        const SizedBox(height: 24),
        ModelsProvidersSection(
          device: widget.device,
          usageCubit: _usageCubit,
          providers: page.providers,
          activeFilter: _activeFilter,
          availableFilters: filters,
          onFilterChanged: (filter) => setState(() => _activeFilter = filter),
          onAddProvider: () => unawaited(_openAddProviderSheet(initialAbility: 'all')),
          onModels: () => unawaited(_openSanadModelsPage()),
          onManage: (provider) => unawaited(_openProviderManage(provider)),
        ),
        const SizedBox(height: 20),
        _buildFailoverCard(context, l10n),
      ],
    );
  }

  Widget _buildTasksSection(BuildContext context, ProviderPageDto page) {
    Widget section(DictationModelStatus? answered) => ModelsTasksSection(
      tasks: page.tasks,
      answeredDictation: answered,
      onOpenChat: () => unawaited(_openChatChangeSheet()),
      onOpenTranscription: () => unawaited(_openTranscriptionChangeSheet()),
      onOpenSearch: () => unawaited(_openSearchChangeSheet()),
      onOpenImageGeneration: () => unawaited(_openImageGenerationChangeSheet()),
      onOpenReadAloud: () => unawaited(_openReadAloudChangeSheet()),
    );
    DictationCubit? cubit;
    try {
      cubit = context.read<DictationCubit>();
    } on ProviderNotFoundException {
      cubit = null;
    }
    if (cubit == null) return section(null);
    final dictationCubit = cubit;
    return BlocBuilder<DictationCubit, DictationState>(
      bloc: dictationCubit,
      builder: (context, state) => section(
        // Only a real status answer for this device outranks the Agent
        // page projection; a mere command never does.
        dictationCubit.answeredSourceDeviceId == widget.device.id ? state.model : null,
      ),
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
