import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/core/navigation/app_routes.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/model_brand_icon.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/read_aloud/data/read_aloud_client.dart';
import 'package:sanad_client/features/read_aloud/domain/read_aloud_catalogue.dart';
import 'package:sanad_client/features/read_aloud/presentation/read_aloud_cubit.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';

import 'models_change_shell.dart';
import 'models_read_aloud_change_sheet.dart';
import 'models_read_aloud_local_group.dart';
import 'models_read_aloud_package_follow.dart';
import 'models_read_aloud_row_specs.dart';

const _localProviderId = 'local';

String _codeOf(Object error) => error is DeviceCommandException ? (error.code ?? 'failed') : 'failed';

/// The read-aloud voice window (card 885): every provider with its models
/// and voices in one place. The chosen provider and its chosen model (or
/// voice) carry the one check each; the chosen model's voices open at the
/// start and come into view. It opens on the last answer read for this
/// device from [ReadAloudClient] and reads the list again quietly.
class ReadAloudVoiceWindow extends StatefulWidget {
  const ReadAloudVoiceWindow({
    super.key,
    required this.device,
    required this.client,
    required this.isCurrent,
    required this.cubit,
    required this.isSheet,
    required this.fromSettings,
    required this.currentProviderId,
    required this.currentModel,
    required this.currentVoice,
    required this.onAddProvider,
  });

  final DeviceConfig device;
  final ReadAloudClient client;
  final bool Function() isCurrent;
  final ReadAloudCubit? cubit;
  final bool isSheet;
  final bool fromSettings;
  final String? currentProviderId;
  final String? currentModel;
  final String? currentVoice;
  final VoidCallback? onAddProvider;

  @override
  State<ReadAloudVoiceWindow> createState() => _ReadAloudVoiceWindowState();
}

class _ReadAloudVoiceWindowState extends State<ReadAloudVoiceWindow> {
  ReadAloudCatalogue? _catalogue;
  bool _firstLoad = true;
  bool _updating = false;
  bool _offline = false;
  String? _listErrorCode;
  String? _errorCode;
  String? _selecting;
  String _query = '';
  final Set<String> _expanded = {};
  final Map<String, List<ReadAloudVoice>> _voices = {};
  final Set<String> _loadingVoices = {};
  final Map<String, String> _voiceErrors = {};
  final ReadAloudPackageFollow _package = ReadAloudPackageFollow();
  int _generation = 0;
  final ScrollController _scroll = ScrollController();
  final GlobalKey _chosenRowKey = GlobalKey();
  bool _revealScheduled = false;
  bool _revealed = false;
  late final int _pickerSession;

  bool get _isCurrent => widget.isCurrent() && widget.client.pickerSession == _pickerSession;
  late bool _choicePending = widget.fromSettings;
  late final _openingChoice = widget.currentProviderId == ''
      ? null
      : (
          providerId: widget.currentProviderId ?? _localProviderId,
          model: widget.currentModel,
          voice: widget.currentVoice,
        );
  late StoredReadAloudChoice? _choice = widget.fromSettings ? null : _openingChoice;

  Future<void> _readChoice() async {
    final choice = await widget.client.storedChoice(widget.device);
    if (!mounted || !_isCurrent) return;
    setState(() {
      _choicePending = false;
      final changed = _choice != choice;
      _choice = choice;
      if (_catalogue case final catalogue? when changed) _openChosenModel(catalogue);
    });
    _scheduleReveal();
  }

  static String _key(String providerId, String modelId) => '$providerId|$modelId';

  @override
  void initState() {
    super.initState();
    _pickerSession = widget.client.pickerSession;
    final cached = widget.client.catalogueFor(widget.device.id);
    if (cached != null) {
      _catalogue = cached;
      _firstLoad = false;
      _seedVoices(cached);
      _openChosenModel(cached);
    }
    _package.attach(
      device: widget.device,
      client: widget.client,
      isCurrent: () => _isCurrent,
      onChanged: () {
        if (mounted) setState(() {});
      },
      onSettled: _settlePackage,
      seed: cached?.local?.install,
    );
    _scheduleReveal();
    unawaited(_load());
    if (_choicePending) unawaited(_readChoice());
  }

  @override
  void dispose() {
    _generation++;
    _package.dispose();
    _stopSample();
    _scroll.dispose();
    super.dispose();
  }

  String? get _chosenProviderId {
    final id = _choice?.providerId.trim();
    return id == null || id.isEmpty ? null : id;
  }

  String? get _chosenModelId {
    final model = _choice?.model?.trim() ?? '';
    return model.isEmpty ? null : model;
  }

  String? get _chosenVoiceId {
    final voice = _choice?.voice?.trim() ?? '';
    return voice.isEmpty ? null : voice;
  }

  String? _chosenModelKey(ReadAloudCatalogue? catalogue, {bool openingHint = false}) {
    final providerId = openingHint ? _openingChoice?.providerId : _chosenProviderId;
    if (catalogue == null || providerId == null) return null;
    final stored = openingHint ? _openingChoice?.model : _chosenModelId;
    if (stored != null) return _key(providerId, stored);
    if (providerId == _localProviderId) {
      final local = catalogue.local;
      return local == null || local.models.isEmpty ? null : _key(providerId, local.models.first.id);
    }
    for (final provider in catalogue.providers) {
      if (provider.id != providerId) continue;
      if (provider.defaultModel != null) return _key(providerId, provider.defaultModel!);
      if (provider.models.length == 1) return _key(providerId, provider.models.single.id);
    }
    return null;
  }

  void _seedVoices(ReadAloudCatalogue catalogue) {
    for (final provider in catalogue.providers) {
      for (final model in provider.models) {
        final key = _key(provider.id, model.id);
        if (_voices.containsKey(key)) continue;
        final cached = widget.client.voicesFor(widget.device.id, provider.id, model.id);
        if (cached != null) _voices[key] = cached;
      }
    }
  }

  void _openChosenModel(ReadAloudCatalogue catalogue) {
    final key = _chosenModelKey(catalogue, openingHint: _choicePending);
    if (key != null) _expanded.add(key);
  }

  /// A settled package change re-reads the catalogue, then refreshes this
  /// device's capabilities: the conversation scope re-asks `read_aloud.state`
  /// over the cloud route and re-reads the declared capability over the
  /// local one, so the read button follows a delete or install at once.
  Future<void> _settlePackage() async {
    await _load();
    if (mounted) await _refreshAvailability();
  }

  Future<void> _refreshAvailability() async {
    final DeviceCapabilitiesCubit capabilities;
    try {
      capabilities = context.read<DeviceCapabilitiesCubit>();
    } on ProviderNotFoundException {
      return;
    }
    try {
      await capabilities.ensureFreshForAgent(widget.device, force: true);
    } on Object {
      // A failed refresh leaves the last known availability in place.
    }
  }

  Future<void> _load() async {
    final generation = ++_generation;
    if (!mounted) return;
    final hasCatalogue = _catalogue != null;
    setState(() {
      _updating = hasCatalogue;
      _errorCode = null;
      _loadingVoices.clear();
      if (!hasCatalogue) {
        _firstLoad = true;
        _offline = false;
        _listErrorCode = null;
      }
    });
    if (!widget.client.isLive(widget.device)) {
      if (!mounted || generation != _generation || !_isCurrent) return;
      setState(() {
        _updating = false;
        if (_catalogue == null) {
          _firstLoad = false;
          _offline = true;
        }
      });
      return;
    }
    try {
      final payload = await widget.client.options(widget.device);
      if (!mounted || generation != _generation || !_isCurrent) return;
      final catalogue = parseReadAloudCatalogue(payload);
      widget.client.rememberCatalogue(widget.device.id, catalogue);
      _seedVoices(catalogue);
      setState(() {
        _catalogue = catalogue;
        _package.syncCatalogue(catalogue.local);
        _firstLoad = false;
        _updating = false;
        _offline = false;
        _listErrorCode = null;
        if (!hasCatalogue) _openChosenModel(catalogue);
      });
      _scheduleReveal();
      await _loadVoices(generation, refresh: hasCatalogue);
    } on Object catch (error) {
      if (!mounted || generation != _generation || !_isCurrent) return;
      setState(() {
        _updating = false;
        _firstLoad = false;
        // A failed quiet read keeps the list already on screen.
        if (_catalogue == null) _listErrorCode = _codeOf(error);
      });
    }
  }

  Future<void> _loadVoices(int generation, {bool refresh = false, String? only}) async {
    final catalogue = _catalogue;
    if (catalogue == null) return;
    final chosenKey = _chosenModelKey(catalogue);
    final keys = <(String, String)>[];
    for (final provider in catalogue.providers) {
      for (final model in provider.models) {
        final key = _key(provider.id, model.id);
        if (only != null) {
          if (key == only) keys.add((provider.id, model.id));
          continue;
        }
        if (!refresh && _voices.containsKey(key)) continue;
        keys.add((provider.id, model.id));
      }
    }
    if (chosenKey != null) {
      final index = keys.indexWhere((entry) => _key(entry.$1, entry.$2) == chosenKey);
      if (index > 0) keys.insert(0, keys.removeAt(index));
    }
    for (final (providerId, modelId) in keys) {
      if (!mounted || generation != _generation || !_isCurrent) return;
      final key = _key(providerId, modelId);
      if (_loadingVoices.contains(key)) continue;
      if (!widget.client.isLive(widget.device)) {
        if (!_voices.containsKey(key)) setState(() => _voiceErrors[key] = 'offline');
        continue;
      }
      setState(() {
        _loadingVoices.add(key);
        _voiceErrors.remove(key);
      });
      try {
        final payload = await widget.client.voices(widget.device, providerId, modelId);
        if (!mounted || generation != _generation || !_isCurrent) return;
        final voices = parseReadAloudVoices(payload['voices']);
        widget.client.rememberVoices(widget.device.id, providerId, modelId, voices);
        setState(() {
          _voices[key] = voices;
          _loadingVoices.remove(key);
        });
        if (key == chosenKey) _scheduleReveal();
      } on Object catch (error) {
        if (!mounted || generation != _generation || !_isCurrent) return;
        setState(() {
          _loadingVoices.remove(key);
          if (!_voices.containsKey(key)) _voiceErrors[key] = _codeOf(error);
        });
      }
    }
  }

  bool get _localChosen => _chosenProviderId == _localProviderId;

  Future<void> _confirmDeleteLocal() async {
    if (_package.busy || !_isCurrent) return;
    final l10n = AppLocalizations.of(context)!;
    final local = _catalogue?.local;
    final size = modelsChangeByteLabel(l10n, local?.installedBytes ?? local?.downloadBytes);
    final chosen = _localChosen;
    final confirmed = await showDialog<bool>(
      context: context,
      barrierColor: AppGlass.barrier,
      builder: (dialogContext) => GlassAlertDialog(
        title: Text(l10n.modelsReadAloudDeleteTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(chosen ? l10n.modelsReadAloudDeleteChosenConfirm : l10n.modelsReadAloudDeleteConfirm),
            if (size != null) ...[const SizedBox(height: 8), Text(size)],
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: Text(l10n.cancel)),
          TextButton(
            key: ModelsChangeKeys.readAloudLocalDeleteConfirm,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || !_isCurrent) return;
    setState(() => _errorCode = null);
    final failure = await _package.delete();
    if (!mounted || failure == null) return;
    setState(() => _errorCode = failure);
  }

  Widget? _localDeleteButton(AppLocalizations l10n) {
    final colors = ModelsChangeColors.of(context);
    return IconButton(
      key: ModelsChangeKeys.readAloudLocalDelete,
      tooltip: l10n.delete,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 24, height: 36),
      onPressed: _package.busy ? null : () => unawaited(_confirmDeleteLocal()),
      icon: Icon(Symbols.delete, size: 20, color: colors.muted),
    );
  }

  void _toggleModel(String providerId, String modelId) {
    if (!_isCurrent) return;
    _stopSample();
    final key = _key(providerId, modelId);
    setState(() {
      if (_expanded.contains(key)) {
        _expanded.remove(key);
      } else {
        _expanded.add(key);
      }
    });
    if (_expanded.contains(key) && !_voices.containsKey(key) && !_loadingVoices.contains(key)) {
      unawaited(_loadVoices(_generation, only: key));
    }
  }

  Future<void> _selectVoice(String providerId, ReadAloudModel model, ReadAloudVoice voice) async {
    if (_selecting != null || !_isCurrent) return;
    setState(() {
      _selecting = '${_key(providerId, model.id)}|${voice.id}';
      _errorCode = null;
    });
    try {
      final answer = await widget.client.select(
        widget.device,
        providerId: providerId,
        model: model.id,
        voice: voice.id,
      );
      if (!mounted || !_isCurrent || ModalRoute.of(context)?.isCurrent != true) return;
      if (answer['provider_id'] != providerId || answer['model'] != model.id || answer['voice'] != voice.id) {
        throw DeviceCommandException('Selection did not match.', code: 'provider_changed');
      }
      unawaited(_refreshAvailability());
      Navigator.of(context).pop(true);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _selecting = null;
        _errorCode = _codeOf(error);
      });
    }
  }

  void _toggleSample(String providerId, String modelId, ReadAloudVoice voice) {
    final cubit = widget.cubit;
    if (cubit == null || !_isCurrent) return;
    final sampleKey = '$providerId|$modelId|${voice.id}';
    if (cubit.state.sampleVoice == sampleKey) {
      cubit.stopSample();
      return;
    }
    setState(() => _errorCode = null);
    final refused = cubit.startSample(
      device: widget.device,
      providerId: providerId,
      model: modelId,
      voice: voice.id,
      language: readAloudSampleLanguage(Localizations.localeOf(context).languageCode, voice),
    );
    if (refused != null && mounted) {
      setState(() => _errorCode = refused);
    }
  }

  void _stopSample() {
    final cubit = widget.cubit;
    if (cubit != null && cubit.state.sampleVoice != null) cubit.stopSample();
  }

  void _addProvider() {
    Navigator.of(context).pop(false);
    final callback = widget.onAddProvider;
    if (callback == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => callback());
  }

  void _openSettings() {
    final router = GoRouter.maybeOf(context);
    Navigator.of(context).pop(false);
    if (widget.fromSettings || router == null) return;
    unawaited(
      router.push(
        Uri(
          path: AppRoutes.settings,
          queryParameters: {'section': 'providers', 'device_id': widget.device.id},
        ).toString(),
      ),
    );
  }

  /// Brings the chosen row into view once, after the first list is laid
  /// out; a lazily built sliver scrolls forward until the row's context
  /// exists. Later quiet re-reads replace rows in place and keep the scroll
  /// offset the reader left.
  void _scheduleReveal() {
    if (_revealed || _revealScheduled || _choicePending) return;
    _revealScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealScheduled = false;
      unawaited(_revealChosen());
    });
  }

  Future<void> _revealChosen() async {
    if (_revealed) return;
    final catalogue = _catalogue;
    if (catalogue == null) return;
    if (_chosenModelKey(catalogue) == null) {
      _revealed = true;
      return;
    }
    if (!_scroll.hasClients) return;
    // A list that fits without scrolling stays at the top.
    if (_scroll.position.maxScrollExtent <= 0) {
      _revealed = true;
      return;
    }
    for (var attempt = 0; attempt < 24 && mounted; attempt++) {
      final rowContext = _chosenRowKey.currentContext;
      if (rowContext != null) {
        _revealed = true;
        // The sticky provider header (36) pins over the viewport top, and
        // a chosen voice sits below its model row (and maybe a sibling
        // voice): place the row far enough down that the rows above it
        // clear the header instead of a fixed fraction of a short phone
        // viewport.
        const revealTop = 36.0 + 120.0;
        final alignment = (revealTop / _scroll.position.viewportDimension).clamp(0.0, 0.9);
        await Scrollable.ensureVisible(rowContext, alignment: alignment, duration: Duration.zero);
        return;
      }
      final position = _scroll.position;
      if (position.pixels >= position.maxScrollExtent) {
        _revealed = true;
        return;
      }
      final next = (position.pixels + position.viewportDimension * 0.8).clamp(0.0, position.maxScrollExtent);
      if (next <= position.pixels) {
        _revealed = true;
        return;
      }
      _scroll.jumpTo(next);
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cubit = widget.cubit;
    Widget content(ReadAloudState? cubitState) => PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _stopSample();
      },
      child: _buildWindow(context, cubitState),
    );
    if (cubit == null) return content(null);
    return BlocConsumer<ReadAloudCubit, ReadAloudState>(
      bloc: cubit,
      listenWhen: (previous, current) => current.sampleError != null && current.sampleError != previous.sampleError,
      listener: (context, state) {
        if (mounted) setState(() => _errorCode = state.sampleError);
      },
      builder: (context, state) => content(state),
    );
  }

  Widget _buildWindow(BuildContext context, ReadAloudState? cubitState) {
    final l10n = AppLocalizations.of(context)!;
    final colors = ModelsChangeColors.of(context);
    final cubit = widget.cubit;
    final errorCode = _errorCode;
    final blocked = cubit != null && cubitState?.sampleVoice == null && cubit.sampleBlocked;
    // Only a transient error pins under the list; the standing notes are
    // the last lines of the list itself, so they never take a fixed
    // footer slot over the rows (see the end of `_slivers`).
    final notes = <Widget>[
      if (errorCode != null) ModelsChangeErrorText(message: readAloudCodeLabel(l10n, errorCode)),
      if (blocked) Text(l10n.modelsReadAloudReadingActive, style: TextStyle(color: colors.error, fontSize: 12.5)),
    ];
    return PickerWindow(
      isSheet: widget.isSheet,
      fitContent: true,
      title: Text(l10n.modelsTaskReadAloud),
      onRefresh: () {
        unawaited(_readChoice());
        unawaited(_load());
      },
      isUpdating: _updating,
      refreshTooltip: l10n.modelsReadAloudRefresh,
      onSettings: _openSettings,
      settingsTooltip: l10n.configureProviders,
      onClose: () => Navigator.of(context).pop(false),
      searchHint: l10n.modelsReadAloudSearchHint,
      onSearchChanged: (value) => setState(() => _query = value.trim().toLowerCase()),
      searchFieldKey: ModelsChangeKeys.readAloudSearchField,
      scrollController: _scroll,
      slivers: _slivers(context, l10n, cubitState),
      footer: notes.isEmpty
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < notes.length; i++) ...[
                  if (i > 0) const SizedBox(height: 4),
                  notes[i],
                ],
              ],
            ),
    );
  }

  List<Widget> _slivers(BuildContext context, AppLocalizations l10n, ReadAloudState? cubitState) {
    final colors = ModelsChangeColors.of(context);
    final catalogue = _catalogue;
    final slivers = <Widget>[];
    if (catalogue == null) {
      if (_firstLoad) {
        slivers.add(const SliverToBoxAdapter(child: ModelsChangeLoading()));
      } else {
        final message = _offline ? l10n.modelsReadAloudOffline : readAloudListErrorText(l10n, _listErrorCode);
        slivers.add(
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: ModelsChangeRetryCard(message: message, onRetry: () => unawaited(_load())),
            ),
          ),
        );
      }
      return slivers;
    }
    final query = _query;
    final groups = <Widget>[
      if (catalogue.local case final local?)
        ?ReadAloudLocalGroup(
          local: local,
          install: local.installed ? null : (_package.install ?? local.install),
          packageErrorCode: _package.errorCode,
          oldAgent: _package.oldAgent,
          onDownload: _package.busy ? null : () => unawaited(_package.download()),
          onCancel: _package.cancelling ? null : () => unawaited(_package.cancel()),
          query: query,
          selected: _chosenProviderId == _localProviderId,
          isExpanded: (model) => _expanded.contains(_key(_localProviderId, model.id)),
          voiceTitle: (voice) => _voiceTitle(l10n, voice, isLocal: true),
          modelRow: (model, voices, expanded) => _buildRow(
            l10n,
            ReadAloudModelRowSpec(
              providerId: _localProviderId,
              model: model,
              isLocal: true,
              voices: voices,
              voiceCount: voices.length,
              packageSize: modelsChangeByteLabel(l10n, local.downloadBytes),
              singleVoice: voices.length == 1 ? voices.single : null,
              expanded: expanded,
              showArrow: voices.length > 1,
            ),
            cubitState,
          ),
          voiceRow: (model, voice) => _buildRow(
            l10n,
            ReadAloudVoiceRowSpec(providerId: _localProviderId, isLocal: true, model: model, voice: voice),
            cubitState,
          ),
        ).build(l10n),
      for (final provider in catalogue.providers) ?_remoteGroup(l10n, provider, query, cubitState),
    ];
    if (groups.isEmpty) {
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
            child: Text(
              query.isEmpty ? l10n.modelsReadAloudNoProviders : l10n.noMatchesFound,
              key: query.isEmpty ? ModelsChangeKeys.noProviders : null,
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.muted, fontSize: 13),
            ),
          ),
        ),
      );
    } else {
      slivers.addAll(groups);
    }
    if (widget.onAddProvider != null) {
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
            child: PickerGroup(
              children: [
                PickerRow(
                  key: ModelsChangeKeys.readAloudAddProvider,
                  centerSingleLine: true,
                  title: l10n.modelsAddProvider,
                  leading: Icon(Symbols.add, size: 18, color: Theme.of(context).colorScheme.primary),
                  onTap: _addProvider,
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (catalogue.providers.isNotEmpty) {
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
            child: Text(
              l10n.modelsReadAloudCloudNote,
              style: TextStyle(color: colors.muted, fontSize: 12.5, height: 1.7),
            ),
          ),
        ),
      );
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
            child: Text(
              l10n.modelsReadAloudSampleCost,
              style: TextStyle(color: colors.muted, fontSize: 12.5, height: 1.7),
            ),
          ),
        ),
      );
    }
    slivers.add(SliverToBoxAdapter(child: SizedBox(height: widget.isSheet ? 20 : 14)));
    return slivers;
  }

  Widget? _remoteGroup(
    AppLocalizations l10n,
    ReadAloudProvider provider,
    String query,
    ReadAloudState? cubitState,
  ) {
    final providerMatches = query.isEmpty || _contains(provider.name, query) || _contains(provider.id, query);
    final rows = <ReadAloudRowSpec>[];
    for (final model in provider.models) {
      final key = _key(provider.id, model.id);
      final voices = _voices[key];
      final modelMatches = providerMatches || _contains(model.name, query) || _contains(model.id, query);
      final matchingVoices = voices == null
          ? const <ReadAloudVoice>[]
          : [
              for (final voice in voices)
                if (query.isEmpty || _contains(voice.id, query) || _contains(voice.name, query)) voice,
            ];
      if (query.isNotEmpty && !modelMatches && matchingVoices.isEmpty) continue;
      // The model's own count wins; an older Agent states none, so a
      // single-model provider falls back to its provider count and a
      // multi-model one shows no number at all.
      final modelVoiceCount = model.voiceCount ?? (provider.models.length == 1 ? provider.voiceCount : null);
      final accountVoices = model.voiceCount == null && provider.voiceCount == null;
      if (voices != null && voices.length == 1) {
        rows.add(
          ReadAloudModelRowSpec(
            providerId: provider.id,
            model: model,
            isLocal: false,
            voices: voices,
            voiceCount: modelVoiceCount,
            accountVoices: accountVoices,
            singleVoice: voices.single,
            showArrow: false,
          ),
        );
        continue;
      }
      final voiceOnly = !modelMatches && query.isNotEmpty && matchingVoices.isNotEmpty;
      final expanded = _expanded.contains(key) || voiceOnly;
      rows.add(
        ReadAloudModelRowSpec(
          providerId: provider.id,
          model: model,
          isLocal: false,
          voices: voices,
          voiceCount: modelVoiceCount,
          accountVoices: accountVoices,
          expanded: expanded,
          showArrow: voices == null || voices.length > 1,
        ),
      );
      if (!expanded) continue;
      if (voices == null) {
        rows.add(
          ReadAloudStatusRowSpec(providerId: provider.id, model: model, errorCode: _voiceErrors[key]),
        );
      } else {
        for (final voice in (voiceOnly ? matchingVoices : voices)) {
          rows.add(ReadAloudVoiceRowSpec(providerId: provider.id, isLocal: false, model: model, voice: voice));
        }
      }
    }
    if (rows.isEmpty) return null;
    return SliverPickerGroup(
      key: ModelsChangeKeys.readAloudProvider(provider.id),
      headerName: provider.name,
      headerIcon: ModelBrandIcon(providerId: provider.id, displayName: provider.name, size: 18),
      headerSelected: _chosenProviderId == provider.id,
      headerCountLabel: '${provider.models.length}',
      itemCount: rows.length,
      itemBuilder: (context, index) => _buildRow(l10n, rows[index], cubitState),
    );
  }

  bool _contains(String? value, String query) {
    if (query.isEmpty) return true;
    return value != null && value.toLowerCase().contains(query);
  }

  String _voiceTitle(AppLocalizations l10n, ReadAloudVoice voice, {required bool isLocal}) {
    if (isLocal) {
      final gender = _genderLabel(l10n, voice.gender);
      if (gender != null) return gender;
    }
    return voice.name;
  }

  String? _voiceLine(AppLocalizations l10n, ReadAloudVoice voice, {required bool isLocal}) {
    final gender = isLocal ? null : _genderLabel(l10n, voice.gender);
    final parts = <String>[
      if (gender != null) gender,
      if (isLocal) l10n.modelsReadAloudEgyptian,
      if (voice.language case final language?) language,
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  String? _genderLabel(AppLocalizations l10n, String? gender) => switch (gender) {
    'male' || 'masculine' => l10n.modelsReadAloudMan,
    'female' || 'feminine' => l10n.modelsReadAloudWoman,
    _ => null,
  };

  String? _chosenVoiceLabel(AppLocalizations l10n, ReadAloudModelRowSpec spec) {
    final voiceId = _chosenVoiceId;
    if (voiceId == null) return null;
    if (_chosenProviderId != spec.providerId || _chosenModelId != spec.model.id) return null;
    final voices = spec.voices;
    if (voices != null) {
      for (final voice in voices) {
        if (voice.id == voiceId) return _voiceTitle(l10n, voice, isLocal: spec.isLocal);
      }
    }
    if (spec.isLocal) return _genderLabel(l10n, voiceId) ?? voiceId;
    return voiceId;
  }

  String? _modelSubtitle(AppLocalizations l10n, ReadAloudModelRowSpec spec) {
    if (spec.voices?.isEmpty ?? false) return l10n.modelsNotReady;
    final voiceLabel = _chosenVoiceLabel(l10n, spec);
    final parts = [
      // An isolate keeps a Latin voice name in its own order inside Arabic.
      if (voiceLabel != null) l10n.modelsReadAloudVoiceOf('\u2068$voiceLabel\u2069'),
      if (spec.accountVoices)
        l10n.modelsReadAloudAccountVoices
      else if (spec.voiceCount case final count?)
        l10n.modelsReadAloudVoiceCount(count),
      ?spec.packageSize,
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  bool _isChosenVoice(String providerId, String modelId, String voiceId) =>
      _chosenProviderId == providerId && _chosenModelId == modelId && _chosenVoiceId == voiceId;

  Widget _buildRow(AppLocalizations l10n, ReadAloudRowSpec spec, ReadAloudState? cubitState) {
    switch (spec) {
      case ReadAloudVoiceRowSpec(:final providerId, :final isLocal, :final model, :final voice):
        final row = PickerRow(
          key: ModelsChangeKeys.readAloudVoice(voice.id),
          inset: 14,
          title: _voiceTitle(l10n, voice, isLocal: isLocal),
          subtitle: _voiceLine(l10n, voice, isLocal: isLocal),
          leading: _sampleButton(l10n, providerId, model.id, voice, cubitState),
          selected: _isChosenVoice(providerId, model.id, voice.id),
          onTap: _selecting == null ? () => unawaited(_selectVoice(providerId, model, voice)) : null,
        );
        return _isChosenVoice(providerId, model.id, voice.id) ? KeyedSubtree(key: _chosenRowKey, child: row) : row;
      case ReadAloudStatusRowSpec(:final providerId, :final model, :final errorCode):
        return _statusRow(l10n, providerId, model, errorCode);
      case ReadAloudModelRowSpec(
        :final providerId,
        :final model,
        :final isLocal,
        :final voices,
        :final expanded,
        :final showArrow,
        :final singleVoice,
      ):
        final title = isLocal ? l10n.modelsReadAloudEgyptianVoice : model.name;
        final modelKey = ModelsChangeKeys.readAloudModel(model.id);
        if (singleVoice != null) {
          final chosen =
              _chosenProviderId == providerId &&
              _chosenModelId == model.id &&
              (_chosenVoiceId == null || _chosenVoiceId == singleVoice.id);
          final row = PickerRow(
            key: modelKey,
            title: title,
            subtitle: [
              ?_voiceLine(l10n, singleVoice, isLocal: isLocal),
              ?spec.packageSize,
            ].join(' · '),
            leading: _sampleButton(l10n, providerId, model.id, singleVoice, cubitState),
            trailing: isLocal ? _localDeleteButton(l10n) : null,
            selected: chosen,
            onTap: _selecting == null ? () => unawaited(_selectVoice(providerId, model, singleVoice)) : null,
          );
          return chosen ? KeyedSubtree(key: _chosenRowKey, child: row) : row;
        }
        final chosenModel = _chosenProviderId == providerId && _chosenModelId == model.id;
        final voiceShown =
            expanded && _chosenVoiceId != null && voices != null && voices.any((voice) => voice.id == _chosenVoiceId);
        final selected = chosenModel && !voiceShown;
        final row = PickerRow(
          key: modelKey,
          title: title,
          subtitle: _modelSubtitle(l10n, spec),
          trailing: isLocal ? _localDeleteButton(l10n) : null,
          selected: selected,
          expanded: showArrow ? expanded : null,
          onTap: showArrow ? () => _toggleModel(providerId, model.id) : null,
        );
        return selected ? KeyedSubtree(key: _chosenRowKey, child: row) : row;
    }
  }

  Widget _sampleButton(
    AppLocalizations l10n,
    String providerId,
    String modelId,
    ReadAloudVoice voice,
    ReadAloudState? cubitState,
  ) {
    final colors = ModelsChangeColors.of(context);
    final cubit = widget.cubit;
    final playing = cubitState?.sampleVoice == '$providerId|$modelId|${voice.id}';
    return IconButton(
      key: ModelsChangeKeys.readAloudSample(voice.id),
      tooltip: playing ? l10n.stop : l10n.readAloud,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 36, height: 36),
      onPressed: cubit == null || (!playing && cubit.sampleBlocked)
          ? null
          : () => _toggleSample(providerId, modelId, voice),
      icon: Icon(
        playing ? Symbols.pause_circle : Symbols.play_circle,
        size: 26,
        color: colors.primary,
      ),
    );
  }

  Widget _statusRow(AppLocalizations l10n, String providerId, ReadAloudModel model, String? errorCode) {
    if (errorCode == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 14),
        child: Center(child: AppProgressIndicator(strokeWidth: 2)),
      );
    }
    final colors = ModelsChangeColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            readAloudListErrorText(l10n, errorCode),
            style: TextStyle(color: colors.muted, fontSize: 12.5),
          ),
          const SizedBox(height: 8),
          ModelsChangeActionButton(
            key: ModelsChangeKeys.readAloudVoicesRetry(model.id),
            label: l10n.retry,
            onPressed: () => unawaited(_loadVoices(_generation, only: _key(providerId, model.id))),
          ),
        ],
      ),
    );
  }
}
