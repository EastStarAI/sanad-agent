import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/theme/app_color_scheme.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transcription_source.dart';
import 'package:sanad_client/features/dictation/presentation/dictation_model_text.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../settings_widgets.dart';
import 'models_provider_usage_widgets.dart';

/// Stable widget keys owned by the Models and Providers page and its tests.
class ModelsPageKeys {
  ModelsPageKeys._();

  static const Key loading = Key('models_page_loading');
  static const Key offline = Key('models_page_offline');
  static const Key retry = Key('models_page_retry');
  static const Key addProvider = Key('models_add_provider');
  static const Key providersCard = Key('models_providers_card');
  static const Key filterEmpty = Key('models_filter_empty');

  static Key taskRow(String ability) => Key('models_task_row_$ability');
  static Key taskValue(String ability) => Key('models_task_value_$ability');
  static Key taskAction(String ability) => Key('models_task_action_$ability');
  static Key taskPlace(String ability) => Key('models_task_place_$ability');

  static Key filter(String id) => Key('models_filter_$id');
  static Key providerRow(String id) => Key('models_provider_row_$id');
  static Key providerAction(String id) => Key('models_provider_action_$id');

  static const Key usageNote = Key('models_usage_remaining_note');

  /// The fixed middle column of a wide provider row holding the usage
  /// window lines; on a compact row the same lines sit under the marks.
  static Key providerUsage(String id) => Key('models_provider_usage_$id');
  static Key providerAttention(String id) => Key('models_provider_attention_$id');
  static Key providerUsageRetry(String id) => Key('models_provider_usage_retry_$id');
  static Key providerPlace(String id) => Key('models_provider_place_$id');
  static Key providerState(String id) => Key('models_provider_state_$id');
}

/// Provider ability chips and filter chips offered by the page.
const List<String> modelsPageFilterAbilities = [
  'chat',
  'transcription',
  'read_aloud',
  'search',
  'image_generation',
];

class ModelsTasksSection extends StatelessWidget {
  const ModelsTasksSection({
    super.key,
    required this.tasks,
    required this.onOpenChat,
    required this.onOpenTranscription,
    required this.onOpenSearch,
    this.transcriptionSource,
  });

  final List<ProviderPageTaskDto> tasks;
  final VoidCallback onOpenChat;
  final VoidCallback onOpenTranscription;
  final VoidCallback onOpenSearch;

  /// Where dictation sends audio (`dictation.source`); null on an older Agent.
  final DictationTranscriptionSource? transcriptionSource;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final seen = <String>{};
    final rows = <Widget>[];
    for (final task in tasks) {
      if (!seen.add(task.ability)) continue;
      final visual = _taskVisual(
        context,
        l10n,
        task,
        onOpenChat: onOpenChat,
        onOpenTranscription: onOpenTranscription,
        onOpenSearch: onOpenSearch,
        transcriptionSource: transcriptionSource,
      );
      if (visual == null) continue;
      if (rows.isNotEmpty) rows.add(_rowDivider(context));
      rows.add(_TaskRow(ability: task.ability, visual: visual));
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.modelsSectionTasks,
          style: Theme.of(
            context,
          ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 12),
        SettingsCard.modelsPage(child: Column(children: rows)),
      ],
    );
  }
}

class _TaskVisual {
  const _TaskVisual({
    required this.title,
    required this.value,
    this.place,
    this.actionLabel,
    this.onAction,
  });

  final String title;
  final String value;
  final String? place;
  final String? actionLabel;
  final VoidCallback? onAction;
}

String? _taskTitle(AppLocalizations l10n, String ability) {
  return switch (ability) {
    'chat' => l10n.modelsTaskChat,
    'transcription' => l10n.modelsTaskTranscription,
    'read_aloud' => l10n.modelsTaskReadAloud,
    'search' => l10n.modelsTaskSearch,
    'image_generation' => l10n.modelsTaskImageGeneration,
    'realtime' => l10n.modelsTaskRealtime,
    'decisions' => l10n.modelsTaskDecisions,
    _ => null,
  };
}

String? _knownPlace(String? place) {
  return switch (place) {
    'local' || 'inside_sanad' => place,
    _ => null,
  };
}

_TaskVisual? _taskVisual(
  BuildContext context,
  AppLocalizations l10n,
  ProviderPageTaskDto task, {
  required VoidCallback onOpenChat,
  required VoidCallback onOpenTranscription,
  required VoidCallback onOpenSearch,
  DictationTranscriptionSource? transcriptionSource,
}) {
  final title = _taskTitle(l10n, task.ability);
  if (title == null) return null;
  switch (task.ability) {
    case 'chat':
      final provider = task.providerName?.trim() ?? '';
      if (task.isChosen && provider.isNotEmpty) {
        final model = task.model?.trim() ?? '';
        return _TaskVisual(
          title: title,
          value: model.isEmpty ? provider : l10n.modelsFromProvider(model, provider),
          place: _knownPlace(task.place),
          actionLabel: task.executable ? l10n.modelsActionChange : null,
          onAction: task.executable ? onOpenChat : null,
        );
      }
      if (task.isNotChosen && task.executable) {
        return _TaskVisual(
          title: title,
          value: l10n.modelsNotChosenYet,
          actionLabel: l10n.modelsActionChoose,
          onAction: onOpenChat,
        );
      }
      return _TaskVisual(title: title, value: l10n.modelsNotReady);
    case 'transcription':
      // The source projection owns this row (card 801): a cloud source names
      // its provider, and an invalid or vanished one asks for a choice.
      final source = transcriptionSource;
      if (source != null && source.needsChoice) {
        return _TaskVisual(
          title: title,
          value: l10n.modelsTranscriptionChooseSource,
          actionLabel: l10n.modelsActionChange,
          onAction: onOpenTranscription,
        );
      }
      if (source != null && source.isCloud) {
        return _TaskVisual(
          title: title,
          value: source.providerName!,
          actionLabel: task.executable ? l10n.modelsActionChange : null,
          onAction: task.executable ? onOpenTranscription : null,
        );
      }
      if (task.isChosen && task.place == 'cloud') {
        final providerName = task.providerName?.trim() ?? '';
        if (providerName.isNotEmpty) {
          return _TaskVisual(
            title: title,
            value: providerName,
            actionLabel: task.executable ? l10n.modelsActionChange : null,
            onAction: task.executable ? onOpenTranscription : null,
          );
        }
      }
      if (task.isChosen) {
        final modelTitle = dictationModelTitle(
          l10n,
          id: task.modelId ?? '',
          name: task.modelName,
          labelCode: task.modelLabelCode,
        ).trim();
        if (modelTitle.isEmpty) {
          return _TaskVisual(title: title, value: l10n.modelsNotReady);
        }
        return _TaskVisual(
          title: title,
          value: l10n.modelsFromProvider(modelTitle, l10n.modelsProviderSanad),
          place: _knownPlace(task.place),
          actionLabel: task.executable ? l10n.modelsActionChange : null,
          onAction: task.executable ? onOpenTranscription : null,
        );
      }
      if (task.isNotChosen && task.executable) {
        return _TaskVisual(
          title: title,
          value: l10n.modelsNotChosenYet,
          actionLabel: l10n.modelsActionChoose,
          onAction: onOpenTranscription,
        );
      }
      final reason = task.reason;
      return _TaskVisual(
        title: title,
        value: reason != null && reason.isNotEmpty ? dictationReasonLabel(l10n, reason) : l10n.modelsNotReady,
      );
    case 'search':
      final providerName = switch (task.searchProvider) {
        'ddg' => l10n.deviceSearchDuckDuckGo,
        'serper' => l10n.deviceSearchSerper,
        _ => null,
      };
      if (task.isChosen && task.executable && providerName != null) {
        final value = task.searchProvider == 'serper'
            ? (task.searchHasKey
                  ? l10n.modelsSearchReadyWithKey(providerName)
                  : l10n.modelsSearchNeedsKey(providerName))
            : l10n.modelsSearchReadyNoKey(providerName);
        return _TaskVisual(
          title: title,
          value: value,
          place: _knownPlace(task.place),
          actionLabel: l10n.modelsActionChange,
          onAction: onOpenSearch,
        );
      }
      return _TaskVisual(title: title, value: l10n.modelsNotReady);
    case 'decisions':
      final provider = task.providerName?.trim() ?? '';
      if (task.isChosen && provider.isNotEmpty) {
        final model = task.model?.trim() ?? '';
        return _TaskVisual(
          title: title,
          value: model.isEmpty ? provider : l10n.modelsFromProvider(model, provider),
          place: _knownPlace(task.place),
        );
      }
      return _TaskVisual(title: title, value: l10n.modelsNotReady);
    default:
      // read_aloud, image_generation and realtime have no execution path yet.
      if (task.isChosen && task.executable) {
        final provider = task.providerName?.trim() ?? '';
        if (provider.isNotEmpty) {
          final model = task.model?.trim() ?? '';
          return _TaskVisual(
            title: title,
            value: model.isEmpty ? provider : l10n.modelsFromProvider(model, provider),
            place: _knownPlace(task.place),
          );
        }
      }
      return _TaskVisual(title: title, value: l10n.modelsComingSoon);
  }
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({required this.ability, required this.visual});

  final String ability;
  final _TaskVisual visual;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final titleStyle = theme.textTheme.titleMedium?.copyWith(
      fontWeight: FontWeight.w700,
      color: theme.colorScheme.onSurface,
    );
    final valueStyle = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontSize: 15,
    );
    final hasAction = visual.actionLabel != null && visual.onAction != null;
    return Padding(
      key: ModelsPageKeys.taskRow(ability),
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < _compactRowBreakpoint;
          if (compact) {
            // Phone: the action stands at the row end beside the name and
            // its text; a place mark goes under the text.
            return SizedBox(
              width: double.infinity,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(visual.title, style: titleStyle),
                        const SizedBox(height: 6),
                        Text(
                          visual.value,
                          key: ModelsPageKeys.taskValue(ability),
                          style: valueStyle,
                        ),
                        if (visual.place != null) ...[
                          const SizedBox(height: 10),
                          _PlaceBadge(
                            key: ModelsPageKeys.taskPlace(ability),
                            place: visual.place!,
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (hasAction) ...[
                    const SizedBox(width: 12),
                    _ActionButton(
                      key: ModelsPageKeys.taskAction(ability),
                      label: visual.actionLabel!,
                      onPressed: visual.onAction!,
                    ),
                  ],
                ],
              ),
            );
          }
          return Row(
            children: [
              SizedBox(
                width: _labelColumnWidth(constraints.maxWidth),
                child: Text(visual.title, style: titleStyle),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(start: 16, end: 16),
                  child: Text(
                    visual.value,
                    key: ModelsPageKeys.taskValue(ability),
                    style: valueStyle,
                  ),
                ),
              ),
              if (visual.place != null) ...[
                _PlaceBadge(
                  key: ModelsPageKeys.taskPlace(ability),
                  place: visual.place!,
                ),
                const SizedBox(width: 12),
              ],
              if (hasAction)
                _ActionButton(
                  key: ModelsPageKeys.taskAction(ability),
                  label: visual.actionLabel!,
                  onPressed: visual.onAction!,
                ),
            ],
          );
        },
      ),
    );
  }
}

class ModelsProvidersSection extends StatelessWidget {
  const ModelsProvidersSection({
    super.key,
    required this.providers,
    required this.activeFilter,
    required this.availableFilters,
    required this.onFilterChanged,
    required this.onAddProvider,
    required this.onModels,
    required this.onManage,
    this.device,
    this.usageCubit,
  });

  final List<ProviderPageProviderDto> providers;
  final String activeFilter;
  final List<String> availableFilters;
  final ValueChanged<String> onFilterChanged;
  final VoidCallback onAddProvider;
  final VoidCallback onModels;
  final ValueChanged<ProviderPageProviderDto> onManage;

  /// Inspection device and usage owner for the per-row usage lines. When
  /// either is absent the rows render exactly as before, with no usage.
  final DeviceConfig? device;
  final ProviderUsageCubit? usageCubit;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final ordered = [
      ...providers.where((p) => p.isBuiltIn),
      ...providers.where((p) => p.isInstance),
    ];
    final visible = activeFilter == 'all'
        ? ordered
        : ordered
              .where(
                (provider) => provider.abilities.any(
                  (ability) => ability.ability == activeFilter && ability.enabled,
                ),
              )
              .toList(growable: false);
    final rows = <Widget>[];
    for (final provider in visible) {
      if (rows.isNotEmpty) rows.add(_rowDivider(context));
      rows.add(
        _ProviderRow(
          provider: provider,
          device: device,
          usageCubit: usageCubit,
          onAction: provider.isBuiltIn ? onModels : () => onManage(provider),
        ),
      );
    }
    final sectionTitle = Text(
      l10n.modelsSectionProviders,
      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
    );
    final addButton = FilledButton(
      key: ModelsPageKeys.addProvider,
      onPressed: onAddProvider,
      style: FilledButton.styleFrom(
        foregroundColor: Colors.white,
        backgroundColor: theme.colorScheme.solidActionColor,
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.add, size: 18, color: Colors.white),
          const SizedBox(width: 6),
          Text(l10n.modelsAddProvider),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: sectionTitle),
            addButton,
          ],
        ),
        const SizedBox(height: 12),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (var i = 0; i < availableFilters.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                _FilterChip(
                  key: ModelsPageKeys.filter(availableFilters[i]),
                  label: _filterLabel(l10n, availableFilters[i]),
                  selected: activeFilter == availableFilters[i],
                  onSelected: () => onFilterChanged(availableFilters[i]),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (usageCubit != null && device != null)
          ProviderUsageRemainingNote(
            cubit: usageCubit!,
            deviceId: device!.id,
            instanceIds: [
              for (final provider in visible)
                if (provider.isInstance) provider.id,
            ],
          ),
        if (visible.isEmpty)
          SettingsCard.modelsPage(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                l10n.modelsNotReady,
                key: ModelsPageKeys.filterEmpty,
                style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
          )
        else
          SettingsCard.modelsPage(
            key: ModelsPageKeys.providersCard,
            child: Column(children: rows),
          ),
      ],
    );
  }
}

String _filterLabel(AppLocalizations l10n, String filter) {
  return switch (filter) {
    'all' => l10n.modelsFilterAll,
    'chat' => l10n.modelsAbilityChat,
    'transcription' => l10n.modelsAbilityTranscription,
    'read_aloud' => l10n.modelsAbilitySpeech,
    'search' => l10n.modelsAbilitySearch,
    'image_generation' => l10n.modelsAbilityImages,
    _ => filter,
  };
}

class _ProviderRow extends StatelessWidget {
  const _ProviderRow({
    required this.provider,
    required this.onAction,
    this.device,
    this.usageCubit,
  });

  final ProviderPageProviderDto provider;
  final VoidCallback onAction;
  final DeviceConfig? device;
  final ProviderUsageCubit? usageCubit;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final isBuiltIn = provider.isBuiltIn;
    final name = isBuiltIn ? l10n.modelsProviderSanad : provider.name;
    // No connection-state word on a row: the line under the name carries the
    // account sign-in, else the default model, else nothing. The built-in
    // row keeps its installed-model count there.
    final account = provider.accountLabel?.trim() ?? '';
    final model = provider.defaultModel?.trim() ?? '';
    // Task 1277: a transcription-only row (no chat declared) shows no
    // model line: there is no chat default model to name.
    final secondary = isBuiltIn
        ? l10n.modelsInstalledCount(provider.installedModels)
        : account.isNotEmpty
        ? account
        : provider.declaresChat && model.isNotEmpty
        ? model
        : null;
    final place = _knownPlace(provider.place);
    final abilities = <String>[];
    for (final ability in provider.abilities) {
      if (ability.enabled &&
          modelsPageFilterAbilities.contains(ability.ability) &&
          !abilities.contains(ability.ability)) {
        abilities.add(ability.ability);
      }
    }
    final nameStyle = theme.textTheme.titleMedium?.copyWith(
      fontWeight: FontWeight.w600,
      fontSize: 15,
      color: theme.colorScheme.onSurface,
    );
    final stateStyle = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontSize: 13,
    );
    Widget buildRow(ProviderUsageEntry? entry) => Padding(
      key: ModelsPageKeys.providerRow(provider.id),
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final windows = ProviderRowUsageWindows(
            providerId: provider.id,
            entry: entry,
          );
          final attention = ProviderRowAttentionLine(
            provider: provider,
            entry: entry,
            onRetry: usageCubit == null
                ? null
                : () => usageCubit!.refresh(
                    instanceId: provider.id,
                    agent: device,
                  ),
          );
          // The action follows the same effective auth state as the
          // attention line under the marks: usage auth_required means
          // Relink even when the page projection still says ready.
          final actionLabel = isBuiltIn
              ? l10n.modelsActionModels
              : providerUsageAuthRequired(provider, entry)
              ? l10n.modelsActionRelink
              : switch (provider.state) {
                  'draft' => l10n.modelsActionComplete,
                  _ => l10n.modelsActionManage,
                };
          final action = _ActionButton(
            key: ModelsPageKeys.providerAction(provider.id),
            label: actionLabel,
            onPressed: onAction,
          );
          final compact = constraints.maxWidth < _compactRowBreakpoint;
          final chips = [
            for (final ability in abilities)
              _AbilityChip(
                label: _abilityLabel(l10n, ability),
                ability: ability,
              ),
          ];
          final badge = place == null
              ? null
              : _PlaceBadge(
                  key: ModelsPageKeys.providerPlace(provider.id),
                  place: place,
                );
          Widget nameLine({required bool withPlace}) => Row(
            children: [
              Flexible(
                fit: FlexFit.loose,
                child: Text(
                  name,
                  style: nameStyle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (provider.isDefault && provider.declaresChat) ...[
                const SizedBox(width: 8),
                _DefaultBadge(l10n: l10n),
              ],
              if (withPlace && badge != null) ...[
                const SizedBox(width: 8),
                badge,
              ],
            ],
          );
          Widget secondaryText() => Text(
            secondary!,
            key: ModelsPageKeys.providerState(provider.id),
            style: stateStyle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          );
          if (compact) {
            // Phone: name line with the action at the row end beside the
            // name; the secondary line and ability (and place) marks stack
            // under the name in the same column, so the taller button never
            // pushes the second line down. The usage lines and the attention
            // line then span the full row width under that header, as in
            // the approved phone layout, so every bar aligns across rows.
            return SizedBox(
              width: double.infinity,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            nameLine(withPlace: false),
                            if (secondary != null) ...[
                              const SizedBox(height: 4),
                              secondaryText(),
                            ],
                            if (badge != null || chips.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [if (badge != null) badge, ...chips],
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      action,
                    ],
                  ),
                  windows,
                  attention,
                ],
              ),
            );
          }
          // Wide: fixed columns every row — name and marks at the start, a
          // fixed middle column for the usage lines, the action at the end.
          // All three blocks stand in the vertical middle of the row. The
          // place badge joins the name line here, and the ability marks
          // sit beside the secondary line.
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    nameLine(withPlace: true),
                    if (secondary != null || chips.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          if (secondary != null)
                            Flexible(
                              fit: FlexFit.loose,
                              child: secondaryText(),
                            ),
                          if (secondary != null && chips.isNotEmpty) const SizedBox(width: 8),
                          if (chips.isNotEmpty)
                            Flexible(
                              child: Wrap(
                                spacing: 8,
                                runSpacing: 6,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: chips,
                              ),
                            ),
                        ],
                      ),
                    ],
                    attention,
                  ],
                ),
              ),
              SizedBox(
                width: _usageColumnWidth(constraints.maxWidth),
                child: windows,
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: _actionColumnWidth,
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: action,
                ),
              ),
            ],
          );
        },
      ),
    );

    final cubit = usageCubit;
    if (cubit == null || !provider.isInstance) return buildRow(null);
    final deviceId = device?.id ?? cubit.localDeviceId;
    return BlocSelector<ProviderUsageCubit, ProviderUsageState, ProviderUsageEntry?>(
      bloc: cubit,
      selector: (state) => state.entry(deviceId, provider.id),
      builder: (_, entry) => buildRow(entry),
    );
  }
}

String _abilityLabel(AppLocalizations l10n, String ability) {
  return switch (ability) {
    'chat' => l10n.modelsAbilityChat,
    'transcription' => l10n.modelsAbilityTranscription,
    'read_aloud' => l10n.modelsAbilitySpeech,
    'search' => l10n.modelsAbilitySearch,
    'image_generation' => l10n.modelsAbilityImages,
    _ => ability,
  };
}

/// The blue mark beside a default provider's name.
class _DefaultBadge extends StatelessWidget {
  const _DefaultBadge({required this.l10n});

  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF1E3A6E) : const Color(0xFF1E3A6E).withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        l10n.modelsProviderDefault,
        style: theme.textTheme.labelMedium?.copyWith(
          color: dark ? const Color(0xFF93C5FD) : const Color(0xFF1E3A6E),
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _AbilityChip extends StatelessWidget {
  const _AbilityChip({required this.label, required this.ability});

  final String label;
  final String ability;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    return Container(
      key: Key('models_provider_ability_$ability'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF3A3A3A) : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelMedium?.copyWith(
          color: dark ? const Color(0xFFCFCFCF) : theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _PlaceBadge extends StatelessWidget {
  const _PlaceBadge({super.key, required this.place});

  final String place;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final (Color background, Color foreground, String label) = switch (place) {
      'local' => (
        const Color(0xFF45350F),
        const Color(0xFFE5B04F),
        l10n.modelsPlaceLocal,
      ),
      'inside_sanad' => (
        const Color(0xFF103B2D),
        const Color(0xFF4FD1A5),
        l10n.modelsPlaceInsideSanad,
      ),
      _ => (
        theme.colorScheme.surfaceContainerHighest,
        theme.colorScheme.onSurfaceVariant,
        place,
      ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: dark ? background : background.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelMedium?.copyWith(
          color: dark ? foreground : foreground.withValues(alpha: 0.95),
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => onSelected(),
      showCheckmark: false,
      selectedColor: theme.colorScheme.onSurface,
      backgroundColor: Colors.transparent,
      labelStyle: theme.textTheme.labelMedium?.copyWith(
        color: selected ? theme.colorScheme.surface : theme.colorScheme.onSurfaceVariant,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
      ),
      side: BorderSide(
        color: selected ? theme.colorScheme.onSurface : theme.colorScheme.outline.withValues(alpha: 0.5),
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({
    super.key,
    required this.label,
    required this.onPressed,
  });

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 88),
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          foregroundColor: theme.colorScheme.onSurface,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          side: BorderSide(
            color: theme.colorScheme.outline.withValues(alpha: 0.5),
          ),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        child: Text(label),
      ),
    );
  }
}

Widget _rowDivider(BuildContext context) => Divider(
  height: 1,
  thickness: 1,
  color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.35),
);

/// The design gives the label/name column about a quarter of a wide page;
/// narrower content areas stack the row so every action stays reachable.
const double _compactRowBreakpoint = 600;

double _labelColumnWidth(double availableWidth) => availableWidth >= 1450 ? 380 : 190;

/// Fixed middle column of a wide provider row, reserved for the usage
/// lines; every row shares the same width at a given page width.
double _usageColumnWidth(double availableWidth) => (availableWidth * 0.36).clamp(180.0, 390.0);

/// Fixed end column of a wide provider row: the action button sits at its
/// end edge, so every row's columns align whatever the label width is.
const double _actionColumnWidth = 132;
