import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/auth_session_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_test_result_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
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
    );
    _snapshot = ProviderSetupSnapshotCoordinator(
      client: _client,
      agent: agent,
      showReadyState: showReadyState,
      readState: () => state,
      emit: emit,
      clearDraft: _clearDraft,
      nextSnapshotGeneration: () => ++_snapshotGeneration,
    );
  }

  final ProviderSetupClient _client;
  final DeviceConfig? agent;
  final bool showReadyState;

  /// Plan 746c: the three-step Add provider flow owns a provisional instance
  /// only until Done; failures, expiry and dismissal leave nothing behind.
  final bool addFlow;
  late final ProviderModelSelection _modelSelection;
  late final ProviderSetupSnapshotCoordinator _snapshot;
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

  /// Renames the provisional instance after a typed display-name edit in the
  /// add flow. Failure keeps the agent's previous name and stays silent.
  Future<void> renameSelectedInstance(String displayName) async {
    final instance = state.selectedInstance;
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
      if (!isClosed) emit(state.copyWith(selectedInstance: updated));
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

  Future<bool> checkReadiness() async {
    try {
      final readiness = await _client.runtimeCheck(agent: agent);
      emit(state.copyWith(readiness: readiness));
      return readiness.runtimeReady;
    } catch (_) {
      return false;
    }
  }

  void backToInstances() {
    _stopPolling();
    _modelSelection.invalidate();
    emit(
      state.copyWith(
        status: ProviderSetupStatus.instancesList,
        selectedTemplate: null,
        selectedInstance: null,
        modelOptions: null,
        selectedModel: null,
        authSession: null,
        authPollStatus: null,
        testResult: null,
        error: null,
      ),
    );
  }

  void backToPicker() {
    _stopPolling();
    _modelSelection.invalidate();
    _clearDraft();
    emit(
      state.copyWith(
        status: ProviderSetupStatus.picker,
        selectedTemplate: null,
        selectedInstance: null,
        provisionalInstanceId: null,
        modelOptions: null,
        selectedModel: null,
        authSession: null,
        authPollStatus: null,
        testResult: null,
        error: null,
      ),
    );
  }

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

  Future<void> backToProviderDetails() async {
    _stopPolling();
    _modelSelection.invalidate();
    await _cancelAuthSessionIfAny();
    emit(
      state.copyWith(
        status: ProviderSetupStatus.instanceForm,
        modelOptions: null,
        selectedModel: null,
        authSession: null,
        authPollStatus: null,
        error: null,
      ),
    );
  }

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
    _clearDraft();
    emit(
      state.copyWith(
        status: ProviderSetupStatus.instanceForm,
        selectedTemplate: template,
        selectedInstance: null,
        provisionalInstanceId: null,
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
      final shouldMakeDefault =
          makeDefault ??
          (!wasEditingExisting && !isResumingProvisional && state.instances.isEmpty);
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
        createdProvisional = instance;
      }

      emit(
        state.copyWith(
          selectedInstance: instance,
          provisionalInstanceId: createdNew ? instance.id : state.provisionalInstanceId,
        ),
      );

      if (!wasEditingExisting && authMethod == 'api_key' && newApiKey?.trim().isNotEmpty == true) {
        await _client.updateCredential(
          providerInstanceId: instance.id,
          action: 'replace',
          apiKey: newApiKey!.trim(),
          agent: agent,
        );
        // A new instance may not reach model selection with a rejected key
        // (issue 339): the canonical verification runs first, and a failure
        // keeps the key form visible with its sanitized cause.
        if (await _verifyConnection(instance)) {
          if (cleanupProvisionalOnFailure) {
            await _discardAfterFailedCredential(instance);
            return;
          }
          return _stayOnFormForVerification(instance);
        }
      }

      // Existing credentials change only after an explicit edit action.
      if (wasEditingExisting && credentialAction != null && credentialAction != 'keep') {
        await _client.updateCredential(
          providerInstanceId: instance.id,
          action: credentialAction,
          apiKey: credentialAction == 'replace' ? newApiKey : null,
          agent: agent,
        );
        // Replacing a credential invalidates the model verification associated
        // with the previous credential revision. Complete the canonical
        // connection test before reporting a successful edit so a valid new
        // key does not leave the provider stranded in draft, and a rejected one
        // reports its sanitized cause instead of a generic sentence.
        if (credentialAction == 'replace') {
          emit(state.copyWith(loadingMessage: 'Verifying API key...'));
          if (await _verifyConnection(instance)) {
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
          await _enterModelSelection(instance);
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
          if (cleanupProvisionalOnFailure && state.error != null) {
            await _removeProvisionalBestEffort(instance.id);
            if (!isClosed) {
              emit(state.copyWith(
                selectedInstance: null,
                provisionalInstanceId: null,
                operation: null,
                loadingMessage: null,
              ));
            }
          }
        }
      } else {
        await _enterModelSelection(instance);
      }
    } catch (e) {
      if (cleanupProvisionalOnFailure && createdProvisional != null) {
        await _removeProvisionalBestEffort(createdProvisional.id);
        _clearDraft();
        if (isClosed) return;
        emit(
          state.copyWith(
            status: ProviderSetupStatus.instanceForm,
            operation: null,
            loadingMessage: null,
            selectedInstance: null,
            provisionalInstanceId: null,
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

  Future<void> _removeProvisionalBestEffort(String instanceId) async {
    try {
      await _client.removeInstance(providerInstanceId: instanceId, agent: agent);
    } catch (_) {}
    _clearDraft();
  }

  Future<void> _discardAfterFailedCredential(ProviderInstanceDto instance) async {
    await _removeProvisionalBestEffort(instance.id);
    if (isClosed) return;
    emit(
      state.copyWith(
        status: ProviderSetupStatus.instanceForm,
        operation: null,
        loadingMessage: null,
        selectedInstance: null,
        provisionalInstanceId: null,
        error: null,
      ),
    );
  }

  /// Plan 746c: removes this add attempt's provisional instance and pending
  /// sign-in session. Never touches an existing configured instance.
  Future<void> cleanupProvisional() async {
    _stopPolling();
    await _cancelAuthSessionIfAny();
    final id = state.provisionalInstanceId;
    if (id != null) {
      await _removeProvisionalBestEffort(id);
    }
    if (isClosed) return;
    emit(
      state.copyWith(
        selectedInstance: null,
        provisionalInstanceId: null,
        authSession: null,
        authPollStatus: null,
        operation: null,
        loadingMessage: null,
        error: null,
      ),
    );
  }

  /// Plan 746c: makes [instanceId] the chat default from the done step.
  Future<bool> assignChatDefault(String instanceId) async {
    try {
      await _client.setInstanceDefault(
        providerInstanceId: instanceId,
        agent: agent,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> testInstance(String instanceId) async {
    if (state.instanceOperations.containsKey(instanceId)) return;
    _setInstanceOperation(instanceId, 'Testing...');
    try {
      final payload = await _client.testInstanceConnection(
        providerInstanceId: instanceId, agent: agent,
      );
      final result = ProviderInstanceTestResultDto.fromJson(payload);
      final updated = result.instance;
      if (updated == null || updated.id != instanceId) {
        _recordInstanceTest(instanceId, result);
        await _refreshInstances(feedback: const {}); // Older daemon.
        return;
      }
      final instances = [
        for (final entry in state.instances) entry.id == instanceId ? updated : entry,
      ];
      emit(state.copyWith(
        instances: instances,
        providers: mapProvidersToCatalog(state.templates, instances),
        instanceTests: {...state.instanceTests, instanceId: result},
        instanceOperations: {...state.instanceOperations}..remove(instanceId),
        verificationFailure: result.failure,
      ));
    } catch (error) {
      _finishInstanceOperation(
        instanceId,
        _friendlyError(error, 'Connection test failed.'),
      );
    }
  }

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
  Future<bool> _verifyConnection(ProviderInstanceDto instance) async {
    final result = ProviderInstanceTestResultDto.fromJson(
      await _client.testInstanceConnection(
        providerInstanceId: instance.id,
        agent: agent,
        probe: false,
      ),
    );
    _recordInstanceTest(instance.id, result);
    return result.failure?.definitive ?? false;
  }

  void _recordInstanceTest(
    String instanceId,
    ProviderInstanceTestResultDto result,
  ) => emit(
    state.copyWith(
      instanceTests: {...state.instanceTests, instanceId: result},
      verificationFailure: result.success ? null : result.failure,
    ),
  );

  Future<void> removeInstance(String instanceId) async {
    if (state.instanceOperations.containsKey(instanceId)) return;
    _setInstanceOperation(instanceId, 'Deleting...');
    try {
      await _client.removeInstance(
        providerInstanceId: instanceId,
        agent: agent,
      );
      await _refreshInstances(feedback: const {});
    } catch (error) {
      _finishInstanceOperation(
        instanceId,
        _friendlyError(error, 'Could not delete this provider.'),
      );
    }
  }

  Future<void> setInstanceDefault(String instanceId) async {
    if (state.instanceOperations.containsKey(instanceId)) return;
    _setInstanceOperation(instanceId, 'Setting default...');
    try {
      await _client.setInstanceDefault(
        providerInstanceId: instanceId,
        agent: agent,
      );
      await _refreshInstances(
        feedback: {instanceId: 'Default provider updated.'},
      );
    } catch (error) {
      _finishInstanceOperation(
        instanceId,
        _friendlyError(error, 'Could not change the default provider.'),
      );
    }
  }

  void _setInstanceOperation(String instanceId, String label) {
    emit(
      state.copyWith(
        instanceOperations: {...state.instanceOperations, instanceId: label},
        instanceFeedback: {...state.instanceFeedback}..remove(instanceId),
        error: null,
      ),
    );
  }

  void _finishInstanceOperation(String instanceId, String feedback) {
    final operations = {...state.instanceOperations}..remove(instanceId);
    emit(
      state.copyWith(
        instanceOperations: operations,
        instanceFeedback: {...state.instanceFeedback, instanceId: feedback},
      ),
    );
  }

  Future<void> _refreshInstances({
    required Map<String, String> feedback,
  }) async {
    final snapshot = await _snapshot.load();
    final mappedProviders = mapProvidersToCatalog(snapshot.templates, snapshot.instances);
    emit(
      state.copyWith(
        status: ProviderSetupStatus.instancesList,
        snapshotGeneration: ++_snapshotGeneration,
        templates: snapshot.templates,
        instances: snapshot.instances,
        providers: mappedProviders,
        activeProvider: snapshot.readiness.activeProvider,
        activeModel: snapshot.readiness.activeModel,
        readiness: snapshot.readiness,
        selectedTemplate: null,
        selectedInstance: null,
        provisionalInstanceId: null,
        operation: null,
        loadingMessage: null,
        instanceOperations: const {},
        instanceFeedback: feedback,
        error: null,
      ),
    );
  }

  // ── OAuth Login Actions ────────────────────────────────────────────────

  Future<void> reconnectInstance(ProviderInstanceDto instance) async {
    emit(
      state.copyWith(
        status: instance.authMethod == 'loopback' ? ProviderSetupStatus.loopback : ProviderSetupStatus.deviceCode,
        selectedInstance: instance,
        provisionalInstanceId: null,
        authSession: null,
        authPollStatus: null,
        error: null,
        verificationLaunchAttempted: false,
        verificationPageOpened: false,
        verificationLaunchError: null,
      ),
    );
    try {
      final session = await _client.authReconnect(
        providerInstanceId: instance.id,
        agent: agent,
      );
      emit(state.copyWith(authSession: session));
      if (!session.hasError) {
        _startPolling(session.interval ?? 5);
      }
    } catch (error) {
      emit(
        state.copyWith(
          error: _friendlyError(error, 'Could not start account sign-in.'),
        ),
      );
    }
  }

  Future<void> startOAuthAuth({
    required String templateId,
    required String authMethod,
    String? providerInstanceId,
  }) async {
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
    final generation = _pollGeneration;
    if (_activePollGeneration == generation) return;
    _activePollGeneration = generation;
    try {
      final poll = await _client.authPoll(
        sessionId: sessionId,
        agent: agent,
      );
      if (!_isCurrentAuthFlow(generation, sessionId)) return;
      emit(state.copyWith(authPollStatus: poll.status));
      if (poll.status == AuthPollStatus.approved && poll.authenticated) {
        _stopPolling();
        final instance = state.selectedInstance;
        if (instance != null) {
          final refreshed = await _client.updateInstance(
            providerInstanceId: instance.id,
            agent: agent,
          );
          if (isClosed || state.authSession?.sessionId != sessionId) return;
          emit(state.copyWith(selectedInstance: refreshed));
          await _enterModelSelection(refreshed);
        } else {
          await load();
        }
      } else if (poll.status == AuthPollStatus.expired ||
          poll.status == AuthPollStatus.error ||
          poll.status == AuthPollStatus.cancelled) {
        _stopPolling();
        if (addFlow) {
          final provisionalId = state.provisionalInstanceId;
          if (provisionalId != null) {
            await _removeProvisionalBestEffort(provisionalId);
          }
          if (isClosed) return;
          emit(
            state.copyWith(
              provisionalInstanceId: null,
              selectedInstance: null,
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
      if (_isCurrentAuthFlow(generation, sessionId)) {
        emit(state.copyWith(error: _friendlyError(error, 'Could not check authentication status.')));
      }
    } finally {
      if (_activePollGeneration == generation) {
        _activePollGeneration = null;
      }
    }
  }

  bool _isCurrentAuthFlow(int generation, String sessionId) {
    return !isClosed && _pollGeneration == generation && state.authSession?.sessionId == sessionId;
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

  Future<void> _enterModelSelection(ProviderInstanceDto instance) =>
      _modelSelection.enter(instance);

  void selectModel(String model) => _modelSelection.select(model);

  void startManualModelEntry() => _modelSelection.startManual();

  Future<void> refreshModels() => _modelSelection.refresh();

  Future<void> changeSelectedInstanceModel() => _modelSelection.change();

  Future<bool> confirmModel({bool finishSetup = true}) async {
    final saved = await _modelSelection.confirm();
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
