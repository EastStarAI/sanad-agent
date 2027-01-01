import '../../core/provider_runtime/provider_abilities.dart';
import '../../core/provider_runtime/provider_protocol_constants.dart';
import 'provider_profile.dart';

/// Catalog of official provider **templates** (Plan 29 §7.1).
///
/// Each entry is an immutable [`ProviderProfile`](provider_profile.dart) that
/// describes a provider *kind*. User-created instances reference a template by
/// id (`templateId`) and add their own UUID, display name, credential, and
/// default model. The reserved [kCustomProviderTemplateId] template lets the
/// user build an OpenAI-compatible or Anthropic-compatible instance without a
/// hardcoded gateway name.
class ProviderRegistry {
  static const List<ProviderProfile> profiles = [
    // custom — declared first on purpose (card 1209): provider setup surfaces
    // (CLI `sanad setup`, Client onboarding, Client Settings → Add Provider)
    // render this list in declaration order through `ProviderCatalogService`,
    // so Custom Provider is the first template a user sees and every other
    // template keeps its previous relative order. Do not re-sort downstream,
    // and nothing may depend on list position (no "first template" default).
    ProviderProfile(
      name: kCustomProviderTemplateId,
      displayName: 'Custom Provider',
      description:
          'Any OpenAI-compatible or Anthropic-compatible endpoint you configure manually',
      authType: 'api_key',
      authFlow: 'custom_endpoint',
      apiMode: 'chat_completions',
      aliases: ['custom-provider', 'generic'],
      supportsModelFetch: true,
      apiKeyRequirement: ApiKeyRequirement.optional,
      authMethods: [ProviderAuthMethod.apiKey],
      place: null,
    ),
    // opencode-go
    ProviderProfile(
      name: 'opencode-go',
      displayName: 'OpenCode Go',
      description: '\$10/month subscription for open coding models',
      defaultBaseUrl: 'https://opencode.ai/inference/go/openai/v1',
      legacyBaseUrls: ['https://opencode.ai/zen/go/v1'],
      envApiKeyName: 'OPENCODE_GO_API_KEY',
      envModelName: 'OPENCODE_GO_MODEL',
      envBaseUrlName: 'OPENCODE_GO_BASE_URL',
      authType: 'api_key',
      apiMode: 'chat_completions',
      thinkingPolicyId: 'openai_chat_effort',
      catalogModelWire: true,
      aliases: ['opencode_go', 'go', 'opencode-go-sub'],
      fallbackModels: [
        'kimi-k3',
        'kimi-k2.7-code',
        'kimi-k2.6',
        'kimi-k2.5',
        'glm-5.2',
        'glm-5.1',
        'glm-5',
        'mimo-v2.5-pro',
        'mimo-v2.5',
        'mimo-v2-pro',
        'mimo-v2-omni',
        'minimax-m3',
        'minimax-m2.7',
        'minimax-m2.5',
        'deepseek-v4-pro',
        'deepseek-v4-flash',
        'qwen3.7-max',
        'qwen3.7-plus',
        'qwen3.6-plus',
        'qwen3.5-plus',
      ],
      docsUrl: 'https://opencode.ai/auth',
      apiKeyRequirement: ApiKeyRequirement.required,
      authMethods: [ProviderAuthMethod.apiKey],
      // Plan 746a: its catalog also lists decision models; they are classified
      // out of the chat list with no execution path. The curated list itself
      // is pending its separate review.
      abilities: [ProviderAbility.chat, ProviderAbility.decisions],
    ),
    // opencode-zen (card 765) — OpenCode's pay-per-use service beside Go's
    // monthly plan. Instance-only: no env or legacy setup path.
    // `ProviderZenPolicy` decides each model and its wire.
    ProviderProfile(
      name: 'opencode-zen',
      displayName: 'OpenCode Zen',
      description: 'Pay per use — OpenCode Console models, charged per request',
      defaultBaseUrl: 'https://opencode.ai/inference/openai/v1',
      authType: 'api_key',
      apiMode: 'chat_completions',
      thinkingPolicyId: 'openai_chat_effort',
      aliases: ['opencode_zen', 'zen'],
      fallbackModels: ['deepseek-v4.1-flash', 'kimi-k3', 'minimax-m3'],
      docsUrl: 'https://opencode.ai/auth',
      apiKeyRequirement: ApiKeyRequirement.required,
      authMethods: [ProviderAuthMethod.apiKey],
      abilities: [ProviderAbility.chat],
      genericEnvFallback: false,
    ),
    // codex
    ProviderProfile(
      name: 'openai-codex',
      displayName: 'ChatGPT Plus Subscription',
      description: 'Access GPT models via personal ChatGPT subscription',
      defaultBaseUrl: 'https://chatgpt.com/backend-api/codex',
      envApiKeyName: 'CHATGPT_SESSION_TOKEN',
      envModelName: 'CHATGPT_MODEL',
      envBaseUrlName: 'CHATGPT_API_BASE',
      authType: 'oauth_external',
      authFlow: 'device_code',
      apiMode: 'codex_responses',
      aliases: ['codex', 'chatgpt-subscription'],
      apiKeyRequirement: ApiKeyRequirement.optional,
      authMethods: [ProviderAuthMethod.deviceCode],
      fallbackModels: [
        'gpt-6.2-sol',
        'gpt-5.4',
        'gpt-5.4-mini',
        'gpt-5.3-codex',
        'gpt-5.3-codex-spark',
        'gpt-5.2-codex',
        'gpt-5.1-codex-max',
        'gpt-5.1-codex-mini',
        'gpt-4o',
        'o1',
      ],
    ),
    // kimi
    ProviderProfile(
      name: 'kimi',
      displayName: 'Kimi Moonshot',
      description: 'Moonshot AI API (Kimi)',
      defaultBaseUrl: 'https://api.moonshot.ai/v1',
      legacyBaseUrls: ['https://api.moonshot.cn/v1'],
      envApiKeyName: 'KIMI_API_KEY',
      envModelName: 'KIMI_MODEL',
      envBaseUrlName: 'KIMI_API_BASE',
      authType: 'api_key',
      apiMode: 'chat_completions',
      thinkingPolicyId: 'kimi_thinking',
      aliases: ['moonshot'],
      fallbackModels: ['kimi-k3.2-flash', 'kimi-k3.1-pro'],
      docsUrl: 'https://platform.kimi.ai/docs/get-your-api-key.md',
      apiKeyRequirement: ApiKeyRequirement.required,
      authMethods: [ProviderAuthMethod.apiKey],
    ),
    // claude
    ProviderProfile(
      name: 'anthropic',
      displayName: 'Anthropic Claude',
      description: 'Official Anthropic API (Claude 3.5 Sonnet, Claude 3 Opus)',
      defaultBaseUrl: 'https://api.anthropic.com',
      envApiKeyName: 'ANTHROPIC_API_KEY',
      envModelName: 'ANTHROPIC_MODEL',
      envBaseUrlName: 'ANTHROPIC_API_BASE',
      authType: 'api_key',
      apiMode: 'anthropic_messages',
      aliases: ['claude', 'anthropic-chat'],
      fallbackModels: ['claude-sonnet-5-6', 'claude-haiku-5-5'],
      docsUrl: 'https://console.anthropic.com/settings/keys',
      protocol: ProviderProtocol.anthropicCompatible,
      apiKeyRequirement: ApiKeyRequirement.required,
      authMethods: [ProviderAuthMethod.apiKey],
    ),
    // nvidia
    ProviderProfile(
      name: 'nvidia',
      displayName: 'NVIDIA NIM',
      description: 'NVIDIA NIM — accelerated inference',
      defaultBaseUrl: 'https://integrate.api.nvidia.com/v1',
      envApiKeyName: 'NVIDIA_API_KEY',
      envModelName: 'NVIDIA_MODEL',
      envBaseUrlName: 'NVIDIA_API_BASE',
      authType: 'api_key',
      apiMode: 'chat_completions',
      aliases: ['nvidia-nim'],
      thinkingPolicyId: 'nim_thinking',
      docsUrl: 'https://build.nvidia.com',
      apiKeyRequirement: ApiKeyRequirement.required,
      authMethods: [ProviderAuthMethod.apiKey],
      // First preset is the GLM the hosted endpoint actually lists today
      // (integrate.api.nvidia.com/v1/models); the 5.1 NIM spelling is not
      // served there (repair round 1).
      fallbackModels: [
        'z-ai/glm-5.3-flash',
        'moonshotai/kimi-k2.6',
        'minimaxai/minimax-m3',
        'nex-agi/nex-n2-pro:free',
        'nvidia/nemotron-3-ultra-550b-a55b',
        'qwen/qwen3.7-max',
        'stepfun-ai/step-3.7-flash',
        'deepseek-ai/deepseek-v4-flash',
        'minimaxai/minimax-m2.7',
        'google/gemma-4-31b-it',
      ],
    ),
    // openai
    ProviderProfile(
      name: 'openai',
      displayName: 'OpenAI',
      description: 'Official OpenAI API (GPT-4o, o1, o3-mini)',
      defaultBaseUrl: 'https://api.openai.com/v1',
      envApiKeyName: 'OPENAI_API_KEY',
      envModelName: 'OPENAI_MODEL',
      envBaseUrlName: 'OPENAI_API_BASE',
      authType: 'api_key',
      apiMode: 'chat_completions',
      thinkingPolicyId: 'openai_chat_effort',
      aliases: ['gpt', 'openai-chat'],
      fallbackModels: ['gpt-6-luna'],
      docsUrl: 'https://platform.openai.com/api-keys',
      apiKeyRequirement: ApiKeyRequirement.required,
      authMethods: [ProviderAuthMethod.apiKey],
    ),
    // openrouter
    ProviderProfile(
      name: 'openrouter',
      displayName: 'OpenRouter',
      description: 'Unified gateway to many models',
      defaultBaseUrl: 'https://openrouter.ai/api/v1',
      envApiKeyName: 'OPENROUTER_API_KEY',
      envModelName: 'OPENROUTER_MODEL',
      envBaseUrlName: 'OPENROUTER_API_BASE',
      authType: 'api_key',
      apiMode: 'chat_completions',
      thinkingPolicyId: 'aggregator_upstream',
      // Task 1393 (card 855): the same row reads text aloud through
      // OpenRouter's speech endpoint, raw 24 kHz mono 16-bit PCM only.
      abilities: [ProviderAbility.chat, ProviderAbility.readAloud],
      readAloudWire: 'cloud',
      aliases: ['open-router'],
      defaultHeaders: {
        'HTTP-Referer': 'https://sanad.eaststarai.com',
        'X-OpenRouter-Title': 'Sanad Agent',
      },
      docsUrl: 'https://openrouter.ai/keys',
      apiKeyRequirement: ApiKeyRequirement.required,
      authMethods: [ProviderAuthMethod.apiKey],
      fallbackModels: [
        'z-ai/glm-5.2',
        'moonshotai/kimi-k2.7-code',
        'minimax/minimax-m3',
        'nex-agi/nex-n2-pro:free',
        'nvidia/nemotron-3-ultra-550b-a55b',
        'qwen/qwen3.7-max',
        'anthropic/claude-3.5-sonnet',
        'google/gemini-2.5-flash',
        'deepseek/deepseek-chat',
        'deepseek/deepseek-reasoner',
        'openai/gpt-4o',
        'openai/gpt-4o-mini',
        'openai/gpt-5.5',
        'anthropic/claude-opus-4.7',
        'anthropic/claude-sonnet-latest',
        'google/gemini-3.1-pro-preview',
        'google/gemini-pro-latest',
        'deepseek/deepseek-v4-pro',
        'moonshotai/kimi-k2.6',
        'google/gemma-4-31b-it',
        'meta-llama/llama-4-maverick',
        'mistralai/mistral-large-2512',
        'qwen/qwen3-next-80b-a3b-instruct',
        'cohere/command-r-plus-08-2024',
        'mistralai/mixtral-8x22b-instruct',
      ],
    ),
    // google gemini
    ProviderProfile(
      name: 'gemini',
      displayName: 'Google Gemini',
      description:
          'Official Google Gemini Developer API (via OpenAI compatibility layer)',
      defaultBaseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
      envApiKeyName: 'GEMINI_API_KEY',
      envModelName: 'GEMINI_MODEL',
      envBaseUrlName: 'GEMINI_API_BASE',
      authType: 'api_key',
      apiMode: 'chat_completions',
      thinkingPolicyId: 'google_thinking',
      abilities: [ProviderAbility.chat, ProviderAbility.readAloud],
      readAloudWire: 'streaming',
      aliases: ['google', 'google-gemini'],
      fallbackModels: ['gemini-4-carbon', 'gemini-helium'],
      docsUrl: 'https://aistudio.google.com/app/apikey',
      apiKeyRequirement: ApiKeyRequirement.required,
      authMethods: [ProviderAuthMethod.apiKey],
    ),
    // deepseek
    ProviderProfile(
      name: 'deepseek',
      displayName: 'DeepSeek',
      description: 'Official DeepSeek API (DeepSeek-V3, DeepSeek-R1)',
      defaultBaseUrl: 'https://api.deepseek.com',
      envApiKeyName: 'DEEPSEEK_API_KEY',
      envModelName: 'DEEPSEEK_MODEL',
      envBaseUrlName: 'DEEPSEEK_API_BASE',
      authType: 'api_key',
      apiMode: 'chat_completions',
      thinkingPolicyId: 'deepseek_thinking',
      aliases: ['deep-seek'],
      fallbackModels: ['deepseek-flash', 'deepseek-v4-pro'],
      docsUrl: 'https://platform.deepseek.com/api_keys',
      apiKeyRequirement: ApiKeyRequirement.required,
      authMethods: [ProviderAuthMethod.apiKey],
    ),
    // ollama
    ProviderProfile(
      name: 'ollama',
      displayName: 'Ollama (Local)',
      description: 'Local models run via Ollama',
      defaultBaseUrl: 'http://localhost:11434',
      envModelName: 'OLLAMA_MODEL',
      envBaseUrlName: 'OLLAMA_BASE_URL',
      authType: 'api_key',
      authFlow: 'custom_endpoint',
      apiMode: 'ollama',
      aliases: ['local', 'ollama-local', 'custom-ollama'],
      fallbackModels: ['gemma4:e2b', 'llama3:latest'],
      supportsModelFetch: true,
      apiKeyRequirement: ApiKeyRequirement.optional,
      authMethods: [ProviderAuthMethod.apiKey],
      place: ProviderPlace.local,
    ),
    // lm-studio
    ProviderProfile(
      name: 'lm-studio',
      displayName: 'LM Studio (Local)',
      description: 'Local models run via LM Studio',
      defaultBaseUrl: 'http://localhost:1234/v1',
      envModelName: 'LM_STUDIO_MODEL',
      envBaseUrlName: 'LM_STUDIO_BASE_URL',
      authType: 'api_key',
      authFlow: 'custom_endpoint',
      apiMode: 'chat_completions',
      aliases: ['lmstudio', 'lm-studio-local'],
      // No fixed model: the server's own list (`/v1/models`) is the catalog.
      fallbackModels: [],
      supportsModelFetch: true,
      apiKeyRequirement: ApiKeyRequirement.optional,
      authMethods: [ProviderAuthMethod.apiKey],
      place: ProviderPlace.local,
    ),
    // llama.cpp
    ProviderProfile(
      name: 'llama-cpp',
      displayName: 'llama.cpp (Local)',
      description: 'Local models run via llama.cpp server',
      defaultBaseUrl: 'http://localhost:9931/v1',
      envModelName: 'LLAMA_CPP_MODEL',
      envBaseUrlName: 'LLAMA_CPP_BASE_URL',
      authType: 'api_key',
      authFlow: 'custom_endpoint',
      apiMode: 'chat_completions',
      aliases: ['llamacpp', 'llama.cpp'],
      // No fixed model: the server-loaded model (`/v1/models`) is the catalog.
      fallbackModels: [],
      supportsModelFetch: true,
      apiKeyRequirement: ApiKeyRequirement.optional,
      authMethods: [ProviderAuthMethod.apiKey],
      place: ProviderPlace.local,
    ),
    // xai
    ProviderProfile(
      name: 'xai',
      displayName: 'xAI Grok',
      description: 'Official xAI Grok API',
      defaultBaseUrl: 'https://api.grok.com/v1',
      legacyBaseUrls: ['https://api.x.ai/v1'],
      envApiKeyName: 'XAI_API_KEY',
      envModelName: 'XAI_MODEL',
      envBaseUrlName: 'XAI_API_BASE',
      authType: 'api_key',
      apiMode: 'chat_completions',
      aliases: ['grok', 'x-ai', 'x.ai'],
      fallbackModels: ['grok-4.7'],
      docsUrl: 'https://console.x.ai',
      apiKeyRequirement: ApiKeyRequirement.required,
      authMethods: [ProviderAuthMethod.apiKey],
    ),
    // zai
    ProviderProfile(
      name: 'zai',
      displayName: 'Z.AI',
      description: 'Z.AI / GLM API',
      defaultBaseUrl: 'https://api.z.ai/api/paas/v4',
      envApiKeyName: 'ZAI_API_KEY',
      envModelName: 'ZAI_MODEL',
      envBaseUrlName: 'ZAI_API_BASE',
      authType: 'api_key',
      apiMode: 'chat_completions',
      thinkingPolicyId: 'zai_thinking',
      aliases: ['glm', 'z-ai', 'z.ai', 'zhipu'],
      fallbackModels: ['glm-5.4', 'glm-4.5-air', 'glm-4.7-flash'],
      docsUrl: 'https://docs.z.ai/guides/overview',
      apiKeyRequirement: ApiKeyRequirement.required,
      authMethods: [ProviderAuthMethod.apiKey],
    ),
    // zai-coding
    ProviderProfile(
      name: 'zai-coding',
      displayName: 'Z.AI Coding Plan',
      description: 'Z.AI Coding Plan API',
      defaultBaseUrl: 'https://api.z.ai/api/coding/paas/v4',
      envApiKeyName: 'ZAI_CODING_API_KEY',
      envModelName: 'ZAI_CODING_MODEL',
      envBaseUrlName: 'ZAI_CODING_API_BASE',
      authType: 'api_key',
      apiMode: 'chat_completions',
      thinkingPolicyId: 'zai_thinking',
      aliases: ['zai-coding', 'glm-coding-plan', 'zhipu-coding-plan'],
      fallbackModels: ['glm-4.7', 'glm-5.1', 'glm-4.5-air', 'glm-5-turbo'],
      docsUrl: 'https://docs.z.ai/devpack/overview',
      apiKeyRequirement: ApiKeyRequirement.required,
      authMethods: [ProviderAuthMethod.apiKey],
    ),
    // groq — plan 746h: the one cloud batch transcription slice bound in this
    // build (template id `groq`), chat on the same OpenAI-compatible base.
    // Task 1394 adds read-aloud on the same connection: the cloud binding
    // posts to the fixed speech address with Orpheus English and Arabic Saudi
    // voices. Declared last so every earlier template keeps its relative
    // order.
    ProviderProfile(
      name: 'groq',
      displayName: 'Groq',
      description: 'Groq inference (chat, batch transcription and read aloud)',
      defaultBaseUrl: 'https://api.groq.com/openai/v1',
      envApiKeyName: 'GROQ_API_KEY',
      envModelName: 'GROQ_MODEL',
      envBaseUrlName: 'GROQ_API_BASE',
      authType: 'api_key',
      apiMode: 'chat_completions',
      aliases: ['groq-cloud'],
      docsUrl: 'https://console.groq.com/docs/speech-to-text',
      apiKeyRequirement: ApiKeyRequirement.required,
      authMethods: [ProviderAuthMethod.apiKey],
      abilities: [
        ProviderAbility.chat,
        ProviderAbility.transcription,
        ProviderAbility.readAloud,
      ],
      transcriptionWire: 'batch',
      readAloudWire: 'cloud',
    ),
    // deepgram — task 1277 (card 807): transcription on the streaming wire
    // (746i binding `deepgram`). Task 1394 adds read-aloud (Aura voices,
    // linear16 24000 with no container) on the same transcription connection;
    // its key check stays `GET /v1/projects` (transcription-only path). No
    // chat protocol: this template never enters chat model lists, the chat
    // default, fallback order, model discovery, or usage. Declared last,
    // after Groq.
    ProviderProfile(
      name: 'deepgram',
      displayName: 'Deepgram',
      description: 'Deepgram speech-to-text and Aura read-aloud voices',
      defaultBaseUrl: 'https://api.deepgram.com/v1',
      envApiKeyName: 'DEEPGRAM_API_KEY',
      authType: 'api_key',
      apiMode: 'transcription_streaming',
      docsUrl: 'https://console.deepgram.com/api-keys',
      apiKeyRequirement: ApiKeyRequirement.required,
      authMethods: [ProviderAuthMethod.apiKey],
      supportsModelFetch: false,
      abilities: [ProviderAbility.transcription, ProviderAbility.readAloud],
      transcriptionWire: 'streaming',
      readAloudWire: 'cloud',
    ),
    // serper — plan 746d: web search as one connection. Search ability only,
    // bound to its own wire; no chat protocol and no model list. Declared last
    // so every earlier template keeps its relative order. No `envApiKeyName`:
    // the `.env` SERPER_API_KEY belongs to the device settings, so the generic
    // env paths must neither list it as a provider nor remove it.
    ProviderProfile(
      name: 'serper',
      displayName: 'Serper',
      description: 'Google web results through Serper',
      defaultBaseUrl: 'https://google.serper.dev',
      authType: 'api_key',
      apiMode: 'search_serper',
      docsUrl: 'https://serper.dev/dashboard',
      apiKeyRequirement: ApiKeyRequirement.required,
      authMethods: [ProviderAuthMethod.apiKey],
      supportsModelFetch: false,
      supportsMultipleInstances: false,
      abilities: [ProviderAbility.search],
      searchWire: 'serper_search',
    ),
    // elevenlabs — task 1383 (card 854): voice ONLY, task 1374's read-aloud
    // binding. No chat protocol: this template never enters chat model lists,
    // the chat default, fallback order, model discovery, or usage. The key
    // check is GET /v2/voices?page_size=1 (no credits, no user-read
    // permission) and account voices are listed with one bounded GET when
    // asked. Declared last, after Serper.
    ProviderProfile(
      name: 'elevenlabs',
      displayName: 'ElevenLabs',
      description: 'ElevenLabs text-to-speech voices (read aloud only)',
      defaultBaseUrl: 'https://api.elevenlabs.io',
      envApiKeyName: 'ELEVENLABS_API_KEY',
      authType: 'api_key',
      apiMode: 'read_aloud_cloud',
      docsUrl: 'https://elevenlabs.io/app/developers/api-keys',
      apiKeyRequirement: ApiKeyRequirement.required,
      authMethods: [ProviderAuthMethod.apiKey],
      supportsModelFetch: false,
      abilities: [ProviderAbility.readAloud],
      readAloudWire: 'cloud',
    ),
    // cartesia — task 1383 (card 854): voice ONLY, the same read-aloud
    // binding shape. No chat protocol and no model list. The key check is
    // GET /voices?limit=1 (no credits spent) and account voices are listed
    // with one bounded GET when asked. Declared last, after ElevenLabs.
    ProviderProfile(
      name: 'cartesia',
      displayName: 'Cartesia',
      description: 'Cartesia Sonic text-to-speech voices (read aloud only)',
      defaultBaseUrl: 'https://api.cartesia.ai',
      envApiKeyName: 'CARTESIA_API_KEY',
      authType: 'api_key',
      apiMode: 'read_aloud_cloud',
      docsUrl: 'https://play.cartesia.ai/keys',
      apiKeyRequirement: ApiKeyRequirement.required,
      authMethods: [ProviderAuthMethod.apiKey],
      supportsModelFetch: false,
      abilities: [ProviderAbility.readAloud],
      readAloudWire: 'cloud',
    ),
  ];

  static ProviderProfile? findByNameOrAlias(String identifier) {
    final lower = identifier.toLowerCase();
    for (var profile in profiles) {
      if (profile.name == lower || profile.aliases.contains(lower)) {
        return profile;
      }
    }
    return null;
  }
}
