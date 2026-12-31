import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/features/provider_setup/data/models/auth_session_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_state.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_done_view.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_widgets.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/device_code_auth_view.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/loopback_auth_view.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

import 'provider_manage_widgets.dart' show manageWarningColor;

/// A Manage dialog on the shared window glass: one blur keeps the page
/// behind unreadable, so no dialog here paints an opaque surface.
class _GlassAlertDialog extends StatelessWidget {
  const _GlassAlertDialog({this.title, this.content, this.actions = const []});

  final Widget? title;
  final Widget? content;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return GlassDialogSurface(
      borderRadius: BorderRadius.circular(16),
      child: AlertDialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: title,
        content: content,
        actions: actions,
      ),
    );
  }
}

/// The faint inner layer for a field inside a glass dialog.
InputDecoration _glassFieldDecoration(
  BuildContext context, {
  String? labelText,
  String? hintText,
  String? errorText,
}) {
  return InputDecoration(
    labelText: labelText,
    hintText: hintText,
    errorText: errorText,
    filled: true,
    fillColor: AppGlass.innerSurface(context),
    border: OutlineInputBorder(
      borderSide: BorderSide(color: AppGlass.innerBorder(context)),
    ),
  );
}

class ProviderKeyDialogResult {
  const ProviderKeyDialogResult.replace(this.apiKey) : remove = false;
  const ProviderKeyDialogResult.remove() : apiKey = null, remove = true;

  final String? apiKey;
  final bool remove;
}

class ProviderAddressResult {
  const ProviderAddressResult({
    required this.baseUrl,
    this.apiKey,
    this.removeKey = false,
  });

  final String baseUrl;
  final String? apiKey;
  final bool removeKey;
}

class ChatReplacementChoice {
  const ChatReplacementChoice.replacement(this.replacementId) : leaveUnassigned = false;
  const ChatReplacementChoice.unassigned() : replacementId = null, leaveUnassigned = true;

  final String? replacementId;
  final bool leaveUnassigned;
}

/// Rename dialog: returns the trimmed new name or null when cancelled.
Future<String?> showProviderRenameDialog(
  BuildContext context, {
  required String initialName,
}) {
  final l10n = AppLocalizations.of(context)!;
  final controller = TextEditingController(text: initialName);
  return showDialog<String>(
    context: context,
    barrierColor: AppGlass.barrier,
    builder: (dialogContext) => _GlassAlertDialog(
      title: Text(l10n.providerManageRenameTitle),
      content: TextField(
        key: const Key('provider_manage_rename_field'),
        controller: controller,
        autofocus: true,
        decoration: _glassFieldDecoration(
          dialogContext,
          labelText: l10n.providerSetupDisplayName,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const Key('provider_manage_rename_save'),
          onPressed: () {
            final value = controller.text.trim();
            if (value.isEmpty) return;
            Navigator.pop(dialogContext, value);
          },
          child: Text(l10n.providerManageRenameSave),
        ),
      ],
    ),
  );
}

/// Key dialog: change key (never reads the stored key back) or remove it.
Future<ProviderKeyDialogResult?> showProviderKeyDialog(
  BuildContext context, {
  required bool hasSecret,
  required bool canRemove,
}) {
  final l10n = AppLocalizations.of(context)!;
  final controller = TextEditingController();
  String? validationError;
  return showDialog<ProviderKeyDialogResult>(
    context: context,
    barrierColor: AppGlass.barrier,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setState) => _GlassAlertDialog(
        title: Text(l10n.providerManageKeyTitle),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                hasSecret ? l10n.providerManageKeyStored : l10n.providerSetupNotSet,
                style: Theme.of(dialogContext).textTheme.bodyMedium,
              ),
              const SizedBox(height: 4),
              Text(
                l10n.providerManageKeyNeverShown,
                style: Theme.of(dialogContext).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('provider_manage_key_field'),
                controller: controller,
                obscureText: true,
                decoration: _glassFieldDecoration(
                  dialogContext,
                  labelText: l10n.providerSetupNewApiKey,
                  errorText: validationError,
                ),
              ),
            ],
          ),
        ),
        actions: [
          if (canRemove)
            TextButton(
              key: const Key('provider_manage_key_remove'),
              onPressed: () async {
                final confirmed = await showDialog<bool>(
                  context: dialogContext,
                  barrierColor: AppGlass.barrier,
                  builder: (confirmContext) => _GlassAlertDialog(
                    title: Text(l10n.providerSetupRemoveApiKeyTitle),
                    content: Text(l10n.providerSetupRemoveApiKeyBody),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(confirmContext, false),
                        child: Text(l10n.cancel),
                      ),
                      FilledButton(
                        key: const Key('provider_manage_key_remove_confirm'),
                        onPressed: () => Navigator.pop(confirmContext, true),
                        child: Text(l10n.remove),
                      ),
                    ],
                  ),
                );
                if (confirmed == true && dialogContext.mounted) {
                  Navigator.pop(
                    dialogContext,
                    const ProviderKeyDialogResult.remove(),
                  );
                }
              },
              child: Text(l10n.providerManageKeyRemove),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const Key('provider_manage_key_save'),
            onPressed: () {
              final value = controller.text.trim();
              if (value.isEmpty) {
                setState(() => validationError = l10n.providerSetupApiKeyRequired);
                return;
              }
              Navigator.pop(
                dialogContext,
                ProviderKeyDialogResult.replace(value),
              );
            },
            child: Text(
              hasSecret ? l10n.providerManageKeyChange : l10n.providerManageKeyAdd,
            ),
          ),
        ],
      ),
    ),
  );
}

/// Address editor: server address through `provider.instance.update`.
///
/// When the scheme, host or port changes and a key is stored, the editor asks
/// for the key again and saves both together, or saves without a key (which
/// removes the stored key). No stored key is ever sent to the new address.
Future<ProviderAddressResult?> showProviderAddressDialog(
  BuildContext context, {
  required String initialAddress,
  required bool hasStoredKey,
}) {
  return showDialog<ProviderAddressResult>(
    context: context,
    barrierColor: AppGlass.barrier,
    builder: (dialogContext) => _ProviderAddressDialog(
      initialAddress: initialAddress,
      hasStoredKey: hasStoredKey,
    ),
  );
}

class _ProviderAddressDialog extends StatefulWidget {
  const _ProviderAddressDialog({
    required this.initialAddress,
    required this.hasStoredKey,
  });

  final String initialAddress;
  final bool hasStoredKey;

  @override
  State<_ProviderAddressDialog> createState() => _ProviderAddressDialogState();
}

class _ProviderAddressDialogState extends State<_ProviderAddressDialog> {
  late final TextEditingController _addressController;
  final TextEditingController _keyController = TextEditingController();
  String? _addressError;
  String? _keyError;

  @override
  void initState() {
    super.initState();
    _addressController = TextEditingController(text: widget.initialAddress);
  }

  @override
  void dispose() {
    _addressController.dispose();
    _keyController.dispose();
    super.dispose();
  }

  bool get _needsKeyQuestion =>
      widget.hasStoredKey &&
      providerAddressOriginChanged(
        widget.initialAddress,
        _addressController.text,
      );

  String? _validateAddress() {
    final l10n = AppLocalizations.of(context)!;
    final value = _addressController.text.trim();
    final uri = Uri.tryParse(value);
    if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https') || uri.host.isEmpty) {
      return l10n.providerManageAddressInvalid;
    }
    return null;
  }

  void _save({required bool withoutKey}) {
    final l10n = AppLocalizations.of(context)!;
    final addressError = _validateAddress();
    if (addressError != null) {
      setState(() => _addressError = addressError);
      return;
    }
    final address = _addressController.text.trim();
    if (_needsKeyQuestion && !withoutKey) {
      final key = _keyController.text.trim();
      if (key.isEmpty) {
        setState(() => _keyError = l10n.providerManageAddressKeyRequired);
        return;
      }
      Navigator.pop(
        context,
        ProviderAddressResult(baseUrl: address, apiKey: key),
      );
      return;
    }
    Navigator.pop(
      context,
      ProviderAddressResult(
        baseUrl: address,
        removeKey: _needsKeyQuestion && withoutKey,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final needsQuestion = _needsKeyQuestion;
    return _GlassAlertDialog(
      title: Text(l10n.providerManageAddressField),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const Key('provider_manage_address_field'),
                controller: _addressController,
                decoration: _glassFieldDecoration(
                  context,
                  labelText: l10n.providerManageAddressField,
                  hintText: l10n.providerManageAddressHint,
                  errorText: _addressError,
                ),
                onChanged: (_) => setState(() {
                  _addressError = null;
                  _keyError = null;
                }),
              ),
              if (needsQuestion) ...[
                const SizedBox(height: 12),
                Text(
                  l10n.providerManageKeyQuestion,
                  key: const Key('provider_manage_address_key_question'),
                  style: TextStyle(
                    fontSize: 12.5,
                    color: manageWarningColor(context),
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const Key('provider_manage_address_key_field'),
                  controller: _keyController,
                  obscureText: true,
                  decoration: _glassFieldDecoration(
                    context,
                    labelText: l10n.providerSetupNewApiKey,
                    errorText: _keyError,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        if (needsQuestion)
          TextButton(
            key: const Key('provider_manage_address_save_without_key'),
            onPressed: () => _save(withoutKey: true),
            child: Text(l10n.providerManageAddressSaveWithoutKey),
          ),
        FilledButton(
          key: const Key('provider_manage_address_save'),
          onPressed: () => _save(withoutKey: false),
          child: Text(l10n.providerManageAddressSave),
        ),
      ],
    );
  }
}

/// True when the new URL changes the scheme, host or port (not merely the path).
bool providerAddressOriginChanged(String oldUrl, String newUrl) {
  final oldOrigin = _originOf(oldUrl);
  final newOrigin = _originOf(newUrl);
  if (newOrigin == null) return false;
  return oldOrigin != newOrigin;
}

String? _originOf(String url) {
  final trimmed = url.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.host.isEmpty) return null;
  final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
  return '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}:$port';
}

/// Chat-off replacement dialog when the provider is the present default.
Future<ChatReplacementChoice?> showChatReplacementDialog(
  BuildContext context, {
  required List<ProviderInstanceDto> choices,
}) {
  final l10n = AppLocalizations.of(context)!;
  String? selected = choices.isEmpty ? null : choices.first.id;
  return showDialog<ChatReplacementChoice>(
    context: context,
    barrierColor: AppGlass.barrier,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setState) {
        final theme = Theme.of(dialogContext);
        return _GlassAlertDialog(
          title: Text(l10n.providerManageChatReplacementTitle),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(l10n.providerManageChatReplacementBody),
                if (choices.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  for (final choice in choices)
                    ListTile(
                      key: Key('provider_manage_chat_replacement_${choice.id}'),
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        selected == choice.id ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                      ),
                      title: Text(choice.displayName),
                      onTap: () => setState(() => selected = choice.id),
                    ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(l10n.cancel),
            ),
            TextButton(
              key: const Key('provider_manage_chat_unassigned'),
              onPressed: () => Navigator.pop(
                dialogContext,
                const ChatReplacementChoice.unassigned(),
              ),
              child: Text(
                l10n.providerManageChatLeaveUnassigned,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
            FilledButton(
              key: const Key('provider_manage_chat_confirm'),
              onPressed: selected == null
                  ? null
                  : () => Navigator.pop(
                      dialogContext,
                      ChatReplacementChoice.replacement(selected),
                    ),
              child: Text(l10n.providerManageConfirm),
            ),
          ],
        );
      },
    ),
  );
}

/// Task 1282 relink: the device-code (or loopback) view inside a dialog
/// over this same connection. Approval closes it at once — the instance
/// keeps its id, its order and its default; no model step runs.
///
/// 1283: every other way out — the view's buttons, the X, an outside tap
/// (the barrier does not dismiss) and system Back — cancels exactly this
/// sign-in session once and waits for the answer before the route pops,
/// so the caller can close the cubit only after cancellation landed. A
/// finished relink is never cancelled.
Future<void> showProviderRelinkDialog(BuildContext context, ProviderSetupCubit cubit) {
  return showDialog<void>(
    context: context,
    barrierColor: AppGlass.barrier,
    barrierDismissible: false,
    builder: (dialogContext) {
      final l10n = AppLocalizations.of(dialogContext)!;
      var closing = false;
      void pop() {
        if (Navigator.of(dialogContext).canPop()) {
          Navigator.pop(dialogContext);
        }
      }

      Future<void> close() async {
        if (closing) return;
        closing = true;
        if (cubit.state.authPollStatus != AuthPollStatus.approved) {
          await cubit.cancelAuth();
        }
        if (dialogContext.mounted) pop();
      }

      void closePressed() => unawaited(close());

      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) closePressed();
        },
        child: Dialog(
          key: const Key('provider_manage_setup_dialog'),
          // 1292: this window is glass like every other window; its blur
          // keeps the manage page behind it unreadable.
          backgroundColor: Colors.transparent,
          elevation: 0,
          child: GlassDialogSurface(
            borderRadius: BorderRadius.circular(16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720, maxHeight: 640),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: BlocProvider<ProviderSetupCubit>.value(
                  value: cubit,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: IconButton(
                          key: const Key('provider_manage_setup_close'),
                          tooltip: l10n.close,
                          icon: const Icon(Icons.close),
                          onPressed: closePressed,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Expanded(
                        child: BlocListener<ProviderSetupCubit, ProviderSetupState>(
                          bloc: cubit,
                          listenWhen: (previous, next) =>
                              previous.authPollStatus != AuthPollStatus.approved &&
                              next.authPollStatus == AuthPollStatus.approved,
                          listener: (_, _) => pop(),
                          child: BlocBuilder<ProviderSetupCubit, ProviderSetupState>(
                            bloc: cubit,
                            builder: (context, state) {
                              if (state.status == ProviderSetupStatus.loopback) {
                                return LoopbackAuthView(onClose: closePressed);
                              }
                              return DeviceCodeAuthView(onClose: closePressed);
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// Task 1282 model change: the Add provider steps' last step over the
/// existing connection. Done saves the chosen model, and — when no chat
/// model is chosen yet — also makes it the chat default through Use,
/// exactly as in the steps (1282 review).
Future<void> showProviderModelDialog(
  BuildContext context,
  ProviderSetupCubit cubit, {
  required List<ProviderInstanceDto> fallbackInstances,
}) {
  return showDialog<void>(
    context: context,
    barrierColor: AppGlass.barrier,
    builder: (dialogContext) {
      return Dialog(
        key: const Key('provider_manage_setup_dialog'),
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: GlassDialogSurface(
          borderRadius: BorderRadius.circular(16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720, maxHeight: 640),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: BlocProvider<ProviderSetupCubit>.value(
                value: cubit,
                child: BlocBuilder<ProviderSetupCubit, ProviderSetupState>(
                  bloc: cubit,
                  builder: (context, state) {
                    final instance = state.selectedInstance;
                    final template = state.selectedTemplate;
                    final tasks = ProviderPageDto.chatOnlyFromInstances(
                      state.instances.isEmpty ? fallbackInstances : state.instances,
                    ).tasks;
                    Future<bool> useChatNow() async {
                      final current = instance;
                      if (current == null) return false;
                      final selected = cubit.state.selectedModel?.trim();
                      if (selected != null &&
                          selected.isNotEmpty &&
                          current.defaultModel?.trim() != selected &&
                          !await cubit.confirmModel()) {
                        return false;
                      }
                      return cubit.assignChatDefault(current.id);
                    }

                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AddProviderHeader(
                          title: instance?.displayName ?? '',
                          success: true,
                          onClose: () => Navigator.pop(dialogContext),
                        ),
                        const SizedBox(height: 8),
                        Expanded(
                          child: SingleChildScrollView(
                            child: instance == null || template == null
                                ? const Padding(
                                    padding: EdgeInsets.symmetric(vertical: 48),
                                    child: Center(child: AppProgressIndicator()),
                                  )
                                : AddProviderDoneView(
                                    cubit: cubit,
                                    template: template,
                                    instance: instance,
                                    tasks: tasks,
                                    chatInUse: state.instances.any(
                                      (candidate) => candidate.id == instance.id && candidate.isDefault,
                                    ),
                                    modelFailed:
                                        state.modelDiscoveryStatus == ModelDiscoveryStatus.failed ||
                                        state.modelDiscoveryStatus == ModelDiscoveryStatus.manual,
                                    loadingModels: state.modelDiscoveryStatus == ModelDiscoveryStatus.loading,
                                    onUseChat: useChatNow,
                                    onDone: () async {
                                      // 1282 review, as in the steps: with no
                                      // chat model chosen yet Done takes the
                                      // shown model for chat through Use.
                                      final chatTask = tasks.where((task) => task.ability == 'chat').firstOrNull;
                                      final declaresChat =
                                          template.abilities.isEmpty ||
                                          template.abilities.any(
                                            (ability) => ability.ability == 'chat',
                                          );
                                      final chatNotChosen = chatTask == null || chatTask.state != 'chosen';
                                      if (declaresChat && chatNotChosen) {
                                        if (!await useChatNow()) return;
                                      } else {
                                        final selected = cubit.state.selectedModel?.trim();
                                        if (selected != null &&
                                            selected.isNotEmpty &&
                                            instance.defaultModel?.trim() != selected &&
                                            !await cubit.confirmModel()) {
                                          return;
                                        }
                                      }
                                      if (dialogContext.mounted) {
                                        Navigator.pop(dialogContext);
                                      }
                                    },
                                    onManualModelSaved: () {},
                                    onReloadModels: () => cubit.refreshModels(),
                                  ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
