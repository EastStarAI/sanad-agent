import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_mappers.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_state.dart';

/// The one per-instance operation the surviving surfaces still run: account
/// relink on the existing connection (task 1282). Connection test, delete
/// and set-default moved to the Manage page, which drives the client
/// directly and refreshes itself.
class ProviderInstanceOperations {
  ProviderInstanceOperations({
    required ProviderSetupClient client,
    required DeviceConfig? agent,
    required ProviderSetupState Function() readState,
    required void Function(ProviderSetupState) emit,
    required void Function(int seconds) startPolling,
    required bool Function() isClosed,
  }) : _client = client,
       _agent = agent,
       _readState = readState,
       _emit = emit,
       _startPolling = startPolling,
       _isClosed = isClosed;

  final ProviderSetupClient _client;
  final DeviceConfig? _agent;
  final ProviderSetupState Function() _readState;
  final void Function(ProviderSetupState) _emit;
  final void Function(int seconds) _startPolling;
  final bool Function() _isClosed;

  ProviderSetupState get _state => _readState();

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
}
