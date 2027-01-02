import 'package:flutter/material.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/presentation/utils/provider_search_filter.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import 'add_provider_connect_view.dart' show addProviderTemplateName;
import 'add_provider_widgets.dart';

/// Plan 746c step 1: choose a provider from the templates the Agent declares,
/// filtered by ability and search, grouped the way the approved picture shows.
class AddProviderPickView extends StatefulWidget {
  const AddProviderPickView({
    super.key,
    required this.templates,
    required this.instances,
    required this.onSelect,
    this.initialAbility,
  });

  final List<ProviderTemplateDto> templates;
  final List<ProviderInstanceDto> instances;
  final ValueChanged<ProviderTemplateDto> onSelect;

  /// Ability filter the list opens on, if the caller named one.
  final String? initialAbility;

  @override
  State<AddProviderPickView> createState() => _AddProviderPickViewState();
}

class _AddProviderPickViewState extends State<AddProviderPickView> {
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _filterScrollController = ScrollController();
  final Map<String, GlobalKey> _filterKeys = {
    for (final filter in _filters) filter: GlobalKey(),
  };
  late String _filter;
  String _query = '';
  bool _revealScheduled = false;
  bool _initialChipRevealed = false;

  static const List<String> _filters = [
    'all',
    'chat',
    'transcription',
    'read_aloud',
    'search',
    'image_generation',
  ];

  @override
  void initState() {
    super.initState();
    final initial = widget.initialAbility;
    _filter = initial != null && _filters.contains(initial) ? initial : 'all';
  }

  @override
  void dispose() {
    _filterScrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  /// Brings the opening chip into view in the horizontal row once it is laid
  /// out, in both writing directions.
  void _scheduleInitialChipReveal() {
    if (_initialChipRevealed || _revealScheduled) return;
    _revealScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealScheduled = false;
      if (!mounted || _initialChipRevealed) return;
      final chipContext = _filterKeys[_filter]?.currentContext;
      if (chipContext == null || !_filterScrollController.hasClients) return;
      final box = chipContext.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return;
      final position = _filterScrollController.position;
      if (!position.hasViewportDimension) return;
      position.ensureVisible(
        box,
        alignment: 0.5,
        duration: Duration.zero,
        alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
      );
      _initialChipRevealed = true;
    });
  }

  bool _isCustom(ProviderTemplateDto template) => template.name == 'custom';

  bool _isLocal(ProviderTemplateDto template) =>
      template.place == 'local' ||
      (template.place == null && template.authFlow == 'custom_endpoint' && !_isCustom(template));

  List<String> _abilitiesOf(ProviderTemplateDto template) {
    if (template.abilities.isEmpty) return const ['chat'];
    return [
      for (final ability in template.abilities)
        if (ability.ability.isNotEmpty) ability.ability,
    ];
  }

  bool _matchesFilter(ProviderTemplateDto template) {
    if (_filter == 'all') return true;
    return _abilitiesOf(template).contains(_filter);
  }

  bool _matchesQuery(ProviderTemplateDto template) =>
      ProviderSearchFilter.matchesTemplate(template, _query) ||
      ProviderSearchFilter.normalize(
        addProviderTemplateName(template),
      ).contains(ProviderSearchFilter.normalize(_query));

  String _filterLabel(AppLocalizations l10n, String filter) => switch (filter) {
    'all' => l10n.modelsFilterAll,
    'chat' => l10n.modelsAbilityChat,
    'transcription' => l10n.modelsAbilityTranscription,
    'read_aloud' => l10n.modelsAbilitySpeech,
    'search' => l10n.modelsAbilitySearch,
    'image_generation' => l10n.modelsAbilityImages,
    _ => filter,
  };

  String _abilityLabel(AppLocalizations l10n, String ability) => switch (ability) {
    'chat' => l10n.modelsAbilityChat,
    'transcription' => l10n.modelsAbilityTranscription,
    'read_aloud' => l10n.modelsAbilitySpeech,
    'search' => l10n.modelsAbilitySearch,
    'image_generation' => l10n.modelsAbilityImages,
    _ => '',
  };

  String _rowTitle(AppLocalizations l10n, ProviderTemplateDto template) =>
      _isCustom(template) ? l10n.addProviderCustomRow : addProviderTemplateName(template);

  String _rowSubtitle(AppLocalizations l10n, ProviderTemplateDto template) {
    if (_isCustom(template) || _isLocal(template)) return '';
    // Task 1277: a streaming-transcription-only template (Deepgram) reads
    // as transcription while you speak, not as a bare ability list.
    final declared = template.abilities;
    if (declared.length == 1 && declared.single.ability == 'transcription' && declared.single.wire == 'streaming') {
      return l10n.addProviderStreamingTranscriptionSubtitle;
    }
    final parts = <String>[
      for (final ability in _abilitiesOf(template))
        if (_abilityLabel(l10n, ability).isNotEmpty) _abilityLabel(l10n, ability),
      if (template.authFlow == 'device_code' || template.authFlow == 'loopback') l10n.addProviderWithSubscription,
    ];
    final accounts = widget.instances.where((instance) => instance.templateId == template.name).length;
    if (accounts == 1) {
      parts.add(l10n.addProviderAlreadyAdded);
    } else if (accounts > 1) {
      parts.add(l10n.addProviderAccountsCount(accounts));
    }
    return parts.join(' · ');
  }

  Widget _buildGroup(
    BuildContext context,
    AppLocalizations l10n,
    String label,
    List<ProviderTemplateDto> templates,
  ) {
    final visible = templates.where((t) => _matchesFilter(t) && _matchesQuery(t)).toList(growable: false);
    if (visible.isEmpty) return const SizedBox.shrink();
    final rows = <Widget>[];
    for (var i = 0; i < visible.length; i++) {
      final template = visible[i];
      rows.add(
        AddProviderRow(
          key: Key('add_provider_pick_row_${template.name}'),
          title: _rowTitle(l10n, template),
          subtitle: _rowSubtitle(l10n, template),
          divider: i > 0,
          trailing: const AddProviderChevron(),
          onTap: () => widget.onSelect(template),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AddProviderGroupLabel(label),
        AddProviderCard(children: rows),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    _scheduleInitialChipReveal();
    final cloud = [
      for (final template in widget.templates)
        if (!_isCustom(template) && !_isLocal(template)) template,
    ];
    final local = [
      for (final template in widget.templates)
        if (_isLocal(template)) template,
    ];
    final custom = [
      for (final template in widget.templates)
        if (_isCustom(template)) template,
    ];
    final hasAnyVisible = [...cloud, ...local, ...custom].any(
      (t) => _matchesFilter(t) && _matchesQuery(t),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 42,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: context.addProviderFill(context.ap.field),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: context.addProviderEdge(context.ap.fieldBorder)),
          ),
          child: Row(
            children: [
              Icon(
                Icons.search,
                size: 19,
                color: context.glassMuted,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  key: const Key('add_provider_search_field'),
                  controller: _searchController,
                  onChanged: (value) => setState(() => _query = value),
                  cursorOpacityAnimates: false,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontSize: 14,
                    color: context.ap.text,
                  ),
                  decoration: InputDecoration(
                    isCollapsed: true,
                    border: InputBorder.none,
                    hintText: l10n.addProviderSearchHint,
                    hintStyle: theme.textTheme.bodyMedium?.copyWith(
                      fontSize: 14,
                      color: context.glassMuted,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        SingleChildScrollView(
          controller: _filterScrollController,
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final filter in _filters) ...[
                AddProviderChip(
                  key: _filterKeys[filter],
                  chipKey: Key('add_provider_filter_$filter'),
                  label: _filterLabel(l10n, filter),
                  selected: _filter == filter,
                  onTap: () => setState(() => _filter = filter),
                ),
                if (filter != _filters.last) const SizedBox(width: 7),
              ],
            ],
          ),
        ),
        if (!hasAnyVisible)
          Padding(
            key: const Key('add_provider_pick_empty'),
            padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 12),
            child: Text(
              l10n.providerPickerEmptyResults,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                fontSize: 13,
                height: 1.5,
                color: context.glassMuted,
              ),
            ),
          ),
        _buildGroup(context, l10n, l10n.addProviderGroupAccountKey, cloud),
        _buildGroup(context, l10n, l10n.addProviderGroupLocal, local),
        _buildGroup(context, l10n, l10n.addProviderGroupOther, custom),
        const SizedBox(height: 8),
      ],
    );
  }
}
