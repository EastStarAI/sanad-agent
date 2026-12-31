import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/settings/data/device_settings_client.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import 'models_change_shell.dart';

/// Opens the web search Change sheet and reports whether the choice changed.
Future<bool> showSearchChangeSheet(
  BuildContext context, {
  required DeviceConfig device,
  required DeviceSettingsClient client,
  ProviderPageProviderDto? serperConnection,
  bool serperConnectionSuppliesKey = false,
  VoidCallback? onOpenSerperConnection,
}) async {
  final changed = await showModelsChangeSurface<bool>(
    context,
    kind: 'search',
    builder: (sheetContext, isSheet) => _SearchChangeSheet(
      device: device,
      client: client,
      isSheet: isSheet,
      serperConnection: serperConnection,
      serperConnectionSuppliesKey: serperConnectionSuppliesKey,
      onOpenSerperConnection: onOpenSerperConnection,
    ),
  );
  return changed ?? false;
}

class _SearchChangeSheet extends StatefulWidget {
  const _SearchChangeSheet({
    required this.device,
    required this.client,
    required this.isSheet,
    required this.serperConnection,
    required this.serperConnectionSuppliesKey,
    required this.onOpenSerperConnection,
  });

  final DeviceConfig device;
  final DeviceSettingsClient client;
  final bool isSheet;

  /// Plan 746d: the single Serper connection the page already read; offered as
  /// the connection only with its own usable key, otherwise its present
  /// add-key row leads to its editor.
  final ProviderPageProviderDto? serperConnection;

  /// Whether [serperConnection] actually supplies the effective key; an
  /// external or unfinished `.env` key keeps the unnamed Serper row.
  final bool serperConnectionSuppliesKey;
  final VoidCallback? onOpenSerperConnection;

  @override
  State<_SearchChangeSheet> createState() => _SearchChangeSheetState();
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

class _SearchChangeSheetState extends State<_SearchChangeSheet> {
  final _SecretTextEditingController _keyController = _SecretTextEditingController();
  DeviceSettingsSnapshot? _settings;
  bool _loading = true;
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
    unawaited(_load());
  }

  @override
  void dispose() {
    // The key lives only in this controller and is dropped with the sheet.
    _keyController.clear();
    _keyController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadFailed = false;
    });
    try {
      final snapshot = await widget.client.load(widget.device);
      if (!mounted) return;
      setState(() {
        _settings = snapshot;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadFailed = true;
      });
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

  void _openConnectionEditor() {
    final callback = widget.onOpenSerperConnection;
    Navigator.of(context).pop(false);
    if (callback == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => callback());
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
              labelText: l10n.modelsChangeSearchKeyLabel,
              hintText: l10n.modelsChangeSearchKeyHint,
              labelStyle: TextStyle(color: colors.muted),
              hintStyle: TextStyle(color: colors.placeholder),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(
                  color: colors.buttonBorder,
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
    final Widget body;
    if (_loading && settings == null) {
      body = const ModelsChangeLoading();
    } else if (_loadFailed && settings == null) {
      body = ModelsChangeRetryCard(
        message: l10n.modelsChangeLoadError,
        onRetry: () => unawaited(_load()),
      );
    } else if (settings == null) {
      body = const ModelsChangeLoading();
    } else {
      final ddgSelected = settings.webSearchProvider == 'ddg';
      final serperSelected = settings.webSearchProvider == 'serper';
      final hasKey = settings.serperConfigured;
      final connection = widget.serperConnection;
      final connectionSuppliesKey =
          connection != null && widget.serperConnectionSuppliesKey && hasKey;
      final keylessConnection = connection != null && !hasKey;
      final showAddKey = !hasKey && !settings.serperKeyManagedExternally;
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_error != null) ...[
            ModelsChangeErrorText(message: _error!),
            const SizedBox(height: 10),
          ],
          ModelsChangeBox(
            children: [
              ModelsChangeRow(
                key: ModelsChangeKeys.searchOptionDdg,
                title: l10n.deviceSearchDuckDuckGo,
                subtitle: ddgSelected ? l10n.modelsChangeSearchDdgUsedNoKey : l10n.modelsChangeSearchDdgNoKey,
                selected: ddgSelected,
                trailing: ddgSelected ? const ModelsChangeCheckMark() : null,
                onTap: _saving ? null : () => unawaited(_choose('ddg')),
              ),
              if (connectionSuppliesKey)
                ModelsChangeRow(
                  key: ModelsChangeKeys.searchSerperConnection(connection.id),
                  title: connection.name,
                  subtitle: serperSelected ? l10n.modelsChangeUsedNow : l10n.modelsChangeSearchSerperHasKey,
                  selected: serperSelected,
                  trailing: serperSelected ? const ModelsChangeCheckMark() : null,
                  onTap: _saving ? null : () => unawaited(_choose('serper')),
                )
              else
                ModelsChangeRow(
                  key: ModelsChangeKeys.searchOptionSerper,
                  title: keylessConnection ? connection.name : l10n.deviceSearchSerper,
                  subtitle: hasKey ? l10n.modelsChangeSearchSerperHasKey : l10n.modelsChangeSearchSerperNeedsKey,
                  selected: serperSelected,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (serperSelected) ...[
                        const ModelsChangeCheckMark(),
                        if (!hasKey) const SizedBox(width: 8),
                      ],
                      if (showAddKey)
                        ModelsChangeActionButton(
                          key: ModelsChangeKeys.serperAddKey,
                          label: l10n.modelsChangeSearchAddKey,
                          onPressed: keylessConnection
                              ? _openConnectionEditor
                              : _toggleKeyEntry,
                        ),
                    ],
                  ),
                  // A connection without a usable key is not selectable; the
                  // present add-key row leads to its editor instead. An
                  // external or unfinished `.env` key stays selectable as
                  // Serper without naming a connection that does not own it.
                  onTap: keylessConnection || _saving
                      ? null
                      : () => unawaited(_choose('serper')),
                ),
              if (_keyEntryOpen && connection == null) _keyEditor(l10n, settings),
            ],
          ),
        ],
      );
    }

    return ModelsChangeLayout(
      isSheet: widget.isSheet,
      title: l10n.modelsTaskSearch,
      children: [const SizedBox(height: 10), body],
    );
  }
}
