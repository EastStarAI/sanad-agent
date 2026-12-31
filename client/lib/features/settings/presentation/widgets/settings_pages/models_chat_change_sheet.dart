import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_runtime_cubit.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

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

/// Opens the chat model Change sheet and reports whether the choice changed.
Future<bool> showChatChangeSheet(
  BuildContext context, {
  required DeviceConfig device,
  required ProviderSetupClient client,
  required List<ChatUsableProvider> providers,
  String? currentProviderId,
  String? currentModel,
}) async {
  final changed = await showModelsChangeSurface<bool>(
    context,
    kind: 'chat',
    builder: (sheetContext, isSheet) => _ChatChangeSheet(
      device: device,
      client: client,
      providers: providers,
      currentProviderId: currentProviderId,
      currentModel: currentModel,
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
    required this.isSheet,
  });

  final DeviceConfig device;
  final ProviderSetupClient client;
  final List<ChatUsableProvider> providers;
  final String? currentProviderId;
  final String? currentModel;
  final bool isSheet;

  @override
  State<_ChatChangeSheet> createState() => _ChatChangeSheetState();
}

class _ChatChangeSheetState extends State<_ChatChangeSheet> {
  final TextEditingController _searchController = TextEditingController();
  late final ProviderRuntimeCubit _runtime;
  String _query = '';
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _runtime = ProviderRuntimeCubit(
      client: widget.client,
      agent: widget.device,
    );
  }

  @override
  void dispose() {
    _searchController.dispose();
    unawaited(_runtime.close());
    super.dispose();
  }

  Future<void> _select(String providerId, String model) async {
    // A pending save owns the sheet: a second tap never starts a second write.
    if (_saving) return;
    final l10n = AppLocalizations.of(context)!;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.client.setChatDefault(
        providerInstanceId: providerId,
        defaultModel: model,
        agent: widget.device,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = switch (error) {
          ProviderDefaultError(code: 'chat_disabled') => l10n.modelsChangeChatDisabled,
          ProviderDefaultError(code: 'atomic_chat_default_unsupported') => l10n.modelsChangeAtomicDefaultUnsupported,
          _ => l10n.modelsChangeSaveFailed,
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return BlocBuilder<ProviderRuntimeCubit, ProviderRuntimeState>(
      bloc: _runtime,
      builder: (context, state) {
        final colors = ModelsChangeColors.of(context);
        final query = _query.trim().toLowerCase();
        final groups = <(ChatUsableProvider, List<String>)>[];
        for (final provider in widget.providers) {
          ProviderModelGroupLookup? lookup;
          for (final group in state.groups) {
            if (group.providerId == provider.id && group.runtimeReady) {
              lookup = ProviderModelGroupLookup(group.models.models);
              break;
            }
          }
          if (lookup == null) continue;
          final models = lookup.models
              .where(
                (model) => query.isEmpty || model.toLowerCase().contains(query),
              )
              .toList(growable: false);
          if (models.isEmpty && query.isNotEmpty) continue;
          if (provider.id == widget.currentProviderId) {
            groups.insert(0, (provider, models));
          } else {
            groups.add((provider, models));
          }
        }

        final Widget body;
        if (widget.providers.isEmpty) {
          body = Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Text(
              l10n.modelsChangeNoUsableProviders,
              key: ModelsChangeKeys.noProviders,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: colors.muted,
                fontSize: 13,
              ),
            ),
          );
        } else if (state.loading && state.groups.isEmpty) {
          body = const ModelsChangeLoading();
        } else if (state.error != null && state.groups.isEmpty) {
          body = ModelsChangeRetryCard(
            message: l10n.modelsChangeLoadError,
            onRetry: () => unawaited(_runtime.refreshModels()),
          );
        } else if (groups.isEmpty) {
          body = Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Text(
              query.isEmpty ? l10n.providerSetupNoModels : l10n.noModelsMatch(_query.trim()),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: colors.muted,
                fontSize: 13,
              ),
            ),
          );
        } else {
          body = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (provider, models) in groups) ...[
                ModelsChangeSectionHeader(
                  title: Text(
                    provider.name,
                    key: ModelsChangeKeys.group(provider.id),
                    style: TextStyle(
                      color: colors.muted,
                      fontSize: 12.5,
                      height: 1.6,
                    ),
                  ),
                  chip: provider.place == null ? null : ModelsChangePlaceChip(place: provider.place),
                ),
                ModelsChangeBox(
                  children: [
                    for (final model in models)
                      ModelsChangeRow(
                        key: ModelsChangeKeys.option(provider.id, model),
                        title: model,
                        subtitle: provider.id == widget.currentProviderId && model == widget.currentModel
                            ? l10n.modelsChangeUsedNow
                            : null,
                        selected: provider.id == widget.currentProviderId && model == widget.currentModel,
                        trailing: provider.id == widget.currentProviderId && model == widget.currentModel
                            ? const ModelsChangeCheckMark()
                            : null,
                        onTap: _saving ? null : () => unawaited(_select(provider.id, model)),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  l10n.modelsChangeChatNewConversationNote,
                  style: TextStyle(
                    color: colors.muted,
                    fontSize: 12.5,
                    height: 1.7,
                  ),
                ),
              ),
            ],
          );
        }

        return ModelsChangeLayout(
          isSheet: widget.isSheet,
          title: l10n.modelsChangeChatTitle,
          children: [
            const SizedBox(height: 10),
            ModelsChangeSearchField(
              controller: _searchController,
              hint: l10n.modelsChangeSearchHint,
              onChanged: (value) => setState(() => _query = value),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              ModelsChangeErrorText(message: _error!),
            ],
            body,
          ],
        );
      },
    );
  }
}

/// Small holder so the group loop reads one field instead of a nullable group.
class ProviderModelGroupLookup {
  const ProviderModelGroupLookup(this.models);

  final List<String> models;
}
