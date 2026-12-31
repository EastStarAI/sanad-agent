import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_test_result_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_mappers.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_snapshot.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_state.dart';

/// Per-instance list operations: connection test, delete, and set-default,
/// each publishing its own operation/feedback entry while it runs.
class ProviderInstanceOperations {
  ProviderInstanceOperations({
    required ProviderSetupClient client,
    required DeviceConfig? agent,
    required ProviderSetupSnapshotCoordinator snapshots,
    required ProviderSetupState Function() readState,
    required void Function(ProviderSetupState) emit,
    required void Function(int seconds) startPolling,
    required bool Function() isClosed,
  }) : _client = client,
       _agent = agent,
       _snapshots = snapshots,
       _readState = readState,
       _emit = emit,
       _startPolling = startPolling,
       _isClosed = isClosed;

  final ProviderSetupClient _client;
  final DeviceConfig? _agent;
  final ProviderSetupSnapshotCoordinator _snapshots;
  final ProviderSetupState Function() _readState;
  final void Function(ProviderSetupState) _emit;
  final void Function(int seconds) _startPolling;
  final bool Function() _isClosed;

  ProviderSetupState get _state => _readState();

  Future<void> test(String instanceId) async {
    if (_state.instanceOperations.containsKey(instanceId)) return;
    _setOperation(instanceId, 'Testing...');
    try {
      final payload = await _client.testInstanceConnection(
        providerInstanceId: instanceId, agent: _agent,
      );
      final result = ProviderInstanceTestResultDto.fromJson(payload);
      final updated = result.instance;
      if (updated == null || updated.id != instanceId) {
        _recordTest(instanceId, result);
        await _refresh(const {}); // Older daemon.
        return;
      }
      final instances = [
        for (final entry in _state.instances) entry.id == instanceId ? updated : entry,
      ];
      _emit(_state.copyWith(
        instances: instances,
        providers: mapProvidersToCatalog(_state.templates, instances),
        instanceTests: {..._state.instanceTests, instanceId: result},
        instanceOperations: {..._state.instanceOperations}..remove(instanceId),
        verificationFailure: result.failure,
      ));
    } catch (error) {
      _finishOperation(
        instanceId,
        friendlySetupError(error, 'Connection test failed.'),
      );
    }
  }

  Future<void> remove(String instanceId) async {
    if (_state.instanceOperations.containsKey(instanceId)) return;
    _setOperation(instanceId, 'Deleting...');
    try {
      await _client.removeInstance(
        providerInstanceId: instanceId,
        agent: _agent,
      );
      await _refresh(const {});
    } catch (error) {
      _finishOperation(
        instanceId,
        friendlySetupError(error, 'Could not delete this provider.'),
      );
    }
  }

  Future<void> setDefault(String instanceId) async {
    if (_state.instanceOperations.containsKey(instanceId)) return;
    _setOperation(instanceId, 'Setting default...');
    try {
      await _client.setInstanceDefault(
        providerInstanceId: instanceId,
        agent: _agent,
      );
      await _refresh({instanceId: 'Default provider updated.'});
    } catch (error) {
      _finishOperation(
        instanceId,
        friendlySetupError(error, 'Could not change the default provider.'),
      );
    }
  }

  Future<void> reconnect(ProviderInstanceDto instance) async {
    _emit(_state.copyWith(
      status: instance.authMethod == 'loopback' ? ProviderSetupStatus.loopback : ProviderSetupStatus.deviceCode,
      selectedInstance: instance,
      provisionalInstanceId: null,
      authSession: null,
      authPollStatus: null,
      error: null,
      verificationLaunchAttempted: false,
      verificationPageOpened: false,
      verificationLaunchError: null,
    ));
    try {
      final session = await _client.authReconnect(
        providerInstanceId: instance.id,
        agent: _agent,
      );
      if (_isClosed()) return;
      _emit(_state.copyWith(authSession: session));
      if (!session.hasError) {
        _startPolling(session.interval ?? 5);
      }
    } catch (error) {
      if (_isClosed()) return;
      _emit(_state.copyWith(
        error: friendlySetupError(error, 'Could not start account sign-in.'),
      ));
    }
  }

  void _setOperation(String instanceId, String label) {
    _emit(_state.copyWith(
      instanceOperations: {..._state.instanceOperations, instanceId: label},
      instanceFeedback: {..._state.instanceFeedback}..remove(instanceId),
      error: null,
    ));
  }

  void _finishOperation(String instanceId, String feedback) {
    final operations = {..._state.instanceOperations}..remove(instanceId);
    _emit(_state.copyWith(
      instanceOperations: operations,
      instanceFeedback: {..._state.instanceFeedback, instanceId: feedback},
    ));
  }

  void _recordTest(String instanceId, ProviderInstanceTestResultDto result) {
    _emit(_state.copyWith(
      instanceTests: {..._state.instanceTests, instanceId: result},
      verificationFailure: result.success ? null : result.failure,
    ));
  }

  Future<void> _refresh(Map<String, String> feedback) async {
    final snapshot = await _snapshots.load();
    _snapshots.emitInstancesList(snapshot, feedback: feedback);
  }
}
