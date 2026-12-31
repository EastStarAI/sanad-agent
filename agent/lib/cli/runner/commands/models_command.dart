import 'dart:async';
import 'dart:convert' hide json;
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/models/model_metadata.dart';
import 'package:sanad_agent/core/provider_runtime/local_provider_routes.dart';
import 'package:sanad_agent/core/provider_runtime/provider_abilities.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_model_id.dart';
import 'package:sanad_agent/core/provider_runtime/provider_zen_policy.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_control_models.dart';
import 'package:sanad_agent/engine/adapters/provider_registry.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';

import '../../models/provider_selector.dart';
import '../sanad_command.dart';

/// Command to list and inspect available AI models across configured providers.
///
/// `--provider` narrows the report to one configured instance and `--model`
/// narrows it to one cached model inside that selection; both fail closed with
/// a usage error instead of silently reporting an unrelated catalog.
class ModelsCommand extends SanadCommand {
  final ProviderInstanceRepository? repositoryOverride;

  ModelsCommand({super.customAction, this.repositoryOverride}) {
    addCommonOptions(argParser);
  }

  @override
  String get name => 'models';

  @override
  String get description => 'List and inspect available AI models';

  @override
  String get invocation => 'sanad models [options]';

  @override
  Future<int> execute() async {
    final stateHome = getSanadStateHome();
    final dbFile = File(p.join(stateHome, 'state.db'));

    AgentStateDatabase? db;
    try {
      final ProviderInstanceRepository repo;
      if (repositoryOverride != null) {
        repo = repositoryOverride!;
      } else if (dbFile.existsSync()) {
        db = AgentStateDatabase.atPath(stateHome);
        repo = ProviderInstanceRepository(db);
      } else {
        stdoutSink.writeln(
          'No local state database found. Run "sanad setup" to configure providers.',
        );
        return 0;
      }

      final configuredInstances = repo.findAll();
      if (configuredInstances.isEmpty) {
        stdoutSink.writeln('No AI providers configured.');
        stdoutSink.writeln(
          'Run "sanad setup" to add and configure an AI provider.',
        );
        return 0;
      }

      final selected = _selectInstances(configuredInstances);
      if (selected == null) return 2;

      // The same strict `config.yaml` policy owner the daemon uses, so the list
      // reports the window the runtime would actually resolve.
      final policy = ModelAwareRuntimePolicy.load(
        File('${getSanadHome()}/config.yaml'),
      );

      final catalog = <_ProviderCatalog>[
        for (final instance in selected)
          _buildCatalog(repo, instance, policy),
      ];

      final modelQuery = model?.trim() ?? '';
      final filteredCatalog = modelQuery.isEmpty
          ? catalog
          : _filterByModel(catalog, modelQuery);
      if (filteredCatalog == null) {
        final nonChat = _findNonChatMatch(catalog, modelQuery);
        if (nonChat != null) {
          stderrSink.writeln(
            'Error: --model "$modelQuery" is '
            '${nonChat.kind} for ${nonChat.instance.displayName}, '
            'not a chat model.',
          );
        } else {
          stderrSink.writeln(
            'Error: --model "$modelQuery" is not in the cached catalog for '
            '${catalog.map((entry) => entry.instance.templateId).join(', ')}.',
          );
        }
        return 2;
      }

      if (json) {
        stdoutSink.writeln(
          jsonEncode({
            'schema': 'sanad.models.v1',
            'providers': [
              for (final entry in filteredCatalog) entry.toJson(),
            ],
          }),
        );
        return 0;
      }

      if (!quiet) {
        stdoutSink.writeln('Configured Providers & Available Models:');
      }
      // A single-model inspection is the one place the authority provenance is
      // worth printing: the caller asked about exactly one route.
      final detail = modelQuery.isNotEmpty;
      for (final entry in filteredCatalog) {
        _writeHumanBlock(entry, detail: detail);
      }
      return 0;
    } catch (e) {
      stderrSink.writeln('Failed to read model catalog: $e');
      return 1;
    } finally {
      db?.dispose();
    }
  }

  /// Applies `--provider`, or returns every configured instance when unset.
  ///
  /// Returns `null` after reporting a usage error so the caller can exit `2`.
  List<ProviderInstance>? _selectInstances(
    List<ProviderInstance> configuredInstances,
  ) {
    final selector = provider?.trim() ?? '';
    if (selector.isEmpty) return configuredInstances;

    final resolution = ProviderSelector.resolve(configuredInstances, selector);
    switch (resolution) {
      case ProviderSelectorMatch(:final instance):
        return [instance];
      case ProviderSelectorAmbiguous(:final candidates):
        stderrSink.writeln(
          'Error: --provider "$selector" matches ${candidates.length} '
          'providers: ${candidates.map((instance) => instance.displayName).join(', ')}. '
          'Pass one of: ${candidates.map((instance) => instance.id).join(', ')}.',
        );
        return null;
      case ProviderSelectorUnknown(:final acceptedSelectors):
        stderrSink.writeln(
          'Error: --provider "$selector" does not match any configured '
          'provider.',
        );
        stderrSink.writeln(
          'Accepted selectors: ${acceptedSelectors.join(', ')}.',
        );
        return null;
    }
  }

  /// Keeps only providers whose cached catalog offers [modelQuery] for chat.
  ///
  /// Both ids are compared after instance-local normalization. Returns `null`
  /// when no provider offers that model.
  List<_ProviderCatalog>? _filterByModel(
    List<_ProviderCatalog> catalog,
    String modelQuery,
  ) {
    final matches = <_ProviderCatalog>[];
    for (final entry in catalog) {
      final needle = _normalizeId(entry.instance, modelQuery).toLowerCase();
      final models = entry.models
          .where(
            (model) =>
                _normalizeId(entry.instance, model.value).toLowerCase() ==
                needle,
          )
          .toList(growable: false);
      if (models.isNotEmpty) {
        matches.add(
          _ProviderCatalog(
            instance: entry.instance,
            models: models,
            source: entry.source,
            fetchedAt: entry.fetchedAt,
            rawModels: entry.rawModels,
          ),
        );
      }
    }
    return matches.isEmpty ? null : matches;
  }

  /// Finds a cached entry that matches [modelQuery] after normalization but is
  /// not a chat choice, so `--model` can say what it is (Plan 746a).
  ({ProviderInstance instance, String kind})? _findNonChatMatch(
    List<_ProviderCatalog> catalog,
    String modelQuery,
  ) {
    for (final entry in catalog) {
      final needle = _normalizeId(entry.instance, modelQuery).toLowerCase();
      for (final raw in entry.rawModels) {
        if (raw is! Map) continue;
        final rawId = (raw['value'] ?? raw['id'] ?? raw['name'] ?? '')
            .toString();
        if (rawId.trim().isEmpty) continue;
        if (_normalizeId(entry.instance, rawId).toLowerCase() != needle) {
          continue;
        }
        final kind = ProviderAbility.nonChatKindOf(raw);
        if (kind != null) {
          return (instance: entry.instance, kind: kind);
        }
      }
    }
    return null;
  }

  /// One instance-local normalized model id.
  String _normalizeId(ProviderInstance instance, String rawModelId) =>
      ProviderModelId.normalize(
        templateId: instance.templateId,
        protocol: instance.protocol,
        rawModelId: rawModelId,
      );

  _ProviderCatalog _buildCatalog(
    ProviderInstanceRepository repo,
    ProviderInstance instance,
    ModelAwareRuntimePolicy policy,
  ) {
    final cache =
        repo.readModelCache(instance.id, 'models') ??
        repo.readModelCache(instance.id, 'all') ??
        repo.readModelCache(instance.id, 'default');

    final rawModels = cache?['models'];
    if (rawModels is List) {
      // Zen asks its one decision; cold here means chat-completions rows and
      // presets only. All others keep the shared main rule.
      final profile = ProviderRegistry.findByNameOrAlias(instance.templateId);
      bool offered(Object? raw) {
        if (!ProviderZenPolicy.isZenProfile(profile)) {
          return ProviderAbility.mayOfferForChat(raw);
        }
        final map = raw is Map ? Map<String, dynamic>.from(raw) : null;
        final id = map != null
            ? (map['value'] ?? map['id'] ?? map['name'] ?? '').toString()
            : raw?.toString();
        return ProviderZenPolicy.decide(
          template: profile,
          modelId: id,
          cachedEntry: map,
          lookup: null,
        ).allowed;
      }
      return _ProviderCatalog(
        instance: instance,
        models: [
          // Plan 746a: the one shared chat-choice rule decides what is offered;
          // a saved route is never erased or refused.
          for (final raw in rawModels)
            if (offered(raw)) _ModelEntry.fromRaw(raw, instance, policy),
        ],
        source: cache?['source']?.toString(),
        fetchedAt: cache?['fetched_at']?.toString(),
        rawModels: rawModels,
      );
    }

    final defaultModel = instance.defaultModel;
    return _ProviderCatalog(
      instance: instance,
      models: [
        if (defaultModel != null && defaultModel.isNotEmpty)
          _ModelEntry.fromRaw(
            {'value': defaultModel},
            instance,
            policy,
          ),
      ],
      source: cache?['source']?.toString(),
      fetchedAt: cache?['fetched_at']?.toString(),
    );
  }

  void _writeHumanBlock(_ProviderCatalog entry, {bool detail = false}) {
    final instance = entry.instance;
    final defaultBadge = instance.isDefault ? ' [DEFAULT]' : '';
    stdoutSink.writeln(
      '\n• Provider: ${instance.displayName} (${instance.templateId})$defaultBadge',
    );
    final defaultModel = instance.defaultModel;
    if (defaultModel != null && defaultModel.isNotEmpty) {
      stdoutSink.writeln('  Default Model: $defaultModel');
    }
    if (entry.models.isEmpty) {
      stdoutSink.writeln(
        entry.rawModels.isEmpty
            ? '  Available Models: none cached'
            : '  Available Models: no chat choices',
      );
      return;
    }
    stdoutSink.writeln('  Available Models (${entry.models.length}):');
    for (final model in entry.models) {
      final reasoning = model.supportsReasoning ? ' [reasoning]' : '';
      final active = model.isDefault ? ' (active default)' : '';
      final contextWindow = ' · ctx ${model.contextWindow.tokens}';
      if (model.label.isNotEmpty && model.label != model.value) {
        stdoutSink.writeln(
          '    - ${model.value} (${model.label})$reasoning$active$contextWindow',
        );
      } else {
        stdoutSink.writeln(
          '    - ${model.value}$reasoning$active$contextWindow',
        );
      }
      final thinking = _thinkingSummary(model.thinkingControl);
      if (thinking != null) {
        stdoutSink.writeln('      $thinking');
      }
      if (detail) {
        for (final line in _thinkingAuthorityLines(model.thinkingControl)) {
          stdoutSink.writeln('      $line');
        }
        stdoutSink.writeln('      ${model.contextWindowProvenance}');
      }
    }
  }

  /// One-line summary of the thinking levels this exact route admits.
  ///
  /// Returns `null` when the cached entry carries no descriptor at all, so a
  /// catalog without capability data reads exactly as it did before. A route
  /// that resolved to `unknown` or `unsupported` says so and never lists
  /// levels it does not have.
  String? _thinkingSummary(ThinkingControlDescriptor? control) {
    if (control == null) return null;
    switch (control.status) {
      case ThinkingCapabilityStatus.supported:
        if (control.options.isEmpty) {
          return 'thinking: supported (no declared options)';
        }
        final levels = control.options.map((option) {
          final badges = [
            if (option.isOff) 'off',
            // The effective default is whatever the descriptor names, so a
            // lower layer that filled the default is marked exactly like a
            // native one; the authority is disclosed separately.
            if (option.isProviderDefault ||
                option.id == control.defaultOptionId)
              'default',
          ];
          final id = option.id;
          return badges.isEmpty ? id : '$id [${badges.join(', ')}]';
        }).join(', ');
        final kind = control.kind == null ? '' : ' (${control.kind!.wireValue})';
        return 'thinking: supported$kind — $levels';
      case ThinkingCapabilityStatus.unsupported:
        return 'thinking: unsupported';
      case ThinkingCapabilityStatus.unknown:
        return 'thinking: unknown — no declared levels for this route';
    }
  }

  /// Authority provenance lines, only for a single-model inspection.
  List<String> _thinkingAuthorityLines(ThinkingControlDescriptor? control) {
    if (control == null) {
      return ['thinking source: none recorded for this route'];
    }
    return [
      'thinking source: ${control.source}',
      if (control.defaultOptionId != null)
        'thinking default: ${control.defaultOptionId} '
            '(from ${control.defaultSource ?? control.source})',
      'capability revision: ${control.capabilityRevision}',
    ];
  }
}

/// One provider instance plus the models cached for it.
class _ProviderCatalog {
  final ProviderInstance instance;
  final List<_ModelEntry> models;
  final String? source;
  final String? fetchedAt;

  /// The raw cached entries this catalog was built from, so a filtered-out
  /// entry can still be named when `--model` asks about it.
  final List<dynamic> rawModels;

  const _ProviderCatalog({
    required this.instance,
    required this.models,
    this.source,
    this.fetchedAt,
    this.rawModels = const [],
  });

  Map<String, dynamic> toJson() => {
    'id': instance.id,
    'template_id': instance.templateId,
    'display_name': instance.displayName,
    'default_model': instance.defaultModel,
    'is_default': instance.isDefault,
    'status': instance.status,
    'catalog_source': source,
    'catalog_fetched_at': fetchedAt,
    'models': [for (final model in models) model.toJson()],
  };
}

/// A single catalog entry, normalized from the cached provider payload.
///
/// The cached row already carries the thinking capability the daemon resolved
/// for this exact route (five-layer authority, `provider_protocol.md` §2.3).
/// This entry surfaces it instead of dropping it: [thinkingControl] is the
/// stored descriptor, so the CLI reports the same record the Client snapshot
/// does and never re-derives or re-orders any authority layer.
///
/// It also carries the resolved context window and its provenance, computed
/// through the same policy owner the runtime uses, so the listing can never
/// advertise a window that differs from the one a turn is planned against.
class _ModelEntry {
  final String value;
  final String label;
  final bool supportsReasoning;
  final bool isDefault;
  final ThinkingControlDescriptor? thinkingControl;
  final ContextWindowResolution contextWindow;

  const _ModelEntry({
    required this.value,
    required this.label,
    required this.supportsReasoning,
    required this.isDefault,
    required this.contextWindow,
    this.thinkingControl,
  });

  factory _ModelEntry.fromRaw(
    Object? raw,
    ProviderInstance instance,
    ModelAwareRuntimePolicy policy,
  ) {
    if (raw is Map) {
      final value = (raw['value'] ?? raw['id'] ?? raw['name'] ?? '').toString();
      final label = (raw['label'] ?? raw['display_name'] ?? '').toString();
      return _ModelEntry(
        value: value,
        label: label == value ? '' : label,
        supportsReasoning: raw['supports_reasoning'] == true,
        isDefault:
            _normalize(instance, value) ==
            _normalize(instance, instance.defaultModel ?? ''),
        thinkingControl: _parseThinkingControl(raw['thinking_control']),
        contextWindow: _resolveContextWindow(raw, value, instance, policy),
      );
    }
    final value = raw?.toString() ?? '';
    return _ModelEntry(
      value: value,
      label: '',
      supportsReasoning: false,
      isDefault:
          _normalize(instance, value) ==
          _normalize(instance, instance.defaultModel ?? ''),
      contextWindow: _resolveContextWindow(const {}, value, instance, policy),
    );
  }

  /// One instance-local normalized model id for comparison.
  static String _normalize(ProviderInstance instance, String rawModelId) =>
      ProviderModelId.normalize(
        templateId: instance.templateId,
        protocol: instance.protocol,
        rawModelId: rawModelId,
      );

  /// The resolved window for one cached row.
  ///
  /// The catalog stores the provider's own value as internal evidence
  /// (`context_window_raw`); rows written before the global cap existed kept
  /// that value in `context_window`, which is why both keys are read here.
  static ContextWindowResolution _resolveContextWindow(
    Map<dynamic, dynamic> raw,
    String modelId,
    ProviderInstance instance,
    ModelAwareRuntimePolicy policy,
  ) {
    final candidate = raw['context_window_raw'] ?? raw['context_window'];
    final evidence = candidate is num && candidate > 0
        ? ProviderContextWindow(
            tokens: candidate.toInt(),
            source: ContextWindowSource.providerCatalog,
          )
        : null;
    return policy.resolveContextWindow(
      modelId: modelId,
      providerEvidence: evidence,
      localProvider: LocalProviderRoutes.isLocalRoute(
        templateId: instance.templateId,
        baseUrl: instance.baseUrl,
      ),
      unknownCloudFallback: ModelMetadata.unknownContextLimit,
    );
  }

  /// One diagnostic line naming the layer that answered and whether the cap
  /// lowered the value.
  String get contextWindowProvenance =>
      'context window: ${contextWindow.describe()}';

  /// Parses a cached `thinking_control` member, tolerating a malformed record.
  ///
  /// A catalog read is an inspection path, so one unparsable descriptor must
  /// not fail the whole listing; the entry then reports no control rather than
  /// an invented one.
  static ThinkingControlDescriptor? _parseThinkingControl(Object? raw) {
    if (raw is! Map) return null;
    try {
      return ThinkingControlDescriptor.fromMap(
        raw.map((key, value) => MapEntry(key.toString(), value)),
      );
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> toJson() => {
    'value': value,
    'label': label,
    'supports_reasoning': supportsReasoning,
    'is_default': isDefault,
    'context_window': contextWindow.tokens,
    'context_window_source': contextWindow.source.label,
    if (contextWindow.cappedFrom != null)
      'context_window_capped_from': contextWindow.cappedFrom,
    if (thinkingControl != null) 'thinking_control': thinkingControl!.toMap(),
  };
}
