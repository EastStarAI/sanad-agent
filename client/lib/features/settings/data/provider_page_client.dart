import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';

/// What one read of `provider.instances.list` answered.
class ProviderPageSnapshot {
  final List<ProviderInstanceDto> instances;
  final ProviderPageDto? page;

  const ProviderPageSnapshot({required this.instances, this.page});
}

/// Reads the Models and Providers answer without writing anything.
///
/// The page projection rides additively inside the existing
/// `provider.instances.list` result. An older Agent sends the same result
/// without `page`, which is reported as `page == null` so the page can render
/// the chat-only fallback from [ProviderPageSnapshot.instances].
class ProviderPageClient {
  ProviderPageClient(this._commands);

  /// Optional request flag that opts into the additive `page` projection.
  static const includePageField = 'include_page';

  final DeviceCommandClient _commands;

  Future<ProviderPageSnapshot> load(DeviceConfig device) async {
    final payload = await _commands.request(
      device: device,
      command: 'provider.instances.list',
      expectedEvent: 'provider.instances.result',
      payload: const {includePageField: true},
    );
    final rawInstances = payload['instances'];
    final instances = rawInstances is List
        ? rawInstances
              .whereType<Map>()
              .map(
                (entry) => ProviderInstanceDto.fromJson(Map<String, dynamic>.from(entry)),
              )
              .toList(growable: false)
        : const <ProviderInstanceDto>[];
    final rawPage = payload['page'];
    final page = rawPage is Map ? ProviderPageDto.fromJson(Map<String, dynamic>.from(rawPage)) : null;
    return ProviderPageSnapshot(instances: instances, page: page);
  }
}
