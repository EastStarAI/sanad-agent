import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/settings/data/device_settings_client.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import 'models_change_shell.dart';

/// Opens the image generation Change sheet and reports whether the choice
/// changed. It is built from the same change-sheet widgets as the search
/// sheet and stores the chosen connection through the device settings call.
Future<bool> showImageGenerationChangeSheet(
  BuildContext context, {
  required DeviceConfig device,
  required DeviceSettingsClient client,
  required List<ProviderPageImageCandidateDto> candidates,
  VoidCallback? onAddProvider,
}) async {
  final changed = await showModelsChangeSurface<bool>(
    context,
    kind: 'image_generation',
    builder: (sheetContext, isSheet) => _ImageGenerationChangeSheet(
      device: device,
      client: client,
      isSheet: isSheet,
      candidates: candidates,
      onAddProvider: onAddProvider,
    ),
  );
  return changed ?? false;
}

class _ImageGenerationChangeSheet extends StatefulWidget {
  const _ImageGenerationChangeSheet({
    required this.device,
    required this.client,
    required this.isSheet,
    required this.candidates,
    required this.onAddProvider,
  });

  final DeviceConfig device;
  final DeviceSettingsClient client;
  final bool isSheet;

  /// Connected providers that can make pictures, with their readiness.
  final List<ProviderPageImageCandidateDto> candidates;
  final VoidCallback? onAddProvider;

  @override
  State<_ImageGenerationChangeSheet> createState() =>
      _ImageGenerationChangeSheetState();
}

class _ImageGenerationChangeSheetState
    extends State<_ImageGenerationChangeSheet> {
  bool _saving = false;
  String? _error;

  Future<void> _choose(String instanceId) async {
    if (_saving) return;
    final l10n = AppLocalizations.of(context)!;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.client.update(widget.device, {
        'image_generation_provider': instanceId,
      });
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = l10n.modelsChangeSaveFailed;
      });
    }
  }

  void _addProvider() {
    Navigator.of(context).pop(false);
    final callback = widget.onAddProvider;
    if (callback == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => callback());
  }

  String _subtitle(AppLocalizations l10n, ProviderPageImageCandidateDto candidate) {
    if (!candidate.ready) {
      return switch (candidate.reason) {
        'sign_in_expired' => l10n.modelsImageSignInExpired,
        'sign_in_required' => l10n.modelsImageSignInRequired,
        'key_missing' => l10n.modelsImageKeyMissing,
        'address_changed' => l10n.modelsImageAddressChanged,
        _ => l10n.modelsImageNotReady,
      };
    }
    return candidate.templateId == 'openai-codex'
        ? l10n.modelsChangeImageChatGpt
        : l10n.modelsChangeImageApiKey;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final candidates = widget.candidates;
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_error != null) ...[
          ModelsChangeErrorText(message: _error!),
          const SizedBox(height: 10),
        ],
        if (candidates.isNotEmpty)
          ModelsChangeBox(
            children: [
              for (final candidate in candidates)
                ModelsChangeRow(
                  key: ModelsChangeKeys.imageOption(candidate.providerInstanceId),
                  title: candidate.providerName,
                  subtitle: _subtitle(l10n, candidate),
                  selected: candidate.selected,
                  trailing: candidate.selected
                      ? const ModelsChangeCheckMark()
                      : null,
                  onTap: _saving || !candidate.ready
                      ? null
                      : () => unawaited(_choose(candidate.providerInstanceId)),
                ),
            ],
          ),
        if (widget.onAddProvider != null) ...[
          if (candidates.isNotEmpty) const SizedBox(height: 12),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: ModelsChangeActionButton(
              key: ModelsChangeKeys.imageAddProvider,
              label: l10n.modelsChangeImageAddProvider,
              onPressed: _saving ? null : _addProvider,
            ),
          ),
        ],
      ],
    );
    return ModelsChangeLayout(
      isSheet: widget.isSheet,
      title: l10n.modelsTaskImageGeneration,
      children: [const SizedBox(height: 10), body],
    );
  }
}
