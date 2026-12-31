import '../../engine/adapters/models_dev_service.dart';
import '../../interfaces/platforms/sanad_gateway/capabilities.dart';
import '../config.dart';
import '../models/modality_declaration.dart';
import '../provider_thinking/native_thinking_directive.dart';
import '../provider_thinking/thinking_control_models.dart';
import '../provider_thinking/thinking_selection_resolver.dart';
import 'provider_abilities.dart';
import 'provider_instance_repository.dart';
import 'provider_model_id.dart';

enum RouteImageSupport { supported, unsupported, unknown }

/// One input kind's answer for one route and model (Plan 746e). Only
/// [knownTrue] may authorize sending that kind; [unknown] is never support.
enum InputKindSupport { knownTrue, knownFalse, unknown }

/// What one route's model accepts as input (Plan 746e), each kind known-true,
/// known-false or unknown. Owned only by [RouteCapabilityResolver].
class ModelInputKinds {
  final InputKindSupport image;
  final InputKindSupport pdf;
  final InputKindSupport audio;
  final InputKindSupport video;

  const ModelInputKinds({
    this.image = InputKindSupport.unknown,
    this.pdf = InputKindSupport.unknown,
    this.audio = InputKindSupport.unknown,
    this.video = InputKindSupport.unknown,
  });

  /// Every kind unestablished.
  static const unknown = ModelInputKinds();

  InputKindSupport of(ProviderInputKind kind) => switch (kind) {
    ProviderInputKind.image => image,
    ProviderInputKind.pdf => pdf,
    ProviderInputKind.audio => audio,
    ProviderInputKind.video => video,
  };

  /// Whether the model's own declaration may authorize sending [kind].
  bool authorizes(ProviderInputKind kind) =>
      of(kind) == InputKindSupport.knownTrue;
}

/// Identifiable local image capability rejection thrown before lossy dispatch
/// when image input is unsupported or unknown for the active model route.
final class LocalImageCapabilityException extends UnsupportedError {
  final String modelId;
  final RouteImageSupport imageSupport;

  LocalImageCapabilityException({
    required this.modelId,
    required this.imageSupport,
  }) : super(switch (imageSupport) {
         RouteImageSupport.unsupported =>
           'The selected model "$modelId" does not support image input.',
         RouteImageSupport.unknown =>
           'Image input capability is unknown for model "$modelId". Specify supports_image_input in config.yaml under model_capabilities.',
         RouteImageSupport.supported =>
           'Image input is supported for model "$modelId".',
       });

  String get userMessage => message ?? 'Image input is not supported.';
}

/// Coherent authoritative resolved capability snapshot for a specific provider/model route.
final class RouteCapabilityProfile {
  final String providerInstanceId;
  final String modelId;
  final RouteImageSupport imageSupport;
  final ThinkingControlDescriptor? thinkingDescriptor;
  final NativeThinkingDirective? thinkingDirective;
  final String? thinkingSelectionId;
  final String evidenceSource;
  final ModelCapabilityOverride? rawOverride;

  const RouteCapabilityProfile({
    required this.providerInstanceId,
    required this.modelId,
    required this.imageSupport,
    this.thinkingDescriptor,
    this.thinkingDirective,
    this.thinkingSelectionId,
    required this.evidenceSource,
    this.rawOverride,
  });

  bool get supportsImageInput => imageSupport == RouteImageSupport.supported;

  bool matchesRoute(String? providerInstanceId, String? modelId) =>
      providerInstanceId != null &&
      modelId != null &&
      this.providerInstanceId.trim() == providerInstanceId.trim() &&
      this.modelId.trim() == modelId.trim();
}

/// Resolves exact-route capabilities.
///
/// Input kinds (image, pdf, audio, video) resolve per kind in tiers:
/// 1. Explicit config override (`model_capabilities`, exact model id)
/// 2. Curated declaration (exact model id; Sanad ships none yet)
/// 3. Recognized endpoint per-model modality metadata for this route
/// 4. Intrinsic model catalog evidence (models.dev / account catalog
///    `modalities.input`), by model identity only
/// 5. Fail-closed unknown when no evidence is established
///
/// Never a model name, never the template or instance UUID. Image keeps the
/// pre-746e answers exactly. Thinking resolution is unchanged.
class RouteCapabilityResolver {
  final ProviderInstanceRepository? _instances;
  final Config? _config;
  final ModelsDevService? _modelsDevService;
  final ThinkingSelectionResolver? _thinkingResolver;
  final Map<String, ModelInputKinds> _curatedDeclarations;

  const RouteCapabilityResolver({
    ProviderInstanceRepository? instances,
    Config? config,
    ModelsDevService? modelsDevService,
    ThinkingSelectionResolver? thinkingResolver,
    Map<String, ModelInputKinds> curatedDeclarations =
        curatedModelInputDeclarations,
  }) : _instances = instances,
       _config = config,
       _modelsDevService = modelsDevService,
       _thinkingResolver = thinkingResolver,
       _curatedDeclarations = curatedDeclarations;

  /// Parses recognized image support declarations from raw endpoint model metadata.
  /// Returns `true` if declared supported, `false` if declared unsupported/text-only,
  /// or `null` if unestablished/missing.
  static bool? parseDeclaredImageSupport(Map<String, Object?> metadata) {
    if (metadata.isEmpty) return null;

    if (metadata.containsKey('supports_image_input')) {
      final val = metadata['supports_image_input'];
      if (val is bool) return val;
    }
    if (metadata.containsKey('image_input')) {
      final val = metadata['image_input'];
      if (val is bool) return val;
    }

    final capabilities = metadata['capabilities'];
    if (capabilities is Map) {
      if (capabilities.containsKey('vision') &&
          capabilities['vision'] is bool) {
        return capabilities['vision'] as bool;
      }
      if (capabilities.containsKey('image_input') &&
          capabilities['image_input'] is bool) {
        return capabilities['image_input'] as bool;
      }
      if (capabilities.containsKey('supports_image_input') &&
          capabilities['supports_image_input'] is bool) {
        return capabilities['supports_image_input'] as bool;
      }
    } else {
      final declared = declaredModalityTokens(capabilities);
      if (declared != null && declared.any(declaresVisionOrImageModality)) {
        return true;
      }
      // Generic features such as ['tools'] are not complete modality evidence.
    }

    final rawOllamaCaps = metadata['ollama_capabilities'];
    if (rawOllamaCaps is List && rawOllamaCaps.isNotEmpty) {
      final declared = declaredModalityTokens(rawOllamaCaps);
      // A malformed complete-list declaration establishes neither state.
      if (declared == null) return null;
      return declared.any(declaresVisionOrImageModality);
    }

    final inputModalities = declaredImageModalitySupport(
      metadata['input_modalities'],
    );
    if (inputModalities != null) return inputModalities;

    final modalities = metadata['modalities'];
    final declaredModalities = declaredImageModalitySupport(
      modalities is Map ? modalities['input'] : modalities,
    );
    if (declaredModalities != null) return declaredModalities;

    final architecture = metadata['architecture'];
    if (architecture is Map) {
      final modality = architecture['modality']
          ?.toString()
          .trim()
          .toLowerCase();
      if (modality != null && modality.isNotEmpty) {
        final arrow = modality.indexOf('->');
        if (arrow >= 0) {
          // Only the input side declares image *input*; `text->image` is output.
          final declaredInput = declaredImageModalitySupport(
            modality.substring(0, arrow).split('+'),
          );
          if (declaredInput != null) return declaredInput;
        } else if (modality.contains('image')) {
          // A single non-arrow descriptor keeps its established meaning.
          return true;
        }
      }
    }

    if (metadata.containsKey('supports_vision') &&
        metadata['supports_vision'] is bool) {
      return metadata['supports_vision'] as bool;
    }
    if (metadata.containsKey('vision') && metadata['vision'] is bool) {
      return metadata['vision'] as bool;
    }

    return null;
  }

  /// Endpoint-metadata evidence for one input [kind], using the same grammar
  /// and order as [parseDeclaredImageSupport]. Image keeps that method's
  /// exact answer; the other kinds read the recognized modality lists.
  static InputKindSupport parseDeclaredInputKindSupport(
    Map<String, Object?> metadata,
    ProviderInputKind kind,
  ) {
    if (kind == ProviderInputKind.image) {
      return _kindSupportOf(parseDeclaredImageSupport(metadata));
    }
    if (metadata.isEmpty) return InputKindSupport.unknown;

    final capabilities = metadata['capabilities'];
    if (capabilities is! Map) {
      final declared = declaredModalityTokens(capabilities);
      // Generic features such as ['tools'] are not complete modality evidence.
      if (declared != null &&
          declared.any((token) => declaresModality(token, kind))) {
        return InputKindSupport.knownTrue;
      }
    }

    final rawOllamaCaps = metadata['ollama_capabilities'];
    if (rawOllamaCaps is List && rawOllamaCaps.isNotEmpty) {
      final declared = declaredModalityTokens(rawOllamaCaps);
      // A malformed complete-list declaration establishes neither state.
      if (declared == null) return InputKindSupport.unknown;
      return declared.any((token) => declaresModality(token, kind))
          ? InputKindSupport.knownTrue
          : InputKindSupport.knownFalse;
    }

    final inputModalities = declaredInputModalities(
      metadata['input_modalities'],
    );
    if (inputModalities != null) {
      final state = inputModalities.of(kind);
      if (state != null) return _kindSupportOf(state);
    }

    final modalities = metadata['modalities'];
    final declaredModalities = declaredInputModalities(
      modalities is Map ? modalities['input'] : modalities,
    );
    if (declaredModalities != null) {
      final state = declaredModalities.of(kind);
      if (state != null) return _kindSupportOf(state);
    }

    final architecture = metadata['architecture'];
    if (architecture is Map) {
      final modality = architecture['modality']?.toString().trim().toLowerCase();
      if (modality != null && modality.isNotEmpty) {
        final arrow = modality.indexOf('->');
        if (arrow >= 0) {
          // Only the input side declares input; `text->image` is output.
          final declaredInput = declaredInputModalities(
            modality.substring(0, arrow).split('+'),
          );
          final state = declaredInput?.of(kind);
          if (state != null) return _kindSupportOf(state);
        } else if (modality.contains(kind.wireName)) {
          return InputKindSupport.knownTrue;
        }
      }
    }

    return InputKindSupport.unknown;
  }

  /// Resolves the input kinds of one route and model (Plan 746e).
  ///
  /// Per kind the first tier with evidence answers: explicit override, curated
  /// declaration, endpoint metadata, then models.dev / account catalog
  /// `modalities.input`; otherwise unknown. Nothing is read from the model
  /// name, the template or the instance UUID.
  ModelInputKinds resolveInputKindsSync({
    required String providerInstanceId,
    required String modelId,
  }) {
    final override = _config?.modelAwarePolicy.capabilityOverrideFor(modelId);
    final curated = _curatedDeclarations[modelId];
    Map<String, Object?>? loadedMetadata;
    var metadataLoaded = false;
    Map<String, Object?>? metadata() {
      if (!metadataLoaded) {
        metadataLoaded = true;
        loadedMetadata = _lookupCachedModelOption(
          providerInstanceId,
          modelId,
        )?.modelMetadata;
      }
      return loadedMetadata;
    }

    InputKindSupport resolve(ProviderInputKind kind) => _resolveKind(
      kind,
      modelId: modelId,
      override: override,
      curated: curated,
      metadata: metadata,
    ).support;

    return ModelInputKinds(
      image: resolve(ProviderInputKind.image),
      pdf: resolve(ProviderInputKind.pdf),
      audio: resolve(ProviderInputKind.audio),
      video: resolve(ProviderInputKind.video),
    );
  }

  ({InputKindSupport support, String source}) _resolveKind(
    ProviderInputKind kind, {
    required String modelId,
    required ModelCapabilityOverride? override,
    required ModelInputKinds? curated,
    required Map<String, Object?>? Function() metadata,
  }) {
    final overridden = _overrideKindSupport(override, kind);
    if (overridden != null) return (support: overridden, source: 'override');

    final curatedState = curated?.of(kind);
    if (curatedState != null && curatedState != InputKindSupport.unknown) {
      return (support: curatedState, source: 'curated');
    }

    final rawMetadata = metadata();
    if (rawMetadata != null) {
      final declared = parseDeclaredInputKindSupport(rawMetadata, kind);
      if (declared != InputKindSupport.unknown) {
        return (support: declared, source: 'endpoint_metadata');
      }
    }

    // Intrinsic model knowledge resolved purely by model identity across catalog
    // namespaces. Provider instance UUID, template and endpoint never select or
    // hint intrinsic metadata.
    final catalog = _modelsDevService?.supportsInputKindSync(modelId, kind);
    if (catalog != null) {
      return (
        support: catalog
            ? InputKindSupport.knownTrue
            : InputKindSupport.knownFalse,
        source: 'catalog',
      );
    }
    return (support: InputKindSupport.unknown, source: 'unknown');
  }

  static InputKindSupport? _overrideKindSupport(
    ModelCapabilityOverride? override,
    ProviderInputKind kind,
  ) {
    if (override == null) return null;
    final declared = switch (kind) {
      ProviderInputKind.image => override.supportsImageInput,
      ProviderInputKind.pdf => override.supportsPdfInput,
      ProviderInputKind.audio => override.supportsAudioInput,
      ProviderInputKind.video => override.supportsVideoInput,
    };
    if (declared == null) return null;
    return declared ? InputKindSupport.knownTrue : InputKindSupport.knownFalse;
  }

  static InputKindSupport _kindSupportOf(bool? value) => switch (value) {
    true => InputKindSupport.knownTrue,
    false => InputKindSupport.knownFalse,
    null => InputKindSupport.unknown,
  };

  static RouteImageSupport _routeImageSupportOf(InputKindSupport support) =>
      switch (support) {
        InputKindSupport.knownTrue => RouteImageSupport.supported,
        InputKindSupport.knownFalse => RouteImageSupport.unsupported,
        InputKindSupport.unknown => RouteImageSupport.unknown,
      };

  /// Authoritatively and synchronously resolves capabilities from memory cache and overrides.
  RouteCapabilityProfile resolveSync({
    required String providerInstanceId,
    required String modelId,
    String? thinkingMode,
    String? baseUrl,
  }) {
    final override = _config?.modelAwarePolicy.capabilityOverrideFor(modelId);
    final image = _resolveKind(
      ProviderInputKind.image,
      modelId: modelId,
      override: override,
      curated: _curatedDeclarations[modelId],
      metadata: () =>
          _lookupCachedModelOption(providerInstanceId, modelId)?.modelMetadata,
    );
    final imageSupport = _routeImageSupportOf(image.support);
    final evidenceSource = image.source;

    // Thinking capability resolution
    ThinkingControlDescriptor? thinkingDescriptor;
    NativeThinkingDirective? thinkingDirective;
    String? resolvedThinkingSelectionId;

    if (_thinkingResolver != null) {
      final trimmedMode = thinkingMode?.trim();
      if (trimmedMode != null && trimmedMode.isNotEmpty) {
        // Explicit selection requested: do NOT catch ThinkingSelectionException!
        // Invalid explicit choice must halt turn admission actionably.
        final resolution = _thinkingResolver.resolve(
          providerInstanceId: providerInstanceId,
          modelId: modelId,
          selectionId: trimmedMode,
        );
        thinkingDescriptor = resolution.descriptor;
        thinkingDirective = resolution.directive;
        resolvedThinkingSelectionId = resolution.selectionId;
      } else {
        try {
          final resolution = _thinkingResolver.resolve(
            providerInstanceId: providerInstanceId,
            modelId: modelId,
            selectionId: null,
          );
          thinkingDescriptor = resolution.descriptor;
          thinkingDirective = resolution.directive;
          resolvedThinkingSelectionId = resolution.selectionId;
        } catch (_) {
          // Provider default / unconfigured falls back gracefully
        }
      }
    }

    return RouteCapabilityProfile(
      providerInstanceId: providerInstanceId,
      modelId: modelId,
      imageSupport: imageSupport,
      thinkingDescriptor: thinkingDescriptor,
      thinkingDirective: thinkingDirective,
      thinkingSelectionId: resolvedThinkingSelectionId,
      evidenceSource: evidenceSource,
      rawOverride: override,
    );
  }

  /// Authoritatively resolves capabilities for a route at turn admission.
  /// Uses synchronous prepared/cached state without hot-path network I/O.
  Future<RouteCapabilityProfile> resolve({
    required String providerInstanceId,
    required String modelId,
    String? thinkingMode,
    String? baseUrl,
  }) async {
    return resolveSync(
      providerInstanceId: providerInstanceId,
      modelId: modelId,
      thinkingMode: thinkingMode,
      baseUrl: baseUrl,
    );
  }

  ModelOption? _lookupCachedModelOption(String instanceId, String modelId) {
    if (_instances == null) return null;
    final instance = _instances.findById(instanceId);
    if (instance == null) return null;

    final cached = _instances.readModelCache(instanceId, 'models');
    if (cached == null) return null;

    if (cached['config_revision'] != instance.configRevision ||
        cached['credential_revision'] != instance.credentialRevision) {
      return null;
    }

    final modelsList = cached['models'] as List<dynamic>?;
    if (modelsList == null) return null;

    final target = ProviderModelId.normalize(
      templateId: instance.templateId,
      protocol: instance.protocol,
      rawModelId: modelId,
    );
    for (final raw in modelsList) {
      if (raw is Map) {
        try {
          final rawMap = Map<String, dynamic>.from(raw);
          if (!rawMap.containsKey('value') && rawMap.containsKey('id')) {
            rawMap['value'] = rawMap['id'];
          }
          final option = ModelOption.fromJson(rawMap);
          final opt = ProviderModelId.normalize(
            templateId: instance.templateId,
            protocol: instance.protocol,
            rawModelId: option.value,
          );
          if (opt.isNotEmpty && opt == target) {
            return option;
          }
        } catch (_) {
          // Gracefully skip malformed entries
          continue;
        }
      }
    }
    return null;
  }
}

/// Sanad's curated per-model input-kind declarations, keyed by exact model id
/// only. A declaration states a model's own kinds; a template, an instance or a
/// model name never selects or hints one. No model is declared today: entries
/// are added only with evidence, and the resolver reads this table as its
/// curated tier.
const Map<String, ModelInputKinds> curatedModelInputDeclarations = {};

/// One wire and destination proven to carry a PDF file part.
///
/// [wire] is the route's adapted api mode (`chat_completions`,
/// `codex_responses`, `anthropic_messages`, `ollama`); [destination] is the
/// normalized base URL the bytes would leave to. Exact match only.
class AdaptedPdfRoute {
  final String wire;
  final String destination;

  const AdaptedPdfRoute({required this.wire, required this.destination});
}

/// The wires whose adapters send a PDF file part today, with their proven
/// destinations. Empty: no route is adapted yet, so [canSendPdf] answers false
/// for every wire.
///
/// 746f turns a route on by adding the proven `(wire, destination)` pair here
/// once that wire's adapter actually sends the PDF file part in the verified
/// shape; until then every PDF keeps the existing `file://` link.
const List<AdaptedPdfRoute> adaptedPdfRoutes = [];

/// The one predicate for sending a PDF (Plan 746 D12).
///
/// All three must prove support: the model's own [ModelInputKinds] answer is
/// known-true for PDF, the route's [wire] has an adapted PDF adapter, and the
/// [destination] is proven for that wire. The supported-here badge (746e G2)
/// and the send path (746f) both call this; nothing else may decide it. Today
/// no route is adapted, so it answers false for every wire even when the model
/// declares PDF.
bool canSendPdf(ModelInputKinds model, String wire, String destination) {
  if (!model.authorizes(ProviderInputKind.pdf)) return false;
  for (final route in adaptedPdfRoutes) {
    if (route.wire == wire && route.destination == destination) return true;
  }
  return false;
}
