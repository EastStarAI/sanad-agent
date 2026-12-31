import '../../engine/adapters/provider_profile.dart';
import 'provider_model_wire.dart';
import 'provider_zen_base.dart';

/// The single decision result for an OpenCode Zen model.
class ZenModelDecision {
  final bool allowed;
  final String? reason;

  const ZenModelDecision.allowed() : allowed = true, reason = null;

  const ZenModelDecision.refused(String this.reason) : allowed = false;
}

/// The one function that decides whether a Zen model may be used.
///
/// It is asked by list and snapshot projections, default create/update, turn
/// admission and failover candidate choice. Non-Zen templates are always
/// allowed here and continue to use the shared main rules at their surfaces.
class ProviderZenPolicy {
  ProviderZenPolicy._();

  static bool isZenProfile(ProviderProfile? template) =>
      template != null &&
      ProviderZenBase.isZenTemplateName(template.name);

  /// Decides whether [modelId] on [template] is a usable Zen chat model.
  ///
  /// [cachedEntry] is an optional cached/live row supplying declared type and
  /// wire metadata. [lookup] is the same models.dev lookup dispatch reads, so
  /// Responses and Messages models are accepted only when that wire resolves.
  static ZenModelDecision decide({
    required ProviderProfile? template,
    required String? modelId,
    Map<String, dynamic>? cachedEntry,
    required ModelWireEntryLookup? lookup,
  }) {
    if (!isZenProfile(template)) return const ZenModelDecision.allowed();
    final id = (modelId ?? _entryId(cachedEntry) ?? '').trim();
    if (id.isEmpty) return const ZenModelDecision.refused('model id is required');
    final lower = id.toLowerCase();
    if (lower.endsWith('-free')) {
      return const ZenModelDecision.refused(
        'free-tier Zen models are not available to external clients',
      );
    }

    final row = _rowSource(cachedEntry);
    if (row != null) {
      final problem = _rowProblem(row);
      if (problem != null) return ZenModelDecision.refused(problem);
    }

    final lookupEntry = lookup?.call(template!.name, id);
    final declaredType = _declaredType(row);
    final families = _declaredFamilies(row);
    final presets = {
      for (final preset in template!.fallbackModels) preset.trim().toLowerCase(),
    };

    if (lookupEntry != null) {
      final lookupProblem = _lookupEntryProblem(lookupEntry);
      if (lookupProblem != null) return ZenModelDecision.refused(lookupProblem);
      final lookupProvider = lookupEntry['provider'];
      final npm = lookupProvider is Map
          ? lookupProvider['npm']?.toString()
          : null;
      final String family;
      if (npm == null || npm == '@ai-sdk/openai-compatible') {
        family = 'chat-completions';
      } else if (npm == '@ai-sdk/openai') {
        final wire = ProviderModelWire.fromCatalog(
          template: template,
          entry: lookupEntry,
        );
        if (wire == null || wire.apiMode != 'codex_responses') {
          return const ZenModelDecision.refused(
            'Responses wire evidence is unavailable for this Zen model',
          );
        }
        family = 'responses';
      } else if (npm == '@ai-sdk/anthropic') {
        final wire = ProviderModelWire.fromCatalog(
          template: template,
          entry: lookupEntry,
        );
        if (wire == null || wire.apiMode != 'anthropic_messages') {
          return const ZenModelDecision.refused(
            'Messages wire evidence is unavailable for this Zen model',
          );
        }
        family = 'messages';
      } else {
        return ZenModelDecision.refused(
          'Zen wire package "$npm" is not routed by Sanad',
        );
      }
      if (declaredType != null && declaredType != 'chat') {
        return ZenModelDecision.refused('not a chat model ($declaredType)');
      }
      if (families.isNotEmpty && !families.contains(family)) {
        return ZenModelDecision.refused(
          'catalog wire does not match the dispatching wire',
        );
      }
      return const ZenModelDecision.allowed();
    }

    if (row == null) {
      return presets.contains(lower)
          ? const ZenModelDecision.allowed()
          : const ZenModelDecision.refused(
              'no catalog evidence for this Zen model',
            );
    }
    if (declaredType == null) {
      if (!presets.contains(lower)) {
        return const ZenModelDecision.refused('model type is missing');
      }
      if (families.isNotEmpty && !families.contains('chat-completions')) {
        return const ZenModelDecision.refused(
          'preset wire does not match chat-completions',
        );
      }
      return const ZenModelDecision.allowed();
    }
    if (declaredType != 'chat') {
      return ZenModelDecision.refused('not a chat model ($declaredType)');
    }
    if (families.isEmpty) {
      return presets.contains(lower)
          ? const ZenModelDecision.allowed()
          : const ZenModelDecision.refused(
              'no declared wire for this Zen model',
            );
    }
    if (families.contains('chat-completions')) {
      return const ZenModelDecision.allowed();
    }
    return const ZenModelDecision.refused(
      'responses/messages Zen models need models.dev wire evidence',
    );
  }

  static Map<String, dynamic>? _rowSource(Map<String, dynamic>? entry) {
    if (entry == null) return null;
    final metadata = entry['model_metadata'];
    return metadata is Map ? Map<String, dynamic>.from(metadata) : entry;
  }

  static String? _entryId(Map<String, dynamic>? entry) {
    if (entry == null) return null;
    final row = _rowSource(entry);
    for (final candidate in [
      entry['value'],
      entry['id'],
      row?['id'],
      entry['name'],
    ]) {
      if (candidate is String && candidate.trim().isNotEmpty) {
        return candidate.trim();
      }
    }
    return null;
  }

  static String? _declaredType(Map<String, dynamic>? row) {
    if (row == null) return null;
    final raw = row['type'];
    if (raw is! String) return null;
    final value = raw.trim().toLowerCase();
    return value.isEmpty ? null : value;
  }

  static Set<String> _declaredFamilies(Map<String, dynamic>? row) {
    if (row == null) return const {};
    final recommended = row['recommended_api'];
    if (recommended is String && recommended.trim().isNotEmpty) {
      return {recommended.trim().toLowerCase()};
    }
    final api = row['api'];
    if (api is Map && api.isNotEmpty) {
      return {
        for (final family in api.keys)
          if (family is String && family.trim().isNotEmpty)
            family.trim().toLowerCase(),
      };
    }
    return const {};
  }

  static String? _rowProblem(Map<String, dynamic> row) {
    final type = _declaredType(row);
    if (type != null && type != 'chat') {
      return 'not a chat model ($type)';
    }
    final api = row['api'];
    if (api is Map) {
      for (final value in api.values) {
        if (value is Map) {
          final base = value['base_url'] ?? value['api'];
          if (base is String &&
              base.trim().isNotEmpty &&
              !ProviderZenBase.isAllowedCatalogApi(base)) {
            return 'Zen catalog base is on another host or the Go path';
          }
        }
      }
    }
    final provider = row['provider'];
    if (provider is Map) {
      final apiValue = provider['api'];
      if (apiValue is String &&
          apiValue.trim().isNotEmpty &&
          !ProviderZenBase.isAllowedCatalogApi(apiValue)) {
        return 'Zen catalog base is on another host or the Go path';
      }
    }
    final base = row['base_url'];
    if (base is String &&
        base.trim().isNotEmpty &&
        !ProviderZenBase.isAllowedCatalogApi(base)) {
      return 'Zen catalog base is on another host or the Go path';
    }
    return null;
  }

  static String? _lookupEntryProblem(Map<String, dynamic> entry) {
    final type = entry['type'];
    if (type is String &&
        type.trim().isNotEmpty &&
        type.trim().toLowerCase() != 'chat') {
      return 'not a chat model ($type)';
    }
    final provider = entry['provider'];
    if (provider is Map) {
      final api = provider['api'];
      if (api is String &&
          api.trim().isNotEmpty &&
          !ProviderZenBase.isAllowedCatalogApi(api)) {
        return 'Zen catalog base is on another host or the Go path';
      }
    }
    return null;
  }
}
