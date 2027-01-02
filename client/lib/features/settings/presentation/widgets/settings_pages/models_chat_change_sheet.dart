import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/model_picker_dialog.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';

import 'models_change_shell.dart';

/// One chat-capable provider offered by the Change sheet.
///
/// Built from the page projection: only a ready provider whose chat ability is
/// enabled and executable is offered; a chat-off or signed-out provider is
/// never usable.
class ChatUsableProvider {
  const ChatUsableProvider({required this.id, required this.name, this.place});

  final String id;
  final String name;
  final String? place;
}

/// Opens the chat model Change window — the same picker window the conversation
/// opens — and saves the choice as the Agent's chat default.
///
/// Reports whether the choice changed. The catalog owner ([runtimeCubit]) and
/// the usage owner are the page's (or the app's), so reopening the window shows
/// the rows it last knew at once.
Future<bool> showChatChangeSheet(
  BuildContext context, {
  required DeviceConfig device,
  required ProviderSetupClient client,
  required List<ChatUsableProvider> providers,
  String? currentProviderId,
  String? currentModel,
  ProviderUsageCubit? usageCubit,
  ValueListenable<DeviceConfig>? deviceScope,
  VoidCallback? onAddProvider,
}) async {
  final changed = await showPickerWindow<bool>(
    context,
    builder: (sheetContext, isSheet) => _ChatChangeSheet(
      device: device,
      client: client,
      providers: providers,
      currentProviderId: currentProviderId,
      currentModel: currentModel,
      usageCubit: usageCubit,
      deviceScope: deviceScope,
      onAddProvider: onAddProvider,
      isSheet: isSheet,
    ),
  );
  return changed ?? false;
}

class _ChatChangeSheet extends StatefulWidget {
  const _ChatChangeSheet({
    required this.device,
    required this.client,
    required this.providers,
    required this.currentProviderId,
    required this.currentModel,
    required this.usageCubit,
    required this.deviceScope,
    required this.isSheet,
    this.onAddProvider,
  });

  final DeviceConfig device;
  final ProviderSetupClient client;
  final List<ChatUsableProvider> providers;
  final String? currentProviderId;
  final String? currentModel;
  final ProviderUsageCubit? usageCubit;
  final ValueListenable<DeviceConfig>? deviceScope;
  final VoidCallback? onAddProvider;
  final bool isSheet;

  @override
  State<_ChatChangeSheet> createState() => _ChatChangeSheetState();
}

class _ChatChangeSheetState extends State<_ChatChangeSheet> {
  bool _saving = false;
  String? _error;

  Future<bool> _select(String providerId, String model) async {
    // A pending save owns the sheet: a second tap never starts a second write.
    if (_saving) return false;
    final l10n = AppLocalizations.of(context)!;
    final device = widget.device;
    final client = widget.client;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await client.setChatDefault(
        providerInstanceId: providerId,
        defaultModel: model,
        agent: device,
      );
      return true;
    } catch (error) {
      if (!mounted) return false;
      setState(() {
        _saving = false;
        _error = switch (error) {
          ProviderDefaultError(code: 'chat_disabled') => l10n.modelsChangeChatDisabled,
          ProviderDefaultError(code: 'atomic_chat_default_unsupported') => l10n.modelsChangeAtomicDefaultUnsupported,
          _ => l10n.modelsChangeSaveFailed,
        };
      });
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ModelPickerDialog(
      agent: widget.device,
      client: widget.client,
      usageCubit: widget.usageCubit,
      deviceScope: widget.deviceScope,
      onAddProvider: widget.onAddProvider,
      isSheet: widget.isSheet,
      openedFromProviderSettings: true,
      activeProviderId: widget.currentProviderId,
      activeModelId: widget.currentModel,
      providerOrder: widget.providers.map((p) => p.id).toList(),
      title: l10n.modelsChangeChatTitle,
      searchHint: l10n.modelsChangeSearchHint,
      chosenSubtitle: l10n.modelsChangeUsedNow,
      note: l10n.modelsChangeChatNewConversationNote,
      windowKey: ModelsChangeKeys.chatSheet,
      keys: ModelPickerKeys(
        closeKey: const Key('models_change_close'),
        refreshKey: const Key('picker_window_refresh_btn'),
        settingsKey: const Key('picker_window_settings_btn'),
        searchFieldKey: ModelsChangeKeys.searchField,
        retryKey: ModelsChangeKeys.retry,
        errorKey: ModelsChangeKeys.error,
        noProvidersKey: ModelsChangeKeys.noProviders,
        optionKey: ModelsChangeKeys.option,
        groupKey: ModelsChangeKeys.group,
      ),
      errorText: _error,
      onSelected: _select,
    );
  }
}
