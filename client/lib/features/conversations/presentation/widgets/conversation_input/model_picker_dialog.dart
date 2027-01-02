import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_options_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_model_group_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_runtime_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/open_add_provider.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';
import 'package:go_router/go_router.dart';
import 'package:sanad_client/core/navigation/app_routes.dart';

import 'model_brand_icon.dart';
import 'model_picture_badge.dart';
import 'model_picker_provider_usage.dart';

/// Established widget keys of one chat picker surface. Every caller keeps the
/// keys its tests and UI recipes already use; the shared picker defaults apply
/// when a slot is null.
class ModelPickerKeys {
  const ModelPickerKeys({
    this.refreshKey = const Key('model_picker_refresh_btn'),
    this.settingsKey = const Key('model_picker_settings_btn'),
    this.closeKey = const Key('model_picker_close_btn'),
    this.searchFieldKey = const Key('model_picker_search_input'),
    this.retryKey = const Key('model_picker_retry_btn'),
    this.errorKey,
    this.noProvidersKey,
    this.optionKey,
    this.recentKey,
    this.groupKey,
    this.loadMoreKey,
  });

  final Key? refreshKey;
  final Key? settingsKey;
  final Key? closeKey;
  final Key? searchFieldKey;
  final Key? retryKey;
  final Key? errorKey;
  final Key? noProvidersKey;

  /// Row key of a model under its provider.
  final Key Function(String providerId, String model)? optionKey;

  /// Row key of a recently used model.
  final Key Function(String model)? recentKey;

  /// Header key of one provider group.
  final Key Function(String providerId)? groupKey;

  /// Expand-row key of one provider group.
  final Key Function(String providerId)? loadMoreKey;

  /// The conversation picker keys.
  static const ModelPickerKeys conversation = ModelPickerKeys();

  Key optionFor(String providerId, String model) =>
      optionKey?.call(providerId, model) ?? Key('model_option_$model');

  Key recentFor(String model) => recentKey?.call(model) ?? Key('recent_model_option_$model');

  Key loadMoreFor(String providerId) =>
      loadMoreKey?.call(providerId) ?? Key('model_picker_load_more_$providerId');
}

/// One window for choosing the conversation's chat model, opened from the
/// composer, the provider notice, retry actions and the settings Change button.
///
/// It is built from the shared picker parts ([PickerWindow], [SliverPickerGroup],
/// [PickerRow], [PickerProviderHeader], [PickerUsageRing]): the window glass,
/// one sticky provider header, one row. Every provider and every model row shows
/// its brand mark; the chosen provider and its chosen model carry the one check,
/// and the chosen recently-used row is only tinted. A model's trailing sign
/// slot carries its picture badge (task 1430) when the Agent answered that
/// the model accepts images — no sign for no or unknown — before the check.
///
/// The catalog state lives in one [ProviderRuntimeCubit] per window, bound to
/// the device the window was opened for. The last answer per device is kept by
/// the injected catalog client and dropped by `DeviceCubit` when a device leaves
/// or on sign-out, so reopening shows those rows in the first frame behind the
/// thin 2 px updating line while it reads again. When the bound device changes
/// or goes away (or no longer matches [deviceScope]), the window closes.
class ModelPickerDialog extends StatefulWidget {
  const ModelPickerDialog({
    super.key,
    required this.onSelected,
    this.agent,
    this.deviceScope,
    this.activeProviderId,
    this.activeModelId,
    this.isSheet = false,
    this.openedFromProviderSettings = false,
    this.client,
    this.usageCubit,
    this.onAddProvider,
    this.title,
    this.searchHint,
    this.chosenSubtitle,
    this.note,
    this.providerOrder,
    this.windowKey,
    this.keys = ModelPickerKeys.conversation,
    this.errorText,
  });

  /// Called with the tapped provider and model; returning true closes the
  /// window (a settings save closes only after it succeeded).
  final Future<bool> Function(String providerId, String modelId) onSelected;

  /// The device the window is bound to for its whole life. Null targets the
  /// local daemon.
  final DeviceConfig? agent;

  /// The caller's current device for this window; the window closes when it no
  /// longer names the bound [agent] (a settings page whose inspected device
  /// changed, or a chip whose active device changed).
  final ValueListenable<DeviceConfig?>? deviceScope;
  final String? activeProviderId;
  final String? activeModelId;

  /// Phone presentation: shows the grab handle.
  final bool isSheet;

  /// Opened from the Models and Providers page itself: the gear only closes.
  final bool openedFromProviderSettings;

  /// The catalog client; defaults to the app's setup client.
  final ProviderSetupClient? client;

  final ProviderUsageCubit? usageCubit;

  /// Opener-owned Add provider action (the Settings chat sheet routes it
  /// through the Models and Providers page so the page re-reads); null opens
  /// the shared flow directly.
  final VoidCallback? onAddProvider;

  final String? title;
  final String? searchHint;

  /// Second line under the chosen model row (the settings sheet's "Used now").
  final String? chosenSubtitle;

  /// A note pinned under the list (the settings sheet's new-conversation note).
  final String? note;

  /// When set, only these providers are offered, in this order (the settings
  /// sheet's usable chat providers); null offers every chat-enabled provider
  /// ordered by last use.
  final List<String>? providerOrder;

  final Key? windowKey;
  final ModelPickerKeys keys;

  /// A failed-save message supplied by the caller (the settings sheet owns its
  /// save wording); the window's own error sits above it.
  final String? errorText;

  static IconData getProviderIconData(
    String providerId, {
    String? displayName,
    String? modelName,
  }) {
    final combined =
        '${providerId.toLowerCase()} ${displayName?.toLowerCase() ?? ''} ${modelName?.toLowerCase() ?? ''}';
    if (combined.contains('openai') || combined.contains('chatgpt') || combined.contains('gpt')) {
      return Symbols.smart_toy;
    }
    if (combined.contains('opencode')) {
      return Symbols.terminal;
    }
    if (combined.contains('deepseek')) {
      return Symbols.explore;
    }
    if (combined.contains('qwen') || combined.contains('alibaba')) {
      return Symbols.psychology_alt;
    }
    if (combined.contains('kimi') || combined.contains('moonshot')) {
      return Symbols.dark_mode;
    }
    if (combined.contains('anthropic') || combined.contains('claude')) {
      return Symbols.psychology;
    }
    if (combined.contains('google') || combined.contains('gemini')) {
      return Symbols.auto_awesome;
    }
    if (combined.contains('ollama') || combined.contains('local')) {
      return Symbols.terminal;
    }
    if (combined.contains('groq')) {
      return Symbols.bolt;
    }
    if (combined.contains('mistral') || combined.contains('codestral')) {
      return Symbols.air;
    }
    if (combined.contains('openrouter')) {
      return Symbols.hub;
    }
    if (combined.contains('bedrock') || combined.contains('aws')) {
      return Symbols.cloud;
    }
    if (combined.contains('azure')) {
      return Symbols.cloud_queue;
    }
    if (combined.contains('copilot') || combined.contains('github')) {
      return Symbols.code_blocks;
    }
    return Symbols.memory;
  }

  @override
  State<ModelPickerDialog> createState() => _ModelPickerDialogState();
}

class _ModelPickerDialogState extends State<ModelPickerDialog> {
  TextEditingController? _searchController;
  late final ProviderRuntimeCubit _runtime;
  late final bool Function() _ownsPicker;
  ProviderUsageCubit? _usage;
  late final DeviceConfig? _boundAgent;
  late final String _deviceKey;
  ValueListenable<DeviceConfig?>? _scopeListened;
  // The window's own route, kept while this context is still live: a scope
  // change can land while the tree is being torn down (the chip that owns
  // the scope disposes and nulls it), when looking the route up from a
  // deactivated context throws.
  ModalRoute<dynamic>? _route;
  DeviceCubit? _deviceCubit;
  StreamSubscription<DeviceState>? _deviceStates;
  bool _wasActive = false;
  bool _closing = false;

  String _query = '';
  final Set<String> _expandedProviderIds = {};
  int _focusedIndex = 0;
  List<({String providerId, String model})> _flatVisibleModels = [];
  bool _saving = false;
  String? _error;

  static String _keyFor(DeviceConfig? agent) => agent?.canonicalDeviceKey ?? 'local';

  static bool _represents(DeviceConfig a, DeviceConfig b) =>
      a.representsDeviceId(b.id) || b.representsDeviceId(a.id) || a.canonicalDeviceKey == b.canonicalDeviceKey;

  @override
  void initState() {
    super.initState();
    _boundAgent = widget.agent;
    _deviceKey = _keyFor(_boundAgent);
    _usage =
        widget.usageCubit ??
        (getIt.isRegistered<ProviderUsageCubit>() ? getIt<ProviderUsageCubit>() : null);
    final client = widget.client ?? getIt<ProviderSetupClient>();
    _ownsPicker = client.capturePickerOwnership(agent: _boundAgent);
    _runtime = ProviderRuntimeCubit(client: client, agent: _boundAgent);
    _scopeListened = widget.deviceScope;
    _scopeListened?.addListener(_onDeviceScopeChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onDeviceScopeChanged();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route ??= ModalRoute.of(context);
    _attachDeviceWatch();
  }

  void _attachDeviceWatch() {
    if (_deviceCubit != null) return;
    DeviceCubit? cubit;
    try {
      cubit = context.read<DeviceCubit>();
    } on ProviderNotFoundException {
      return;
    }
    _deviceCubit = cubit;
    final bound = _boundAgent;
    if (bound != null) {
      final state = cubit.state;
      if (state is DeviceActive && _represents(state.activeAgent, bound)) {
        _wasActive = true;
      }
    }
    _deviceStates = cubit.stream.listen(_onDeviceState);
    _onDeviceState(cubit.state);
  }

  bool _sameAsBound(DeviceConfig? other) {
    final bound = _boundAgent;
    if (other == null) return bound == null;
    if (bound == null) return false;
    return _represents(other, bound);
  }

  void _onDeviceScopeChanged() {
    final listenable = widget.deviceScope ?? _scopeListened;
    if (listenable == null || _closing) return;
    if (!_sameAsBound(listenable.value)) _closeForScopeChange();
  }

  void _onDeviceState(DeviceState state) {
    if (_closing) return;
    final bound = _boundAgent;
    if (bound == null) return;
    final active = state is DeviceActive ? state.activeAgent : null;
    if (active != null && _represents(active, bound)) {
      _wasActive = true;
      return;
    }
    final agents = state.authoritativeAgents;
    if (agents == null) return;
    if ((_wasActive && active != null) || !agents.any((agent) => _represents(agent, bound))) {
      _closeForScopeChange();
    }
  }

  void _closeForScopeChange() {
    if (_closing) return;
    _closing = true;
    // Close from the kept route after this frame, never by looking it up
    // now: the caller may be inside teardown (a disposed scope owner, or
    // the whole page going away), where this context is already deactivated.
    // Only this window's route is touched, and only while it is still
    // mounted and active.
    final route = _route;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || route == null || !route.isActive) return;
      final navigator = route.navigator;
      if (navigator == null) return;
      // Close this window and anything nested above it (e.g. its own
      // confirmation): popUntil stops at this route, so no route below it
      // is ever popped, then pop this route itself.
      navigator.popUntil((candidate) => identical(candidate, route));
      if (!route.isActive || !route.isCurrent) return;
      navigator.pop();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void didUpdateWidget(covariant ModelPickerDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.deviceScope != _scopeListened) {
      _scopeListened?.removeListener(_onDeviceScopeChanged);
      _scopeListened = widget.deviceScope;
      _scopeListened?.addListener(_onDeviceScopeChanged);
      _onDeviceScopeChanged();
    }
    // One window = one device: a new device prop closes this window instead of
    // swapping its catalog and save recipient in place.
    if (_keyFor(widget.agent) != _deviceKey) {
      _closeForScopeChange();
    }
  }

  @override
  void dispose() {
    _scopeListened?.removeListener(_onDeviceScopeChanged);
    unawaited(_deviceStates?.cancel());
    _searchController?.dispose();
    unawaited(_runtime.close());
    super.dispose();
  }

  TextEditingController get _search => _searchController ??= TextEditingController();

  Future<void> _select(String providerId, String model) async {
    if (_saving || _closing) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final close = await widget.onSelected(providerId, model);
      if (!mounted || _closing) return;
      if (close) {
        Navigator.of(context).pop(true);
        return;
      }
      setState(() => _saving = false);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = AppLocalizations.of(context)!.modelsChangeSaveFailed;
      });
    }
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    final isDownOrRepeat = event is KeyDownEvent || event is KeyRepeatEvent;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      if (isDownOrRepeat && _flatVisibleModels.isNotEmpty) {
        setState(() {
          _focusedIndex = (_focusedIndex + 1).clamp(0, _flatVisibleModels.length - 1);
        });
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      if (isDownOrRepeat && _flatVisibleModels.isNotEmpty) {
        setState(() {
          _focusedIndex = (_focusedIndex - 1).clamp(0, _flatVisibleModels.length - 1);
        });
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter) {
      if (event is KeyDownEvent &&
          !_saving &&
          _flatVisibleModels.isNotEmpty &&
          _focusedIndex >= 0 &&
          _focusedIndex < _flatVisibleModels.length) {
        final target = _flatVisibleModels[_focusedIndex];
        unawaited(_select(target.providerId, target.model));
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  bool get _canAddProvider => canOpenAddProvider(_boundAgent, client: widget.client);

  void _addProvider() {
    _onDeviceScopeChanged();
    if (_deviceCubit case final devices?) _onDeviceState(devices.state);
    if (_closing || !_ownsPicker() || !_canAddProvider) return;
    final callback = widget.onAddProvider;
    if (callback != null) {
      final route = _route ?? ModalRoute.of(context);
      if (route != null && route.isCurrent) {
        Navigator.of(context).pop();
        callback();
      }
      return;
    }
    unawaited(
      openAddProvider(
        context,
        device: _boundAgent,
        initialAbility: 'chat',
        client: widget.client,
        closePicker: true,
      ),
    );
  }

  Widget? _addProviderSliver(AppLocalizations l10n) {
    if (!_canAddProvider) return null;
    return SliverToBoxAdapter(
      child: PickerAddProviderRow(
        key: const Key('model_picker_add_provider'),
        label: l10n.modelsAddProvider,
        onTap: _addProvider,
      ),
    );
  }

  void _openProviderSettings() {
    if (widget.openedFromProviderSettings) {
      Navigator.of(context).pop();
      return;
    }
    final router = GoRouter.of(context);
    final location = Uri(path: AppRoutes.settings, queryParameters: {
      'section': 'providers',
      if (_boundAgent case final agent?) 'device_id': agent.id,
    });
    Navigator.of(context).pop();
    unawaited(router.push(location.toString()));
  }

  @override
  Widget build(BuildContext context) {
    final usage = _usage;
    return MultiBlocProvider(
      providers: [
        BlocProvider<ProviderRuntimeCubit>.value(value: _runtime),
        if (usage != null) BlocProvider<ProviderUsageCubit>.value(value: usage),
      ],
      child: BlocListener<ProviderRuntimeCubit, ProviderRuntimeState>(
        listenWhen: (prev, next) => prev.groups != next.groups && next.groups.isNotEmpty,
        listener: (context, state) {
          final usageCubit = _usage;
          if (usageCubit == null) return;
          unawaited(
            usageCubit.onInstancesLoaded(
              agent: _boundAgent,
              instanceIds: state.groups.map((g) => g.providerId).toList(),
            ),
          );
        },
        child: Focus(
          onKeyEvent: _onKeyEvent,
          child: KeyedSubtree(
            key: widget.windowKey,
            child: BlocBuilder<ProviderRuntimeCubit, ProviderRuntimeState>(
              builder: (context, state) => _buildWindow(context, state),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildWindow(BuildContext context, ProviderRuntimeState state) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final keys = widget.keys;
    return PickerWindow(
      key: ValueKey('model_picker_$_deviceKey'),
      isSheet: widget.isSheet,
      fitContent: widget.isSheet,
      title: Text(
        widget.title ?? l10n.selectModel,
        style: theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.onSurface),
      ),
      onRefresh: () => unawaited(_runtime.refreshModels()),
      isRefreshing: state.loading,
      isUpdating: state.isRefreshing,
      refreshTooltip: state.loading || state.isRefreshing ? l10n.refreshingModels : l10n.refreshModels,
      refreshKey: keys.refreshKey ?? const Key('picker_window_refresh_btn'),
      onSettings: _openProviderSettings,
      settingsTooltip: l10n.configureProviders,
      settingsKey: keys.settingsKey ?? const Key('picker_window_settings_btn'),
      closeKey: keys.closeKey ?? const Key('picker_window_close_btn'),
      searchHint: widget.searchHint ?? l10n.searchModels,
      searchController: _search,
      searchFieldKey: keys.searchFieldKey,
      onSearchChanged: (value) => setState(() {
        _query = value.trim().toLowerCase();
        _focusedIndex = 0;
      }),
      footer: widget.note == null
          ? null
          : Text(
              widget.note!,
              style: TextStyle(
                color: AppGlass.mutedInk(context),
                fontSize: 12.5,
                height: 1.7,
              ),
            ),
      slivers: _buildSlivers(context, state),
    );
  }

  List<Widget> _buildSlivers(BuildContext context, ProviderRuntimeState state) {
    final l10n = AppLocalizations.of(context)!;
    final keys = widget.keys;
    final theme = Theme.of(context);
    final mutedStyle = TextStyle(
      color: AppGlass.mutedInk(context),
      fontSize: 13,
      height: 1.5,
    );

    final errorText = _error ?? widget.errorText;
    final topSlivers = <Widget>[
      if (errorText != null)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              errorText,
              style: TextStyle(color: theme.colorScheme.error, fontSize: 12.5, height: 1.5),
            ),
          ),
        ),
    ];

    if (widget.providerOrder != null && widget.providerOrder!.isEmpty) {
      _flatVisibleModels = [];
      return [
        ...topSlivers,
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Text(
              l10n.modelsChangeNoUsableProviders,
              key: keys.noProvidersKey,
              textAlign: TextAlign.center,
              style: mutedStyle,
            ),
          ),
        ),
        if (_addProviderSliver(l10n) case final add?) add,
      ];
    }
    if (state.loading && !state.hasAnswer) {
      _flatVisibleModels = [];
      return [
        ...topSlivers,
        const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 36),
            child: Center(
              child: AppProgressIndicator(key: Key('model_picker_loading'), strokeWidth: 2),
            ),
          ),
        ),
      ];
    }
    if (state.error != null && !state.hasAnswer) {
      _flatVisibleModels = [];
      return [
        ...topSlivers,
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.modelsChangeLoadError,
                  key: keys.errorKey,
                  textAlign: TextAlign.center,
                  style: mutedStyle,
                ),
                const SizedBox(height: 12),
                Center(
                  child: OutlinedButton(
                    key: keys.retryKey,
                    onPressed: () => unawaited(_runtime.refreshModels()),
                    child: Text(l10n.retry),
                  ),
                ),
              ],
            ),
          ),
        ),
      ];
    }

    final groups = _orderedGroups(state);
    final recent = _query.isNotEmpty
        ? const <RecentModelDto>[]
        : state.recent.where((recent) => widget.providerOrder == null || groups.any(
            (group) => group.providerId == recent.instanceId && group.models.models.contains(recent.modelId),
          )).take(5).toList();

    final flatList = <({String providerId, String model})>[];
    for (final r in recent) {
      flatList.add((providerId: r.instanceId, model: r.modelId));
    }
    for (final group in groups) {
      final sortedModels = _sortedModels(group, state.recent);
      final isExpanded = _expandedProviderIds.contains(group.providerId);
      final models = (_query.isNotEmpty || isExpanded) ? sortedModels : sortedModels.take(5);
      for (final m in models) {
        flatList.add((providerId: group.providerId, model: m));
      }
    }
    _flatVisibleModels = flatList;

    if (groups.isEmpty && recent.isEmpty) {
      final String message;
      if (_query.isNotEmpty) {
        message = l10n.noModelsMatch(_query);
      } else if (widget.providerOrder != null) {
        message = l10n.providerSetupNoModels;
      } else {
        message = l10n.noConfiguredProviders;
      }
      return [
        ...topSlivers,
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: mutedStyle,
            ),
          ),
        ),
        if (_addProviderSliver(l10n) case final add?) add,
      ];
    }

    final slivers = <Widget>[...topSlivers];
    if (recent.isNotEmpty) {
      slivers.add(SliverToBoxAdapter(child: _recentHeader(context)));
      slivers.add(
        SliverPickerGroup(
          itemCount: recent.length,
          itemBuilder: (context, index) => _buildRecentRow(context, state, recent, index),
        ),
      );
    }

    for (final group in groups) {
      final totalCount = _totalCountOf(state.groups, group);
      final sortedModels = _sortedModels(group, state.recent);
      final isExpanded = _expandedProviderIds.contains(group.providerId);
      final hasMore = totalCount > 5;

      final List<String> modelsToShow;
      final String? expandLabel;
      final IconData expandIcon;
      if (_query.isNotEmpty) {
        modelsToShow = sortedModels;
        expandLabel = null;
        expandIcon = Icons.expand_more;
      } else if (isExpanded) {
        modelsToShow = sortedModels;
        expandLabel = hasMore ? l10n.showLess : null;
        expandIcon = Icons.expand_less;
      } else {
        modelsToShow = sortedModels.take(5).toList();
        expandLabel = hasMore ? l10n.loadMoreModels(totalCount - 5) : null;
        expandIcon = Icons.expand_more;
      }

      final shownCount = modelsToShow.length;
      final countLabel = shownCount < totalCount ? l10n.pickerCountOf(shownCount, totalCount) : '$totalCount';

      slivers.add(
        SliverPickerGroup(
          headerName: group.displayName,
          headerKey: widget.keys.groupKey?.call(group.providerId),
          headerIcon: ModelBrandIcon(
            providerId: group.providerId,
            displayName: group.displayName,
            size: 18,
          ),
          headerSelected: _isChosenProvider(group.providerId),
          headerErrorSlot: group.runtimeReady
              ? null
              : Icon(Icons.error_outline, size: 14, color: theme.colorScheme.error),
          headerUsageSlot: _usage == null
              ? null
              : ModelPickerProviderUsage(providerId: group.providerId, agent: _boundAgent),
          headerCountLabel: countLabel,
          itemCount: modelsToShow.length,
          itemBuilder: (context, index) => _buildModelRow(context, group, modelsToShow[index]),
          expandLabel: expandLabel,
          expandIcon: expandIcon,
          onExpandTap: expandLabel == null
              ? null
              : () => setState(() {
                  if (_expandedProviderIds.contains(group.providerId)) {
                    _expandedProviderIds.remove(group.providerId);
                  } else {
                    _expandedProviderIds.add(group.providerId);
                  }
                }),
          expandKey: expandLabel == null || isExpanded
              ? null
              : widget.keys.loadMoreFor(group.providerId),
        ),
      );
    }
    if (_addProviderSliver(l10n) case final add?) slivers.add(add);
    slivers.add(SliverToBoxAdapter(child: SizedBox(height: widget.isSheet ? 20 : 12)));
    return slivers;
  }

  int _totalCountOf(List<ProviderModelGroupDto> original, ProviderModelGroupDto group) {
    for (final g in original) {
      if (g.providerId == group.providerId) return g.models.models.length;
    }
    return group.models.models.length;
  }

  List<ProviderModelGroupDto> _orderedGroups(ProviderRuntimeState state) {
    final order = widget.providerOrder;
    if (order != null) {
      final filtered = _filteredGroups(state.groups);
      final offered = [
        for (final id in order)
          for (final g in filtered)
            if (g.providerId == id && g.runtimeReady) g,
      ];
      // The chosen provider comes first without reordering the others.
      final chosen = widget.activeProviderId?.trim();
      if (chosen == null || chosen.isEmpty) return offered;
      final index = offered.indexWhere((g) => g.providerId == chosen);
      if (index <= 0) return offered;
      return [offered[index], ...offered.sublist(0, index), ...offered.sublist(index + 1)];
    }
    return _sortGroupsByRecency(_filteredGroups(state.groups), state.recent);
  }

  List<ProviderModelGroupDto> _sortGroupsByRecency(
    List<ProviderModelGroupDto> groups,
    List<RecentModelDto> recentList,
  ) {
    final sortedGroups = List<ProviderModelGroupDto>.from(groups);
    final providerRecency = <String, int>{};
    for (int i = 0; i < recentList.length; i++) {
      final pId = recentList[i].instanceId;
      if (!providerRecency.containsKey(pId)) {
        providerRecency[pId] = i;
      }
    }

    final originalIndices = {for (int i = 0; i < groups.length; i++) groups[i].providerId: i};

    sortedGroups.sort((a, b) {
      final indexA = providerRecency[a.providerId] ?? 1000000;
      final indexB = providerRecency[b.providerId] ?? 1000000;
      if (indexA == indexB) {
        final origA = originalIndices[a.providerId] ?? 0;
        final origB = originalIndices[b.providerId] ?? 0;
        return origA.compareTo(origB);
      }
      return indexA.compareTo(indexB);
    });

    return sortedGroups;
  }

  List<String> _sortedModels(ProviderModelGroupDto group, List<RecentModelDto> recentList) {
    final models = group.models.models;
    final providerRecentModels = recentList
        .where((r) => r.instanceId == group.providerId)
        .map((r) => r.modelId)
        .toSet()
        .toList();

    final existingRecent = providerRecentModels.where((m) => models.contains(m)).toList();
    final otherModels = models.where((m) => !existingRecent.contains(m)).toList();

    return [...existingRecent, ...otherModels];
  }

  List<ProviderModelGroupDto> _filteredGroups(List<ProviderModelGroupDto> groups) {
    if (_query.isEmpty) return groups;
    final result = <ProviderModelGroupDto>[];
    for (final g in groups) {
      final matching = g.models.models.where((m) => m.toLowerCase().contains(_query)).toList();
      if (matching.isNotEmpty) {
        result.add(
          ProviderModelGroupDto(
            providerId: g.providerId,
            displayName: g.displayName,
            runtimeReady: g.runtimeReady,
            models: ModelOptionsDto(
              providerId: g.models.providerId,
              models: matching,
              selectedModel: g.models.selectedModel,
              authenticated: g.models.authenticated,
              authType: g.models.authType,
              keyEnv: g.models.keyEnv,
              warning: g.models.warning,
              source: g.models.source,
            ),
            liveFetchFailed: g.liveFetchFailed,
          ),
        );
      }
    }
    return result;
  }

  bool _isChosenModel(String providerId, String model) {
    if (!_isChosenProvider(providerId)) return false;
    final activeModel = widget.activeModelId!.trim().toLowerCase();
    final prefix = '${providerId.toLowerCase()}/';
    final cleanModel = activeModel.startsWith(prefix) ? activeModel.substring(prefix.length) : activeModel;
    return model.toLowerCase() == cleanModel;
  }

  bool _isChosenProvider(String providerId) =>
      widget.activeModelId?.trim().isNotEmpty == true &&
      widget.activeProviderId?.trim().toLowerCase() == providerId.toLowerCase();

  bool _isFocused(String providerId, String model) =>
      _flatVisibleModels.isNotEmpty &&
      _focusedIndex >= 0 &&
      _focusedIndex < _flatVisibleModels.length &&
      _flatVisibleModels[_focusedIndex].providerId == providerId &&
      _flatVisibleModels[_focusedIndex].model == model;

  Widget _recentHeader(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.history, size: 14, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Text(
            AppLocalizations.of(context)!.recentlyUsed,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  /// The trailing signs of one model row (task 1430): the picture badge when
  /// the Agent answered image=yes for this model, nothing for no or unknown.
  /// A second sign later joins the same row beside the badge.
  Widget? _modelSigns(ProviderModelGroupDto? group, String modelId) {
    if (group?.modelInputKinds[modelId]?['image'] != true) return null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [ModelPictureBadge(key: Key('model_picture_badge_$modelId'))],
    );
  }

  ProviderModelGroupDto? _groupOf(ProviderRuntimeState state, String providerId) {
    for (final group in state.groups) {
      if (group.providerId == providerId) return group;
    }
    return null;
  }

  Widget _buildRecentRow(
    BuildContext context,
    ProviderRuntimeState state,
    List<RecentModelDto> recent,
    int index,
  ) {
    final item = recent[index];
    final label = item.instanceDisplayName != null
        ? '${item.instanceDisplayName} / ${item.modelId}'
        : item.modelId;
    return PickerRow(
      key: widget.keys.recentFor(item.modelId),
      title: label,
      centerSingleLine: true,
      leading: ModelBrandIcon(
        providerId: item.instanceId,
        displayName: item.instanceDisplayName,
        modelName: item.modelId,
        size: 20,
      ),
      trailing: _modelSigns(_groupOf(state, item.instanceId), item.modelId),
      // The recently used chosen row is only tinted; the one check stays on
      // the chosen model under its provider.
      selected: _isChosenModel(item.instanceId, item.modelId),
      showCheck: false,
      highlighted: _isFocused(item.instanceId, item.modelId),
      enabled: !_saving,
      onTap: _saving ? null : () => unawaited(_select(item.instanceId, item.modelId)),
    );
  }

  Widget _buildModelRow(BuildContext context, ProviderModelGroupDto group, String model) {
    final isSelected = _isChosenModel(group.providerId, model);
    return PickerRow(
      key: widget.keys.optionFor(group.providerId, model),
      title: model,
      titleKey: Key('model_title_$model'),
      centerSingleLine: true,
      subtitle: isSelected ? widget.chosenSubtitle : null,
      leading: ModelBrandIcon(
        providerId: group.providerId,
        displayName: group.displayName,
        modelName: model,
        size: 20,
      ),
      trailing: _modelSigns(group, model),
      selected: isSelected,
      highlighted: _isFocused(group.providerId, model),
      enabled: !_saving,
      onTap: _saving ? null : () => unawaited(_select(group.providerId, model)),
    );
  }
}

@visibleForTesting
int modelPickerVisibleSectionCount({
  required int groupCount,
  required int recentCount,
}) => groupCount + (recentCount > 0 ? recentCount + 1 : 0);
