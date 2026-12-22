import 'dart:async';
import 'dart:convert' hide json;

import '../../../client/local_gateway_cli_client.dart';
import '../gateway_command_base.dart';
import '../session/session_resource_projection.dart';

/// `sanad providers usage <instance-id> [--json]`.
///
/// Reads the daemon's allowlisted CLI provider-usage projection through the
/// same bounded live read, last-good cache, and projection as `session show`
/// (Task 662 O6). The command never resolves credentials or calls a provider
/// itself, and an older daemon that does not implement `provider.usage.read`
/// answers with an explicit `unsupported_command` outcome.
class ProvidersUsageCommand extends GatewayCommandBase {
  ProvidersUsageCommand({
    super.clientFactory,
    super.clientOverride,
    super.customAction,
  });

  @override
  String get name => 'usage';

  @override
  String get description =>
      'Show provider account usage limits for one provider instance';

  @override
  String get invocation => 'sanad providers usage <instance-id> [--json]';

  @override
  Future<int> execute() async {
    final instanceId = argResults?.rest.firstOrNull?.trim() ?? '';
    if (instanceId.isEmpty) {
      stderrSink.writeln('Error: Provider instance ID is required.');
      stderrSink.writeln('Usage: $invocation');
      if (json) {
        stdoutSink.writeln(
          jsonEncode({
            'status': 'error',
            'error_code': 'invalid_arguments',
            'error': 'Provider instance ID is required.',
            'exit_code': 2,
          }),
        );
      }
      return 2;
    }

    try {
      return await withClient((client) async {
        final projection = await client.readProviderUsage(
          instanceId: instanceId,
        );
        if (json) {
          stdoutSink.writeln(jsonEncode(projection));
          return 0;
        }
        for (final line in providerUsageLines(projection)) {
          stdoutSink.writeln(line);
        }
        return 0;
      });
    } on CliClientException catch (error) {
      if (error.code == 'query_timeout' ||
          gatewayUnsupportedCommandCodes.contains(error.code)) {
        return _reportError(
          instanceId,
          code: 'unsupported_command',
          message:
              'The connected daemon does not support provider usage reads '
              '(provider.usage.read). Update the Agent and try again.',
        );
      }
      return _reportError(
        instanceId,
        code: error.code,
        message:
            'Failed to read provider usage for $instanceId '
            '(gateway code ${error.code}).',
      );
    } catch (error) {
      rethrowEndpointFailure(error);
      return _reportError(
        instanceId,
        code: 'usage_read_failed',
        message: 'Failed to read provider usage for $instanceId.',
      );
    }
  }

  int _reportError(
    String instanceId, {
    required String code,
    required String message,
  }) {
    stderrSink.writeln('Error: $message');
    if (json) {
      stdoutSink.writeln(
        jsonEncode({
          'provider_instance_id': instanceId,
          'status': 'error',
          'error_code': code,
          'error': message,
          'exit_code': 1,
        }),
      );
    }
    return 1;
  }
}
