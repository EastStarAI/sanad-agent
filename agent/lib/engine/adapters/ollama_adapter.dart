import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:sanad_agent/core/models/model_metadata.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';

import '../../core/config.dart';
import '../../core/di.dart';
import '../../core/models/message.dart';
import '../../core/models/agent_response.dart';
import '../../core/models/tool_call.dart';
import '../../capabilities/models/tool_schema.dart';
import '../../core/provider_runtime/credential_redirect_client.dart';
import '../../core/provider_runtime/provider_instance_repository.dart';
import '../../core/provider_runtime/route_capability_resolver.dart';
import '../../core/provider_thinking/ollama_thinking_probe.dart';
import '../../core/provider_thinking/ollama_thinking_wire_codec.dart';
import 'base_openai_adapter.dart';
import 'llm_adapter.dart';
import 'llm_request_options.dart';
import 'llm_http_exception.dart';
import 'provider_request_transport.dart';
import 'tagged_reasoning_parser.dart';
import 'provider_payload_decode_exception.dart';
import 'tool_call_decoder.dart';
import 'tool_result_wire_codec.dart';

class OllamaAdapter extends BaseOpenAIAdapter {
  final _logger = Logger('OllamaAdapter');
  final Map<String, int> _probedContextLimits = {};

  OllamaAdapter(
    super.config,
    super.profile, {
    super.client,
    super.requestClientFactory,
    super.modelsDevService,
    super.modelContextLimitLookup,
    super.baseUrlOverride,
    super.apiKeyOverride,
    super.defaultModelOverride,
    super.providerInstanceId,
  });

  @override
  Future<List<ModelOption>> getAvailableModels() async {
    setLastModelsException(null);
    try {
      final url = Uri.parse('${super.baseUrl}/api/tags');
      final response = await CredentialRedirectClient.wrap(client ?? http.Client()).get(url);
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final modelsList = data['models'] as List?;
        if (modelsList != null) {
          final List<ModelOption> options = [];
          for (var item in modelsList) {
            final name = item['name'] as String;
            final label = _formatOllamaModelLabel(name);
            final metadata = await _probeModelMetadata(name);
            final supportsReasoning =
                OllamaThinkingProbe.hasThinkingCapability(metadata) ?? false;

            final rawContextWindow =
                _probedContextLimits[name] ??
                ModelMetadata.getLimitForModel(name);

            options.add(
              ModelOption(
                value: name,
                label: label,
                provider: profile.name,
                contextWindow: _resolveContextWindowLimit(
                  name,
                  rawContextWindow == null
                      ? null
                      : ProviderContextWindow(
                          tokens: rawContextWindow,
                          source: ContextWindowSource.providerMetadata,
                        ),
                ),
                contextWindowRaw: rawContextWindow,
                supportsReasoning: supportsReasoning,
                modelMetadata: metadata,
              ),
            );
          }
          if (options.isNotEmpty) {
            if (profile.fallbackModels.isNotEmpty) {
              options.sort((a, b) {
                final aId = a.value;
                final bId = b.value;

                final aIndex = profile.fallbackModels.indexOf(aId);
                final bIndex = profile.fallbackModels.indexOf(bId);

                if (aIndex != -1 && bIndex != -1) {
                  return aIndex.compareTo(bIndex);
                } else if (aIndex != -1) {
                  return -1;
                } else if (bIndex != -1) {
                  return 1;
                }
                return 0;
              });
            }
            setAvailableModelsSource('live');
            setLastModelsException(null);
            return options;
          }
        } else {
          setLastModelsException(StateError('Response models is not a list'));
        }
      } else {
        setLastModelsException(
          LlmHttpException.fromResponse(
            response,
            operation: 'getAvailableModels',
          ),
        );
      }
    } catch (e) {
      _logger.warning('Failed to fetch Ollama models: $e');
      setLastModelsException(e);
    }

    final rawContextWindow = ModelMetadata.getLimitForModel(config.llmModel);
    final metadata = await _probeModelMetadata(config.llmModel);
    return [
      ModelOption(
        value: config.llmModel,
        label: _formatOllamaModelLabel(config.llmModel),
        provider: profile.name,
        contextWindow: _resolveContextWindowLimit(
          config.llmModel,
          rawContextWindow == null
              ? null
              : ProviderContextWindow(
                  tokens: rawContextWindow,
                  source: ContextWindowSource.providerMetadata,
                ),
        ),
        contextWindowRaw: rawContextWindow,
        supportsReasoning:
            OllamaThinkingProbe.hasThinkingCapability(metadata) ?? false,
        modelMetadata: metadata,
      ),
    ];
  }

  Future<Map<String, Object?>> _probeModelMetadata(String modelName) async {
    try {
      final url = Uri.parse('${super.baseUrl}/api/show');
      final response = await CredentialRedirectClient.wrap(client ?? http.Client()).post(
        url,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'name': modelName}),
      );
      if (response.statusCode != 200) {
        return const {};
      }
      final data = jsonDecode(response.body);
      if (data is! Map) {
        return const {};
      }
      final showResponse = data.map(
        (key, value) => MapEntry(key.toString(), value),
      );
      final metadata = OllamaThinkingProbe.metadataFromShowResponse(
        showResponse,
      );
      final parameters = showResponse['parameters']?.toString();
      if (parameters != null && parameters.isNotEmpty) {
        return {...metadata, 'ollama_parameters': parameters};
      }
      return metadata;
    } catch (e) {
      _logger.warning(
        'Failed to probe Ollama model metadata for $modelName: $e',
      );
      return const {};
    }
  }

  String _formatOllamaModelLabel(String name) {
    final parts = name.split(':');
    final mainName = parts[0];
    final tag = parts.length > 1 ? parts[1] : '';

    String capitalize(String s) =>
        s.isEmpty ? '' : '${s[0].toUpperCase()}${s.substring(1)}';

    final mainCapitalized = mainName.split('-').map(capitalize).join(' ');
    if (tag.isNotEmpty && tag != 'latest') {
      return '$mainCapitalized (${capitalize(tag)})';
    }
    return mainCapitalized;
  }

  @override
  Future<int> getContextLimit([String? modelOverride]) async {
    final resolvedModel = super.resolveModel(modelOverride);

    // 1. Return previously probed live limit if cached in memory
    if (_probedContextLimits.containsKey(resolvedModel)) {
      return _resolveContextWindowLimit(
        resolvedModel,
        ProviderContextWindow(
          tokens: _probedContextLimits[resolvedModel]!,
          source: ContextWindowSource.providerMetadata,
        ),
      );
    }

    // 2. Probe Ollama live via /api/show to read the exact GGUF context_length
    try {
      final url = Uri.parse('${super.baseUrl}/api/show');
      final response = await CredentialRedirectClient.wrap(client ?? http.Client()).post(
        url,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'name': resolvedModel}),
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final modelInfo = data['model_info'];
        if (modelInfo != null) {
          for (var entry in modelInfo.entries) {
            if (entry.key.contains('context_length')) {
              final parsed = int.tryParse(entry.value.toString());
              if (parsed != null && parsed > 0) {
                _probedContextLimits[resolvedModel] = parsed;
                return _resolveContextWindowLimit(
                  resolvedModel,
                  ProviderContextWindow(
                    tokens: parsed,
                    source: ContextWindowSource.providerMetadata,
                  ),
                );
              }
            }
          }
        }
      }
    } catch (e) {
      _logger.warning('Failed to probe Ollama context limit: $e');
    }

    // 3. Fallback to catalog lookup (from model cache DB)
    final catalogLimit = modelContextLimitLookup?.call(resolvedModel);
    if (catalogLimit != null && catalogLimit > 0) {
      return _resolveContextWindowLimit(
        resolvedModel,
        ProviderContextWindow(
          tokens: catalogLimit,
          source: ContextWindowSource.providerCatalog,
        ),
      );
    }

    // 4. Fallback to known static model metadata
    final metadataLimit = ModelMetadata.getLimitForModel(resolvedModel);
    if (metadataLimit != null) {
      return _resolveContextWindowLimit(
        resolvedModel,
        ProviderContextWindow(
          tokens: metadataLimit,
          source: ContextWindowSource.providerMetadata,
        ),
      );
    }

    // 5. A local engine with no evidence uses the local fallback, never a cloud
    //    catalog window.
    return _resolveContextWindowLimit(resolvedModel, null);
  }

  /// The one effective window for a local Ollama route.
  int _resolveContextWindowLimit(
    String modelId,
    ProviderContextWindow? evidence,
  ) => config
      .resolveContextWindow(
        modelId: modelId,
        providerEvidence: evidence,
        localProvider: true,
        unknownCloudFallback: ModelMetadata.unknownContextLimit,
      )
      .tokens;

  @override
  Future<Map<String, dynamic>> buildRequestBody(
    List<Message> history, {
    required String resolvedModel,
    required LLMRequestOptions options,
    List<ToolSchema>? tools,
    bool stream = false,
    // Native Ollama projects only portable fields and never replays reasoning,
    // so it has no history shape to reject (Task 116 D6).
    bool enforceProjection = true,
  }) async {
    final messages = await _prepareMessages(
      history,
      resolvedModel: resolvedModel,
      options: options,
    );
    return _buildChatBody(
      resolvedModel: resolvedModel,
      messages: messages,
      options: options,
      tools: tools,
      stream: stream,
    );
  }

  Map<String, dynamic> _buildChatBody({
    required String resolvedModel,
    required List<Map<String, dynamic>> messages,
    required LLMRequestOptions options,
    List<ToolSchema>? tools,
    required bool stream,
  }) {
    final body = <String, dynamic>{
      'model': resolvedModel,
      'messages': messages,
      'stream': stream,
    };

    if (tools != null && tools.isNotEmpty) {
      body['tools'] = tools
          .map(
            (t) => {
              'type': 'function',
              'function': {
                'name': t.name,
                'description': t.description,
                'parameters': t.parameters,
              },
            },
          )
          .toList(growable: false);
    }

    OllamaThinkingWireCodec.applyThink(body, options.thinkingDirective);
    return body;
  }

  Map<String, dynamic> _messageToWire(Message m) {
    final Map<String, dynamic> data = {
      'role': super.roleToString(m.role),
      'content': m.content ?? '',
    };

    if (m.role == MessageRole.tool && m.toolCallId != null) {
      data['tool_call_id'] = m.toolCallId;
    }
    if (m.toolCalls != null && m.toolCalls!.isNotEmpty) {
      data['tool_calls'] = m.toolCalls!
          .map(
            (tc) => {
              'type': 'function',
              'function': {'name': tc.name, 'arguments': tc.arguments},
            },
          )
          .toList(growable: false);
    }
    return data;
  }

  Future<List<Map<String, dynamic>>> _prepareMessages(
    List<Message> history, {
    required String resolvedModel,
    required LLMRequestOptions options,
  }) async {
    final hasImages = ToolResultWireCodec.hasImages(history);
    bool supportsImages = false;
    if (hasImages) {
      final instanceId = options.providerInstanceId ?? providerInstanceId;
      final overrideSnapshot =
          options.routeCapabilityProfile?.rawOverride ??
          options.routeCapabilitySnapshot;
      final profileSnapshot =
          options.routeCapabilityProfile ??
          (overrideSnapshot != null
              ? RouteCapabilityProfile(
                  providerInstanceId: instanceId ?? profile.name,
                  modelId: resolvedModel,
                  imageSupport: overrideSnapshot.supportsImageInput == true
                      ? RouteImageSupport.supported
                      : (overrideSnapshot.supportsImageInput == false
                            ? RouteImageSupport.unsupported
                            : RouteImageSupport.unknown),
                  evidenceSource: 'snapshot',
                  rawOverride: overrideSnapshot,
                )
              : RouteCapabilityResolver(
                  instances: getIt.isRegistered<ProviderInstanceRepository>()
                      ? getIt<ProviderInstanceRepository>()
                      : null,
                  config: config,
                  modelsDevService: modelsDevService,
                ).resolveSync(
                  providerInstanceId: instanceId ?? profile.name,
                  modelId: resolvedModel,
                  baseUrl: baseUrl,
                ));

      if (profileSnapshot.imageSupport == RouteImageSupport.unsupported) {
        throw LocalImageCapabilityException(
          modelId: resolvedModel,
          imageSupport: RouteImageSupport.unsupported,
        );
      } else if (profileSnapshot.imageSupport == RouteImageSupport.unknown) {
        throw LocalImageCapabilityException(
          modelId: resolvedModel,
          imageSupport: RouteImageSupport.unknown,
        );
      }
      supportsImages = true;
    }

    final verifiedAttachments =
        await ToolResultWireCodec.loadVerifiedUserAttachments(
          history,
          attachmentStore: options.attachmentStore,
          preparationContext: options.imagePreparationContext,
        );

    return ToolResultWireCodec.ollamaMessages(
      history,
      messageToWire: _messageToWire,
      supportsImageInput: supportsImages,
      verifiedAttachments: verifiedAttachments,
      attachmentStore: options.attachmentStore,
    );
  }

  @override
  Future<AgentResponse> generateResponse(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async {
    final url = Uri.parse('${super.baseUrl}/api/chat');
    final resolvedModel = super.resolveModel(modelOverride);
    final messages = await _prepareMessages(
      history,
      resolvedModel: resolvedModel,
      options: options,
    );
    var body = _buildChatBody(
      resolvedModel: resolvedModel,
      messages: messages,
      options: options,
      tools: tools,
      stream: false,
    );

    final transport = ProviderRequestTransport(
      options: options,
      adapterSharedClient: client,
      requestClientFactory:
          requestClientFactory ?? options.requestClientFactory,
    );
    late http.Response response;
    try {
      response = await transport.post(
        url,
        headers: {
          'Content-Type': 'application/json',
          ...profile.defaultHeaders,
        },
        body: jsonEncode(body),
        operation: 'generateResponse',
      );

      if (response.statusCode == 400) {
        final responseBody = response.body;
        if (responseBody.contains('does not support tools')) {
          body.remove('tools');
          response = await transport.post(
            url,
            headers: {
              'Content-Type': 'application/json',
              ...profile.defaultHeaders,
            },
            body: jsonEncode(body),
            operation: 'generateResponse',
          );
        }
      }
    } finally {
      await transport.dispose();
    }

    if (response.statusCode != 200) {
      throw LlmHttpException.fromResponse(
        response,
        operation: 'generateResponse',
      );
    }

    final data = decodeProviderPayload(response.body);
    final choice = data['message'];

    final rawContent = choice['content']?.toString() ?? '';
    final structuredReasoning = choice['thinking']?.toString().trim();
    final tagged = splitTaggedReasoning(rawContent);
    final content = tagged.content ?? '';
    final reasoning = structuredReasoning?.isNotEmpty == true
        ? structuredReasoning
        : tagged.reasoning;

    List<ToolCall>? toolCalls;
    final toolCallsData = choice['tool_calls'] as List?;
    toolCalls = toolCallsData == null
        ? null
        : [
            for (var index = 0; index < toolCallsData.length; index++)
              _decodeOllamaToolCall(toolCallsData[index], index),
          ];

    final usage = {
      'prompt_tokens': data['prompt_eval_count'],
      'completion_tokens': data['eval_count'],
    };

    return AgentResponse(
      message: Message(
        role: MessageRole.assistant,
        content: content,
        toolCalls: toolCalls,
        reasoning: reasoning,
      ),
      isToolCall: toolCalls != null && toolCalls.isNotEmpty,
      usage: usage,
      model: resolvedModel,
      provider: profile.name,
      finishReason: _normalizeOllamaFinishReason(
        data['done_reason'],
        isDone: data['done'] == true,
        hasToolCalls: toolCalls?.isNotEmpty ?? false,
      ),
    );
  }

  @override
  Stream<AgentResponse> generateStream(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async* {
    final sendCheckpoint = AdapterSendCheckpoint.begin();
    final url = Uri.parse('${super.baseUrl}/api/chat');
    final resolvedModel = super.resolveModel(modelOverride);
    final messages = await _prepareMessages(
      history,
      resolvedModel: resolvedModel,
      options: options,
    );

    final transport = ProviderRequestTransport(
      options: options,
      adapterSharedClient: client,
      requestClientFactory:
          requestClientFactory ?? options.requestClientFactory,
    );
    final request = http.Request('POST', url);
    request.headers['Content-Type'] = 'application/json';
    profile.defaultHeaders.forEach((k, v) => request.headers[k] = v);

    var body = _buildChatBody(
      resolvedModel: resolvedModel,
      messages: messages,
      options: options,
      tools: tools,
      stream: true,
    );

    request.body = jsonEncode(body);
    sendCheckpoint.finishBeforeSend();
    late http.StreamedResponse response;
    try {
      response = await transport.send(request, operation: 'generateStream');
    } catch (_) {
      await transport.dispose();
      rethrow;
    }

    try {
      if (response.statusCode == 400) {
        final errorBody = await response.stream.bytesToString();
        if (errorBody.contains('does not support tools')) {
          body.remove('tools');
          final retryRequest = http.Request('POST', url);
          retryRequest.headers['Content-Type'] = 'application/json';
          profile.defaultHeaders.forEach(
            (key, value) => retryRequest.headers[key] = value,
          );
          retryRequest.body = jsonEncode(body);
          response = await transport.send(
            retryRequest,
            operation: 'generateStream',
          );
        } else {
          throw LlmHttpException.fromStreamedResponse(
            response,
            errorBody,
            operation: 'generateStream',
          );
        }
      }

      if (response.statusCode != 200) {
        final errBody = await response.stream.bytesToString();
        throw LlmHttpException.fromStreamedResponse(
          response,
          errBody,
          operation: 'generateStream',
        );
      }

      final taggedReasoning = TaggedReasoningStreamParser();
      await for (final line in transport.decodeSseLines(
        response.stream,
        operation: 'generateStream',
      )) {
        transport.throwIfCancelled(operation: 'generateStream');
        if (line.trim().isEmpty) continue;

        final data = decodeProviderPayload(line);
        final choice = data['message'];
        if (choice == null) continue;

        final rawContent = choice['content']?.toString() ?? '';
        final structuredReasoning = choice['thinking']?.toString();
        final tagged = structuredReasoning?.isNotEmpty == true
            ? TaggedReasoningText(content: rawContent)
            : taggedReasoning.add(rawContent);
        final done = data['done'] ?? false;

        List<ToolCall>? toolCalls;
        if (choice['tool_calls'] != null) {
          final toolCallsData = choice['tool_calls'] as List;
          toolCalls = [
            for (var index = 0; index < toolCallsData.length; index++)
              _decodeOllamaToolCall(toolCallsData[index], index),
          ];
        }

        Map<String, dynamic>? usage;
        if (data['prompt_eval_count'] != null || data['eval_count'] != null) {
          usage = {
            'prompt_tokens': data['prompt_eval_count'],
            'completion_tokens': data['eval_count'],
          };
        }

        yield AgentResponse(
          message: Message(
            role: MessageRole.assistant,
            content: tagged.content,
            reasoning: structuredReasoning?.isNotEmpty == true
                ? structuredReasoning
                : tagged.reasoning,
            toolCalls: toolCalls,
          ),
          isToolCall: toolCalls != null && toolCalls.isNotEmpty,
          usage: usage,
          model: resolvedModel,
          provider: profile.name,
        );

        if (done) break;
      }

      final pending = taggedReasoning.finish();
      if (pending.content != null || pending.reasoning != null) {
        yield AgentResponse(
          message: Message(
            role: MessageRole.assistant,
            content: pending.content,
            reasoning: pending.reasoning,
          ),
          model: resolvedModel,
          provider: profile.name,
        );
      }
    } finally {
      await transport.dispose();
    }
  }
}

ToolCall _decodeOllamaToolCall(dynamic raw, int index) {
  final call = raw is Map ? raw : const <String, dynamic>{};
  final function = call['function'] is Map ? call['function'] as Map : const {};
  final name = function['name']?.toString() ?? '';
  final decoded = ToolCallDecoder.decode(
    function['arguments'],
    toolName: name,
    allowText: false,
  );
  return ToolCall(
    id: ToolCallDecoder.idOrFallback(call['id']),
    name: name,
    arguments: decoded.arguments,
    argumentParseError: decoded.parseError,
  );
}

LLMFinishReason _normalizeOllamaFinishReason(
  dynamic rawDoneReason, {
  required bool isDone,
  required bool hasToolCalls,
}) {
  if (hasToolCalls) return LLMFinishReason.toolCalls;
  switch (rawDoneReason?.toString()) {
    case 'stop':
      return LLMFinishReason.stop;
    case 'length':
      return LLMFinishReason.length;
  }
  return isDone ? LLMFinishReason.stop : LLMFinishReason.incomplete;
}
