import 'dart:async';

import '../../client/local_gateway_cli_client.dart';
import '../../../core/setup/cli_provider_setup.dart';
import '../../oneshot/oneshot_runner.dart';
import '../sanad_command.dart';
import 'gateway_command_base.dart';
import 'providers/usage_command.dart';

export 'providers/usage_command.dart';

/// Command family for provider inspection.
///
/// Bare `sanad providers [--json]` remains the standalone configured-provider
/// listing; `sanad providers usage <instance-id>` reads the daemon's
/// allowlisted account usage projection.
class ProvidersCommand extends SanadCommand implements GatewayClientHost {
  @override
  final ClientFactory? clientFactory;
  @override
  final LocalGatewayCliClient? clientOverride;

  ProvidersCommand({
    super.customAction,
    this.clientFactory,
    this.clientOverride,
  }) {
    addCommonOptions(argParser);
    addSubcommand(
      ProvidersUsageCommand(
        clientFactory: clientFactory,
        clientOverride: clientOverride,
        customAction: customAction != null ? (cmd) => customAction!(cmd) : null,
      ),
    );
  }

  @override
  String get name => 'providers';

  @override
  String get description =>
      'List configured AI providers or inspect provider account usage';

  @override
  String get invocation => 'sanad providers [usage <instance-id>] [--json]';

  @override
  Future<int> execute() async {
    final services = CliProviderServices();
    final cli = CliProviderSetup(services);
    cli.listProviders(out: stdoutSink, json: json);
    return 0;
  }
}
