import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_model_id.dart';
import 'package:sanad_agent/core/provider_runtime/provider_model_wire.dart';
import 'package:sanad_agent/core/provider_runtime/provider_zen_policy.dart';
import 'package:sanad_agent/engine/adapters/provider_registry.dart';

/// Wire projection of cached provider models onto the `model.snapshot_result`
/// contract.
///
/// The cache keeps each provider's raw `/models` record (`model_metadata`) for
/// Agent-side capability derivation; it is not part of the snapshot contract and
/// dominated the payload (about 1.2 MB of a 1.5 MB aggregator catalog), which
/// stalled every later reply on the relayed cloud path.
class ProviderModelProjection {
  const ProviderModelProjection._();

  /// Maps [cachedModels] onto the snapshot contract, normalizing each model id
  /// for [templateId] and [protocol] and dropping the internal metadata field.
  ///
  /// Only entries the shared rule allows are offered as chat choices; a
  /// saved route is never erased from the cache or refused, it is only
  /// never offered again (Plan 746a). Zen asks the one Zen decision with
  /// [modelWireLookup] as its dispatch evidence; every other template keeps
  /// the shared main rule exactly.
  static List<dynamic> normalizeCachedModels(
    List<dynamic> cachedModels, {
    required String templateId,
    required String protocol,
    ModelWireEntryLookup? modelWireLookup,
  }) {
    final profile = ProviderRegistry.findByNameOrAlias(templateId);
    final isZen = ProviderZenPolicy.isZenProfile(profile);
    bool offered(Object? entry) {
      if (!isZen) return ProviderAbility.mayOfferForChat(entry);
      if (entry is! Map) {
        return ProviderZenPolicy.decide(
          template: profile,
          modelId: entry?.toString(),
          lookup: modelWireLookup,
        ).allowed;
      }
      final map = Map<String, dynamic>.from(entry);
      final id =
          (map['value'] ?? map['id'] ?? map['name'] ?? '').toString();
      return ProviderZenPolicy.decide(
        template: profile,
        modelId: id,
        cachedEntry: map,
        lookup: modelWireLookup,
      ).allowed;
    }

    return cachedModels
        .where(offered)
        .map((entry) {
          if (entry is! Map) {
            return entry;
          }
          final map = Map<String, dynamic>.from(entry);
          final rawValue = map['value']?.toString();
          if (rawValue == null || rawValue.isEmpty) {
            return normalizeModelEntry(map);
          }
          return normalizeModelEntry({
            ...map,
            'value': ProviderModelId.normalize(
              templateId: templateId,
              protocol: protocol,
              rawModelId: rawValue,
            ),
          });
        })
        .toList(growable: false);
  }

  /// Projects one cached model onto the `model.snapshot_result` contract.
  static Map<String, dynamic> normalizeModelEntry(Map<String, dynamic> map) {
    final normalized = Map<String, dynamic>.from(map)
      // The pre-policy provider window is internal evidence only; the snapshot
      // carries the single effective `context_window`.
      ..remove('context_window_raw')
      ..remove('model_metadata');
    final value = normalized['value']?.toString();
    if (value != null && value.isNotEmpty) {
      normalized['id'] ??= value;
    }
    final label = normalized['label']?.toString();
    if (label != null && label.isNotEmpty) {
      normalized['name'] ??= label;
    }
    if (normalized.containsKey('supports_reasoning')) {
      normalized['supports_reasoning_output'] ??=
          normalized['supports_reasoning'];
    }
    return normalized;
  }

  /// Maps recent-selection rows onto the snapshot/recent contract, normalizing
  /// each entry's model id through its owning instance.
  static List<Map<String, dynamic>> normalizeRecentSelections({
    required List<Map<String, dynamic>> recent,
    required ProviderInstance? Function(String instanceId) findInstance,
  }) {
    return recent.map((entry) {
      final instance = findInstance(entry['instance_id']?.toString() ?? '');
      if (instance == null) return entry;
      return {
        ...entry,
        'model_id': normalizeModelId(
          instance.templateId,
          instance.protocol,
          entry['model_id']?.toString(),
        ),
      };
    }).toList();
  }

  /// Normalizes one instance-local model id for [templateId] and [protocol].
  static String? normalizeModelId(
    String templateId,
    String protocol,
    String? rawModelId,
  ) {
    if (rawModelId == null || rawModelId.isEmpty) {
      return rawModelId;
    }
    return ProviderModelId.normalize(
      templateId: templateId,
      protocol: protocol,
      rawModelId: rawModelId,
    );
  }
}
