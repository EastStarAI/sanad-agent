import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';

/// Seeds one default provider instance with a selected model into [stateHome],
/// so an attaching CLI resolves a route instead of failing on an empty Home.
void seedConfiguredRoute(String stateHome, {String model = 'seed-model'}) {
  final db = AgentStateDatabase.atPath(stateHome);
  try {
    ProviderInstanceRepository(db).createInstance(
      ProviderInstance(
        id: 'seed-provider',
        templateId: 'openai',
        displayName: 'Seed Provider',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: model,
        status: InstanceStatus.ready,
        isDefault: true,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );
  } finally {
    db.dispose();
  }
}
