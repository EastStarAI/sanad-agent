import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/navigation/app_routes.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_helpers.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';
import 'package:sanad_client/features/dictation/presentation/dictation_model_text.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_flow.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';
import 'package:sanad_client/features/settings/data/provider_page_client.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';
import 'package:sanad_client/shared/widgets/picker/picker_group.dart';
import 'package:sanad_client/shared/widgets/picker/picker_window.dart';

import 'models_change_shell.dart';
import 'models_transcription_picker_ownership.dart';
import 'models_transcription_rows.dart';

const String _addKeyPrefix = 'add-key:';

/// Opens the transcription picker: one glass window listing the local Sanad
/// models and, on an Agent that can choose the source, the cloud providers
/// under **With your key**. Returns true when a choice was confirmed (so a
/// first-use press can continue into recording).
///
/// [providers] and the two add-key flags come from the Models and Providers
/// page when it already holds the page answer; otherwise the window reads the
/// provider page itself when the app registered its client. Add key without an
/// explicit callback opens the same Add provider flow here, starting at that
/// provider.
Future<bool> showTranscriptionPicker(
  BuildContext context, {
  required DeviceConfig device,
  required DictationCubit cubit,
  bool fromSettings = false,
  List<ProviderPageProviderDto>? providers,
  bool showGroqAddKey = false,
  bool showDeepgramAddKey = false,
  VoidCallback? onAddGroqKey,
  VoidCallback? onAddDeepgramKey,
  ProviderPageClient? pageClient,
  TranscriptionPickerSession? session,
}) async {
  dismissComposerKeyboardForOverlay(context);
  final result = await showPickerWindow<Object?>(
    context,
    builder: (sheetContext, isSheet) => TranscriptionPicker(
      device: device,
      cubit: cubit,
      isSheet: isSheet,
      fromSettings: fromSettings,
      providers: providers,
      showGroqAddKey: showGroqAddKey,
      showDeepgramAddKey: showDeepgramAddKey,
      onAddGroqKey: onAddGroqKey,
      onAddDeepgramKey: onAddDeepgramKey,
      pageClient: pageClient,
      session: session,
    ),
  );
  if (result is String && result.startsWith(_addKeyPrefix)) {
    final template = result.substring(_addKeyPrefix.length);
    if (context.mounted) {
      await _openAddProviderFlow(context, device, cubit, template);
    }
    return false;
  }
  return result == true;
}

/// The Open provider flow for one transcription provider template, using the
/// app's setup client. Absent registration (bare harnesses) does nothing.
Future<void> _openAddProviderFlow(
  BuildContext context,
  DeviceConfig device,
  DictationCubit cubit,
  String templateId,
) async {
  if (!getIt.isRegistered<ProviderSetupClient>()) return;
  final setup = ProviderSetupCubit(
    client: getIt<ProviderSetupClient>(),
    agent: device,
    addFlow: true,
  );
  try {
    final supportsSelection = getIt.isRegistered<DeviceCapabilitiesStore>()
        ? getIt<DeviceCapabilitiesStore>()
              .getForAgent(device.id)
              .supportsDictationSourceSelection
        : false;
    if (!context.mounted) return;
    await showAddProviderSheet(
      context: context,
      cubit: setup,
      deviceName: device.name,
      tasks: const [],
      initialTemplateId: templateId,
      supportsDictationSourceSelection: supportsSelection,
      onUseTranscriptionSource: supportsSelection
          ? (providerId, mode) => cubit.selectTranscriptionSource(
              device: device,
              providerId: providerId,
              mode: mode,
            )
          : null,
    );
  } finally {
    await setup.close();
  }
}

/// The one transcription picker window. Place it directly in tests; callers
/// use [showTranscriptionPicker] for the glass sheet/dialog presentation.
class TranscriptionPicker extends StatefulWidget {
  const TranscriptionPicker({
    super.key,
    required this.device,
    required this.cubit,
    this.isSheet = false,
    this.fromSettings = false,
    this.providers,
    this.showGroqAddKey = false,
    this.showDeepgramAddKey = false,
    this.onAddGroqKey,
    this.onAddDeepgramKey,
    this.pageClient,
    this.session,
  });

  final DeviceConfig device;
  final DictationCubit cubit;
  final bool isSheet;
  final bool fromSettings;

  /// Connected providers when the opener already read the page; null makes
  /// the window seed from the cached provider-page snapshot.
  final List<ProviderPageProviderDto>? providers;
  final bool showGroqAddKey;
  final bool showDeepgramAddKey;
  final VoidCallback? onAddGroqKey;
  final VoidCallback? onAddDeepgramKey;

  /// Per-device provider-page cache/boundary; defaults to the registered one.
  final ProviderPageClient? pageClient;

  /// Opener-owned lifetime; when null the window owns one.
  final TranscriptionPickerSession? session;

  @override
  State<TranscriptionPicker> createState() => _TranscriptionPickerState();
}

class _TranscriptionPickerState extends State<TranscriptionPicker> {
  /// How often the window re-asks the daemon while a runtime preparation runs.
  static const Duration _preparingRefreshInterval = Duration(seconds: 2);

  /// Upper bound on that cadence, so a long build never polls forever.
  static const int _maxPreparingRefreshes = 150;

  StreamSubscription<Map<String, dynamic>>? _events;
  String? _pendingSelectId;
  String? _pendingSourceId;
  String? _pendingDeleteId;
  String? _error;

  /// True once this window's own device has held an open transport: losing
  /// it afterwards ends a pending save, but the wait for the first open
  /// (right after a tap) must not read as a loss.
  bool _sawOwnTransportOpen = false;

  /// Bounds every pending save: an answer, a lost transport, or the cubit's
  /// status-reply timeout ends it, so taps never stay blocked forever.
  Timer? _pendingTimer;
  Timer? _preparingRefresh;
  int _preparingRefreshes = 0;

  List<ProviderPageProviderDto> _providers = const [];
  bool _showGroqAddKey = false;
  bool _showDeepgramAddKey = false;

  ProviderPageClient? _pageClient;
  ProviderPageDto? _providerPage;
  bool _providerUpdating = false;
  Future<void>? _providerRead;

  late final TranscriptionPickerOwnership _ownership;
  TranscriptionPickerSession? _ownedSession;
  Route<dynamic>? _pickerRoute;
  Route<dynamic>? _confirmationRoute;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    final session = widget.session ?? (_ownedSession = TranscriptionPickerSession());
    _pageClient =
        widget.pageClient ??
        (getIt.isRegistered<ProviderPageClient>() ? getIt<ProviderPageClient>() : null);
    _ownership = TranscriptionPickerOwnership(
      device: widget.device,
      session: session,
      cubit: widget.cubit,
      pageClient: _pageClient,
    )
      ..onClosed = _handleOwnershipClosed
      ..bind();
    _providers = widget.providers ?? const [];
    _showGroqAddKey = widget.showGroqAddKey;
    _showDeepgramAddKey = widget.showDeepgramAddKey;
    final cached = _pageClient?.cachedSnapshotFor(widget.device);
    if (cached?.page != null && widget.providers == null) {
      _applyProviderPage(cached!.page!);
    }
    _events = widget.cubit.lifecycleEvents.listen(_onEvent);
    _providerUpdating = _pageClient != null;
    _startProviderRead();
    unawaited(
      widget.cubit.refreshStatus(widget.device, stillCurrent: () => _ownership.isActive),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pickerRoute ??= ModalRoute.of(context);
  }

  @override
  void didUpdateWidget(covariant TranscriptionPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.device.id != widget.device.id ||
        oldWidget.cubit != widget.cubit ||
        oldWidget.session != widget.session) {
      _ownership.ensureActive();
      _ownership.invalidate();
    }
  }

  @override
  void dispose() {
    _pendingTimer?.cancel();
    _preparingRefresh?.cancel();
    unawaited(_events?.cancel());
    _ownership.dispose();
    final owned = _ownedSession;
    _ownedSession = null;
    owned?.close();
    super.dispose();
  }

  void _applyProviderPage(ProviderPageDto page) {
    _providerPage = page;
    _providers = transcriptionProvidersForPage(page);
    _showGroqAddKey = !page.providers.any((provider) => provider.templateId == 'groq');
    _showDeepgramAddKey = !page.providers.any((provider) => provider.templateId == 'deepgram');
  }

  void _startProviderRead() {
    final client = _pageClient;
    if (client == null || _providerRead != null) return;
    final future = _loadProviders(client);
    _providerRead = future;
    unawaited(
      future.whenComplete(() {
        if (!identical(_providerRead, future)) return;
        _providerRead = null;
        if (mounted && !_closed && _ownership.isActive && _providerUpdating) {
          setState(() => _providerUpdating = false);
        }
      }),
    );
  }

  Future<void> _loadProviders(ProviderPageClient client) async {
    try {
      final snapshot = await client.load(widget.device);
      if (!mounted || _closed || !_ownership.isActive) return;
      final page = snapshot.page;
      if (page == null) return;
      setState(() => _applyProviderPage(page));
    } catch (_) {
      // Quiet: the kept cloud groups and the local catalog stay usable.
    }
  }

  void _refreshPicker() {
    if (!_ownership.ensureActive() || _closed) return;
    setState(() {
      if (_pageClient != null) _providerUpdating = true;
    });
    _startProviderRead();
    unawaited(
      widget.cubit.refreshStatus(widget.device, stillCurrent: () => _ownership.isActive),
    );
  }

  /// Keeps status refreshing exactly while the daemon reports an attempt.
  void _syncPreparingRefresh(DictationCubit cubit, String? readinessReason) {
    if (readinessReason != 'native_runtime_preparing') {
      _preparingRefresh?.cancel();
      _preparingRefresh = null;
      _preparingRefreshes = 0;
      return;
    }
    if (_preparingRefresh != null) return;
    if (_preparingRefreshes >= _maxPreparingRefreshes) return;
    _preparingRefresh = Timer.periodic(_preparingRefreshInterval, (timer) {
      if (!mounted || _closed || !_ownership.isActive) {
        timer.cancel();
        _preparingRefresh = null;
        return;
      }
      if (_preparingRefreshes >= _maxPreparingRefreshes) {
        timer.cancel();
        _preparingRefresh = null;
        return;
      }
      _preparingRefreshes++;
      unawaited(
        cubit.refreshStatus(widget.device, stillCurrent: () => _ownership.isActive),
      );
    });
  }

  void _armPendingTimeout() {
    _pendingTimer?.cancel();
    _pendingTimer = Timer(DictationCubit.statusReplyTimeout, _onPendingTimeout);
  }

  void _clearPendingTimer() {
    _pendingTimer?.cancel();
    _pendingTimer = null;
  }

  void _onPendingTimeout() {
    if (!mounted || _closed || !_ownership.isActive) return;
    if (_pendingSelectId == null && _pendingSourceId == null) return;
    final l10n = AppLocalizations.of(context)!;
    setState(() {
      _pendingSelectId = null;
      _pendingSourceId = null;
      _error = dictationReasonLabel(l10n, 'timeout');
    });
  }

  bool _eventIsOwnDevice() {
    final projected = widget.cubit.sourceDeviceId;
    return projected == null || projected == widget.device.id;
  }

  void _removeOwnedRoutes() {
    final confirmation = _confirmationRoute;
    _confirmationRoute = null;
    if (confirmation != null && confirmation.isActive) {
      confirmation.navigator?.removeRoute(confirmation);
    }
    final picker = _pickerRoute ?? (mounted ? ModalRoute.of(context) : null);
    _pickerRoute = null;
    if (picker != null && picker.isActive && !picker.isFirst) {
      picker.navigator?.removeRoute(picker);
    }
  }

  void _handleOwnershipClosed() {
    if (_closed) return;
    _closed = true;
    _pendingTimer?.cancel();
    _pendingTimer = null;
    _preparingRefresh?.cancel();
    _preparingRefresh = null;
    _pendingSelectId = null;
    _pendingSourceId = null;
    _pendingDeleteId = null;
    unawaited(_events?.cancel());
    void finish() {
      if (!mounted) return;
      _removeOwnedRoutes();
      setState(() {});
    }

    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => finish());
    } else {
      finish();
    }
  }

  /// Pops this window's route once, and never a dialog or another route on
  /// top of it. A late answer after closure must not dismiss an unrelated
  /// screen.
  void _popPicker(Object? result) {
    if (!mounted || _closed) return;
    final route = _pickerRoute ?? ModalRoute.of(context);
    if (route != null && !route.isActive) return;
    if (route != null && !route.isCurrent) return;
    final navigator = Navigator.of(context);
    if (!navigator.canPop()) return;
    navigator.pop(result);
  }

  /// A lost own transport ends the pending save with the usual error rather
  /// than an endless wait.
  void _onState(BuildContext context, DictationState state) {
    if (!mounted || _closed || !_ownership.ensureActive()) return;
    if (widget.cubit.transportOpenFor(widget.device.id)) {
      _sawOwnTransportOpen = true;
      return;
    }
    if (_sawOwnTransportOpen &&
        (_pendingSelectId != null || _pendingSourceId != null)) {
      _clearPendingTimer();
      final l10n = AppLocalizations.of(context)!;
      setState(() {
        _pendingSelectId = null;
        _pendingSourceId = null;
        _error = dictationReasonLabel(l10n, 'connect_failed');
      });
    }
  }

  void _onEvent(Map<String, dynamic> event) {
    if (!mounted || _closed || !_ownership.ensureActive()) return;
    final name = event['event'];
    if (name == 'dictation_error') {
      if (!_eventIsOwnDevice()) return;
      final code = event['code'] == 'unavailable'
          ? event['reason']?.toString()
          : event['code']?.toString();
      final l10n = AppLocalizations.of(context)!;
      if (_pendingDeleteId != null) {
        setState(() {
          _pendingDeleteId = null;
          _error = code == 'model_in_use'
              ? l10n.modelsSanadDeleteInUse
              : l10n.modelsSanadDeleteFailed;
        });
        return;
      }
      if (_pendingSelectId == null && _pendingSourceId == null) return;
      final messageCode = event['code']?.toString() ?? '';
      _clearPendingTimer();
      setState(() {
        _pendingSelectId = null;
        _pendingSourceId = null;
        _error =
            dictationChannelRefusalLabel(l10n, messageCode) ??
            dictationReasonLabel(
              l10n,
              messageCode,
              model: widget.cubit.state.model,
            );
      });
      return;
    }
    if (name != 'stt_status') return;
    if (!_eventIsOwnDevice()) return;
    if (_pendingDeleteId != null) {
      final pending = _pendingDeleteId!;
      final raw = event['models'];
      final stillPresent =
          raw is List &&
          raw.any((entry) => entry is Map && entry['id']?.toString() == pending);
      if (!stillPresent) {
        setState(() {
          _pendingDeleteId = null;
          _error = null;
        });
      }
    }
    if (_pendingSelectId == null && _pendingSourceId == null) return;
    final pendingSource = _pendingSourceId;
    if (pendingSource != null) {
      final source = event['source'];
      if (source is Map &&
          source['source']?.toString() == 'cloud' &&
          source['provider_id']?.toString() == pendingSource) {
        _clearPendingTimer();
        _popPicker(true);
      }
      return;
    }
    if (event['selected']?.toString() == _pendingSelectId) {
      _clearPendingTimer();
      _popPicker(true);
    }
  }

  void _selectModel(String modelId) {
    if (!_ownership.ensureActive() || _closed) return;
    if (_pendingSelectId != null ||
        _pendingSourceId != null ||
        _pendingDeleteId != null) {
      return;
    }
    setState(() {
      _pendingSelectId = modelId;
      _pendingSourceId = null;
      _error = null;
    });
    _armPendingTimeout();
    unawaited(
      widget.cubit.selectModel(
        modelId,
        device: widget.device,
        stillCurrent: () => _ownership.isActive,
      ),
    );
  }

  void _selectSource(ProviderPageProviderDto provider) {
    if (!_ownership.ensureActive() || _closed) return;
    if (_pendingSelectId != null ||
        _pendingSourceId != null ||
        _pendingDeleteId != null) {
      return;
    }
    setState(() {
      _pendingSourceId = provider.id;
      _pendingSelectId = null;
      _error = null;
    });
    _armPendingTimeout();
    unawaited(
      widget.cubit.selectTranscriptionSource(
        device: widget.device,
        providerId: provider.id,
        mode: provider.templateId == 'deepgram' ? 'streaming' : null,
        stillCurrent: () => _ownership.isActive,
      ),
    );
  }

  void _requestAddKey({required String templateId, VoidCallback? callback}) {
    if (!_ownership.ensureActive() || _closed) return;
    if (callback != null) {
      _popPicker(false);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _closed || !_ownership.isActive) return;
        callback();
      });
      return;
    }
    _popPicker('$_addKeyPrefix$templateId');
  }

  Future<void> _confirmAndDelete(DictationModelOption option) async {
    if (!_ownership.ensureActive() || _closed) return;
    if (_pendingDeleteId != null) return;
    final l10n = AppLocalizations.of(context)!;
    final title = dictationModelTitle(
      l10n,
      id: option.id,
      name: option.name,
      labelCode: option.labelCode,
    );
    Route<dynamic>? dialogRoute;
    final confirmed = await showDialog<bool>(
      context: context,
      barrierColor: AppGlass.barrier,
      builder: (dialogContext) {
        dialogRoute = ModalRoute.of(dialogContext);
        _confirmationRoute = dialogRoute;
        return GlassAlertDialog(
          title: Text(l10n.modelsSanadDeleteTitle),
          content: Text(l10n.modelsSanadDeleteConfirm(title)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(l10n.cancel),
            ),
            TextButton(
              key: ModelsChangeKeys.sanadConfirmDelete,
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(l10n.delete),
            ),
          ],
        );
      },
    );
    if (identical(_confirmationRoute, dialogRoute)) _confirmationRoute = null;
    if (confirmed != true || !mounted || _closed || !_ownership.ensureActive()) {
      return;
    }
    setState(() {
      _pendingDeleteId = option.id;
      _error = null;
    });
    unawaited(
      widget.cubit.deleteModel(
        option.id,
        device: widget.device,
        stillCurrent: () => _ownership.isActive,
      ),
    );
  }

  void _openProviderSettings() {
    if (!_ownership.ensureActive() || _closed) return;
    final router = GoRouter.maybeOf(context);
    _popPicker(false);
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

  Widget _statusAction(
    BuildContext context,
    DictationCubit cubit,
    AppLocalizations l10n,
    DictationModelStatus model,
  ) {
    switch (model.readinessReason) {
      case 'native_runtime_preparing':
        return const Padding(
          padding: EdgeInsets.only(top: 8),
          child: SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        );
      case 'native_runtime_missing':
      case 'native_runtime_install_failed':
      case 'native_runtime_prepare_failed':
        return Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TextButton(
            key: const Key('dictation_prepare_runtime'),
            onPressed: () => cubit.prepareRuntime(
              widget.device,
              stillCurrent: () => _ownership.isActive,
            ),
            child: Text(l10n.dictationPrepareNow),
          ),
        );
      default:
        return const SizedBox.shrink();
    }
  }

  String _modeLabel(AppLocalizations l10n, ProviderPageProviderDto provider) =>
      provider.templateId == 'deepgram'
      ? l10n.modelsChangeTranscriptionStreaming
      : l10n.modelsChangeTranscriptionBatch;

  bool _hasCloudGroups(bool cloudSupported) =>
      cloudSupported &&
      (_providers.isNotEmpty || _showGroqAddKey || _showDeepgramAddKey);

  List<Widget> _groupSlivers(
    BuildContext context,
    AppLocalizations l10n,
    DictationModelStatus model,
    List<DictationModelOption> options,
    bool cloudSupported, {
    required bool includeLocal,
  }) {
    final source = model.source;
    // Unknown source marks nothing: the check appears only when a real choice
    // is known. Both the chosen provider header and its row carry it.
    final localActive = source != null && source.isInternal;
    final slivers = <Widget>[];

    if (includeLocal) {
      slivers.add(
        SliverPickerGroup(
          itemCount: options.length,
          headerName: l10n.modelsProviderSanad,
          headerIcon: const TranscriptionProviderIcon(local: true),
          headerSelected: localActive &&
              options.any((option) => option.id == model.selectedModelId),
          headerCountLabel: '${options.length}',
          itemBuilder: (context, index) {
            final option = options[index];
            final installing = model.installingModelId == option.id;
            final isSelectedModel = model.selectedModelId == option.id;
            final used =
                isSelectedModel && (source == null || localActive);
            final marked = localActive && isSelectedModel;
            return TranscriptionModelRow(
              option: option,
              used: used,
              marked: marked,
              installing: installing,
              installBusy:
                  model.installingModelId != null && !installing,
              interactionEnabled:
                  _pendingSelectId == null &&
                  _pendingSourceId == null &&
                  _pendingDeleteId == null,
              progress: installing ? model.downloadProgress : null,
              eta: installing ? model.installEta : null,
              phase: installing ? model.installingPhase : null,
              canDelete: option.installed && option.hosted && !used,
              deleteEnabled: _pendingDeleteId == null,
              onSelect: () => _selectModel(option.id),
              onDownload: () => unawaited(
                widget.cubit.installModel(
                  option.id,
                  device: widget.device,
                  stillCurrent: () => _ownership.isActive,
                ),
              ),
              onCancel: () => unawaited(
                widget.cubit.cancelInstallModel(
                  device: widget.device,
                  stillCurrent: () => _ownership.isActive,
                ),
              ),
              onDelete: () => unawaited(_confirmAndDelete(option)),
            );
          },
        ),
      );
    }

    final hasCloudGroups = _hasCloudGroups(cloudSupported);
    if (hasCloudGroups) {
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 2),
            child: Text(
              l10n.modelsChangeWithYourKey,
              key: const Key('models_change_transcription_with_your_key'),
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontSize: 12.5,
                height: 1.5,
              ),
            ),
          ),
        ),
      );
      for (final provider in _providers) {
        final used =
            source != null &&
            source.isCloud &&
            source.providerId == provider.id;
        final mode = _modeLabel(l10n, provider);
        slivers.add(
          SliverPickerGroup(
            itemCount: 1,
            headerName: provider.name,
            headerIcon: TranscriptionProviderIcon(
              providerId: provider.templateId ?? '',
              displayName: provider.name,
            ),
            headerSelected: used,
            headerCountLabel: '1',
            itemBuilder: (context, index) => TranscriptionCloudRow(
              provider: provider,
              title: transcriptionProviderModelName(
                provider,
                page: _providerPage,
              ),
              used: used,
              modeLabel: mode,
              onSelect: () => _selectSource(provider),
            ),
          ),
        );
      }
      if (_showGroqAddKey) {
        slivers.add(
          SliverPickerGroup(
            itemCount: 1,
            headerName: 'Groq',
            headerIcon: const TranscriptionProviderIcon(
              providerId: 'groq',
              displayName: 'Groq',
            ),
            itemBuilder: (context, index) => TranscriptionAddKeyRow(
              providerKey: 'groq-add-key',
              buttonKey: ModelsChangeKeys.transcriptionGroqAddKey,
              title: 'Groq',
              modeLabel: l10n.modelsChangeTranscriptionBatch,
              onAddKey: () => _requestAddKey(
                templateId: 'groq',
                callback: widget.onAddGroqKey,
              ),
            ),
          ),
        );
      }
      if (_showDeepgramAddKey) {
        slivers.add(
          SliverPickerGroup(
            itemCount: 1,
            headerName: 'Deepgram',
            headerIcon: const TranscriptionProviderIcon(
              providerId: 'deepgram',
              displayName: 'Deepgram',
            ),
            itemBuilder: (context, index) => TranscriptionAddKeyRow(
              providerKey: 'deepgram-add-key',
              buttonKey: ModelsChangeKeys.transcriptionDeepgramAddKey,
              title: 'Deepgram',
              modeLabel: l10n.modelsChangeTranscriptionStreaming,
              onAddKey: () => _requestAddKey(
                templateId: 'deepgram',
                callback: widget.onAddDeepgramKey,
              ),
            ),
          ),
        );
      }
    }

    slivers.add(
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 14, 4, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // One fact each: on-device use, and cloud cost when cloud rows
              // are present. The repeated on-device lines are gone.
              TranscriptionNote(l10n.modelsSanadNote),
              if (hasCloudGroups)
                TranscriptionNote(l10n.modelsChangeTranscriptionCloudNote),
            ],
          ),
        ),
      ),
    );
    return slivers;
  }

  List<Widget> _bodySlivers(
    BuildContext context,
    AppLocalizations l10n,
    DictationState state,
    DictationModelStatus model,
    DictationModelStatus? cached,
  ) {
    final channelReason = dictationChannelRefusalLabel(l10n, state.errorCode);
    final options = modelsTranscriptionOrdered(model);
    final cloudSupported =
        widget.cubit.sourceSelectionSupportedFor(widget.device.id) ||
        _providerPage != null ||
        _providers.isNotEmpty ||
        _showGroqAddKey ||
        _showDeepgramAddKey;
    final neverRead =
        cached == null &&
        model.fetchedAt == null &&
        model.models.isEmpty &&
        model.blockedReason == null &&
        model.installingModelId == null;

    final slivers = <Widget>[];
    if (model.blockedReason != null) {
      slivers.add(
        SliverToBoxAdapter(
          child: TranscriptionBlockedCard(
            title: [
              l10n.dictationUnavailableTitle,
              dictationReasonLabel(
                l10n,
                model.blockedReason!,
                model: model,
              ),
            ].join(' · '),
            action: _statusAction(context, widget.cubit, l10n, model),
          ),
        ),
      );
    }
    if (_error != null) {
      slivers.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            child: ModelsChangeErrorText(
              key: ModelsChangeKeys.error,
              message: _error!,
            ),
          ),
        ),
      );
    }
    if (options.isEmpty && state.errorCode != null) {
      slivers.add(
        SliverToBoxAdapter(
          child: TranscriptionRetryCard(
            message:
                channelReason ??
                dictationReasonLabel(l10n, state.errorCode!, model: model),
            onRetry: () => _refreshPicker(),
          ),
        ),
      );
    } else if (options.isEmpty && neverRead) {
      slivers.add(const SliverToBoxAdapter(child: ModelsChangeLoading()));
    } else if (options.isEmpty) {
      slivers.add(const SliverToBoxAdapter(child: TranscriptionEmptyState()));
    }
    final includeLocal = options.isNotEmpty;
    final hasCloud = _hasCloudGroups(cloudSupported);
    if (includeLocal || hasCloud) {
      slivers.addAll(
        _groupSlivers(
          context,
          l10n,
          model,
          options,
          cloudSupported,
          includeLocal: includeLocal,
        ),
      );
    }
    return slivers;
  }

  @override
  Widget build(BuildContext context) {
    if (_closed) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context)!;
    return KeyedSubtree(
      key: const Key('dictation_model_sheet'),
      child: BlocListener<DictationCubit, DictationState>(
        bloc: widget.cubit,
        listener: _onState,
        child: BlocBuilder<DictationCubit, DictationState>(
          bloc: widget.cubit,
          builder: (context, state) {
            final cached = widget.cubit.cachedModelFor(widget.device.id);
            final sameProjection =
                state.modelDeviceId == null ||
                state.modelDeviceId == widget.device.id;
            final model =
                cached ??
                (sameProjection ? state.model : const DictationModelStatus());
            final updating =
                widget.cubit.modelReadingFor(widget.device.id) ||
                (sameProjection && state.modelUpdating) ||
                _providerUpdating;
            _syncPreparingRefresh(widget.cubit, model.readinessReason);
            return PickerWindow(
              key: ModelsChangeKeys.transcriptionSheet,
              title: Text(l10n.modelsTaskTranscription),
              isSheet: widget.isSheet,
              fitContent: true,
              onRefresh: _refreshPicker,
              isRefreshing: updating,
              isUpdating: updating,
              refreshTooltip: updating
                  ? l10n.refreshingModels
                  : l10n.refreshModels,
              onSettings: _openProviderSettings,
              settingsTooltip: l10n.configureProviders,
              onClose: () => _popPicker(false),
              slivers: _bodySlivers(context, l10n, state, model, cached),
            );
          },
        ),
      ),
    );
  }
}
