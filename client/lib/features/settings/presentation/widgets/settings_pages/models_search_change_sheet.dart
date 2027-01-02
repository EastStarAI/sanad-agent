import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/model_brand_icon.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/open_add_provider.dart';
import 'package:sanad_client/features/settings/data/device_settings_client.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';

import 'models_change_shell.dart';

/// Opens the web search picker window and reports whether the choice
/// changed. Each search provider has no model below it, so each is one
/// plain row with its icon instead of an empty group. The window opens
/// on the last answer read for this device (held by
/// [DeviceSettingsClient]) and re-reads quietly behind the progress
/// line; a failed quiet read keeps the rows on screen.
Future<bool> showSearchChangeSheet(
  BuildContext context, {
  required DeviceConfig device,
  required DeviceSettingsClient client,
  ProviderSetupClient? setupClient,
  VoidCallback? onAddProvider,
  bool Function()? isStillCurrent,
  VoidCallback? onOpenDeviceSettings,
}) async {
  final changed = await showPickerWindow<bool>(
    context,
    builder: (sheetContext, isSheet) => KeyedSubtree(
      key: ModelsChangeKeys.searchSheet,
      child: _SearchPicker(
        device: device,
        client: client,
        setupClient: setupClient,
        onAddProvider: onAddProvider,
        isStillCurrent: isStillCurrent,
        isSheet: isSheet,
        onOpenDeviceSettings: onOpenDeviceSettings,
      ),
    ),
  );
  return changed ?? false;
}

class _SearchPicker extends StatefulWidget {
  const _SearchPicker({
    required this.device,
    required this.client,
    required this.setupClient,
    required this.onAddProvider,
    required this.isStillCurrent,
    required this.isSheet,
    required this.onOpenDeviceSettings,
  });

  final DeviceConfig device;
  final DeviceSettingsClient client;
  final ProviderSetupClient? setupClient;
  final VoidCallback? onAddProvider;
  final bool Function()? isStillCurrent;
  final bool isSheet;
  final VoidCallback? onOpenDeviceSettings;

  @override
  State<_SearchPicker> createState() => _SearchPickerState();
}

/// A text controller whose diagnostics never carry the secret it holds.
///
/// The stock controller formats the raw [TextEditingValue] through
/// `ValueNotifier.toString()`, and both `TextField` and `EditableText` add
/// the controller to widget diagnostics, so an obscured key would still
/// appear in controller/widget/state dumps. This controller reports only
/// whether text is present, eye open or closed.
class _SecretTextEditingController extends TextEditingController {
  @override
  String toString() => '_SecretTextEditingController(hidden)';
}

class _SearchPickerState extends State<_SearchPicker> {
  final _SecretTextEditingController _keyController = _SecretTextEditingController();
  late final bool Function()? _ownsPicker;
  DeviceSettingsSnapshot? _settings;
  bool _updating = false;
  bool _loadFailed = false;
  bool _saving = false;
  String? _error;
  bool _keyEntryOpen = false;
  bool _keyVisible = false;
  bool _savingKey = false;
  String? _keyError;

  @override
  void initState() {
    super.initState();
    final setup = widget.setupClient ??
        (getIt.isRegistered<ProviderSetupClient>() ? getIt<ProviderSetupClient>() : null);
    _ownsPicker = setup?.capturePickerOwnership(agent: widget.device);
    _settings = widget.client.cachedSnapshotFor(widget.device);
    unawaited(_reload());
  }

  @override
  void dispose() {
    // The key lives only in this controller and is dropped with the window.
    _keyController.clear();
    _keyController.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    if (_updating) return;
    setState(() {
      _updating = true;
      _loadFailed = false;
    });
    try {
      final snapshot = await widget.client.load(widget.device);
      if (!mounted) return;
      setState(() => _settings = snapshot);
    } catch (_) {
      if (!mounted) return;
      // A failed quiet read keeps the rows; the retry card is only for a
      // device whose answer was never read in this run.
      setState(() => _loadFailed = _settings == null);
    } finally {
      if (mounted) setState(() => _updating = false);
    }
  }

  Future<void> _choose(String provider) async {
    if (_saving) return;
    final l10n = AppLocalizations.of(context)!;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.client.update(widget.device, {
        'web_search_provider': provider,
      });
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = l10n.modelsChangeSaveFailed;
      });
    }
  }

  void _openDeviceSettings() {
    Navigator.of(context).pop(false);
    final callback = widget.onOpenDeviceSettings;
    if (callback == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => callback());
  }

  Future<void> _saveKey() async {
    final key = _keyController.text.trim();
    if (key.isEmpty || _savingKey) return;
    final l10n = AppLocalizations.of(context)!;
    setState(() {
      _savingKey = true;
      _keyError = null;
    });
    try {
      final updated = await widget.client.update(widget.device, {
        'serper_api_key': key,
      });
      if (!mounted) return;
      _keyController.clear();
      setState(() {
        _settings = updated;
        _savingKey = false;
        _keyEntryOpen = false;
        _keyVisible = false;
      });
    } catch (_) {
      if (!mounted) return;
      _keyController.clear();
      setState(() {
        _savingKey = false;
        _keyError = l10n.modelsChangeSaveFailed;
      });
    }
  }

  void _toggleKeyEntry() {
    setState(() {
      _keyEntryOpen = !_keyEntryOpen;
      _keyVisible = false;
      _keyError = null;
      _keyController.clear();
    });
  }

  void _addProvider() {
    if (_ownsPicker?.call() != true ||
        widget.isStillCurrent?.call() == false ||
        !canOpenAddProvider(widget.device, client: widget.setupClient)) {
      return;
    }
    final callback = widget.onAddProvider;
    if (callback != null) {
      final route = ModalRoute.of(context);
      if (route == null || !route.isCurrent) return;
      Navigator.of(context).pop();
      callback();
      return;
    }
    unawaited(
      openAddProvider(
        context,
        device: widget.device,
        initialAbility: 'search',
        client: widget.setupClient,
        closePicker: true,
      ),
    );
  }

  Widget _keyEditor(AppLocalizations l10n, DeviceSettingsSnapshot settings) {
    final colors = ModelsChangeColors.of(context);
    final managed = settings.serperKeyManagedExternally;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: ModelsChangeKeys.serperKeyField,
            controller: _keyController,
            obscureText: !_keyVisible,
            enableSuggestions: false,
            autocorrect: false,
            smartDashesType: SmartDashesType.disabled,
            smartQuotesType: SmartQuotesType.disabled,
            enabled: !_savingKey && !managed,
            cursorOpacityAnimates: ActivityAnimationPolicy.allowCaretOpacityAnimation,
            onChanged: (_) => setState(() {}),
            style: DefaultTextStyle.of(context).style.copyWith(
              color: colors.text,
              fontSize: 13.5,
            ),
            decoration: InputDecoration(
              isDense: true,
              filled: true,
              fillColor: AppGlass.innerSurface(context),
              labelText: l10n.modelsChangeSearchKeyLabel,
              hintText: l10n.modelsChangeSearchKeyHint,
              labelStyle: TextStyle(color: colors.muted),
              hintStyle: TextStyle(color: colors.placeholder),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(
                  color: AppGlass.innerBorder(context),
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(
                  color: colors.primary,
                ),
              ),
              suffixIcon: IconButton(
                key: ModelsChangeKeys.serperKeyEye,
                onPressed: () => setState(() => _keyVisible = !_keyVisible),
                icon: Icon(
                  _keyVisible ? Symbols.visibility_off : Symbols.visibility,
                  size: 19,
                  color: colors.muted,
                ),
              ),
            ),
          ),
          if (_keyError != null) ...[
            const SizedBox(height: 8),
            ModelsChangeErrorText(message: _keyError!),
          ],
          const SizedBox(height: 10),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: ModelsChangeActionButton(
              key: ModelsChangeKeys.serperKeySave,
              label: l10n.deviceSaveKey,
              emphasized: true,
              onPressed: _savingKey || managed || _keyController.text.trim().isEmpty
                  ? null
                  : () => unawaited(_saveKey()),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final settings = _settings;
    final List<Widget> slivers = [
      if (_error != null)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: ModelsChangeErrorText(message: _error!),
          ),
        ),
    ];
    if (settings == null) {
      slivers.add(
        SliverToBoxAdapter(
          child: _loadFailed
              ? ModelsChangeRetryCard(
                  message: l10n.modelsChangeLoadError,
                  onRetry: () => unawaited(_reload()),
                )
              : const ModelsChangeLoading(),
        ),
      );
    } else {
      final ddgSelected = settings.webSearchProvider == 'ddg';
      final serperSelected = settings.webSearchProvider == 'serper';
      final hasKey = settings.serperKeyAvailable;
      slivers.addAll([
        SliverPickerGroup(
          itemCount: 1,
          itemBuilder: (context, index) => PickerRow(
            key: ModelsChangeKeys.searchOptionDdg,
            title: l10n.deviceSearchDuckDuckGo,
            subtitle: ddgSelected ? l10n.modelsChangeSearchDdgUsedNoKey : l10n.modelsChangeSearchDdgNoKey,
            leading: ModelBrandIcon(
              providerId: 'ddg',
              displayName: l10n.deviceSearchDuckDuckGo,
              size: 18,
            ),
            selected: ddgSelected,
            onTap: _saving ? null : () => unawaited(_choose('ddg')),
          ),
        ),
        SliverPickerGroup(
          itemCount: _keyEntryOpen ? 2 : 1,
          itemBuilder: (context, index) {
            if (index == 1) return _keyEditor(l10n, settings);
            return PickerRow(
              key: ModelsChangeKeys.searchOptionSerper,
              title: settings.serperConnectionName ?? l10n.deviceSearchSerper,
              subtitle: hasKey ? l10n.modelsChangeSearchSerperHasKey : l10n.modelsChangeSearchSerperNeedsKey,
              leading: ModelBrandIcon(
                providerId: 'serper',
                displayName: settings.serperConnectionName ?? l10n.deviceSearchSerper,
                size: 18,
              ),
              selected: serperSelected,
              trailing: hasKey
                  ? null
                  : ModelsChangeActionButton(
                      key: ModelsChangeKeys.serperAddKey,
                      label: l10n.modelsChangeSearchAddKey,
                      onPressed: settings.serperKeyManagedExternally ? null : _toggleKeyEntry,
                    ),
              onTap: _saving ? null : () => unawaited(_choose('serper')),
            );
          },
        ),
      ]);
      if (canOpenAddProvider(widget.device, client: widget.setupClient)) {
        slivers.add(
          SliverToBoxAdapter(
            child: PickerAddProviderRow(
              key: ModelsChangeKeys.searchAddProvider,
              label: l10n.modelsAddProvider,
              onTap: _addProvider,
            ),
          ),
        );
      }
    }

    return PickerWindow(
      title: Text(l10n.modelsTaskSearch),
      isSheet: widget.isSheet,
      fitContent: true,
      isUpdating: settings != null && _updating,
      onRefresh: () => unawaited(_reload()),
      refreshTooltip: l10n.pickerRefresh,
      // The gear opens the Models and Providers page of this device through
      // the caller; opened from that page it only closes the window.
      onSettings: _openDeviceSettings,
      settingsTooltip: l10n.deviceSettings,
      slivers: slivers,
    );
  }
}
