import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/read_aloud/data/read_aloud_client.dart';
import 'package:sanad_client/features/read_aloud/presentation/read_aloud_cubit.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import 'models_change_shell.dart';

typedef _RaModel = ({String id, String name});
typedef _RaVoice = ({String id, String name, String? gender});
typedef _RaLocal = ({
  bool installed,
  int? downloadBytes,
  List<_RaModel> models,
  List<_RaVoice> voices,
  String? defaultVoice,
});
typedef _RaProvider = ({
  String id,
  String name,
  List<_RaModel> models,
  int? voiceCount,
  String? defaultModel,
  String? defaultVoice,
});

const _localProviderId = 'local';

/// Short localized text for one Agent voice-refusal code; the raw code
/// and the Agent's English message never reach the page.
String readAloudCodeLabel(AppLocalizations l10n, String? code) => switch (code) {
  'missing_key' => l10n.modelsReadAloudErrorMissingKey,
  'sign_in_invalid' => l10n.modelsReadAloudErrorSignInInvalid,
  'limit' => l10n.modelsReadAloudErrorLimit,
  'sample_not_cached' => l10n.modelsReadAloudErrorSampleNotCached,
  'provider_changed' => l10n.modelsReadAloudErrorProviderChanged,
  'offline' => l10n.modelsReadAloudOffline,
  'microphone_busy' => l10n.modelsReadAloudMicrophoneBusy,
  'reading_active' => l10n.modelsReadAloudReadingActive,
  'not_installed' => l10n.readAloudNotInstalled,
  'unsupported_language' => l10n.readAloudUnsupportedLanguage,
  _ => l10n.readAloudFailed,
};

/// A list that could not be loaded says so; a known reason keeps its own text.
String _listErrorText(AppLocalizations l10n, String? code) => switch (code) {
  'failed' || 'timeout' => l10n.modelsReadAloudListFailed,
  _ => readAloudCodeLabel(l10n, code),
};

String _codeOf(Object error) => error is DeviceCommandException ? (error.code ?? 'failed') : 'failed';

String? _text(Object? raw) {
  final value = raw is String ? raw.trim() : '';
  return value.isEmpty ? null : value;
}

List<_RaModel> _modelsOf(Object? raw) => [
  if (raw is List)
    for (final entry in raw)
      if (entry is Map && _text(entry['id']) != null)
        (id: _text(entry['id'])!, name: _text(entry['name']) ?? _text(entry['id'])!),
];

List<_RaVoice> _voicesOf(Object? raw) => [
  if (raw is List)
    for (final entry in raw)
      if (entry is Map && _text(entry['id']) != null)
        (
          id: _text(entry['id'])!,
          name: _text(entry['name']) ?? _text(entry['id'])!,
          gender: _text(entry['gender']),
        ),
];

Text _sectionTitle(BuildContext context, String label) => Text(
  label,
  style: TextStyle(
    color: ModelsChangeColors.of(context).muted,
    fontSize: 12.5,
    height: 1.6,
  ),
);

Widget _chevron(BuildContext context) => Icon(
  Symbols.arrow_forward_ios,
  size: 16,
  color: ModelsChangeColors.of(context).muted,
);

/// Opens the read-aloud Change sheet (provider first, then model and
/// voice) and reports whether the stored choice changed.
Future<bool> showReadAloudChangeSheet(
  BuildContext context, {
  required DeviceConfig device,
  required ReadAloudClient client,
  required bool Function() isCurrent,
  ReadAloudCubit? cubit,
  String? currentProviderId,
  String? currentModel,
  String? currentVoice,
  VoidCallback? onAddProvider,
}) async {
  final changed = await showModelsChangeSurface<bool>(
    context,
    kind: 'read_aloud',
    builder: (sheetContext, isSheet) => _ReadAloudChangeSheet(
      device: device,
      client: client,
      isCurrent: isCurrent,
      cubit: cubit,
      isSheet: isSheet,
      currentProviderId: currentProviderId,
      currentModel: currentModel,
      currentVoice: currentVoice,
      onAddProvider: onAddProvider,
    ),
  );
  return changed ?? false;
}

class _ReadAloudChangeSheet extends StatefulWidget {
  const _ReadAloudChangeSheet({
    required this.device,
    required this.client,
    required this.isCurrent,
    required this.cubit,
    required this.isSheet,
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
  final String? currentProviderId;
  final String? currentModel;
  final String? currentVoice;
  final VoidCallback? onAddProvider;
  @override
  State<_ReadAloudChangeSheet> createState() => _ReadAloudChangeSheetState();
}

class _ReadAloudChangeSheetState extends State<_ReadAloudChangeSheet> {
  bool _loading = true;
  bool _offline = false;
  String? _errorCode;
  _RaLocal? _local;
  List<_RaProvider> _providers = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _offline = false;
      _errorCode = null;
    });
    if (!widget.client.isLive(widget.device)) {
      setState(() {
        _loading = false;
        _offline = true;
      });
      return;
    }
    try {
      final payload = await widget.client.options(widget.device);
      if (!mounted) return;
      final locals = payload['local_models'];
      _RaLocal? local;
      if (locals is List && locals.firstOrNull is Map) {
        final row = Map<String, dynamic>.from(locals.first as Map);
        local = (
          installed: row['installed'] == true,
          downloadBytes: row['download_bytes'] is int ? row['download_bytes'] as int : null,
          models: _modelsOf([
            {'id': row['id'] ?? 'eghelper', 'name': row['name'] ?? ''},
          ]),
          voices: _voicesOf(row['voices']),
          defaultVoice: _text(row['default_voice']),
        );
      }
      final providers = <_RaProvider>[];
      final rawProviders = payload['providers'];
      if (rawProviders is List) {
        for (final entry in rawProviders) {
          if (entry is! Map) continue;
          final row = Map<String, dynamic>.from(entry);
          final id = _text(row['provider_id']);
          if (id == null) continue;
          providers.add((
            id: id,
            name: _text(row['name']) ?? id,
            models: _modelsOf(row['models']),
            defaultModel: _text(row['default_model']),
            defaultVoice: _text(row['default_voice']),
            voiceCount: row['voice_count'] is int ? row['voice_count'] as int : null,
          ));
        }
      }
      setState(() {
        _loading = false;
        _local = local;
        _providers = providers;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorCode = _codeOf(error);
      });
    }
  }

  bool get _localSelected => widget.currentProviderId == null || widget.currentProviderId == _localProviderId;

  Future<void> _openVoices(_RaProvider provider, {required bool isLocal}) async {
    if (!widget.isCurrent()) return;
    final storedHere = isLocal ? _localSelected : widget.currentProviderId == provider.id;
    final result = await showModelsChangeSurface<String>(
      context,
      kind: 'read_aloud_voices',
      builder: (sheetContext, isSheet) => _ReadAloudVoicesSheet(
        device: widget.device,
        client: widget.client,
        isCurrent: widget.isCurrent,
        cubit: widget.cubit,
        isSheet: isSheet,
        providerId: provider.id,
        providerName: provider.name,
        models: provider.models,
        isLocal: isLocal,
        storedModel: storedHere ? widget.currentModel : null,
        storedVoice: storedHere ? widget.currentVoice : null,
        defaultModel: provider.defaultModel,
        defaultVoice: provider.defaultVoice,
      ),
    );
    if (!mounted) return;
    if (result == 'selected') Navigator.of(context).pop(true);
    if (result == 'close') Navigator.of(context).pop(false);
  }

  void _addProvider() {
    Navigator.of(context).pop(false);
    final callback = widget.onAddProvider;
    if (callback == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => callback());
  }

  String? _localSubtitle(AppLocalizations l10n, _RaLocal local) {
    if (!local.installed) return l10n.modelsComingSoon;
    final genders = {for (final v in local.voices) v.gender};
    final parts = [
      if (modelsChangeByteLabel(l10n, local.downloadBytes) case final size?) size,
      if (genders.contains('male') && genders.contains('female')) l10n.modelsReadAloudManAndWoman,
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colors = ModelsChangeColors.of(context);
    final Widget body;
    if (_loading) {
      body = const ModelsChangeLoading();
    } else if (_offline || _errorCode != null) {
      body = ModelsChangeRetryCard(
        message: _offline ? l10n.modelsReadAloudOffline : l10n.modelsReadAloudListFailed,
        onRetry: () => unawaited(_load()),
      );
    } else {
      final local = _local;
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ModelsChangeSectionHeader(
            title: _sectionTitle(context, l10n.modelsReadAloudOnDevice),
            chip: ModelsChangeChip(
              label: l10n.modelsPlaceInsideSanad,
              kind: ModelsChangeChipKind.insideSanad,
            ),
          ),
          if (local != null)
            ModelsChangeBox(
              children: [
                ModelsChangeRow(
                  key: ModelsChangeKeys.readAloudLocalRow,
                  title: l10n.modelsReadAloudEgyptianVoice,
                  subtitle: _localSubtitle(l10n, local),
                  selected: local.installed && _localSelected,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ModelsChangeChip(
                        label: l10n.modelsReadAloudEgyptian,
                        kind: ModelsChangeChipKind.neutral,
                      ),
                      if (local.installed && _localSelected) ...[
                        const SizedBox(width: 8),
                        const ModelsChangeCheckMark(),
                      ],
                    ],
                  ),
                  onTap: !local.installed
                      ? null
                      : () => unawaited(
                          _openVoices(
                            (
                              id: _localProviderId,
                              name: l10n.modelsReadAloudEgyptianVoice,
                              models: local.models,
                              voiceCount: null,
                              defaultModel: local.models.single.id,
                              defaultVoice: local.defaultVoice,
                            ),
                            isLocal: true,
                          ),
                        ),
                ),
              ],
            ),
          const SizedBox(height: 8),
          ModelsChangeSectionHeader(
            title: _sectionTitle(context, l10n.modelsReadAloudConnectedProviders),
            chip: ModelsChangeChip(
              label: l10n.deviceRouteCloud,
              kind: ModelsChangeChipKind.cloud,
            ),
          ),
          ModelsChangeBox(
            children: [
              for (final provider in _providers)
                ModelsChangeRow(
                  key: ModelsChangeKeys.readAloudProvider(provider.id),
                  title: provider.name,
                  subtitle: provider.voiceCount == null
                      ? l10n.modelsReadAloudAccountVoices
                      : l10n.modelsReadAloudCounts(
                          provider.models.length,
                          provider.voiceCount!,
                        ),
                  selected: widget.currentProviderId == provider.id,
                  trailing: _chevron(context),
                  onTap: () => unawaited(_openVoices(provider, isLocal: false)),
                ),
              if (widget.onAddProvider != null)
                ModelsChangeRow(
                  key: ModelsChangeKeys.readAloudAddProvider,
                  title: l10n.modelsAddProvider,
                  leading: Icon(Symbols.add, size: 18, color: colors.primary),
                  trailing: _chevron(context),
                  onTap: _addProvider,
                ),
            ],
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              l10n.modelsReadAloudCloudNote,
              style: TextStyle(color: colors.muted, fontSize: 12.5, height: 1.7),
            ),
          ),
        ],
      );
    }
    return ModelsChangeLayout(
      isSheet: widget.isSheet,
      title: l10n.modelsTaskReadAloud,
      children: [const SizedBox(height: 10), body],
    );
  }
}

class _ReadAloudVoicesSheet extends StatefulWidget {
  const _ReadAloudVoicesSheet({
    required this.device,
    required this.client,
    required this.isCurrent,
    required this.cubit,
    required this.isSheet,
    required this.providerId,
    required this.providerName,
    required this.models,
    required this.isLocal,
    required this.storedModel,
    required this.storedVoice,
    required this.defaultModel,
    required this.defaultVoice,
  });
  final DeviceConfig device;
  final ReadAloudClient client;
  final bool Function() isCurrent;
  final ReadAloudCubit? cubit;
  final bool isSheet;
  final String providerId;
  final String providerName;
  final List<_RaModel> models;
  final bool isLocal;
  final String? storedModel;
  final String? storedVoice;
  final String? defaultModel;
  final String? defaultVoice;
  @override
  State<_ReadAloudVoicesSheet> createState() => _ReadAloudVoicesSheetState();
}

class _ReadAloudVoicesSheetState extends State<_ReadAloudVoicesSheet> {
  late String _model;
  List<_RaVoice> _voices = const [];
  bool _loadingVoices = true;
  bool _offline = false;
  String? _errorCode;
  String? _selectingVoice;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _model = widget.models.any((m) => m.id == widget.storedModel)
        ? widget.storedModel!
        : (widget.defaultModel ?? widget.models.firstOrNull?.id ?? '');
    unawaited(_loadVoices());
  }

  @override
  void dispose() {
    _stopSample();
    super.dispose();
  }

  void _stopSample() {
    final cubit = widget.cubit;
    if (cubit != null && (cubit.state.sampleVoice?.startsWith('${widget.providerId}|') ?? false)) {
      cubit.stopSample();
    }
  }

  Future<void> _loadVoices() async {
    final generation = ++_loadGeneration;
    if (!mounted) return;
    setState(() {
      _loadingVoices = true;
      _offline = false;
      _errorCode = null;
    });
    if (!widget.client.isLive(widget.device)) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _loadingVoices = false;
        _offline = true;
      });
      return;
    }
    try {
      final payload = await widget.client.voices(
        widget.device,
        widget.providerId,
        _model,
      );
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _loadingVoices = false;
        _voices = _voicesOf(payload['voices']);
      });
    } on Object catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _loadingVoices = false;
        _errorCode = _codeOf(error);
      });
    }
  }

  void _selectModel(String model) {
    if (model == _model || _selectingVoice != null) return;
    widget.cubit?.stopSample();
    setState(() {
      _model = model;
      _voices = const [];
      _errorCode = null;
    });
    unawaited(_loadVoices());
  }

  Future<void> _selectVoice(_RaVoice voice) async {
    if (_selectingVoice != null || !widget.isCurrent()) return;
    setState(() {
      _selectingVoice = voice.id;
      _errorCode = null;
    });
    try {
      final answer = await widget.client.select(
        widget.device,
        providerId: widget.providerId,
        model: _model,
        voice: voice.id,
      );
      if (!mounted || !widget.isCurrent() || ModalRoute.of(context)?.isCurrent != true) return;
      if (answer['provider_id'] != widget.providerId || answer['model'] != _model || answer['voice'] != voice.id) {
        throw DeviceCommandException('Selection did not match.', code: 'provider_changed');
      }
      Navigator.of(context).pop('selected');
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _selectingVoice = null;
        _errorCode = _codeOf(error);
      });
    }
  }

  void _toggleSample(_RaVoice voice) {
    final cubit = widget.cubit;
    if (cubit == null || !widget.isCurrent()) return;
    if (cubit.state.sampleVoice == '${widget.providerId}|$_model|${voice.id}') {
      cubit.stopSample();
      return;
    }
    setState(() => _errorCode = null);
    final refused = cubit.startSample(
      device: widget.device,
      providerId: widget.providerId,
      model: _model,
      voice: voice.id,
      language: Localizations.localeOf(context).languageCode == 'ar' ? 'ar' : 'en',
    );
    if (refused != null && mounted) {
      setState(() => _errorCode = refused);
    }
  }

  Widget _modelButtons(BuildContext context) {
    final colors = ModelsChangeColors.of(context);
    final models = widget.models;
    // Measure with the ambient font the button text renders in.
    final textStyle = DefaultTextStyle.of(context).style.copyWith(fontSize: 13.5, fontWeight: FontWeight.w500);
    return LayoutBuilder(
      builder: (context, constraints) {
        final halfWidth = models.length == 1 ? constraints.maxWidth : (constraints.maxWidth - 8) / 2;
        // A name is never cut: at half width it may take two lines, and
        // past that it stands on its own full-width row.
        bool fitsHalf(String name) {
          if (models.length == 1) return true;
          final painter = TextPainter(
            text: TextSpan(text: name, style: textStyle),
            textDirection: Directionality.of(context),
          )..layout(maxWidth: halfWidth - 16);
          final fits = painter.computeLineMetrics().length <= 2;
          painter.dispose();
          return fits;
        }

        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final model in models)
              SizedBox(
                width: fitsHalf(model.name) ? halfWidth : constraints.maxWidth,
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    key: ModelsChangeKeys.readAloudModel(model.id),
                    borderRadius: BorderRadius.circular(10),
                    onTap: _selectingVoice == null ? () => _selectModel(model.id) : null,
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 40),
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                      decoration: BoxDecoration(
                        color: model.id == _model ? colors.text : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: colors.buttonBorder),
                      ),
                      child: Text(
                        model.name,
                        textAlign: TextAlign.center,
                        style: textStyle.copyWith(
                          color: model.id == _model ? colors.surface : colors.text,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _voiceRow(
    BuildContext context,
    AppLocalizations l10n,
    _RaVoice voice,
    ReadAloudState? cubitState,
  ) {
    final colors = ModelsChangeColors.of(context);
    final playing = cubitState?.sampleVoice == '${widget.providerId}|$_model|${voice.id}';
    // Defaults are suggested in the picker; only select writes the choice.
    final hasStoredVoice = widget.storedModel != null && widget.storedVoice != null;
    final stored = hasStoredVoice
        ? widget.storedModel == _model && widget.storedVoice == voice.id
        : _model == widget.defaultModel && widget.defaultVoice == voice.id;
    final genderLabel = voice.gender == 'male'
        ? l10n.modelsReadAloudMan
        : voice.gender == 'female'
        ? l10n.modelsReadAloudWoman
        : null;
    return ModelsChangeRow(
      key: ModelsChangeKeys.readAloudVoice(voice.id),
      title: voice.name,
      subtitle: genderLabel,
      selected: stored,
      leading: IconButton(
        key: ModelsChangeKeys.readAloudSample(voice.id),
        tooltip: playing ? l10n.stop : l10n.readAloud,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 36, height: 36),
        onPressed: widget.cubit == null || (!playing && widget.cubit!.sampleBlocked)
            ? null
            : () => _toggleSample(voice),
        icon: Icon(
          playing ? Symbols.pause_circle : Symbols.play_circle,
          size: 26,
          color: colors.primary,
        ),
      ),
      trailing: stored ? const ModelsChangeCheckMark() : null,
      onTap: _selectingVoice == null ? () => unawaited(_selectVoice(voice)) : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colors = ModelsChangeColors.of(context);
    final cubit = widget.cubit;

    Widget content(ReadAloudState? cubitState) {
      final blocked = cubit != null && cubitState?.sampleVoice == null && cubit.sampleBlocked;
      final Widget voicesBody;
      if (_loadingVoices) {
        voicesBody = const ModelsChangeLoading();
      } else if (_offline || _errorCode != null && _voices.isEmpty && _selectingVoice == null) {
        voicesBody = ModelsChangeRetryCard(
          message: _offline
              ? l10n.modelsReadAloudOffline
              : _listErrorText(l10n, _errorCode),
          onRetry: () => unawaited(_loadVoices()),
        );
      } else if (_voices.isEmpty) {
        voicesBody = Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Text(
            l10n.modelsNotReady,
            style: TextStyle(color: colors.muted, fontSize: 13),
          ),
        );
      } else {
        voicesBody = ModelsChangeBox(
          children: [
            for (final voice in _voices) _voiceRow(context, l10n, voice, cubitState),
          ],
        );
      }
      return ModelsChangeLayout(
        isSheet: widget.isSheet,
        title: widget.providerName,
        header: Row(
          children: [
            IconButton(
              tooltip: l10n.back,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 32, height: 32),
              onPressed: () => Navigator.of(context).pop(),
              icon: Icon(
                Icons.arrow_back,
                size: 20,
                color: colors.muted,
              ),
            ),
            Expanded(
              child: Text(
                widget.providerName,
                style: TextStyle(
                  color: colors.text,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            IconButton(
              tooltip: l10n.close,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 32, height: 32),
              onPressed: () => Navigator.of(context).pop('close'),
              icon: Icon(Symbols.close, size: 20, color: colors.muted),
            ),
          ],
        ),
        children: [
          const SizedBox(height: 10),
          if (_errorCode != null && !(_voices.isEmpty && _selectingVoice == null)) ...[
            ModelsChangeErrorText(
              message: readAloudCodeLabel(l10n, _errorCode),
            ),
            const SizedBox(height: 10),
          ],
          if (widget.models.length > 1) ...[
            _sectionTitle(context, l10n.model),
            _modelButtons(context),
            const SizedBox(height: 6),
          ],
          _sectionTitle(context, l10n.modelsReadAloudVoice),
          const SizedBox(height: 6),
          voicesBody,
        ],
        footer: !blocked && widget.isLocal
            ? null
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (blocked)
                    Text(l10n.modelsReadAloudReadingActive, style: TextStyle(color: colors.error, fontSize: 12.5)),
                  if (!widget.isLocal)
                    Text(
                      l10n.modelsReadAloudSampleCost,
                      style: TextStyle(color: colors.muted, fontSize: 12.5, height: 1.7),
                    ),
                ],
              ),
      );
    }

    if (cubit == null) return content(null);
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _stopSample();
      },
      child: BlocConsumer<ReadAloudCubit, ReadAloudState>(
        bloc: cubit,
        listenWhen: (previous, current) => current.sampleError != null && current.sampleError != previous.sampleError,
        listener: (context, state) {
          if (mounted) setState(() => _errorCode = state.sampleError);
        },
        builder: (context, state) => content(state),
      ),
    );
  }
}
