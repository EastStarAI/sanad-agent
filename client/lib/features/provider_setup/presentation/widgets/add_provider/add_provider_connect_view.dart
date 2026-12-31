import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/provider_setup/data/models/auth_session_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_state.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_widgets.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/device_code_auth_view.dart'
    show VerificationPageLauncher;
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/toast_utils.dart';
import 'package:url_launcher/url_launcher.dart';

/// Which connection shape step 2 shows for one template.
enum AddProviderConnectKind { key, deviceCode, loopback, local, custom }

AddProviderConnectKind addProviderConnectKindOf(ProviderTemplateDto template) {
  if (template.name == 'custom') return AddProviderConnectKind.custom;
  if (template.authFlow == 'device_code') return AddProviderConnectKind.deviceCode;
  if (template.authFlow == 'loopback') return AddProviderConnectKind.loopback;
  if (template.place == 'local' ||
      (template.place == null && template.authFlow == 'custom_endpoint' && template.name != 'custom')) {
    return AddProviderConnectKind.local;
  }
  return AddProviderConnectKind.key;
}

/// Sends the per-ability state a template declares and Sanad can execute today.
Map<String, bool>? addProviderAbilitiesFor(ProviderTemplateDto template) {
  if (template.abilities.isEmpty) return null;
  final enabled = <String, bool>{};
  for (final ability in template.abilities) {
    if (ability.executable) enabled[ability.ability] = true;
  }
  return enabled.isEmpty ? null : enabled;
}

String addProviderTemplateName(ProviderTemplateDto template) => switch (template.name) {
  'openai-codex' => 'ChatGPT',
  'ollama' => 'Ollama',
  'lm-studio' => 'LM Studio',
  'llama-cpp' => 'llama.cpp',
  _ => template.displayName.trim().isEmpty ? template.name : template.displayName.trim(),
};

String addProviderSuggestedName(
  ProviderTemplateDto template,
  List<ProviderInstanceDto> instances,
) {
  final base = addProviderTemplateName(template);
  final taken = {
    for (final instance in instances) instance.displayName.trim().toLowerCase(),
  };
  if (!taken.contains(base.toLowerCase())) return base;
  var suffix = 2;
  while (taken.contains('$base $suffix'.toLowerCase())) {
    suffix++;
  }
  return '$base $suffix';
}

Future<void> startAddProviderOAuth({
  required ProviderSetupCubit cubit,
  required ProviderTemplateDto template,
  required String displayName,
}) {
  return cubit.createOrUpdateInstance(
    displayName: displayName,
    authMethod: template.authFlow == 'loopback' ? 'loopback' : 'device_code',
    protocol: template.protocol,
    abilities: addProviderAbilitiesFor(template),
    cleanupProvisionalOnFailure: true,
  );
}

/// Step 2: only the fields this provider needs, with what the user typed kept
/// across every failure.
class AddProviderConnectView extends StatefulWidget {
  const AddProviderConnectView({
    super.key,
    required this.cubit,
    required this.template,
    required this.instances,
    required this.deviceName,
    this.verificationLauncher,
  });

  final ProviderSetupCubit cubit;
  final ProviderTemplateDto template;
  final List<ProviderInstanceDto> instances;
  final String deviceName;
  final VerificationPageLauncher? verificationLauncher;

  @override
  State<AddProviderConnectView> createState() => _AddProviderConnectViewState();
}

class _AddProviderConnectViewState extends State<AddProviderConnectView> {
  late final TextEditingController _nameController;
  late final TextEditingController _baseUrlController;
  late final TextEditingController _keyController;
  late String _protocol;
  bool _obscure = true;
  String? _localError;
  String? _lastSessionId;

  AddProviderConnectKind get _kind => addProviderConnectKindOf(widget.template);

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(
      text: addProviderSuggestedName(widget.template, widget.instances),
    );
    _baseUrlController = TextEditingController(
      text: _kind == AddProviderConnectKind.custom || _kind == AddProviderConnectKind.local
          ? (widget.template.defaultBaseUrl ?? '')
          : '',
    );
    _keyController = TextEditingController();
    _protocol = widget.template.protocol.isEmpty ? 'openai_compatible' : widget.template.protocol;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _baseUrlController.dispose();
    _keyController.dispose();
    super.dispose();
  }

  String? _validateName(AppLocalizations l10n, List<ProviderInstanceDto> instances) {
    final name = _nameController.text.trim();
    if (name.isEmpty) return l10n.providerSetupDisplayNameRequired;
    final normalized = name.toLowerCase();
    if (widget.instances.any(
      (instance) => instance.displayName.trim().toLowerCase() == normalized,
    )) {
      return l10n.providerSetupDisplayNameDuplicate;
    }
    return null;
  }

  Future<void> _submitUndoable(AppLocalizations l10n) async {
    if (!mounted) return;
    final state = context.read<ProviderSetupCubit>().state;
    if (state.operation == ProviderSetupOperation.savingDetails) return;
    final nameError = _validateName(l10n, widget.instances);
    if (nameError != null) {
      setState(() => _localError = nameError);
      return;
    }
    final key = _keyController.text.trim();
    final keyOptional =
        widget.template.isApiKeyOptional ||
        _kind == AddProviderConnectKind.local ||
        _kind == AddProviderConnectKind.custom;
    if (_kind == AddProviderConnectKind.key && !keyOptional && key.isEmpty) {
      setState(() => _localError = l10n.providerSetupApiKeyRequired);
      return;
    }
    String? baseUrl;
    if (_kind == AddProviderConnectKind.local || _kind == AddProviderConnectKind.custom) {
      baseUrl = _baseUrlController.text.trim();
      if (baseUrl.isEmpty) {
        setState(() => _localError = l10n.addProviderServerAddressRequired);
        return;
      }
    }
    setState(() => _localError = null);
    final cubit = context.read<ProviderSetupCubit>();
    cubit.clearVerificationError();
    await cubit.createOrUpdateInstance(
      displayName: _nameController.text.trim(),
      authMethod: 'api_key',
      protocol: _protocol,
      baseUrl: baseUrl,
      abilities: addProviderAbilitiesFor(widget.template),
      newApiKey: key.isEmpty ? null : key,
      cleanupProvisionalOnFailure: true,
    );
  }

  Future<void> _startOAuth() async {
    final l10n = AppLocalizations.of(context)!;
    final state = context.read<ProviderSetupCubit>().state;
    if (state.operation == ProviderSetupOperation.savingDetails) return;
    final nameError = _validateName(l10n, widget.instances);
    if (nameError != null) {
      setState(() => _localError = nameError);
      return;
    }
    setState(() => _localError = null);
    final cubit = context.read<ProviderSetupCubit>();
    cubit.clearVerificationError();
    await startAddProviderOAuth(
      cubit: cubit,
      template: widget.template,
      displayName: _nameController.text.trim(),
    );
  }

  Future<void> _copyCode(String code) async {
    final l10n = AppLocalizations.of(context)!;
    // Copying is a route to the sign-in page too: carry the typed name now.
    await context.read<ProviderSetupCubit>().renameSelectedInstance(_nameController.text);
    if (!mounted) return;
    try {
      await Clipboard.setData(ClipboardData(text: code));
      if (mounted) ToastUtils.showSuccess(context, l10n.providerSetupDeviceCodeCopied);
    } catch (_) {
      if (mounted) ToastUtils.showError(context, l10n.providerSetupDeviceCodeCopyFailed);
    }
  }

  Future<void> _openVerification(AuthSessionDto session) async {
    // Carry the typed name into the commit now; opening the page is not a
    // keyboard submit, so the field's onSubmitted rename would be lost.
    await context.read<ProviderSetupCubit>().renameSelectedInstance(_nameController.text);
    if (!mounted) return;
    final url = session.verificationUriComplete ?? session.verificationUri;
    final uri = url == null ? null : Uri.tryParse(url);
    if (uri == null) return;
    try {
      final opened =
          await (widget.verificationLauncher?.call(uri) ?? launchUrl(uri, mode: LaunchMode.externalApplication));
      if (mounted) {
        context.read<ProviderSetupCubit>().recordVerificationLaunch(
          sessionId: session.sessionId,
          opened: opened,
        );
      }
    } catch (_) {
      if (mounted) {
        context.read<ProviderSetupCubit>().recordVerificationLaunch(
          sessionId: session.sessionId,
          opened: false,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return BlocBuilder<ProviderSetupCubit, ProviderSetupState>(
      builder: (context, state) {
        final saving = state.operation == ProviderSetupOperation.savingDetails;
        switch (_kind) {
          case AddProviderConnectKind.deviceCode:
            return _buildDeviceCode(context, l10n, state, saving);
          case AddProviderConnectKind.loopback:
            return _buildLoopback(context, l10n, state, saving);
          case AddProviderConnectKind.key:
          case AddProviderConnectKind.local:
          case AddProviderConnectKind.custom:
            return _buildFields(context, l10n, state, saving);
        }
      },
    );
  }

  Widget _nameField(
    BuildContext context,
    AppLocalizations l10n, {
    bool editable = true,
    bool oauthRename = false,
  }) {
    return AddProviderLabeledField(
      label: l10n.addProviderDisplayNameLabel,
      error:
          _localError == l10n.providerSetupDisplayNameRequired || _localError == l10n.providerSetupDisplayNameDuplicate
          ? _localError
          : null,
      child: AddProviderInput(
        fieldKey: const Key('add_provider_name_field'),
        controller: _nameController,
        enabled: editable,
        onChanged: (value) {
          context.read<ProviderSetupCubit>().rememberTypedDisplayName(value);
          if (_localError != null) setState(() => _localError = null);
        },
        onSubmitted: (value) {
          if (oauthRename) {
            unawaited(context.read<ProviderSetupCubit>().renameSelectedInstance(value));
          }
        },
      ),
    );
  }

  Widget _buildFields(
    BuildContext context,
    AppLocalizations l10n,
    ProviderSetupState state,
    bool saving,
  ) {
    final isLocal = _kind == AddProviderConnectKind.local;
    final isCustom = _kind == AddProviderConnectKind.custom;
    final keyRejected = state.verificationFailure != null && state.verificationFailure!.definitive;
    final saveFailed = state.error != null && !keyRejected;
    final docsUrl = widget.template.docsUrl?.trim();
    final showWhere = !isLocal && !isCustom && docsUrl != null && docsUrl.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _nameField(context, l10n),
        if (isLocal || isCustom)
          AddProviderLabeledField(
            label: l10n.addProviderServerAddress,
            error: _localError == l10n.addProviderServerAddressRequired ? _localError : null,
            child: AddProviderInput(
              fieldKey: const Key('add_provider_base_url_field'),
              controller: _baseUrlController,
              dirLtr: true,
              keyboardType: TextInputType.url,
              onChanged: (_) {
                if (_localError != null) setState(() => _localError = null);
              },
            ),
          ),
        if (isCustom)
          AddProviderLabeledField(
            label: l10n.addProviderConnectionMethod,
            child: Container(
              height: 46,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: context.addProviderFill(context.ap.field),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: context.addProviderEdge(context.ap.fieldBorder)),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  key: const Key('add_provider_protocol_field'),
                  value: _protocol,
                  isExpanded: true,
                  dropdownColor: context.ap.card,
                  icon: Icon(
                    Icons.expand_more,
                    color: context.glassMuted,
                  ),
                  // ignore: prefer_const_constructors
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    fontSize: 14,
                    color: context.ap.text,
                  ),
                  items: [
                    DropdownMenuItem(
                      value: 'openai_compatible',
                      child: Text(
                        l10n.addProviderProtocolOpenAi,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'anthropic_compatible',
                      child: Text(
                        l10n.addProviderProtocolAnthropic,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                  onChanged: saving
                      ? null
                      : (value) {
                          if (value != null) {
                            setState(() => _protocol = value);
                          }
                        },
                ),
              ),
            ),
          ),
        AddProviderLabeledField(
          label: isLocal || isCustom ? l10n.providerSetupApiKeyOptional : l10n.providerSetupApiKey,
          error: keyRejected
              ? l10n.addProviderKeyRejected(addProviderTemplateName(widget.template))
              : (_localError == l10n.providerSetupApiKeyRequired ? _localError : null),
          child: AddProviderInput(
            fieldKey: const Key('add_provider_api_key_field'),
            controller: _keyController,
            obscure: _obscure,
            error: keyRejected || _localError == l10n.providerSetupApiKeyRequired,
            suffix: IconButton(
              key: const Key('add_provider_api_key_visibility'),
              onPressed: () => setState(() => _obscure = !_obscure),
              icon: Icon(
                _obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                size: 20,
                color: context.glassMuted,
              ),
            ),
            onChanged: (_) {
              if (_localError != null) setState(() => _localError = null);
            },
          ),
        ),
        if (showWhere)
          AddProviderLinkRow(
            keyName: 'add_provider_where_key',
            icon: Icons.open_in_new,
            text: l10n.addProviderWhereKey,
            onTap: () => _launchUrl(docsUrl),
          ),
        if (!isLocal && !isCustom)
          AddProviderNote(
            l10n.addProviderKeySavedNote(widget.deviceName),
            top: showWhere ? 4 : 16,
          ),
        if (isLocal)
          AddProviderNote(
            l10n.addProviderLocalServerNote(
              addProviderTemplateName(widget.template),
              widget.deviceName,
            ),
            top: 16,
          ),
        if (saveFailed)
          AddProviderMessageRow(
            icon: Icons.error_outline,
            text: l10n.addProviderSaveFailed,
            color: context.ap.error,
            top: 12,
          ),
        const SizedBox(height: 16),
        AddProviderPrimaryButton(
          buttonKey: const Key('add_provider_connect_button'),
          label: l10n.addProviderConnect,
          onPressed: saving ? null : () => unawaited(_submitUndoable(l10n)),
        ),
      ],
    );
  }

  Widget _codeCard(
    BuildContext context,
    String code, {
    required bool struck,
    required bool showCopy,
  }) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 14),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: BoxDecoration(
        color: context.addProviderFill(context.ap.card),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.addProviderEdge(context.ap.fieldBorder)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Text(
                code,
                key: const Key('add_provider_device_code'),
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontSize: 30,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 5,
                  color: struck ? context.glassMuted.withValues(alpha: 0.75) : context.ap.text,
                  decoration: struck ? TextDecoration.lineThrough : null,
                ),
              ),
            ),
          ),
          if (showCopy)
            IconButton(
              key: const Key('add_provider_copy_code'),
              onPressed: () => unawaited(_copyCode(code)),
              icon: const Icon(Icons.copy_outlined),
              color: context.glassMuted,
            ),
        ],
      ),
    );
  }

  Widget _buildDeviceCode(
    BuildContext context,
    AppLocalizations l10n,
    ProviderSetupState state,
    bool saving,
  ) {
    final session = state.authSession;
    final expired =
        state.authPollStatus == AuthPollStatus.expired ||
        state.authPollStatus == AuthPollStatus.cancelled ||
        (state.error != null && session == null);
    if (session != null && session.sessionId != _lastSessionId) {
      _lastSessionId = session.sessionId;
    }
    if (expired) {
      final code = session?.userCode ?? '';
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AddProviderMessageRow(
            icon: Icons.schedule,
            text: l10n.addProviderCodeExpired,
            color: context.ap.warning,
            top: 8,
          ),
          if (code.isNotEmpty) _codeCard(context, code, struck: true, showCopy: false),
          if (state.error != null && !state.provisionalDeleteFailed)
            AddProviderMessageRow(
              icon: Icons.error_outline,
              text: l10n.addProviderSaveFailed,
              color: context.ap.error,
            ),
          const SizedBox(height: 16),
          AddProviderPrimaryButton(
            buttonKey: const Key('add_provider_new_code_button'),
            label: l10n.addProviderNewCode,
            icon: Icons.refresh,
            onPressed: saving ? null : () => unawaited(_startOAuth()),
          ),
        ],
      );
    }
    if (session == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _nameField(context, l10n, oauthRename: true),
          const SizedBox(height: 24),
          if (saving)
            const Center(child: CircularProgressIndicator())
          else ...[
            if (state.error != null)
              AddProviderMessageRow(
                icon: Icons.error_outline,
                text: l10n.addProviderSaveFailed,
                color: context.ap.error,
              ),
            const SizedBox(height: 16),
            AddProviderPrimaryButton(
              buttonKey: const Key('add_provider_oauth_retry_button'),
              label: l10n.retry,
              onPressed: saving ? null : () => unawaited(_startOAuth()),
            ),
          ],
        ],
      );
    }
    final waiting = state.authPollStatus == null || state.authPollStatus == AuthPollStatus.pending;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _nameField(context, l10n, oauthRename: true),
        AddProviderNote(l10n.addProviderSignInInstructions, top: 14),
        _codeCard(
          context,
          session.userCode ?? '',
          struck: false,
          showCopy: (session.userCode ?? '').isNotEmpty,
        ),
        AddProviderPrimaryButton(
          buttonKey: const Key('add_provider_open_sign_in_button'),
          label: l10n.addProviderOpenSignInPage,
          icon: Icons.open_in_new,
          onPressed: () => unawaited(_openVerification(session)),
        ),
        if (waiting)
          AddProviderNote(
            l10n.addProviderWaitingSignIn,
            alignment: TextAlign.center,
            top: 14,
          )
        else if (state.authPollStatus == AuthPollStatus.error || state.authPollStatus == AuthPollStatus.cancelled)
          AddProviderMessageRow(
            icon: Icons.error_outline,
            text: l10n.addProviderSaveFailed,
            color: context.ap.error,
            top: 14,
          ),
      ],
    );
  }

  Widget _buildLoopback(
    BuildContext context,
    AppLocalizations l10n,
    ProviderSetupState state,
    bool saving,
  ) {
    final session = state.authSession;
    if (session == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _nameField(context, l10n, oauthRename: true),
          const SizedBox(height: 24),
          if (saving)
            const Center(child: CircularProgressIndicator())
          else ...[
            if (state.error != null)
              AddProviderMessageRow(
                icon: Icons.error_outline,
                text: l10n.addProviderSaveFailed,
                color: context.ap.error,
              ),
            const SizedBox(height: 16),
            AddProviderPrimaryButton(
              buttonKey: const Key('add_provider_oauth_retry_button'),
              label: l10n.retry,
              onPressed: saving ? null : () => unawaited(_startOAuth()),
            ),
          ],
        ],
      );
    }
    final waiting = state.authPollStatus == null || state.authPollStatus == AuthPollStatus.pending;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _nameField(context, l10n, oauthRename: true),
        AddProviderNote(l10n.providerSetupLoopbackSubtitle, top: 14),
        const SizedBox(height: 16),
        AddProviderPrimaryButton(
          buttonKey: const Key('add_provider_open_sign_in_button'),
          label: l10n.providerSetupOpenAuthorizationPage,
          icon: Icons.open_in_new,
          onPressed: () => unawaited(_openVerification(session)),
        ),
        if (waiting)
          AddProviderNote(
            l10n.providerSetupWaitingForBrowserAuthorization,
            alignment: TextAlign.center,
            top: 14,
          ),
      ],
    );
  }

  Future<void> _launchUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri != null) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }
}
