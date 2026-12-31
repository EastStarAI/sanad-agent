import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_options_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_discovery_error_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_test_result_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_mappers.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_state.dart';

/// Owns provider model discovery, selection, reload, and confirmation for one
/// setup attempt. Generation tokens discard stale async results so a later
/// refresh or navigation always wins.
class ProviderModelSelection {
  ProviderModelSelection({
    required ProviderSetupClient client,
    required DeviceConfig? agent,
    required ProviderSetupState Function() readState,
    required void Function(ProviderSetupState) emit,
    required bool Function() isClosed,
    required bool Function(int? token) attemptCurrent,
  }) : _client = client,
       _agent = agent,
       _readState = readState,
       _emit = emit,
       _isClosed = isClosed,
       _attemptCurrent = attemptCurrent;

  final ProviderSetupClient _client;
  final DeviceConfig? _agent;
  final ProviderSetupState Function() _readState;
  final void Function(ProviderSetupState) _emit;
  final bool Function() _isClosed;
  final bool Function(int? token) _attemptCurrent;

  int _generation = 0;

  void invalidate() => _generation++;

  Future<void> enter(ProviderInstanceDto instance, {int? token}) async {
    final generation = ++_generation;
    // Task 1277: a template that declares no chat has no model list to load
    // and no model to select; the setup lands on its last step directly.
    final template = _readState().selectedTemplate;
    if (template != null &&
        template.abilities.isNotEmpty &&
        !template.abilities.any((a) => a.ability == 'chat')) {
      // Review 1281 point 2: a recorded non-definitive key-check cause
      // (no network, provider 5xx) stays visible on the last step instead
      // of a synthesized success. Re-entering from the failed state is the
      // retry: re-run the same cheap check once and re-record its outcome.
      ProviderDiscoveryErrorDto? failure = _readState().verificationFailure;
      final retrying =
          failure != null && _readState().modelDiscoveryStatus == ModelDiscoveryStatus.failed;
      if (retrying) {
        _emit(
          _readState().copyWith(
            status: ProviderSetupStatus.modelSelection,
            selectedInstance: instance,
            modelDiscoveryStatus: ModelDiscoveryStatus.loading,
            operation: null,
            loadingMessage: null,
            error: null,
          ),
        );
        try {
          final result = ProviderInstanceTestResultDto.fromJson(
            await _client.testInstanceConnection(
              providerInstanceId: instance.id,
              agent: _agent,
              probe: false,
            ),
          );
          if (!_isCurrentRetry(generation, token)) return;
          failure = result.success ? null : result.failure;
        } catch (_) {
          if (!_isCurrentRetry(generation, token)) return;
          failure = const ProviderDiscoveryErrorDto(kind: 'network', definitive: false);
        }
      }
      _emit(
        _readState().copyWith(
          status: ProviderSetupStatus.modelSelection,
          selectedInstance: instance,
          verificationFailure: failure,
          modelOptions: ModelOptionsDto(
            providerId: instance.templateId,
            models: const [],
            selectedModel: null,
            authenticated: failure == null,
            authType: instance.authMethod,
            keyEnv: null,
            source: failure == null ? 'live' : 'none',
          ),
          selectedModel: null,
          modelDiscoveryStatus: failure == null ? ModelDiscoveryStatus.loaded : ModelDiscoveryStatus.failed,
          modelDiscoveryError: failure?.kind,
          operation: null,
          loadingMessage: null,
          error: null,
        ),
      );
      return;
    }
    _emit(
      _readState().copyWith(
        status: ProviderSetupStatus.modelSelection,
        selectedInstance: instance,
        modelDiscoveryStatus: ModelDiscoveryStatus.loading,
        modelDiscoveryError: null,
        operation: null,
        loadingMessage: null,
        error: null,
      ),
    );
    try {
      await _client.modelRefresh(
        providerInstanceId: instance.id,
        manual: false,
        agent: _agent,
      );
      if (!_isCurrent(generation, instance.id) || !_attemptCurrent(token)) return;
      final snapshot = await _client.modelSnapshot(agent: _agent);
      if (!_isCurrent(generation, instance.id) || !_attemptCurrent(token)) return;
      final cachedInstance = snapshot.instances.where((candidate) => candidate.id == instance.id).firstOrNull;
      final modelIds = cachedInstance?.models.map((model) => model.id).toList() ?? const <String>[];
      if (cachedInstance == null || modelIds.isEmpty) {
        throw StateError('No models were returned by the provider.');
      }
      final recommended = cachedInstance.defaultModel ?? instance.defaultModel ?? modelIds.first;
      _emit(
        _readState().copyWith(
          status: ProviderSetupStatus.modelSelection,
          modelOptions: ModelOptionsDto(
            providerId: instance.templateId,
            models: modelIds,
            selectedModel: recommended,
            authenticated: true,
            authType: instance.authMethod,
            keyEnv: null,
            source: 'live',
          ),
          selectedModel: recommended,
          modelDiscoveryStatus: ModelDiscoveryStatus.loaded,
          modelDiscoveryError: null,
        ),
      );
    } catch (error) {
      if (!_isCurrent(generation, instance.id) || !_attemptCurrent(token)) return;
      final suggestions = _readState().selectedTemplate?.fallbackModels ?? const <String>[];
      _emit(
        _readState().copyWith(
          status: ProviderSetupStatus.modelSelection,
          modelOptions: ModelOptionsDto(
            providerId: instance.templateId,
            models: suggestions,
            selectedModel: null,
            authenticated: true,
            authType: instance.authMethod,
            keyEnv: null,
            source: 'cached_suggestions',
          ),
          selectedModel: null,
          modelDiscoveryStatus: ModelDiscoveryStatus.failed,
          modelDiscoveryError: friendlySetupError(
            error,
            'Could not load models from this provider.',
          ),
          error: null,
        ),
      );
    }
  }

  bool _isCurrentRetry(int generation, int? token) =>
      !_isClosed() && _generation == generation && _attemptCurrent(token);

  bool _isCurrent(int generation, String instanceId) {
    final state = _readState();
    return !_isClosed() &&
        _generation == generation &&
        state.status == ProviderSetupStatus.modelSelection &&
        state.selectedInstance?.id == instanceId;
  }

  void select(String model) {
    _emit(_readState().copyWith(selectedModel: model, error: null));
  }

  void startManual() {
    _emit(
      _readState().copyWith(
        modelDiscoveryStatus: ModelDiscoveryStatus.manual,
        selectedModel: null,
        error: null,
      ),
    );
  }

  Future<void> refresh({int? token}) async {
    final state = _readState();
    final instance = state.selectedInstance;
    if (instance == null || state.modelDiscoveryStatus == ModelDiscoveryStatus.loading) {
      return;
    }
    await enter(instance, token: token);
  }

  Future<void> change({int? token}) async {
    final instance = _readState().selectedInstance;
    if (instance == null) return;
    await enter(instance, token: token);
  }

  Future<bool> confirm({int? token}) async {
    final initialState = _readState();
    final instance = initialState.selectedInstance;
    final model = initialState.selectedModel?.trim();
    if (instance == null || model == null || model.isEmpty) {
      _emit(initialState.copyWith(error: 'Enter or select a model first.'));
      return false;
    }
    _emit(
      initialState.copyWith(
        operation: ProviderSetupOperation.savingModel,
        error: null,
        loadingMessage: 'Saving default model...',
      ),
    );
    try {
      final updated = await _client.updateInstance(
        providerInstanceId: instance.id,
        defaultModel: model,
        agent: _agent,
      );
      if (!_attemptCurrent(token)) return false;
      await _client.modelRecentRecord(
        providerInstanceId: instance.id,
        modelId: model,
        agent: _agent,
      );
      if (!_attemptCurrent(token)) return false;
      _emit(
        _readState().copyWith(
          operation: null,
          loadingMessage: null,
          selectedInstance: updated,
        ),
      );
      return true;
    } catch (error) {
      if (!_attemptCurrent(token)) return false;
      _emit(
        _readState().copyWith(
          status: ProviderSetupStatus.modelSelection,
          operation: null,
          loadingMessage: null,
          selectedModel: model,
          error: friendlySetupError(error, 'Could not save the default model.'),
        ),
      );
      return false;
    }
  }
}
