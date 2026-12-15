import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_state.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/provider_discovery_notice.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/provider_setup_step_scaffold.dart';
import 'package:sanad_client/core/theme/activity_animation_policy.dart';

const _supportedProviderProtocols = [
  'openai_compatible',
  'anthropic_compatible',
];

/// Below this footer width the form's actions stack instead of sharing one row.
///
/// An iPhone-width dialog gives the form ~338 logical px, which cannot hold
/// Cancel + Back to providers + Continue on one line; wider (desktop) dialogs
/// keep the single row.
const double _stackedFooterMaxWidth = 420;

String _protocolDisplayName(AppLocalizations l10n, String protocol) => switch (protocol) {
  'openai_compatible' => l10n.providerSetupProtocolOpenAi,
  'anthropic_compatible' => l10n.providerSetupProtocolAnthropic,
  _ => protocol,
};

class ProviderInstanceFormView extends StatefulWidget {
  const ProviderInstanceFormView({
    super.key,
    this.globalAutoFailoverEnabled = true,
  });

  final bool globalAutoFailoverEnabled;

  @override
  State<ProviderInstanceFormView> createState() => _ProviderInstanceFormViewState();
}

class _ProviderInstanceFormViewState extends State<ProviderInstanceFormView> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _displayNameController;
  late final TextEditingController _baseUrlController;
  late final TextEditingController _newKeyController;
  late String _authMethod;
  late String _protocol;
  String _credentialAction = 'keep';
  late bool _allowAutoFailover;
  bool _showCredentialActions = false;
  bool _obscureKey = true;

  @override
  void initState() {
    super.initState();
    final cubit = context.read<ProviderSetupCubit>();
    final state = cubit.state;
    final instance = state.selectedInstance;
    final template = state.selectedTemplate;
    _displayNameController = TextEditingController(
      text: cubit.draftDisplayName ?? instance?.displayName ?? _suggestUniqueDisplayName(state, template, instance?.id),
    );
    _baseUrlController = TextEditingController(
      text: cubit.draftBaseUrl ?? instance?.baseUrl ?? template?.defaultBaseUrl ?? '',
    );
    _newKeyController = TextEditingController(text: cubit.draftApiKey);
    _authMethod = instance?.authMethod ?? template?.effectiveAuthMethods.firstOrNull ?? 'api_key';
    _protocol = cubit.draftProtocol ?? instance?.protocol ?? template?.protocol ?? 'openai_compatible';
    _allowAutoFailover = cubit.draftAllowAutoFailover ?? instance?.allowAutoFailover ?? true;
  }

  @override
  void dispose() {
    _displayNameController.dispose();
    _baseUrlController.dispose();
    _newKeyController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<ProviderSetupCubit, ProviderSetupState>(
      builder: (context, state) {
        final template = state.selectedTemplate;
        final selected = state.selectedInstance;
        final isEdit = selected != null && state.provisionalInstanceId != selected.id;
        final isCustom = template?.name == 'custom';
        final saving = state.operation == ProviderSetupOperation.savingDetails;
        final l10n = AppLocalizations.of(context)!;

        return Form(
          key: _formKey,
          child: ProviderSetupStepScaffold(
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  isEdit
                      ? l10n.providerSetupEditTitle
                      : l10n.providerSetupAddTitle(
                          template?.displayName ?? l10n.providerSetupProviderFallback,
                        ),
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 20),
                TextFormField(
                  cursorOpacityAnimates: ActivityAnimationPolicy.allowCaretOpacityAnimation,
                  key: const Key('provider_display_name_field'),
                  controller: _displayNameController,
                  decoration: InputDecoration(
                    labelText: l10n.providerSetupDisplayName,
                    hintText: l10n.providerSetupDisplayNameHint,
                    border: const OutlineInputBorder(),
                  ),
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return l10n.providerSetupDisplayNameRequired;
                    }
                    final normalized = value.trim().toLowerCase();
                    final duplicate = state.instances.any(
                      (instance) =>
                          instance.id != selected?.id && instance.displayName.trim().toLowerCase() == normalized,
                    );
                    return duplicate ? l10n.providerSetupDisplayNameDuplicate : null;
                  },
                ),
                const SizedBox(height: 24),
                Text(
                  l10n.providerSetupConnection,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  isEdit
                      ? l10n.providerSetupConnectionFixed
                      : l10n.providerSetupConnectionConfirm,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                if (isEdit)
                  _ReadOnlyConnectionValue(
                    label: l10n.providerSetupBaseUrl,
                    value: selected.baseUrl ?? l10n.providerSetupProviderDefault,
                  )
                else
                  TextFormField(
                    cursorOpacityAnimates: ActivityAnimationPolicy.allowCaretOpacityAnimation,
                    key: const Key('provider_base_url_field'),
                    controller: _baseUrlController,
                    decoration: InputDecoration(
                      labelText: l10n.providerSetupBaseUrl,
                      border: const OutlineInputBorder(),
                      prefixIcon: const Icon(Icons.link),
                    ),
                    validator: (value) =>
                        isCustom && (value == null || value.trim().isEmpty)
                        ? l10n.providerSetupBaseUrlRequired
                        : null,
                  ),
                const SizedBox(height: 12),
                if (!isEdit && isCustom)
                  DropdownButtonFormField<String>(
                    key: const Key('provider_protocol_field'),
                    initialValue: _protocol,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: l10n.providerSetupProtocol,
                      border: const OutlineInputBorder(),
                    ),
                    items: _supportedProviderProtocols
                        .map(
                          (protocol) => DropdownMenuItem(
                            value: protocol,
                            child: Text(
                              _protocolDisplayName(l10n, protocol),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (value) {
                      if (value != null) setState(() => _protocol = value);
                    },
                  )
                else
                  _ReadOnlyConnectionValue(
                    label: l10n.providerSetupProtocol,
                    value: _protocolDisplayName(
                      l10n,
                      selected?.protocol ?? _protocol,
                    ),
                  ),
                if (!isEdit && _authMethod == 'api_key') ...[
                  const SizedBox(height: 20),
                  TextFormField(
                    cursorOpacityAnimates: ActivityAnimationPolicy.allowCaretOpacityAnimation,
                    key: const Key('provider_api_key_field'),
                    controller: _newKeyController,
                    obscureText: _obscureKey,
                    decoration: InputDecoration(
                      labelText: template?.isApiKeyOptional == true
                          ? l10n.providerSetupApiKeyOptional
                          : l10n.providerSetupApiKey,
                      border: const OutlineInputBorder(),
                      prefixIcon: const Icon(Icons.vpn_key_outlined),
                      suffixIcon: IconButton(
                        onPressed: () => setState(() => _obscureKey = !_obscureKey),
                        icon: Icon(
                          _obscureKey ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                        ),
                      ),
                    ),
                    validator: (value) {
                      if (template?.isApiKeyOptional != true &&
                          (value == null || value.trim().isEmpty)) {
                        return l10n.providerSetupApiKeyRequired;
                      }
                      return null;
                    },
                  ),
                ],
                if (isEdit) ...[
                  const SizedBox(height: 24),
                  _buildCredentialSection(state),
                  const SizedBox(height: 24),
                  Text(
                    l10n.providerSetupDefaultModel,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  _ReadOnlyConnectionValue(
                    label: l10n.providerSetupCurrentModel,
                    value: selected.defaultModel ?? l10n.providerSetupNotSelected,
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: const Key('change_provider_model_button'),
                      onPressed: saving ? null : () => _changeModel(selected),
                      icon: const Icon(Icons.swap_horiz),
                      label: Text(l10n.providerSetupChangeModel),
                    ),
                  ),
                ],
                const SizedBox(height: 24),
                Text(
                  l10n.providerSetupReliability,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                SwitchListTile.adaptive(
                  key: const Key('provider_auto_failover_switch'),
                  contentPadding: EdgeInsets.zero,
                  value: _allowAutoFailover,
                  activeThumbColor: Theme.of(context).colorScheme.error,
                  activeTrackColor: Theme.of(context).colorScheme.error.withValues(alpha: 0.35),
                  title: Text(l10n.providerSetupAllowAutoFailover),
                  subtitle: widget.globalAutoFailoverEnabled
                      ? null
                      : Text(l10n.providerSetupGlobalFailoverOff),
                  onChanged: widget.globalAutoFailoverEnabled
                      ? (value) => setState(
                          () => _allowAutoFailover = value,
                        )
                      : null,
                ),
                Padding(
                  key: const Key('provider_auto_failover_warning'),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        size: 20,
                        color: Theme.of(context).colorScheme.error,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          l10n.providerSetupFailoverBody,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (isEdit) ...[
                  const SizedBox(height: 24),
                  Text(
                    l10n.providerSetupDangerZone,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      key: const Key('delete_provider_from_edit_button'),
                      onPressed: saving ? null : () => _deleteSelected(selected),
                      icon: const Icon(Icons.delete_outline),
                      label: Text(l10n.providerSetupDeleteProvider),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                ],
                if (state.verificationFailure != null) ...[
                  const SizedBox(height: 12),
                  ProviderDiscoveryNotice(
                    instanceId: state.selectedInstance?.id ?? 'setup',
                    error: state.verificationFailure,
                  ),
                ],
                if (state.error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    state.error!,
                    key: const Key('provider_form_error'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
            footer: LayoutBuilder(
              builder: (context, constraints) {
                final cancelButton = TextButton(
                  key: const Key('provider_form_cancel'),
                  onPressed: saving ? null : () => _cancel(context),
                  child: Text(l10n.cancel),
                );
                // A provisional instance is already persisted, so leaving must
                // not force a choice between an unusable form and deleting it
                // (issue 339 review 2). Keyed stably for driver automation.
                final backToListButton = state.provisionalInstanceId == null
                    ? null
                    : TextButton.icon(
                        key: const Key('provider_form_back_to_list'),
                        onPressed: saving
                            ? null
                            : () => unawaited(
                                context.read<ProviderSetupCubit>().finishSetupKeepingInstance(),
                              ),
                        icon: const Icon(Icons.arrow_back, size: 16),
                        label: Text(l10n.providerFormBackToList),
                      );
                final submitButton = FilledButton(
                  key: const Key('provider_form_submit'),
                  onPressed: saving ? null : _submit,
                  child: Text(
                    saving
                        ? l10n.providerSetupSaving
                        : (isEdit
                              ? l10n.providerSetupSaveChanges
                              : l10n.providerSetupContinue),
                  ),
                );

                // Three actions share this footer, which does not fit an
                // iPhone-width dialog on one line (the live iOS pass measured
                // 20 px of overflow at 338). Stack them instead of clipping, and
                // keep the single row above that width so a desktop dialog is
                // unchanged.
                if (constraints.maxWidth < _stackedFooterMaxWidth) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      cancelButton,
                      if (backToListButton != null) ...[
                        const SizedBox(height: 8),
                        backToListButton,
                      ],
                      const SizedBox(height: 8),
                      submitButton,
                    ],
                  );
                }

                return Row(
                  children: [
                    cancelButton,
                    if (backToListButton != null) ...[
                      const SizedBox(width: 8),
                      backToListButton,
                    ],
                    const Spacer(),
                    submitButton,
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _buildCredentialSection(ProviderSetupState state) {
    final l10n = AppLocalizations.of(context)!;
    final instance = state.selectedInstance!;
    final credential = instance.credential;
    final isApiKey = instance.authMethod == 'api_key';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.providerSetupCredential,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        if (isApiKey)
          _ReadOnlyConnectionValue(
            label: l10n.providerSetupStoredApiKey,
            value:
                credential?.maskedSecret ??
                (credential?.hasSecret == true
                    ? l10n.providerSetupStoredSecurely
                    : l10n.providerSetupNotSet),
          )
        else ...[
          _ReadOnlyConnectionValue(
            label: l10n.providerSetupConnectedAccount,
            value:
                credential?.accountLabel ??
                (credential?.hasSecret == true
                    ? l10n.providerSetupConnected
                    : l10n.providerSetupDisconnected),
          ),
          if (credential?.accountName != null &&
              credential!.accountName != credential.accountLabel) ...[
            const SizedBox(height: 8),
            _ReadOnlyConnectionValue(
              label: l10n.providerSetupAccountName,
              value: credential.accountName!,
            ),
          ],
        ],
        const SizedBox(height: 8),
        if (isApiKey && !_showCredentialActions)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('provider_credential_actions_button'),
              onPressed: () => setState(() => _showCredentialActions = true),
              icon: const Icon(Icons.key),
              label: Text(
                credential?.hasSecret == true
                    ? l10n.providerSetupReplaceOrRemoveKey
                    : l10n.providerSetupAddApiKey,
              ),
            ),
          ),
        if (isApiKey && _showCredentialActions) ...[
          DropdownButtonFormField<String>(
            key: const Key('provider_credential_action_field'),
            initialValue: _credentialAction,
            decoration: InputDecoration(
              labelText: l10n.providerSetupCredentialAction,
              border: const OutlineInputBorder(),
            ),
            items: [
              DropdownMenuItem(
                key: const Key('provider_credential_action_keep'),
                value: 'keep',
                child: Text(
                  credential?.hasSecret == true
                      ? l10n.providerSetupKeepExisting
                      : l10n.providerSetupKeepAsIs,
                ),
              ),
              DropdownMenuItem(
                key: const Key('provider_credential_action_replace'),
                value: 'replace',
                child: Text(l10n.providerSetupReplaceWithNewKey),
              ),
              if (credential?.hasSecret == true)
                DropdownMenuItem(
                  key: const Key('provider_credential_action_remove'),
                  value: 'remove',
                  child: Text(l10n.providerSetupRemoveCredential),
                ),
            ],
            onChanged: (value) {
              if (value != null) setState(() => _credentialAction = value);
            },
          ),
          if (_credentialAction == 'replace') ...[
            const SizedBox(height: 12),
            TextFormField(
              cursorOpacityAnimates: ActivityAnimationPolicy.allowCaretOpacityAnimation,
              key: const Key('provider_new_api_key_field'),
              controller: _newKeyController,
              obscureText: true,
              decoration: InputDecoration(
                labelText: l10n.providerSetupNewApiKey,
                border: const OutlineInputBorder(),
              ),
              validator: (value) =>
                  _credentialAction == 'replace' &&
                      (value == null || value.trim().isEmpty)
                  ? l10n.providerSetupNewApiKeyRequired
                  : null,
            ),
          ],
        ],
        if (!isApiKey)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('provider_credential_reconnect_button'),
              onPressed: () => _reconnect(instance),
              icon: const Icon(Icons.login),
              label: Text(l10n.providerSetupReconnectAccount),
            ),
          ),
      ],
    );
  }

  Future<void> _cancel(BuildContext context) async {
    final l10n = AppLocalizations.of(context)!;
    final cubit = context.read<ProviderSetupCubit>();
    if (cubit.state.provisionalInstanceId == null) {
      final instance = cubit.state.selectedInstance;
      if (instance != null && _hasUnsavedEdits(instance) && !await _confirmDiscardChanges()) {
        return;
      }
      instance == null ? cubit.backToPicker() : cubit.backToInstances();
      return;
    }
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.providerSetupDiscardSetupTitle),
        content: Text(l10n.providerSetupDiscardSetupBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.providerSetupKeepSetup),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.providerSetupDiscard),
          ),
        ],
      ),
    );
    if (discard == true && context.mounted) {
      await cubit.discardProvisionalSetup();
    }
  }

  bool _hasUnsavedEdits(ProviderInstanceDto instance) {
    return _displayNameController.text.trim() != instance.displayName ||
        _allowAutoFailover != instance.allowAutoFailover ||
        _credentialAction != 'keep' ||
        _newKeyController.text.trim().isNotEmpty;
  }

  Future<bool> _confirmDiscardChanges() async {
    final l10n = AppLocalizations.of(context)!;
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.providerSetupDiscardChangesTitle),
        content: Text(l10n.providerSetupDiscardChangesBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.providerSetupKeepEditing),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.providerSetupDiscardChanges),
          ),
        ],
      ),
    );
    return discard == true;
  }

  Future<void> _changeModel(ProviderInstanceDto instance) async {
    if (_hasUnsavedEdits(instance) && !await _confirmDiscardChanges()) return;
    if (!mounted) return;
    await context.read<ProviderSetupCubit>().changeSelectedInstanceModel();
  }

  Future<void> _reconnect(ProviderInstanceDto instance) async {
    if (_hasUnsavedEdits(instance) && !await _confirmDiscardChanges()) return;
    if (!mounted) return;
    await context.read<ProviderSetupCubit>().reconnectInstance(instance);
  }

  Future<void> _deleteSelected(ProviderInstanceDto instance) async {
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.providerSetupDeleteProviderTitle),
        content: Text(
          instance.isDefault
              ? l10n.providerSetupDeleteDefaultBody
              : l10n.providerSetupDeleteNamedBody(instance.displayName),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await context.read<ProviderSetupCubit>().removeInstance(instance.id);
    }
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_credentialAction == 'remove') {
      final l10n = AppLocalizations.of(context)!;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(l10n.providerSetupRemoveApiKeyTitle),
          content: Text(l10n.providerSetupRemoveApiKeyBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(l10n.remove),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    final cubit = context.read<ProviderSetupCubit>();
    final baseUrl = _baseUrlController.text.trim();
    final apiKey = _newKeyController.text.trim();
    cubit.rememberDraft(
      displayName: _displayNameController.text.trim(),
      protocol: _protocol,
      baseUrl: baseUrl.isEmpty ? null : baseUrl,
      apiKey: apiKey.isEmpty ? null : apiKey,
      allowAutoFailover: _allowAutoFailover,
    );
    unawaited(
      cubit.createOrUpdateInstance(
        displayName: _displayNameController.text.trim(),
        authMethod: _authMethod,
        protocol: _protocol,
        baseUrl: baseUrl.isEmpty ? null : baseUrl,
        allowAutoFailover: _allowAutoFailover,
        credentialAction: _credentialAction,
        newApiKey: apiKey.isEmpty ? null : apiKey,
      ),
    );
  }

  String _suggestUniqueDisplayName(
    ProviderSetupState state,
    ProviderTemplateDto? template,
    String? currentInstanceId,
  ) {
    final base = (template?.displayName ?? template?.name ?? 'Provider').trim();
    final names = state.instances
        .where((instance) => instance.id != currentInstanceId)
        .map((instance) => instance.displayName.trim().toLowerCase())
        .toSet();
    if (!names.contains(base.toLowerCase())) return base;
    var suffix = 2;
    while (names.contains('$base $suffix'.toLowerCase())) {
      suffix++;
    }
    return '$base $suffix';
  }
}

class _ReadOnlyConnectionValue extends StatelessWidget {
  const _ReadOnlyConnectionValue({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        border: Border.all(
          color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.55),
        ),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.labelSmall),
          const SizedBox(height: 2),
          SelectableText(value),
        ],
      ),
    );
  }
}
