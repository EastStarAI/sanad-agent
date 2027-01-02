import 'package:flutter/material.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/read_aloud/data/read_aloud_client.dart';
import 'package:sanad_client/features/read_aloud/presentation/read_aloud_cubit.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/picker/picker.dart';

import 'models_change_shell.dart';
import 'models_read_aloud_local_group.dart';
import 'models_read_aloud_voice_window.dart';

/// Short localized text for one Agent voice-refusal code; the raw code
/// and the Agent's English message never reach the page.
String readAloudCodeLabel(AppLocalizations l10n, String? code) => switch (code) {
  'missing_key' => l10n.modelsReadAloudErrorMissingKey,
  'sign_in_invalid' => l10n.modelsReadAloudErrorSignInInvalid,
  'limit' => l10n.modelsReadAloudErrorLimit,
  'sample_not_cached' => l10n.modelsReadAloudErrorSampleNotCached,
  'provider_changed' => l10n.modelsReadAloudErrorProviderChanged,
  'offline' => l10n.modelsReadAloudOffline,
  'microphone_busy' => l10n.modelsReadAloudMicrophoneBusy,
  'reading_active' => l10n.modelsReadAloudReadingActive,
  'not_installed' => l10n.readAloudNotInstalled,
  'unsupported_language' => l10n.readAloudUnsupportedLanguage,
  'terms_required' => l10n.readAloudTermsRequired,
  'download_failed' ||
  'storage_full' ||
  'checksum_mismatch' ||
  'extract_failed' ||
  'busy' ||
  'unsupported_platform' ||
  'not_hosted' => readAloudPackageLabel(l10n, code),
  _ => l10n.readAloudFailed,
};

/// The list-failure sentence: a failed or timed-out read keeps its own text.
String readAloudListErrorText(AppLocalizations l10n, String? code) => switch (code) {
  'failed' || 'timeout' => l10n.modelsReadAloudListFailed,
  _ => readAloudCodeLabel(l10n, code),
};

/// Opens the read-aloud voice window (every provider with its models and
/// voices in one place) and reports whether the stored choice changed.
Future<bool> showReadAloudChangeSheet(
  BuildContext context, {
  required DeviceConfig device,
  required ReadAloudClient client,
  required bool Function() isCurrent,
  ReadAloudCubit? cubit,
  bool fromSettings = false,
  String? currentProviderId,
  String? currentModel,
  String? currentVoice,
  VoidCallback? onAddProvider,
}) async {
  final changed = await showPickerWindow<bool>(
    context,
    builder: (sheetContext, isSheet) => KeyedSubtree(
      key: ModelsChangeKeys.sheet('read_aloud'),
      child: ReadAloudVoiceWindow(
        device: device,
        client: client,
        isCurrent: isCurrent,
        cubit: cubit,
        isSheet: isSheet,
        fromSettings: fromSettings,
        currentProviderId: currentProviderId,
        currentModel: currentModel,
        currentVoice: currentVoice,
        onAddProvider: onAddProvider,
      ),
    ),
  );
  return changed ?? false;
}
