import 'package:flutter/material.dart';
import 'package:sanad_client/core/theme/app_color_scheme.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transcription_source.dart';
import 'package:sanad_client/features/dictation/presentation/dictation_model_text.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../settings_widgets.dart';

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
        SettingsCard(child: Column(children: rows)),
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
    final hasTrailing = visual.place != null || hasAction;
    return Padding(
      key: ModelsPageKeys.taskRow(ability),
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < _compactRowBreakpoint;
          if (compact) {
            return SizedBox(
              width: double.infinity,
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
                  if (hasTrailing) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (visual.place != null)
                          _PlaceBadge(
                            key: ModelsPageKeys.taskPlace(ability),
                            place: visual.place!,
                          ),
                        if (hasAction)
                          _ActionButton(
                            key: ModelsPageKeys.taskAction(ability),
                            label: visual.actionLabel!,
                            onPressed: visual.onAction!,
                          ),
                      ],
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
  });

  final List<ProviderPageProviderDto> providers;
  final String activeFilter;
  final List<String> availableFilters;
  final ValueChanged<String> onFilterChanged;
  final VoidCallback onAddProvider;
  final VoidCallback onModels;
  final ValueChanged<ProviderPageProviderDto> onManage;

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
      child: Text(l10n.modelsAddProvider),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth < 420) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  sectionTitle,
                  const SizedBox(height: 10),
                  addButton,
                ],
              );
            }
            return Row(
              children: [
                Expanded(child: sectionTitle),
                addButton,
              ],
            );
          },
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final filter in availableFilters)
              _FilterChip(
                key: ModelsPageKeys.filter(filter),
                label: _filterLabel(l10n, filter),
                selected: activeFilter == filter,
                onSelected: () => onFilterChanged(filter),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (visible.isEmpty)
          SettingsCard(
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
          SettingsCard(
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
  const _ProviderRow({required this.provider, required this.onAction});

  final ProviderPageProviderDto provider;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final isBuiltIn = provider.isBuiltIn;
    final name = isBuiltIn ? l10n.modelsProviderSanad : provider.name;
    final state = isBuiltIn
        ? l10n.modelsInstalledCount(provider.installedModels)
        : _providerStateLabel(l10n, provider.state, provider.place);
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
      fontWeight: FontWeight.w700,
      color: theme.colorScheme.onSurface,
    );
    final stateStyle = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontSize: 15,
    );
    final action = _ActionButton(
      key: ModelsPageKeys.providerAction(provider.id),
      label: isBuiltIn ? l10n.modelsActionModels : l10n.modelsActionManage,
      onPressed: onAction,
    );
    return Padding(
      key: ModelsPageKeys.providerRow(provider.id),
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: LayoutBuilder(
        builder: (context, constraints) {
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
          if (compact) {
            return SizedBox(
              width: double.infinity,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, style: nameStyle),
                  const SizedBox(height: 6),
                  Text(
                    state,
                    key: ModelsPageKeys.providerState(provider.id),
                    style: stateStyle,
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [...chips, if (badge != null) badge, action],
                  ),
                ],
              ),
            );
          }
          return Row(
            children: [
              SizedBox(
                width: _labelColumnWidth(constraints.maxWidth),
                child: Text(name, style: nameStyle),
              ),
              Text(
                state,
                key: ModelsPageKeys.providerState(provider.id),
                style: stateStyle,
              ),
              for (final chip in chips) ...[
                const SizedBox(width: 8),
                chip,
              ],
              const Spacer(),
              if (badge != null) ...[badge, const SizedBox(width: 12)],
              action,
            ],
          );
        },
      ),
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

String _providerStateLabel(
  AppLocalizations l10n,
  String state,
  String? place,
) {
  if (state == 'ready') {
    return place == 'local' ? l10n.modelsStateOnDevice : l10n.modelsStateConnected;
  }
  return switch (state) {
    'needs_auth' => l10n.modelsStateSignIn,
    'draft' => l10n.modelsStateNotConnected,
    _ => l10n.modelsNotReady,
  };
}

class _AbilityChip extends StatelessWidget {
  const _AbilityChip({required this.label, required this.ability});

  final String label;
  final String ability;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      key: Key('models_provider_ability_$ability'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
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
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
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
  color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.12),
);

/// The design gives the label/name column about a quarter of a wide page;
/// narrower content areas stack the row so every action stays reachable.
const double _compactRowBreakpoint = 600;

double _labelColumnWidth(double availableWidth) => availableWidth >= 1450 ? 380 : 190;
