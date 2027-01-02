import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_cubit.dart';
import 'package:sanad_client/features/settings/data/models/provider_page_dto.dart';

import 'add_provider_flow.dart';

/// Whether a picker window may show its Add provider row for [device]: the
/// device must be connected and the app must expose a [ProviderSetupClient]
/// (injected here or registered).
bool canOpenAddProvider(DeviceConfig? device, {ProviderSetupClient? client}) {
  if (device == null || !device.isOnline) return false;
  return client != null || getIt.isRegistered<ProviderSetupClient>();
}

/// Opens the Add provider flow for the same [device] every picker window is
/// bound to, starting on the picker's [initialAbility] filter.
///
/// Windows that are already presented as a route pass [closePicker] so the
/// picker closes first and the Add provider surface opens after it; callers
/// that are a page (or open from a button in the conversation) leave it
/// false. Absent a setup client or a connected device this is a no-op.
Future<void> openAddProvider(
  BuildContext context, {
  required DeviceConfig? device,
  required String initialAbility,
  ProviderSetupClient? client,
  List<ProviderPageTaskDto> tasks = const [],
  DictationCubit? dictation,
  bool closePicker = false,
}) async {
  final setupClient =
      client ?? (getIt.isRegistered<ProviderSetupClient>() ? getIt<ProviderSetupClient>() : null);
  if (!canOpenAddProvider(device, client: setupClient)) return;
  final bound = device!;
  final supportsSelection = getIt.isRegistered<DeviceCapabilitiesStore>()
      ? getIt<DeviceCapabilitiesStore>().getForAgent(bound.id).supportsDictationSourceSelection
      : false;
  var dictationCubit = dictation;
  if (supportsSelection && dictationCubit == null) {
    try {
      dictationCubit = context.read<DictationCubit>();
    } on ProviderNotFoundException {
      dictationCubit = null;
    }
  }

  Future<void> run(BuildContext host) async {
    if (!host.mounted) return;
    final cubit = ProviderSetupCubit(
      client: setupClient!,
      agent: bound,
      addFlow: true,
    );
    try {
      await showAddProviderSheet(
        context: host,
        cubit: cubit,
        deviceName: bound.name,
        tasks: tasks,
        initialAbility: initialAbility,
        supportsDictationSourceSelection: supportsSelection,
        onUseTranscriptionSource: supportsSelection && dictationCubit != null
            ? (providerId, mode) => dictationCubit!.selectTranscriptionSource(
                device: bound,
                providerId: providerId,
                mode: mode,
              )
            : null,
      );
    } finally {
      await cubit.close();
    }
  }

  if (!closePicker) {
    await run(context);
    return;
  }

  final navigator = Navigator.of(context);
  final host = navigator.overlay?.context;
  final route = ModalRoute.of(context);
  if (host == null || route == null || !route.isCurrent) return;
  navigator.pop();
  final done = Completer<void>();
  WidgetsBinding.instance.addPostFrameCallback((_) async {
    try {
      await run(host);
    } finally {
      done.complete();
    }
  });
  await done.future;
}
