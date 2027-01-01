import 'package:flutter/material.dart';
import 'package:sanad_client/features/read_aloud/domain/read_aloud_catalogue.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';

import 'models_change_shell.dart';

/// The built-in provider and its local voice package, in the shared picker list.
class ReadAloudLocalGroup {
  const ReadAloudLocalGroup({
    required this.local,
    required this.query,
    required this.selected,
    required this.isExpanded,
    required this.voiceTitle,
    required this.modelRow,
    required this.voiceRow,
  });

  final ReadAloudLocal local;
  final String query;
  final bool selected;
  final bool Function(ReadAloudModel) isExpanded;
  final String Function(ReadAloudVoice) voiceTitle;
  final Widget Function(ReadAloudModel, List<ReadAloudVoice>, bool expanded) modelRow;
  final Widget Function(ReadAloudModel, ReadAloudVoice) voiceRow;

  Widget? build(AppLocalizations l10n) {
    final model = local.models.firstOrNull;
    if (model == null) return null;
    bool matches(String text) => text.toLowerCase().contains(query);
    final modelMatches = [
      l10n.modelsProviderSanad,
      'local',
      l10n.modelsReadAloudEgyptianVoice,
      model.name,
      model.id,
    ].any(matches);
    if (!local.installed && !modelMatches) return null;
    final voices = local.voices;
    final matching = modelMatches
        ? voices
        : voices.where((voice) => [voice.id, voice.name, voiceTitle(voice)].any(matches)).toList();
    if (!modelMatches && matching.isEmpty) return null;
    final expanded = voices.length > 1 && (isExpanded(model) || !modelMatches);
    return SliverPickerGroup(
      key: ModelsChangeKeys.readAloudProvider('local'),
      headerName: l10n.modelsProviderSanad,
      headerIcon: const _LocalProviderIcon(),
      headerSelected: local.installed && selected,
      headerCountLabel: '${local.models.length}',
      itemCount: 1 + (local.installed && expanded ? matching.length : 0),
      itemBuilder: (context, index) {
        if (!local.installed) {
          return PickerRow(
            key: ModelsChangeKeys.readAloudLocalRow,
            title: l10n.modelsReadAloudEgyptianVoice,
            subtitle: [
              if (modelsChangeByteLabel(l10n, local.downloadBytes) case final size?) size,
              l10n.modelsComingSoon,
            ].join(' · '),
          );
        }
        return index == 0 ? modelRow(model, voices, expanded) : voiceRow(model, matching[index - 1]);
      },
    );
  }
}

/// The built-in Sanad mark on its small light tile, as the provider header
/// icon of the other picker windows.
class _LocalProviderIcon extends StatelessWidget {
  const _LocalProviderIcon();

  @override
  Widget build(BuildContext context) {
    final colors = ModelsChangeColors.of(context);
    return Container(
      width: 20,
      height: 20,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: colors.text,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Image.asset('assets/sanad_mark.png', fit: BoxFit.contain),
    );
  }
}
