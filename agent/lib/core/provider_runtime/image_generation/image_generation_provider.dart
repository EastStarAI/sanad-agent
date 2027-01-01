import 'package:http/http.dart' as http;

import '../../config.dart';
import '../provider_credential_service.dart';
import '../provider_instance.dart';
import '../provider_instance_repository.dart';
import '../provider_protocol_constants.dart';
import 'codex_image_binding.dart';
import 'gemini_image_binding.dart';
import 'image_generation_binding.dart';
import 'openai_image_binding.dart';
import 'opencode_zen_image_binding.dart';
import 'openrouter_image_binding.dart';
import 'xai_image_binding.dart';

/// Template of the signed-in ChatGPT connection that can make pictures.
const String codexImageTemplateId = 'openai-codex';

/// Template of the OpenAI API-key connection that can make pictures.
const String openAiImageTemplateId = 'openai';

/// Template of the Gemini API-key connection that can make pictures.
const String geminiImageTemplateId = 'gemini';

/// Template of the xAI API-key connection that can make pictures.
const String xaiImageTemplateId = 'xai';

/// Template of the OpenRouter API-key connection that can make pictures.
const String openRouterImageTemplateId = 'openrouter';

/// Template of the OpenCode Zen API-key connection that can make pictures.
const String openCodeZenImageTemplateId = 'opencode-zen';

/// One connection that can make pictures, and whether it can run now.
class ImageGenerationProviderChoice {
  const ImageGenerationProviderChoice({
    required this.instance,
    required this.model,
    required this.reason,
    this.selected = false,
  });

  final ProviderInstance instance;

  /// Wire model the chosen connection's binding sends.
  final String model;

  /// Null when the credential and address pass the binding's own preflight;
  /// otherwise the safe reason the connection cannot run now.
  final String? reason;

  /// True for the selected connection in a candidate list.
  final bool selected;

  /// True when the connection's credential and address can serve a request.
  bool get ready => reason == null;

  /// True when one picture spends paid credit on the user's own API key.
  bool get isPaidApiKey => const {
    openAiImageTemplateId,
    geminiImageTemplateId,
    xaiImageTemplateId,
    openRouterImageTemplateId,
    openCodeZenImageTemplateId,
  }.contains(instance.templateId);
}

/// Chooses the one connection that serves image generation.
///
/// A stored choice (`IMAGE_GENERATION_PROVIDER`, the chosen connection's id)
/// is authoritative: when it cannot run, nothing is sent and the selection
/// never switches to the other provider. Without a stored choice the signed-in
/// ChatGPT connection comes first, then the OpenAI API-key connection; Gemini,
/// xAI, OpenRouter, and OpenCode Zen are never picked implicitly.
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

  DateTime _nowTime() => (_now ?? DateTime.now)();

  /// The connection that serves image generation, or null when none can.
  ImageGenerationProviderChoice? resolve() {
    final stored = _config.imageGenerationProvider;
    if (stored.isNotEmpty) {
      final instance = _instances.findById(stored);
      return instance == null ? null : _choiceFor(instance);
    }
    for (final instance in _instances.findByTemplate(codexImageTemplateId)) {
      final choice = _choiceFor(instance);
      // An expiring ChatGPT default is not consent to use a paid key.
      if (choice != null &&
          (choice.ready ||
              choice.reason == ImageGenerationNotReadyReason.signInExpired)) {
        return choice;
      }
    }
    for (final instance in _instances.findByTemplate(openAiImageTemplateId)) {
      final choice = _choiceFor(instance);
      if (choice != null && choice.ready) return choice;
    }
    return null;
  }

  /// Every connected provider that can make pictures, in repository order,
  /// with its readiness and whether it is the selected connection.
  List<ImageGenerationProviderChoice> candidates() {
    final selectedId = resolve()?.instance.id;
    final result = <ImageGenerationProviderChoice>[];
    for (final instance in _instances.findAll()) {
      final choice = _choiceFor(instance);
      if (choice == null) continue;
      result.add(
        ImageGenerationProviderChoice(
          instance: choice.instance,
          model: choice.model,
          reason: choice.reason,
          selected: choice.instance.id == selectedId,
        ),
      );
    }
    return result;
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
    if (instance.templateId == geminiImageTemplateId) {
      return GeminiImageBinding(
        instanceId: instance.id,
        credentials: _credentials,
        instances: _instances,
        clientFactory: _clientFactory,
        timeout: _timeout ?? geminiImageTimeout,
        userAgent: _userAgent,
        providerName: instance.displayName,
      );
    }
    if (instance.templateId == xaiImageTemplateId) {
      return XaiImageBinding(
        instanceId: instance.id,
        credentials: _credentials,
        instances: _instances,
        clientFactory: _clientFactory,
        timeout: _timeout ?? xaiImageTimeout,
        userAgent: _userAgent,
        providerName: instance.displayName,
      );
    }
    if (instance.templateId == openRouterImageTemplateId) {
      return OpenRouterImageBinding(
        instanceId: instance.id,
        credentials: _credentials,
        instances: _instances,
        clientFactory: _clientFactory,
        timeout: _timeout ?? openRouterImageTimeout,
        userAgent: _userAgent,
        providerName: instance.displayName,
      );
    }
    if (instance.templateId == openCodeZenImageTemplateId) {
      return OpenCodeZenImageBinding(
        instanceId: instance.id,
        credentials: _credentials,
        instances: _instances,
        clientFactory: _clientFactory,
        timeout: _timeout ?? openCodeZenImageTimeout,
        userAgent: _userAgent,
        providerName: instance.displayName,
      );
    }
    return OpenAiImageBinding(
      instanceId: instance.id,
      credentials: _credentials,
      instances: _instances,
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
        reason: _codexNotReadyReason(instance),
      );
    }
    if (instance.templateId == openAiImageTemplateId) {
      return ImageGenerationProviderChoice(
        instance: instance,
        model: openAiImageModel,
        reason: _apiKeyNotReadyReason(instance, isOpenAiImageAddress),
      );
    }
    if (instance.templateId == geminiImageTemplateId) {
      return ImageGenerationProviderChoice(
        instance: instance,
        model: geminiImageModel,
        reason: _apiKeyNotReadyReason(instance, isGeminiImageAddress),
      );
    }
    if (instance.templateId == xaiImageTemplateId) {
      return ImageGenerationProviderChoice(
        instance: instance,
        model: xaiImageModel,
        reason: _apiKeyNotReadyReason(instance, isXaiImageAddress),
      );
    }
    if (instance.templateId == openRouterImageTemplateId) {
      return ImageGenerationProviderChoice(
        instance: instance,
        model: openRouterImageModel,
        reason: _apiKeyNotReadyReason(instance, isOpenRouterImageAddress),
      );
    }
    if (instance.templateId == openCodeZenImageTemplateId) {
      return ImageGenerationProviderChoice(
        instance: instance,
        model: openCodeZenImageModel,
        reason: _apiKeyNotReadyReason(instance, isOpenCodeZenImageAddress),
      );
    }
    return null;
  }

  /// The same credential preflight the Codex binding runs before sending:
  /// a missing, disconnected, relogin-required, or expired (within 60
  /// seconds of expiry) sign-in cannot make pictures.
  String? _codexNotReadyReason(ProviderInstance instance) {
    if (!ProviderAuthMethod.isAccountMethod(instance.authMethod)) {
      return ImageGenerationNotReadyReason.signInRequired;
    }
    return codexImageCredentialIssue(
      _credentials.rawForResolver(instance.id),
      _nowTime(),
    );
  }

  /// Readiness preflight shared by every API-key binding: the key must exist
  /// and the connection must keep its provider's fixed address.
  String? _apiKeyNotReadyReason(
    ProviderInstance instance,
    bool Function(String) isFixedAddress,
  ) {
    final record = _credentials.rawForResolver(instance.id);
    if (record == null || (record.apiKey?.trim() ?? '').isEmpty) {
      return ImageGenerationNotReadyReason.keyMissing;
    }
    if (!isFixedAddress(instance.effectiveBaseUrl ?? '')) {
      return ImageGenerationNotReadyReason.addressChanged;
    }
    return null;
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
