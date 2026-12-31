import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/auth_session_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_test_result_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_attempt_owner.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_instance_operations.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_model_selection.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_mappers.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_snapshot.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_state.dart';

/// Controls the provider setup flow for multi-instance support and cache management.
class ProviderSetupCubit extends Cubit<ProviderSetupState> {
  ProviderSetupCubit({
    required ProviderSetupClient client,
    this.agent,
    this.showReadyState = true,
    this.addFlow = false,
  }) : _client = client,
       super(const ProviderSetupState()) {
    _modelSelection = ProviderModelSelection(
      client: _client,
      agent: agent,
      readState: () => state,
      emit: emit,
      isClosed: () => isClosed,
      attemptCurrent: _attempts.isCurrentFor,
    );
    _snapshot = ProviderSetupSnapshotCoordinator(
      client: _client,
      agent: agent,
      showReadyState: showReadyState,
      readState: () => state,
      emit: emit,
      clearDraft: _clearDraft,
      nextSnapshotGeneration: () => ++_snapshotGeneration,
      stopPolling: _stopPolling,
      invalidateModelSelection: _modelSelection.invalidate,
    );
    _instanceOps = ProviderInstanceOperations(
      client: _client,
      agent: agent,
      snapshots: _snapshot,
      readState: () => state,
      emit: emit,
      startPolling: _startPolling,
      isClosed: () => isClosed,
    );
  }

  final ProviderSetupClient _client;
  final DeviceConfig? agent;
  final bool showReadyState;

  /// Plan 746c: the three-step Add provider flow owns a provisional instance
  /// only until Done; failures, expiry and dismissal leave nothing behind.
  final bool addFlow;
  final ProviderAttemptOwner _attempts = ProviderAttemptOwner();
  late final ProviderModelSelection _modelSelection;
  late final ProviderSetupSnapshotCoordinator _snapshot;
  late final ProviderInstanceOperations _instanceOps;
  Timer? _pollTimer;
  int _pollGeneration = 0;
  int? _activePollGeneration;
  int _snapshotGeneration = 0;
  String? _draftDisplayName;
  String? _draftBaseUrl;
  String? _draftApiKey;
  String? _draftProtocol;
  bool? _draftAllowAutoFailover;

  String? get draftDisplayName => _draftDisplayName;
  String? get draftBaseUrl => _draftBaseUrl;
  String? get draftApiKey => _draftApiKey;
  String? get draftProtocol => _draftProtocol;
  bool? get draftAllowAutoFailover => _draftAllowAutoFailover;

  void rememberDraft({
    required String displayName,
    required String protocol,
    required bool allowAutoFailover,
    String? baseUrl,
    String? apiKey,
  }) {
    _draftDisplayName = displayName;
    _draftBaseUrl = baseUrl;
    _draftApiKey = apiKey;
    _draftProtocol = protocol;
    _draftAllowAutoFailover = allowAutoFailover;
  }

  void _clearDraft() => _draftDisplayName = _draftBaseUrl = _draftApiKey =
      _draftProtocol = _draftAllowAutoFailover = null;

  void clearError() {
    if (state.error != null) {
      emit(state.copyWith(error: null));
    }
  }

  void clearVerificationError() {
    if (state.error != null ||
        state.verificationFailure != null ||
        state.modelDiscoveryError != null) {
      emit(
        state.copyWith(
          error: null,
          verificationFailure: null,
          modelDiscoveryError: null,
        ),
      );
    }
  }

  void rememberTypedDisplayName(String name) => _attempts.rememberTypedName(name);

  /// Renames the provisional instance after a typed display-name edit in the
  /// add flow. Failure keeps the agent's previous name and stays silent.
  Future<void> renameSelectedInstance(String displayName) async {
    final instance = state.selectedInstance;
    final token = _attempts.capture();
    final trimmed = displayName.trim();
    if (instance == null || trimmed.isEmpty || trimmed == instance.displayName) {
      return;
    }
    try {
      final updated = await _client.renameInstance(
        providerInstanceId: instance.id,
        displayName: trimmed,
        agent: agent,
      );
      if (!isClosed && _attempts.isCurrentFor(token) && state.selectedInstance?.id == instance.id) {
        emit(state.copyWith(selectedInstance: updated));
      }
    } catch (_) {}
  }

  /// Loads provider templates, instances, and current readiness.
  Future<void> load({bool forcePicker = false}) async {
    emit(
      state.copyWith(
        status: ProviderSetupStatus.loading,
        error: null,
        loadingMessage: 'Loading providers...',
      ),
    );
    try {
      // templates/instances/readiness are independent read-only provider
      // queries handled ~concurrently by the agent; issue them in parallel so
      // their transport round-trip latencies overlap instead of summing
      // (Windows provider-list path, plan 97g). Readiness ordering is
      // preserved: the snapshot is emitted only after all three succeed.
      final snapshot = await _snapshot.load();
      final targetStatus = providerSetupStatusFor(
        instances: snapshot.instances,
        readiness: snapshot.readiness,
        forcePicker: forcePicker,
        showReadyState: showReadyState,
      );
      _snapshot.emitSnapshot(
        templates: snapshot.templates,
        instances: snapshot.instances,
        readiness: snapshot.readiness,
        status: targetStatus,
      );
    } catch (error) {
      emit(
        state.copyWith(
          status: ProviderSetupStatus.error,
          error: _friendlyError(error, 'Could not load providers.'),
        ),
      );
    }
  }

  Future<bool> checkReadiness() => _snapshot.checkReadiness();

  void backToInstances() => _snapshot.backToInstances();

  void backToPicker() => _snapshot.backToPicker();

  /// Cancels a pending auth session, if any. One owner for the three flows that
  /// leave an authenticated step.
  Future<void> _cancelAuthSessionIfAny() async {
    final sessionId = state.authSession?.sessionId;
    if (sessionId == null) return;
    try {
      await _client.authCancel(sessionId: sessionId, agent: agent);
    } catch (_) {}
  }

  /// Leaves the setup flow without deleting the instance it persisted.
  ///
  /// A rejected credential keeps the instance in `needs_auth`, so the list — not
  /// a destructive Discard — must be a valid exit (issue 339 review 2).
  Future<void> finishSetupKeepingInstance() async {
    await _cancelAuthSessionIfAny();
    _clearDraft();
    emit(state.copyWith(provisionalInstanceId: null, verificationFailure: null));
    backToInstances();
    await load();
  }

  Future<void> backToProviderDetails() => _snapshot.backToProviderDetails();

  Future<void> discardProvisionalSetup() async {
    _stopPolling();
    _modelSelection.invalidate();
    await _cancelAuthSessionIfAny();
    final provisionalId = state.provisionalInstanceId;
    if (provisionalId == null) {
      if (state.instances.isEmpty) {
        backToPicker();
      } else {
        backToInstances();
      }
      return;
    }
    try {
      await _client.removeInstance(
        providerInstanceId: provisionalId,
        agent: agent,
      );
      _clearDraft();
      await load();
    } catch (_) {
      _clearDraft();
      await load();
      emit(
        state.copyWith(
          status: ProviderSetupStatus.instancesList,
          error: 'Could not discard provider setup. Delete the incomplete provider and try again.',
        ),
      );
    }
  }

  void selectTemplate(ProviderTemplateDto template) {
    if (addFlow) _attempts.begin();
    _clearDraft();
    emit(
      state.copyWith(
        status: ProviderSetupStatus.instanceForm,
        selectedTemplate: template,
        selectedInstance: null,
        provisionalInstanceId: null,
        provisionalDeleteFailed: false,
        error: null,
      ),
    );
  }

  void selectInstanceForEdit(ProviderInstanceDto instance) {
    _clearDraft();
    final template = state.templates.where((t) => t.name == instance.templateId).firstOrNull;
    emit(
      state.copyWith(
        status: ProviderSetupStatus.instanceForm,
        selectedTemplate: template,
        selectedInstance: instance,
        provisionalInstanceId: null,
        error: null,
      ),
    );
  }

  void resumeDraft(ProviderInstanceDto instance) {
    _clearDraft();
    final template = state.templates.where((candidate) => candidate.name == instance.templateId).firstOrNull;
    emit(
      state.copyWith(
        status: ProviderSetupStatus.instanceForm,
        selectedTemplate: template,
        selectedInstance: instance,
        provisionalInstanceId: instance.id,
        error: null,
      ),
    );
  }

  Future<void> saveApiKey({
    required String apiKey,
    String? baseUrl,
    String? model,
  }) async {
    final template = state.selectedTemplate;
    final instance = state.selectedInstance;
    emit(
      state.copyWith(
        status: ProviderSetupStatus.saving,
        error: null,
        loadingMessage: 'Saving API key...',
      ),
    );
    try {
      ProviderInstanceDto inst;
      if (instance != null) {
        inst = instance;
        if (baseUrl != null || model != null) {
          inst = await _client.updateInstance(
            providerInstanceId: inst.id,
            baseUrl: baseUrl,
            defaultModel: model,
            agent: agent,
          );
        }
      } else if (template != null) {
        inst = await _client.createInstance(
          templateId: template.name,
          displayName: template.displayName,
          authMethod: 'api_key',
          baseUrl: baseUrl,
          defaultModel: model,
          isDefault: true,
          agent: agent,
        );
      } else {
        throw StateError('No instance or template selected.');
      }

      // Only persist a non-empty key via replace. For optional templates the
      // user may proceed with an empty key — 'No API key' is a valid state
      // (Plan 29 §6.1, criterion 32). An empty replace is never sent.
      if (apiKey.trim().isNotEmpty) {
        await _client.updateCredential(
          providerInstanceId: inst.id,
          action: 'replace',
          apiKey: apiKey,
          agent: agent,
        );
        // A rejected key may never reach model selection with a preset list
        // presented as if it worked (issue 339).
        if (await _verifyConnection(inst)) {
          return _stayOnFormForVerification(
            inst,
            status: ProviderSetupStatus.apiKey,
          );
        }
      }
      emit(state.copyWith(selectedInstance: inst));
      await _enterModelSelection(inst);
    } catch (error) {
      emit(
        state.copyWith(
          status: ProviderSetupStatus.apiKey,
          error: _friendlyError(error, 'Could not save the API key.'),
        ),
      );
    }
  }

  Future<void> saveCustomEndpoint({
    required String protocol,
    required String baseUrl,
    required String model,
    String? apiKey,
  }) async {
    final template = state.selectedTemplate;
    emit(
      state.copyWith(
        status: ProviderSetupStatus.saving,
        error: null,
        loadingMessage: 'Saving custom endpoint...',
      ),
    );
    try {
      final inst = await _client.createInstance(
        templateId: template?.name ?? 'custom',
        displayName: template?.displayName ?? 'Custom Endpoint',
        authMethod: 'api_key',
        protocol: protocol,
        baseUrl: baseUrl,
        defaultModel: model,
        isDefault: true,
        agent: agent,
      );
      if (apiKey != null) {
        await _client.updateCredential(
          providerInstanceId: inst.id,
          action: 'replace',
          apiKey: apiKey,
          agent: agent,
        );
      }
      emit(state.copyWith(selectedInstance: inst));
      await _snapshot.finishSetup();
    } catch (error) {
      emit(
        state.copyWith(
          status: ProviderSetupStatus.customEndpoint,
          error: _friendlyError(error, 'Could not save the custom endpoint.'),
        ),
      );
    }
  }

  // ── Instance CRUD Actions ──────────────────────────────────────────────

  Future<void> createOrUpdateInstance({
    required String displayName,
    required String authMethod,
    String? protocol,
    String? baseUrl,
    String? defaultModel,
    bool? allowAutoFailover,
    bool isDefault = false,
    bool? makeDefault,
    Map<String, bool>? abilities,
    String? credentialAction,
    String? newApiKey,
    bool cleanupProvisionalOnFailure = false,
  }) async {
    final selected = state.selectedInstance;
    final token = addFlow ? _attempts.begin() : null;
    final wasEditingExisting = selected != null && state.provisionalInstanceId != selected.id;
    final isResumingProvisional = selected != null && state.provisionalInstanceId == selected.id;
    emit(
      state.copyWith(
        operation: ProviderSetupOperation.savingDetails,
        error: null,
        loadingMessage: 'Saving provider details...',
      ),
    );
    ProviderInstanceDto? createdProvisional;

    try {
      // The first instance created during onboarding must become the default
      // automatically; otherwise readiness fails with "no default provider
      // instance is set" and the user is stuck on the providers page
      // (Plan 29 §7.2 / criterion 25). Subsequent instances are not default.
      // The add flow never sets the default at create; only Use, or Done on a
      // slot empty on this device at that moment, may assign it (746c repair).
      final shouldMakeDefault =
          !addFlow &&
          (makeDefault ??
              (!wasEditingExisting && !isResumingProvisional && state.instances.isEmpty));
      final createdNew = selected == null;
      ProviderInstanceDto instance;
      if (selected != null) {
        instance = await _client.updateInstance(
          providerInstanceId: selected.id,
          displayName: displayName,
          baseUrl: wasEditingExisting ? null : baseUrl,
          protocol: wasEditingExisting ? null : protocol,
          defaultModel: wasEditingExisting ? null : defaultModel,
          allowAutoFailover: allowAutoFailover,
          agent: agent,
        );
        if (!_attempts.isCurrentFor(token)) return;
      } else {
        final template = state.selectedTemplate;
        if (template == null) {
          throw StateError('No template selected for instance creation.');
        }
        instance = await _client.createInstance(
          templateId: template.name,
          displayName: displayName,
          authMethod: authMethod,
          protocol: protocol,
          baseUrl: baseUrl,
          defaultModel: defaultModel,
          allowAutoFailover: allowAutoFailover,
          isDefault: isDefault || shouldMakeDefault,
          abilities: abilities,
          agent: agent,
        );
        if (!_attempts.isCurrentFor(token)) {
          await _removeProvisionalAttempt(instance.id, token: token);
          return;
        }
        createdProvisional = instance;
      }

      if (!wasEditingExisting) _attempts.registerProvisional(instance.id);
      emit(
        state.copyWith(
          selectedInstance: instance,
          provisionalInstanceId: createdNew ? instance.id : state.provisionalInstanceId,
        ),
      );

      if (!wasEditingExisting && authMethod == 'api_key' && newApiKey?.trim().isNotEmpty == true) {
        await _writeCredential(instance, 'replace', newApiKey!.trim());
        if (!_attempts.isCurrentFor(token)) return;
        // A new instance may not reach model selection with a rejected key
        // (issue 339): the canonical verification runs first, and a failure
        // keeps the key form visible with its sanitized cause.
        final credentialRejected = await _verifyConnection(instance, token: token);
        if (!_attempts.isCurrentFor(token)) return;
        if (credentialRejected) {
          if (cleanupProvisionalOnFailure) {
            await _discardAfterFailedCredential(instance, token);
            return;
          }
          return _stayOnFormForVerification(instance);
        }
      }

      // Existing credentials change only after an explicit edit action.
      if (wasEditingExisting && credentialAction != null && credentialAction != 'keep') {
        await _writeCredential(
          instance,
          credentialAction,
          credentialAction == 'replace' ? newApiKey : null,
        );
        // Replacing a credential invalidates the model verification associated
        // with the previous credential revision. Complete the canonical
        // connection test before reporting a successful edit so a valid new
        // key does not leave the provider stranded in draft, and a rejected one
        // reports its sanitized cause instead of a generic sentence.
        if (credentialAction == 'replace') {
          emit(state.copyWith(loadingMessage: 'Verifying API key...'));
          final rejected = await _verifyConnection(instance, token: token);
          if (!_attempts.isCurrentFor(token)) return;
          if (rejected) {
            return _stayOnFormForVerification(instance);
          }
        }

        // Reload the authoritative lifecycle after the credential mutation and
        // its verification. A successful test is not enough if the daemon still
        // reports an incomplete revision.
        instance = await _client.updateInstance(
          providerInstanceId: instance.id,
          agent: agent,
        );
        if (!_attempts.isCurrentFor(token)) return;
        emit(state.copyWith(selectedInstance: instance));
        if (credentialAction == 'replace' && instance.status != 'ready') {
          return _stayOnFormForVerification(instance);
        }
      }

      if (authMethod == 'api_key') {
        if (wasEditingExisting) {
          _clearDraft();
          await _refreshInstances(
            feedback: {instance.id: 'Changes saved.'},
          );
        } else {
          await _enterModelSelection(instance, token: token);
        }
      } else if (authMethod == 'external' || authMethod == 'device_code' || authMethod == 'loopback') {
        if (wasEditingExisting) {
          _clearDraft();
          await _refreshInstances(
            feedback: {instance.id: 'Changes saved.'},
          );
        } else {
          await startOAuthAuth(
            providerInstanceId: instance.id,
            templateId: instance.templateId,
            authMethod: authMethod,
          );
          if (cleanupProvisionalOnFailure && state.error != null && _attempts.isCurrentFor(token)) {
            final removed = await _removeProvisionalAttempt(instance.id, token: token);
            if (!isClosed && removed && _attempts.isCurrentFor(token)) {
              emit(state.copyWith(
                selectedInstance: null,
                provisionalInstanceId: null,
                provisionalDeleteFailed: false,
                operation: null,
                loadingMessage: null,
              ));
            }
          }
        }
      } else {
        await _enterModelSelection(instance, token: token);
      }
    } catch (e) {
      if (!_attempts.isCurrentFor(token)) return;
      if (cleanupProvisionalOnFailure && createdProvisional != null) {
        final removed = await _removeProvisionalAttempt(createdProvisional.id, token: token);
        if (!removed || isClosed || !_attempts.isCurrentFor(token)) return;
        emit(
          state.copyWith(
            status: ProviderSetupStatus.instanceForm,
            operation: null,
            loadingMessage: null,
            selectedInstance: null,
            provisionalInstanceId: null,
            provisionalDeleteFailed: false,
            error: _friendlyError(e, 'Could not save provider details.'),
          ),
        );
        return;
      }
      emit(
        state.copyWith(
          status: ProviderSetupStatus.instanceForm,
          operation: null,
          loadingMessage: null,
          error: _friendlyError(e, 'Could not save provider details.'),
        ),
      );
    }
  }

  /// Runs one credential write tracked by the attempt owner, so cleanup can
  /// order the draft's deletion strictly after this exact write returns.
  Future<void> _writeCredential(
    ProviderInstanceDto instance,
    String action,
    String? apiKey,
  ) async {
    final write = _client.updateCredential(
      providerInstanceId: instance.id,
      action: action,
      apiKey: apiKey,
      agent: agent,
    );
    _attempts.trackCredentialWrite(instance.id, write);
    try {
      await write;
    } finally {
      _attempts.clearCredentialWrite(instance.id, write);
    }
  }

  /// Deletes one provisional instance. A failure is recorded and published
  /// ([ProviderSetupState.provisionalDeleteFailed]) instead of swallowed, and
  /// the entry stays in place for a retry.
  Future<bool> _removeProvisionalAttempt(String instanceId, {int? token}) async {
    try {
      await _client.removeInstance(providerInstanceId: instanceId, agent: agent);
      _attempts.noteDeleted(instanceId);
      if (_attempts.isCurrentFor(token)) _clearDraft();
      return true;
    } catch (_) {
      _attempts.noteDeleteFailed(instanceId);
      if (!isClosed) {
        final current = _attempts.isCurrentFor(token);
        emit(state.copyWith(
          provisionalDeleteFailed: true,
          operation: current ? null : state.operation,
          loadingMessage: current ? null : state.loadingMessage,
          error: current ? 'Could not delete the incomplete provider.' : state.error,
        ));
      }
      return false;
    }
  }

  Future<void> _discardAfterFailedCredential(ProviderInstanceDto instance, int? token) async {
    final removed = await _removeProvisionalAttempt(instance.id, token: token);
    if (isClosed || !removed || !_attempts.isCurrentFor(token)) return;
    emit(
      state.copyWith(
        status: ProviderSetupStatus.instanceForm,
        operation: null,
        loadingMessage: null,
        selectedInstance: null,
        provisionalInstanceId: null,
        provisionalDeleteFailed: false,
        error: null,
      ),
    );
  }

  /// Plan 746c: ends the current attempt first (every late answer becomes
  /// inert), then removes its provisional instance and pending sign-in
  /// session. Returns false when the delete failed; the entry is kept.
  Future<bool> cleanupProvisional() async {
    final token = _attempts.capture();
    _attempts.end();
    _stopPolling();
    _modelSelection.invalidate();
    await _cancelAuthSessionIfAny();
    final id = state.provisionalInstanceId ?? _attempts.provisionalId;
    var ok = true;
    if (id != null && !_attempts.isCommitted) {
      final write = _attempts.credentialWriteFor(id);
      if (write != null) {
        // Navigation already ended above and the caller leaves at once; the
        // delete itself is sent only after this draft's write returns.
        unawaited(_deleteAfterCredentialWrite(id, write, token));
      } else {
        ok = await _removeProvisionalAttempt(id);
      }
    }
    if (isClosed) return ok;
    if (!ok) {
      emit(state.copyWith(provisionalDeleteFailed: true));
      return false;
    }
    emit(
      state.copyWith(
        selectedInstance: null,
        provisionalInstanceId: null,
        provisionalDeleteFailed: false,
        authSession: null,
        authPollStatus: null,
        operation: null,
        loadingMessage: null,
        error: null,
      ),
    );
    return true;
  }

  Future<void> _deleteAfterCredentialWrite(
    String instanceId,
    Future<Object?> write,
    int? token,
  ) async {
    try {
      await write;
    } catch (_) {}
    // Settings closes the cubit when the sheet leaves, not when cleanup ends.
    await _removeProvisionalAttempt(instanceId, token: token);
  }

  /// Plan 746c: makes [instanceId] the chat default from the done step. A
  /// successful assignment commits the attempt.
  Future<bool> assignChatDefault(String instanceId) async {
    final token = _attempts.capture();
    try {
      await _client.setInstanceDefault(
        providerInstanceId: instanceId,
        agent: agent,
      );
      if (!_attempts.isCurrentFor(token)) return false;
      _attempts.markCommitted(instanceId);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Done with no pressed Use: assigns the default only when this device
  /// currently has none. Returns null on failure (error already published).
  Future<bool?> assignChatDefaultIfSlotEmpty(String instanceId) async {
    final token = _attempts.capture();
    try {
      final instances = await _client.listInstances(agent: agent);
      if (isClosed || !_attempts.isCurrentFor(token)) return null;
      if (instances.any((entry) => entry.isDefault && entry.id != instanceId)) {
        return false;
      }
      final already = instances.any((entry) => entry.id == instanceId && entry.isDefault);
      if (already) {
        _attempts.markCommitted(instanceId);
        return true;
      }
      return await assignChatDefault(instanceId) ? true : null;
    } catch (error) {
      if (!isClosed && _attempts.isCurrentFor(token)) {
        emit(state.copyWith(error: _friendlyError(error, 'Could not save the provider.')));
      }
      return null;
    }
  }

  Future<void> testInstance(String instanceId) => _instanceOps.test(instanceId);

  /// Keeps the credential form visible with the localized verification error.
  void _stayOnFormForVerification(
    ProviderInstanceDto instance, {
    ProviderSetupStatus status = ProviderSetupStatus.instanceForm,
  }) {
    emit(
      state.copyWith(
        status: status,
        operation: null,
        loadingMessage: null,
        selectedInstance: instance,
        error: state.verificationFailure == null ? unverifiedApiKeyMessage : null,
      ),
    );
  }

  /// Setup-gate verification: discovery only, blocking exclusively on a
  /// definitive failure. A probe cannot prove a credential, so it never runs
  /// here and can never reject a valid key (issue 339 review).
  Future<bool> _verifyConnection(ProviderInstanceDto instance, {int? token}) async {
    final result = ProviderInstanceTestResultDto.fromJson(
      await _client.testInstanceConnection(
        providerInstanceId: instance.id,
        agent: agent,
        probe: false,
      ),
    );
    _recordInstanceTest(instance.id, result, token: token);
    return result.failure?.definitive ?? false;
  }

  void _recordInstanceTest(
    String instanceId,
    ProviderInstanceTestResultDto result, {
    int? token,
  }) {
    if (!_attempts.isCurrentFor(token)) return;
    emit(
      state.copyWith(
        instanceTests: {...state.instanceTests, instanceId: result},
        verificationFailure: result.success ? null : result.failure,
      ),
    );
  }

  Future<void> removeInstance(String instanceId) => _instanceOps.remove(instanceId);

  Future<void> setInstanceDefault(String instanceId) =>
      _instanceOps.setDefault(instanceId);

  Future<void> _refreshInstances({
    required Map<String, String> feedback,
  }) async {
    final snapshot = await _snapshot.load();
    _snapshot.emitInstancesList(snapshot, feedback: feedback);
  }

  // ── OAuth Login Actions ────────────────────────────────────────────────

  Future<void> reconnectInstance(ProviderInstanceDto instance) =>
      _instanceOps.reconnect(instance);

  Future<void> startOAuthAuth({
    required String templateId,
    required String authMethod,
    String? providerInstanceId,
  }) async {
    final token = _attempts.capture();
    emit(
      state.copyWith(
        status: authMethod == 'loopback' ? ProviderSetupStatus.loopback : ProviderSetupStatus.deviceCode,
        error: null,
        loadingMessage: 'Starting sign-in...',
        authPollStatus: null,
        verificationLaunchAttempted: false,
        verificationPageOpened: false,
        verificationLaunchError: null,
      ),
    );
    try {
      final session = await _client.authStart(
        providerId: templateId,
        providerInstanceId: providerInstanceId,
        templateId: templateId,
        authMethod: authMethod,
        agent: agent,
      );
      if (!_attempts.isCurrentFor(token)) {
        // The attempt ended while sign-in started: cancel only this late
        // session and publish nothing into the newer attempt.
        final lateId = session.sessionId;
        if (lateId != null) {
          try {
            await _client.authCancel(sessionId: lateId, agent: agent);
          } catch (_) {}
        }
        return;
      }
      if (session.hasError) {
        emit(
          state.copyWith(
            error: 'Could not start account sign-in.',
            authSession: session,
            loadingMessage: null,
            operation: null,
          ),
        );
        return;
      }
      emit(
        state.copyWith(
          authSession: session,
          loadingMessage: null,
          operation: null,
        ),
      );
      _startPolling(session.interval ?? 5);
    } catch (error) {
      if (!_attempts.isCurrentFor(token)) return;
      emit(
        state.copyWith(
          error: _friendlyError(error, 'Could not start account sign-in.'),
          loadingMessage: null,
          operation: null,
        ),
      );
    }
  }

  Future<void> pollOnce() async {
    final session = state.authSession;
    final sessionId = session?.sessionId;
    if (sessionId == null) return;
    final token = _attempts.capture();
    final generation = _pollGeneration;
    if (_activePollGeneration == generation) return;
    _activePollGeneration = generation;
    try {
      final poll = await _client.authPoll(
        sessionId: sessionId,
        agent: agent,
      );
      if (!_isCurrentAuthFlow(generation, sessionId, token)) return;
      emit(state.copyWith(authPollStatus: poll.status));
      if (poll.status == AuthPollStatus.approved && poll.authenticated) {
        _stopPolling();
        final instance = state.selectedInstance;
        if (instance != null) {
          var refreshed = await _client.updateInstance(
            providerInstanceId: instance.id,
            agent: agent,
          );
          if (isClosed || state.authSession?.sessionId != sessionId || !_attempts.isCurrentFor(token)) return;
          final typedName = _attempts.typedDisplayName?.trim();
          if (typedName != null && typedName.isNotEmpty && typedName != refreshed.displayName) {
            try {
              refreshed = await _client.renameInstance(
                providerInstanceId: refreshed.id,
                displayName: typedName,
                agent: agent,
              );
            } catch (_) {}
            if (isClosed || !_attempts.isCurrentFor(token)) return;
          }
          emit(state.copyWith(selectedInstance: refreshed));
          await _enterModelSelection(refreshed, token: token);
        } else {
          await load();
        }
      } else if (poll.status == AuthPollStatus.expired ||
          poll.status == AuthPollStatus.error ||
          poll.status == AuthPollStatus.cancelled) {
        _stopPolling();
        if (addFlow) {
          final provisionalId = state.provisionalInstanceId ?? _attempts.provisionalId;
          final removed = provisionalId == null || !_attempts.isCurrentFor(token)
              ? true
              : await _removeProvisionalAttempt(provisionalId, token: token);
          if (isClosed || !_attempts.isCurrentFor(token)) return;
          if (!removed) {
            emit(state.copyWith(authPollStatus: poll.status, provisionalDeleteFailed: true));
            return;
          }
          emit(
            state.copyWith(
              provisionalInstanceId: null,
              selectedInstance: null,
              provisionalDeleteFailed: false,
              authPollStatus: poll.status,
              error: null,
            ),
          );
          return;
        }
        if (poll.error != null) {
          emit(state.copyWith(error: _friendlyError(poll.error!, 'Authentication failed.')));
        }
      }
    } catch (error) {
      if (_isCurrentAuthFlow(generation, sessionId, token)) {
        emit(state.copyWith(error: _friendlyError(error, 'Could not check authentication status.')));
      }
    } finally {
      if (_activePollGeneration == generation) {
        _activePollGeneration = null;
      }
    }
  }

  bool _isCurrentAuthFlow(int generation, String sessionId, int? token) {
    return !isClosed &&
        _pollGeneration == generation &&
        state.authSession?.sessionId == sessionId &&
        _attempts.isCurrentFor(token);
  }

  void recordVerificationLaunch({
    required String? sessionId,
    required bool opened,
    String? error,
  }) {
    if (isClosed || state.authSession?.sessionId != sessionId) return;
    emit(
      state.copyWith(
        verificationLaunchAttempted: true,
        verificationPageOpened: opened,
        verificationLaunchError: opened ? null : (error ?? 'Could not open the verification page.'),
      ),
    );
  }

  Future<void> cancelAuth() async {
    _stopPolling();
    final session = state.authSession;
    if (session != null && session.sessionId != null) {
      try {
        await _client.authCancel(sessionId: session.sessionId!, agent: agent);
      } catch (_) {}
    }
    if (state.provisionalInstanceId != null) {
      await discardProvisionalSetup();
      return;
    }
    emit(
      state.copyWith(
        status: state.instances.isEmpty ? ProviderSetupStatus.picker : ProviderSetupStatus.instancesList,
        authSession: null,
        authPollStatus: null,
        error: null,
      ),
    );
  }

  void _startPolling(int intervalSeconds) {
    _stopPolling();
    final duration = Duration(seconds: intervalSeconds.clamp(1, 30));
    _pollTimer = Timer.periodic(duration, (_) => pollOnce());
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _pollGeneration++;
    _activePollGeneration = null;
  }

  // ── Model Selection & Caching ──────────────────────────────────────────

  Future<void> _enterModelSelection(ProviderInstanceDto instance, {int? token}) =>
      _modelSelection.enter(instance, token: token);

  void selectModel(String model) {
    if (addFlow && !_attempts.isActive) return;
    _modelSelection.select(model);
  }

  void startManualModelEntry() {
    if (addFlow && !_attempts.isActive) return;
    _modelSelection.startManual();
  }

  Future<void> refreshModels() => _modelSelection.refresh(token: _attempts.capture());

  Future<void> changeSelectedInstanceModel() =>
      _modelSelection.change(token: _attempts.capture());

  Future<bool> confirmModel({bool finishSetup = true}) async {
    final saved = await _modelSelection.confirm(token: _attempts.capture());
    if (saved && finishSetup) {
      await _snapshot.finishSetup();
    }
    return saved;
  }

  @override
  Future<void> close() async {
    _stopPolling();
    return super.close();
  }

  String _friendlyError(Object error, String fallback) =>
      friendlySetupError(error, fallback);
}
