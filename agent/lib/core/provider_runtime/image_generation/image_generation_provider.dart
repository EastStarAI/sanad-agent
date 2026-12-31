import 'package:http/http.dart' as http;

import '../../config.dart';
import '../provider_credential_service.dart';
import '../provider_instance.dart';
import '../provider_instance_repository.dart';
import '../provider_protocol_constants.dart';
import 'codex_image_binding.dart';
import 'image_generation_binding.dart';
import 'openai_image_binding.dart';

/// Template of the signed-in ChatGPT connection that can make pictures.
const String codexImageTemplateId = 'openai-codex';

/// Template of the OpenAI API-key connection that can make pictures.
const String openAiImageTemplateId = 'openai';

/// One connection chosen to make pictures, and whether it can run now.
class ImageGenerationProviderChoice {
  const ImageGenerationProviderChoice({
    required this.instance,
    required this.model,
    required this.ready,
  });

  final ProviderInstance instance;

  /// Wire model the chosen connection's binding sends.
  final String model;

  /// True when the connection's credential and address can serve a request.
  final bool ready;

  /// True when one picture spends paid credit on the user's own API key.
  bool get isPaidApiKey => instance.templateId == openAiImageTemplateId;
}

/// Chooses the one connection that serves image generation.
///
/// A stored choice (`IMAGE_GENERATION_PROVIDER`, the chosen connection's id)
/// is authoritative: when it cannot run, nothing is sent and the selection
/// never switches to the other provider. Without a stored choice the signed-in
/// ChatGPT connection comes first, then the OpenAI API-key connection.
class ImageGenerationProviderSelection {
  ImageGenerationProviderSelection({
    required Config config,
    required ProviderInstanceRepository instances,
    required ProviderCredentialService credentials,
    http.Client Function()? clientFactory,
    Duration? timeout,
    String? userAgent,
    DateTime Function()? now,
  }) : _config = config,
       _instances = instances,
       _credentials = credentials,
       _clientFactory = clientFactory,
       _timeout = timeout,
       _userAgent = userAgent,
       _now = now;

  final Config _config;
  final ProviderInstanceRepository _instances;
  final ProviderCredentialService _credentials;
  final http.Client Function()? _clientFactory;
  final Duration? _timeout;
  final String? _userAgent;
  final DateTime Function()? _now;

  /// True when the user stored an explicit image provider connection.
  bool get hasStoredChoice => _config.imageGenerationProvider.isNotEmpty;

  /// The connection that serves image generation, or null when none can.
  ImageGenerationProviderChoice? resolve() {
    final stored = _config.imageGenerationProvider;
    if (stored.isNotEmpty) {
      final instance = _instances.findById(stored);
      return instance == null ? null : _choiceFor(instance);
    }
    for (final instance in _instances.findByTemplate(codexImageTemplateId)) {
      final choice = _choiceFor(instance);
      if (choice != null && choice.ready) return choice;
    }
    for (final instance in _instances.findByTemplate(openAiImageTemplateId)) {
      final choice = _choiceFor(instance);
      if (choice != null && choice.ready) return choice;
    }
    return null;
  }

  /// Builds the binding for the resolved connection, or null when it cannot
  /// run. The stored choice is never bypassed for the other provider.
  ImageGenerationBinding? binding() {
    final choice = resolve();
    if (choice == null || !choice.ready) return null;
    final instance = choice.instance;
    if (instance.templateId == codexImageTemplateId) {
      return CodexImageBinding(
        instanceId: instance.id,
        credentials: _credentials,
        clientFactory: _clientFactory,
        timeout: _timeout ?? codexImageTimeout,
        userAgent: _userAgent,
        now: _now,
        providerName: instance.displayName,
      );
    }
    return OpenAiImageBinding(
      instanceId: instance.id,
      credentials: _credentials,
      baseUrl: instance.effectiveBaseUrl ?? '',
      clientFactory: _clientFactory,
      timeout: _timeout ?? openAiImageTimeout,
      userAgent: _userAgent,
      providerName: instance.displayName,
    );
  }

  ImageGenerationProviderChoice? _choiceFor(ProviderInstance instance) {
    if (instance.templateId == codexImageTemplateId) {
      return ImageGenerationProviderChoice(
        instance: instance,
        model: codexImageModel,
        ready: _codexReady(instance),
      );
    }
    if (instance.templateId == openAiImageTemplateId) {
      return ImageGenerationProviderChoice(
        instance: instance,
        model: openAiImageModel,
        ready: _openAiReady(instance),
      );
    }
    return null;
  }

  bool _codexReady(ProviderInstance instance) {
    if (!ProviderAuthMethod.isAccountMethod(instance.authMethod)) return false;
    final record = _credentials.rawForResolver(instance.id);
    if (record == null || !record.isOAuth) return false;
    if (record.status == 'relogin_required') return false;
    return (record.accessToken?.trim() ?? '').isNotEmpty;
  }

  bool _openAiReady(ProviderInstance instance) {
    final record = _credentials.rawForResolver(instance.id);
    if (record == null || (record.apiKey?.trim() ?? '').isEmpty) return false;
    return isOpenAiImageAddress(instance.effectiveBaseUrl ?? '');
  }
}

/// Resolves the active image binding for the current turn, or null when the
/// trial switch is off or the chosen connection cannot make pictures.
ImageGenerationBinding? resolveImageGenerationBinding({
  required bool trialEnabled,
  required Config config,
  required ProviderInstanceRepository instances,
  required ProviderCredentialService credentials,
  http.Client Function()? clientFactory,
  Duration timeout = codexImageTimeout,
  String? userAgent,
  DateTime Function()? now,
}) {
  if (!trialEnabled) return null;
  return ImageGenerationProviderSelection(
    config: config,
    instances: instances,
    credentials: credentials,
    clientFactory: clientFactory,
    timeout: timeout,
    userAgent: userAgent,
    now: now,
  ).binding();
}
