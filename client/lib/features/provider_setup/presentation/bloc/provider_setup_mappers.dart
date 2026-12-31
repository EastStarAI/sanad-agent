import 'dart:async';

import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_readiness_dto.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_state.dart';

/// Copy reported when a credential was stored but its connection could not be
/// proven. The typed cause travels beside it in
/// `ProviderSetupState.verificationFailure` and is what the user actually reads.
const String unverifiedApiKeyMessage =
    'The API key was saved, but its connection could not be verified.';

/// Flattens a transport/setup failure into a bounded setup message.
///
/// The parallel provider snapshot aggregates failures into `ParallelWaitError`;
/// surface the first underlying failure so diagnostics stay specific.
String friendlySetupError(Object error, String fallback) {
  Object candidate = error;
  if (candidate is ParallelWaitError) {
    final errors = candidate.errors as (AsyncError?, AsyncError?, AsyncError?);
    final first = errors.$1 ?? errors.$2 ?? errors.$3;
    if (first != null) candidate = first.error;
  }
  if (candidate is ArgumentError) {
    return candidate.message?.toString() ?? fallback;
  }
  return fallback;
}

/// Landing step for a fresh provider snapshot.
///
/// A picker is forced when nothing is configured yet; otherwise readiness decides
/// between the terminal ready screen (only when the host shows it) and the
/// configured list.
ProviderSetupStatus providerSetupStatusFor({
  required List<ProviderInstanceDto> instances,
  required ProviderReadinessDto readiness,
  required bool forcePicker,
  required bool showReadyState,
}) {
  if (instances.isEmpty || forcePicker) return ProviderSetupStatus.picker;
  if (readiness.runtimeReady && showReadyState) {
    return ProviderSetupStatus.ready;
  }
  return ProviderSetupStatus.instancesList;
}
