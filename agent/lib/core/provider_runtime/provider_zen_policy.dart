import '../../engine/adapters/provider_profile.dart';
import '../../interfaces/platforms/sanad_gateway/capabilities.dart';
import 'provider_abilities.dart';
import 'provider_endpoint_resolver.dart';
import 'provider_instance.dart';
import 'provider_instance_repository.dart';
import 'provider_model_id.dart';
import 'provider_model_wire.dart';
import 'provider_protocol_constants.dart';

/// The wire an admitted Zen model is served on. `apiMode` is null on the
/// template's own Chat wire.
typedef ZenWire = ({String protocol, String baseUrl, String? apiMode});

/// One Zen answer: refused with a [refusal], or allowed with its [wire].
/// Another template is always allowed here and carries no wire.
class ZenModelDecision {
  const ZenModelDecision._({this.refusal, this.wire});

  final String? refusal;
  final ZenWire? wire;

  bool get allowed => refusal == null;
}

/// The one owner of what an OpenCode Zen instance may do (cards 765, 828): the
/// Chat, Responses and Messages wires, each on one exact address.
///
/// The picker, default create and update, recents, failover and turn admission
/// all ask [decide]. It reads the instance's cached model rows plus the
/// models.dev entry and returns the wire, so no caller resolves either again.
class ProviderZenPolicy {
  const ProviderZenPolicy(this._repo, this._modelsDevLookup);

  final ProviderInstanceRepository _repo;
  final ModelWireEntryLookup? _modelsDevLookup;

  static const templateName = 'opencode-zen';
  static const chatWire = (
    protocol: ProviderProtocol.openaiCompatible,
    baseUrl: 'https://opencode.ai/inference/openai/v1',
    apiMode: null,
  );

  // Addresses: `provider.api` of the models.dev `opencode` entries.
  static const _chatFamily = 'chat-completions';
  static const _familyWires = <String, ZenWire>{
    _chatFamily: chatWire,
    'responses': (
      protocol: ProviderProtocol.openaiCompatible,
      baseUrl: 'https://opencode.ai/inference/openai/v1',
      apiMode: 'codex_responses',
    ),
    'messages': (
      protocol: ProviderProtocol.anthropicCompatible,
      baseUrl: 'https://opencode.ai/inference/anthropic/v1',
      apiMode: 'anthropic_messages',
    ),
  };
  static const _packageFamilies = {
    '@ai-sdk/openai-compatible': _chatFamily,
    '@ai-sdk/openai': 'responses',
    '@ai-sdk/anthropic': 'messages',
  };

  static bool isZen(ProviderProfile? template) => template?.name == templateName;

  static bool _isOnChatWire(ProviderInstance instance) =>
      instance.protocol == chatWire.protocol &&
      _isBaseOf(chatWire, instance.effectiveBaseUrl);

  static bool _isBaseOf(ZenWire wire, Object? url) =>
      url is String &&
      ProviderEndpointResolver.normalizeBaseUrl(url) == wire.baseUrl;

  /// Refuses a Zen [instance] on any other address or protocol, before its key
  /// is stored or attached. Other templates pass untouched.
  static void requireWire(ProviderInstance instance) {
    if (!isZen(instance.template) || _isOnChatWire(instance)) return;
    throw ProviderAbilityException(
      code: 'invalid_base_url',
      message:
          'OpenCode Zen works only with the base URL ${chatWire.baseUrl} '
          'and the OpenAI-compatible protocol.',
    );
  }

  /// Decides [modelId] on [instance]. [rows] are the cached model rows when the
  /// caller already holds them; otherwise they are read here.
  ZenModelDecision decide(
    ProviderInstance instance,
    String? modelId, {
    Iterable<Object?>? rows,
  }) => _decide(
    instance,
    modelId,
    rows ?? (isZen(instance.template) ? _cachedRows(instance) : null),
    _modelsDevLookup,
  );

  List<Object?>? _cachedRows(ProviderInstance instance) =>
      _repo.readModelCache(instance.id, 'models')?['models'] as List?;

  /// [instance] viewed through the wire [decide] gives [modelId], so thinking
  /// controls follow the dispatched route. Never persisted.
  static ProviderInstance routeInstance(
    ProviderInstance instance,
    String modelId, {
    required Iterable<Object?>? rows,
    required ModelWireEntryLookup? lookup,
  }) {
    if (instance.routeTemplate != null) return instance;
    final wire = _decide(instance, modelId, rows, lookup).wire;
    final apiMode = wire?.apiMode;
    if (wire == null || apiMode == null) return instance;
    return instance.withRouteTemplate(
      instance.template!.withRouteWire(
        apiMode: apiMode,
        protocol: wire.protocol,
        baseUrl: wire.baseUrl,
      ),
    );
  }

  static ZenModelDecision _decide(
    ProviderInstance instance,
    String? modelId,
    Iterable<Object?>? rows,
    ModelWireEntryLookup? lookup,
  ) {
    final template = instance.template;
    if (template == null || !isZen(template)) return const ZenModelDecision._();
    final id = _normalize(instance, modelId ?? '');
    if (id.isEmpty) return _refuse('a model id is required');
    if (!_isOnChatWire(instance)) {
      return _refuse('the connection is not on the Zen address');
    }
    if (id.toLowerCase().endsWith('-free')) {
      return _refuse('free models are closed to outside programs');
    }

    // A built-in preset is Chat evidence of its own; a row or a models.dev
    // entry that says otherwise still refuses it. All evidence must name one
    // wire [family].
    var isChat = template.fallbackModels.contains(id);
    String? family = isChat ? _chatFamily : null;
    for (final row in (rows ?? const <Object?>[]).map(_rowMap)) {
      if (_normalize(instance, _rowId(row)) != id) continue;
      final type = ProviderAbility.catalogTypeOf(row);
      if (type != null && type != 'chat') {
        return _refuse('it is not a chat model ($type)');
      }
      final metadata = row['model_metadata'];
      final source = metadata is Map ? metadata : row;
      final api = source['api'];
      final recommended = source['recommended_api'];
      final families = recommended is String && recommended.isNotEmpty
          ? [recommended]
          : (api is Map ? api.keys.toList() : const []);
      if (families.isEmpty) continue;
      // Several wires without a recommendation resolve to Chat or to nothing.
      final named = families.contains(_chatFamily)
          ? _chatFamily
          : families.length == 1
          ? families.single
          : null;
      final wire = _familyWires[named];
      if (wire == null || (family ?? named) != named) {
        return _refuse('it is served on ${families.join(', ')}');
      }
      final wireApi = api is Map ? api[named] : null;
      if (!_isOwnAddress(wire, wireApi is Map ? wireApi['base_url'] : null)) {
        return _refuse('its catalog names another address');
      }
      family = named;
      isChat = isChat || type == 'chat';
    }

    final entry = lookup?.call(templateName, id);
    if (entry != null) {
      final modalities = entry['modalities'];
      final output = modalities is Map ? modalities['output'] : null;
      if (output is List && !output.contains('text')) {
        return _refuse('it is not a chat model');
      }
      final provider = entry['provider'];
      final package = provider is Map ? provider['npm'] : null;
      final named = package == null ? _chatFamily : _packageFamilies[package];
      final wire = _familyWires[named];
      if (wire == null || (family ?? named) != named) {
        return _refuse('it is served through ${package ?? named}');
      }
      if (!_isOwnAddress(wire, provider is Map ? provider['api'] : null)) {
        return _refuse('its catalog names another address');
      }
      family = named;
      isChat = true;
    }
    return isChat
        ? ZenModelDecision._(wire: _familyWires[family])
        : _refuse('nothing shows that it is a chat model');
  }

  /// [decide] for a write or a turn: throws the refusal, returns the wire
  /// (null for another template).
  ZenWire? require(ProviderInstance instance, String modelId) {
    final decision = decide(instance, modelId);
    if (decision.allowed) return decision.wire;
    throw ProviderAbilityException(
      code: 'model_not_chat',
      message:
          'Model "$modelId" cannot be used on OpenCode Zen: '
          '${decision.refusal}.',
    );
  }

  /// The cached [rows] a picker may show for [instance]. Another template keeps
  /// every row; `ProviderAbility.mayOfferForChat` stays its rule.
  List<T> offered<T>(ProviderInstance instance, List<T> rows) =>
      !isZen(instance.template)
      ? rows
      : [
          for (final row in rows)
            if (decide(instance, _rowId(_rowMap(row)), rows: rows).allowed) row,
        ];

  static ZenModelDecision _refuse(String reason) =>
      ZenModelDecision._(refusal: reason);

  /// An address a catalog leaves out is not a conflict.
  static bool _isOwnAddress(ZenWire wire, Object? address) =>
      address == null || _isBaseOf(wire, address);

  static Map<String, dynamic> _rowMap(Object? row) => switch (row) {
    final ModelOption option => option.toJson(),
    final Map map => Map<String, dynamic>.from(map),
    _ => {'value': row},
  };

  static String _rowId(Map<String, dynamic> row) =>
      (row['value'] ?? row['id'] ?? row['name'] ?? '').toString();

  static String _normalize(ProviderInstance instance, String modelId) =>
      ProviderModelId.normalize(
        templateId: instance.templateId,
        protocol: instance.protocol,
        rawModelId: modelId,
      );
}
