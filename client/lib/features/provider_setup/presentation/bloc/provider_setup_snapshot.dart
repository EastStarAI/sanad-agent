import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_readiness_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_mappers.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_state.dart';

/// Reads and publishes whole provider snapshots. Every publication carries all
/// three server views or fails without emitting a partial snapshot (plan 97g).
class ProviderSetupSnapshotCoordinator {
  ProviderSetupSnapshotCoordinator({
    required ProviderSetupClient client,
    required DeviceConfig? agent,
    required bool showReadyState,
    required ProviderSetupState Function() readState,
    required void Function(ProviderSetupState) emit,
    required void Function() clearDraft,
    required int Function() nextSnapshotGeneration,
    required void Function() stopPolling,
    required void Function() invalidateModelSelection,
  }) : _client = client,
       _agent = agent,
       _showReadyState = showReadyState,
       _readState = readState,
       _emit = emit,
       _clearDraft = clearDraft,
       _nextSnapshotGeneration = nextSnapshotGeneration,
       _stopPolling = stopPolling,
       _invalidateModelSelection = invalidateModelSelection;

  final ProviderSetupClient _client;
  final DeviceConfig? _agent;
  final bool _showReadyState;
  final ProviderSetupState Function() _readState;
  final void Function(ProviderSetupState) _emit;
  final void Function() _clearDraft;
  final int Function() _nextSnapshotGeneration;
  final void Function() _stopPolling;
  final void Function() _invalidateModelSelection;

  void backToInstances() {
    _stopPolling();
    _invalidateModelSelection();
    _emit(_readState().copyWith(
      status: ProviderSetupStatus.instancesList,
      selectedTemplate: null,
      selectedInstance: null,
      provisionalDeleteFailed: false,
      modelOptions: null,
      selectedModel: null,
      authSession: null,
      authPollStatus: null,
      testResult: null,
      error: null,
    ));
  }

  void backToPicker() {
    _stopPolling();
    _invalidateModelSelection();
    _clearDraft();
    _emit(_readState().copyWith(
      status: ProviderSetupStatus.picker,
      selectedTemplate: null,
      selectedInstance: null,
      provisionalInstanceId: null,
      provisionalDeleteFailed: false,
      modelOptions: null,
      selectedModel: null,
      authSession: null,
      authPollStatus: null,
      testResult: null,
      error: null,
    ));
  }

  Future<bool> checkReadiness() async {
    try {
      final readiness = await _client.runtimeCheck(agent: _agent);
      _emit(_readState().copyWith(readiness: readiness));
      return readiness.runtimeReady;
    } catch (_) {
      return false;
    }
  }

  Future<void> cancelAuthSession(String? sessionId) async {
    if (sessionId == null) return;
    try {
      await _client.authCancel(sessionId: sessionId, agent: _agent);
    } catch (_) {}
  }

  Future<void> backToProviderDetails() async {
    _stopPolling();
    _invalidateModelSelection();
    await cancelAuthSession(_readState().authSession?.sessionId);
    _emit(_readState().copyWith(
      status: ProviderSetupStatus.instanceForm,
      modelOptions: null,
      selectedModel: null,
      authSession: null,
      authPollStatus: null,
      error: null,
    ));
  }

  Future<ProviderSnapshot> load() async {
    final (templates, instances, readiness) = await (
      _client.listTemplates(agent: _agent),
      _client.listInstances(agent: _agent),
      _client.runtimeCheck(agent: _agent),
    ).wait;
    return ProviderSnapshot(
      templates: templates,
      instances: instances,
      readiness: readiness,
    );
  }

  void emitSnapshot({
    required List<ProviderTemplateDto> templates,
    required List<ProviderInstanceDto> instances,
    required ProviderReadinessDto readiness,
    required ProviderSetupStatus status,
    String? error,
  }) {
    _clearDraft();
    _emit(
      _readState().copyWith(
        status: status,
        snapshotGeneration: _nextSnapshotGeneration(),
        templates: templates,
        instances: instances,
        providers: mapProvidersToCatalog(templates, instances),
        activeProvider: readiness.activeProvider,
        activeModel: readiness.activeModel,
        readiness: readiness,
        selectedTemplate: null,
        selectedInstance: null,
        provisionalInstanceId: null,
        authSession: null,
        authPollStatus: null,
        operation: null,
        loadingMessage: null,
        modelDiscoveryStatus: ModelDiscoveryStatus.idle,
        modelDiscoveryError: null,
        error: error,
      ),
    );
  }

  void emitInstancesList(
    ProviderSnapshot snapshot, {
    required Map<String, String> feedback,
  }) {
    _emit(
      _readState().copyWith(
        status: ProviderSetupStatus.instancesList,
        snapshotGeneration: _nextSnapshotGeneration(),
        templates: snapshot.templates,
        instances: snapshot.instances,
        providers: mapProvidersToCatalog(snapshot.templates, snapshot.instances),
        activeProvider: snapshot.readiness.activeProvider,
        activeModel: snapshot.readiness.activeModel,
        readiness: snapshot.readiness,
        selectedTemplate: null,
        selectedInstance: null,
        provisionalInstanceId: null,
        provisionalDeleteFailed: false,
        operation: null,
        loadingMessage: null,
        instanceOperations: const {},
        instanceFeedback: feedback,
        error: null,
      ),
    );
  }

  Future<void> finishSetup() async {
    _emit(
      _readState().copyWith(
        operation: ProviderSetupOperation.savingModel,
        loadingMessage: 'Verifying provider...',
      ),
    );
    try {
      final snapshot = await load();
      emitSnapshot(
        templates: snapshot.templates,
        instances: snapshot.instances,
        readiness: snapshot.readiness,
        status: snapshot.readiness.runtimeReady && _showReadyState
            ? ProviderSetupStatus.ready
            : ProviderSetupStatus.instancesList,
        error: snapshot.readiness.runtimeReady ? null : (snapshot.readiness.reason ?? 'Default provider is not ready.'),
      );
    } catch (error) {
      _emit(
        _readState().copyWith(
          status: ProviderSetupStatus.modelSelection,
          operation: null,
          loadingMessage: null,
          error: friendlySetupError(error, 'Could not verify this provider.'),
        ),
      );
    }
  }
}
