import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport.dart';
import 'package:sanad_client/features/dictation/domain/dictation_transport_resolver.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_state.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_change_shell.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_transcription_picker.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../../helpers/dictation_fakes.dart';
import '../../helpers/pump_app.dart';

/// The local catalog side of the one transcription picker window: daemon
/// codes, install truth, row fields, deletion, and the list-first cache.
class _RecordingCubit extends DictationCubit {
  _RecordingCubit()
    : super(
        resolver: _UnusedResolver(),
        capture: SilentDictationCapture(),
      );

  final preparedFor = <String>[];
  final installedModels = <String>[];
  final selectedModels = <String>[];
  final deletedModels = <String>[];
  final cancelledDownloads = <String>[];
  int refreshes = 0;

  void show(DictationModelStatus model) => emit(DictationState(model: model));

  @override
  Future<void> refreshStatus(
    DeviceConfig device, {
    Duration timeout = const Duration(seconds: 4),
    bool silent = false,
    bool Function()? stillCurrent,
  }) async {
    refreshes++;
  }

  @override
  Future<void> prepareRuntime(DeviceConfig device, {bool Function()? stillCurrent}) async {
    preparedFor.add(device.id);
  }

  @override
  Future<void> installModel(
    String modelId, {
    required DeviceConfig device,
    bool Function()? stillCurrent,
  }) async {
    installedModels.add(modelId);
  }

  @override
  Future<void> cancelInstallModel({
    required DeviceConfig device,
    bool Function()? stillCurrent,
  }) async {
    cancelledDownloads.add(device.id);
  }

  @override
  Future<void> selectModel(
    String modelId, {
    required DeviceConfig device,
    bool Function()? stillCurrent,
  }) async {
    selectedModels.add(modelId);
  }

  @override
  Future<void> deleteModel(
    String modelId, {
    required DeviceConfig device,
    bool Function()? stillCurrent,
  }) async {
    deletedModels.add(modelId);
  }
}

class _UnusedResolver implements DictationResolver {
  @override
  Future<DictationTransport> resolve({
    required DeviceConfig device,
    required String sessionId,
  }) => throw UnimplementedError('the picker never resolves a transport here');
}

void main() {
  final device = DeviceConfig(
    id: 'agent-1',
    name: 'Studio Mac',
    hardwareId: 'studio-mac',
  );

  const hostedRow = <String, dynamic>{
    'id': 'large',
    'name': 'Whisper Large v3 Turbo',
    'size_bytes': 812000000,
    'hosted': true,
    'installed': false,
  };

  Map<String, dynamic> status({
    String? selected,
    List<Map<String, dynamic>> models = const [],
    Map<String, dynamic>? install,
    bool ready = false,
  }) => {
    'event': 'stt_status',
    'supported': true,
    'ready': ready,
    'selected': selected,
    'models': models,
    if (install != null) 'install': install,
  };

  Map<String, dynamic> model({
    required String id,
    required String name,
    bool installed = false,
    bool hosted = true,
    int sizeBytes = 100 * 1024 * 1024,
    String? badge,
  }) => {
    'id': id,
    'name': name,
    'installed': installed,
    'hosted': hosted,
    'size_bytes': sizeBytes,
    if (badge != null) 'badge': badge,
  };

  late _RecordingCubit cubit;
  late FakeDictationResolver liveResolver;
  late DictationCubit liveCubit;

  setUp(() {
    cubit = _RecordingCubit();
    liveResolver = FakeDictationResolver();
    liveCubit = DictationCubit(
      resolver: liveResolver,
      capture: SilentDictationCapture(),
      sessionIdFactory: () => 's1',
    );
  });

  tearDown(() async {
    await cubit.close();
    await liveCubit.close();
  });

  Future<AppLocalizations> pumpPicker(
    WidgetTester tester, {
    DictationCubit? withCubit,
    Locale locale = const Locale('en'),
    bool route = false,
  }) async {
    final target = withCubit ?? cubit;
    if (route) {
      await pumpTestApp(
        tester,
        locale: locale,
        child: Builder(
          builder: (context) => TextButton(
            key: const Key('open_picker'),
            onPressed: () => showTranscriptionPicker(
              context,
              device: device,
              cubit: target,
            ),
            child: const Text('open'),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('open_picker')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    } else {
      await pumpTestApp(
        tester,
        locale: locale,
        child: TranscriptionPicker(device: device, cubit: target),
      );
      await tester.pump();
    }
    return AppLocalizations.of(
      tester.element(find.byKey(const Key('dictation_model_sheet'))),
    )!;
  }

  FakeDictationTransport latestTransport() => liveResolver.latest(device.id);

  Future<FakeDictationTransport> pumpLivePicker(WidgetTester tester) async {
    await pumpTestApp(
      tester,
      child: TranscriptionPicker(device: device, cubit: liveCubit),
    );
    await tester.pump();
    await tester.pump();
    return latestTransport();
  }

  testWidgets('showing the picker drops the composer IME on mobile and never restores it on close',
      (tester) async {
    AppPlatform.overrideIsDesktop = false;
    AppPlatform.overrideIsMobile = true;
    addTearDown(() {
      AppPlatform.overrideIsDesktop = null;
      AppPlatform.overrideIsMobile = null;
    });
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    final probeFocus = FocusNode();
    addTearDown(probeFocus.dispose);

    await pumpTestApp(
      tester,
      child: Builder(
        builder: (context) => Column(
          children: [
            TextField(key: const Key('probe_input'), focusNode: probeFocus),
            TextButton(
              key: const Key('open_dictation_sheet'),
              onPressed: () => showTranscriptionPicker(
                context,
                device: device,
                cubit: cubit,
              ),
              child: const Text('open'),
            ),
          ],
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('probe_input')));
    await tester.pump();
    expect(probeFocus.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);

    await tester.tap(find.byKey(const Key('open_dictation_sheet')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('dictation_model_sheet')), findsOneWidget);
    expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsOneWidget);
    expect(probeFocus.hasFocus, isFalse, reason: 'the mobile sheet dismisses the composer IME');
    expect(tester.testTextInput.hasAnyClients, isFalse);

    await tester.tap(find.byKey(const Key('picker_window_close_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('dictation_model_sheet')), findsNothing);
    expect(probeFocus.hasFocus, isFalse, reason: 'closing never restores the keyboard');
    expect(tester.testTextInput.hasAnyClients, isFalse);

    await tester.tap(find.byKey(const Key('probe_input')));
    await tester.pump();
    expect(probeFocus.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets('a supported device missing its runtime offers the repair', (tester) async {
    cubit.show(
      const DictationModelStatus(
        readinessReason: 'native_runtime_missing',
        isPlatformSupported: true,
      ),
    );

    await pumpPicker(tester);

    expect(find.byKey(const Key('dictation_model_sheet')), findsOneWidget);
    expect(find.byKey(const Key('dictation_prepare_runtime')), findsOneWidget);
    expect(cubit.refreshes, 1, reason: 'opening the window asks for the catalog');

    await tester.tap(find.byKey(const Key('dictation_prepare_runtime')));
    await tester.pump();

    expect(cubit.preparedFor, ['agent-1']);
  });

  testWidgets('a preparing runtime shows a spinner instead of a button', (tester) async {
    cubit.show(
      const DictationModelStatus(
        readinessReason: 'native_runtime_preparing',
        isPlatformSupported: true,
      ),
    );

    await pumpPicker(tester);

    expect(find.byKey(const Key('dictation_prepare_runtime')), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsWidgets);
  });

  testWidgets('a failed preparation keeps the repair and names what happened', (tester) async {
    cubit.show(
      const DictationModelStatus(
        readinessReason: 'native_runtime_prepare_failed',
        isPlatformSupported: true,
      ),
    );

    final l10n = await pumpPicker(tester);

    expect(find.textContaining(l10n.dictationRuntimePrepareFailed), findsOneWidget);
    final button = find.byKey(const Key('dictation_prepare_runtime'));
    expect(button, findsOneWidget);

    await tester.tap(button);
    await tester.pump();

    expect(cubit.preparedFor, ['agent-1']);
  });

  testWidgets('a preparing runtime refreshes itself until the attempt settles', (tester) async {
    cubit.show(
      const DictationModelStatus(
        readinessReason: 'native_runtime_preparing',
        isPlatformSupported: true,
      ),
    );

    await pumpPicker(tester);
    final opening = cubit.refreshes;

    await tester.pump(const Duration(seconds: 2));
    expect(cubit.refreshes, opening + 1);

    cubit.show(
      const DictationModelStatus(
        readinessReason: 'native_runtime_prepare_failed',
        isPlatformSupported: true,
      ),
    );
    await tester.pump();
    final settled = cubit.refreshes;

    await tester.pump(const Duration(seconds: 4));
    expect(cubit.refreshes, settled);
  });

  testWidgets('an unsupported platform shows a localized reason, no repair', (tester) async {
    cubit.show(
      const DictationModelStatus(
        readinessReason: 'unsupported_platform',
        isPlatformSupported: false,
      ),
    );

    final l10n = await pumpPicker(tester);

    expect(find.byKey(const Key('dictation_blocked_reason')), findsOneWidget);
    expect(find.textContaining(l10n.dictationUnsupportedPlatform), findsOneWidget);
    expect(find.byKey(const Key('dictation_prepare_runtime')), findsNothing);
  });

  testWidgets('the daemon override row is localized through its label code', (tester) async {
    cubit.show(
      const DictationModelStatus(
        isPlatformSupported: true,
        isReady: true,
        selectedModelId: 'override',
        models: [
          DictationModelOption(
            id: 'override',
            labelCode: 'path_override',
            badge: 'custom',
            installed: true,
          ),
        ],
      ),
    );

    final l10n = await pumpPicker(tester);

    expect(find.text(l10n.dictationPathOverrideModel), findsOneWidget);
    expect(find.text('path_override'), findsNothing);
    expect(find.byKey(const Key('dictation_badge_override')), findsOneWidget);
  });

  testWidgets('an unknown daemon code is localized, never rendered raw', (tester) async {
    cubit.show(
      const DictationModelStatus(
        readinessReason: 'some_future_code',
        isPlatformSupported: false,
      ),
    );

    final l10n = await pumpPicker(tester);

    expect(find.textContaining('some_future_code'), findsNothing);
    expect(find.textContaining(l10n.dictationUnavailable), findsOneWidget);
  });

  testWidgets('an installing hosted model shows the owned progress bar', (tester) async {
    cubit.show(
      const DictationModelStatus(
        isPlatformSupported: true,
        isReady: true,
        installingModelId: 'large',
        downloadProgress: 0.4,
        models: [
          DictationModelOption(
            id: 'large',
            name: 'Whisper Large v3 Turbo',
            hosted: true,
            sizeBytes: 812000000,
          ),
        ],
      ),
    );

    await pumpPicker(tester);

    expect(find.byKey(const Key('dictation_download_progress')), findsOneWidget);
    expect(find.byKey(const Key('dictation_download_percent')), findsOneWidget);
    expect(find.text('40%'), findsOneWidget);
    expect(find.byKey(const Key('dictation_download_large')), findsNothing);
  });

  testWidgets('a running install shows size, percentage, remaining time, cancel', (tester) async {
    cubit.show(
      const DictationModelStatus(
        isPlatformSupported: true,
        isReady: false,
        installingModelId: 'large',
        downloadProgress: 0.25,
        installReceivedBytes: 250,
        installTotalBytes: 1000,
        installBytesPerSecond: 125,
        installPhase: 'downloading',
        models: [
          DictationModelOption(
            id: 'large',
            name: 'Whisper Large v3 Turbo',
            hosted: true,
            sizeBytes: 812000000,
          ),
        ],
      ),
    );

    final l10n = await pumpPicker(tester);

    final bar = tester.widget<LinearProgressIndicator>(
      find.byKey(const Key('dictation_download_progress')),
    );
    expect(bar.value, closeTo(0.25, 1e-9));
    expect(find.text('25%'), findsOneWidget);
    final caption = tester
        .widget<Text>(find.byKey(const Key('dictation_download_eta_large')))
        .data;
    expect(caption, contains(l10n.dictationModelSizeMb('774')));
    expect(caption, contains(l10n.dictationDownloadEtaSeconds('6')));
    expect(find.byKey(const Key('dictation_download_large')), findsNothing);
    await tester.tap(find.byKey(const Key('dictation_cancel_download_large')));
    await tester.pump();
    expect(cubit.cancelledDownloads, ['agent-1']);
  });

  testWidgets('the rename phase replaces the estimate', (tester) async {
    cubit.show(
      const DictationModelStatus(
        isPlatformSupported: true,
        installingModelId: 'large',
        downloadProgress: 1,
        installReceivedBytes: 1000,
        installTotalBytes: 1000,
        installPhase: 'activating',
        models: [
          DictationModelOption(
            id: 'large',
            name: 'Whisper Large v3 Turbo',
            hosted: true,
            sizeBytes: 812000000,
          ),
        ],
      ),
    );

    final l10n = await pumpPicker(tester);

    expect(
      tester.widget<Text>(find.byKey(const Key('dictation_download_eta_large'))).data,
      contains(l10n.dictationDownloadFinishing),
    );
    expect(find.text('100%'), findsOneWidget);
  });

  testWidgets('another row cannot start a second install', (tester) async {
    cubit.show(
      const DictationModelStatus(
        isPlatformSupported: true,
        installingModelId: 'large',
        downloadProgress: 0.5,
        installTotalBytes: 1000,
        installReceivedBytes: 500,
        models: [
          DictationModelOption(
            id: 'large',
            name: 'Whisper Large v3 Turbo',
            hosted: true,
            sizeBytes: 812000000,
          ),
          DictationModelOption(
            id: 'kroko',
            name: 'Zipformer EN Kroko',
            hosted: true,
            sizeBytes: 70092599,
          ),
        ],
      ),
    );

    await pumpPicker(tester);

    final other = tester.widget<IconButton>(
      find.byKey(const Key('dictation_download_kroko')),
    );
    expect(
      other.onPressed,
      isNull,
      reason: 'the daemon installs one model at a time',
    );
    expect(find.byKey(const Key('dictation_process_loading')), findsNothing);
  });

  testWidgets('a finished install clears the row without closing the window', (tester) async {
    final transport = await pumpLivePicker(tester);
    transport.emit(
      status(
        models: [hostedRow],
        install: {
          'model_id': 'large',
          'received_bytes': 800,
          'total_bytes': 1000,
          'phase': 'downloading',
          'bytes_per_second': 125,
        },
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(liveCubit.state.model.installingModelId, 'large');
    expect(find.byKey(const Key('dictation_cancel_download_large')), findsOneWidget);

    transport.emit(
      status(
        models: [
          {...hostedRow, 'installed': true},
        ],
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const Key('dictation_cancel_download_large')), findsNothing);
    expect(find.byKey(const Key('dictation_download_progress')), findsNothing);
    expect(find.byKey(const Key('dictation_use_large')), findsOneWidget);
  });

  testWidgets('a cancelled install returns the row to Download', (tester) async {
    final transport = await pumpLivePicker(tester);
    transport.emit(
      status(
        models: [hostedRow],
        install: {
          'model_id': 'large',
          'received_bytes': 150,
          'total_bytes': 1000,
          'phase': 'downloading',
          'bytes_per_second': 50,
        },
      ),
    );
    await tester.pump();
    await tester.pump();

    await tester.tap(find.byKey(const Key('dictation_cancel_download_large')));
    await tester.pump();
    expect(transport.commandNames, contains('cancelInstall'));

    transport.emit(status(models: [hostedRow]));
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const Key('dictation_download_large')), findsOneWidget);
    expect(find.byKey(const Key('dictation_cancel_download_large')), findsNothing);
  });

  testWidgets('a row renders its name, badge, description and speed', (tester) async {
    cubit.show(
      const DictationModelStatus(
        isPlatformSupported: true,
        isReady: true,
        selectedModelId: 'egy-whisper-turbo-ggml-q8',
        models: [
          DictationModelOption(
            id: 'egy-whisper-turbo-ggml-q8',
            name: 'Egyptian Whisper Turbo Q8',
            description: {
              'en': 'Recommended for Arabic.',
              'ar': 'الموصى به للعربية.',
            },
            badge: 'recommended',
            speedTier: 3,
            sizeBytes: 874208239,
            installed: true,
          ),
          DictationModelOption(
            id: 'kroko',
            name: 'Zipformer EN Kroko',
            description: {'en': 'English streaming.', 'ar': 'بث إنجليزي.'},
            badge: 'faster',
            speedTier: 4,
            sizeBytes: 70092599,
            streaming: true,
          ),
        ],
      ),
    );

    final l10n = await pumpPicker(tester);

    expect(find.text('Egyptian Whisper Turbo Q8'), findsOneWidget);
    expect(find.text('Zipformer EN Kroko'), findsOneWidget);
    expect(find.text('Recommended for Arabic.'), findsOneWidget);
    expect(find.text('الموصى به للعربية.'), findsNothing);
    expect(find.text(l10n.dictationBadgeRecommended), findsOneWidget);
    expect(find.text(l10n.dictationBadgeFaster), findsOneWidget);
    expect(find.text('recommended'), findsNothing);
    expect(
      find.byKey(const Key('dictation_speed_egy-whisper-turbo-ggml-q8')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('dictation_mode_streaming_badge')), findsOneWidget);
    expect(
      find.byKey(const Key('dictation_model_size_egy-whisper-turbo-ggml-q8')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Text>(
            find.byKey(
              const Key('dictation_model_size_egy-whisper-turbo-ggml-q8'),
            ),
          )
          .data,
      l10n.dictationModelSizeMb('834'),
    );
    // The local group header carries Sanad's mark on its light tile, the
    // same shared widget as the voice window.
    expect(find.byType(SanadProviderIcon), findsOneWidget);
    // The local rows name their provider, the place, and the row's device line.
    expect(find.text(l10n.modelsProviderSanad), findsOneWidget);
    expect(find.text(l10n.modelsStateOnDevice), findsWidgets);
  });

  testWidgets('installed rows come first in the window', (tester) async {
    cubit.show(
      const DictationModelStatus(
        isPlatformSupported: true,
        isReady: true,
        models: [
          DictationModelOption(
            id: 'new',
            name: 'New Model',
            hosted: true,
          ),
          DictationModelOption(
            id: 'on-disk',
            name: 'Installed Model',
            installed: true,
          ),
        ],
      ),
    );

    await pumpPicker(tester);

    final installedY = tester
        .getTopLeft(find.byKey(const Key('dictation_model_name_on-disk')))
        .dy;
    final newY =
        tester.getTopLeft(find.byKey(const Key('dictation_model_name_new'))).dy;
    expect(installedY, lessThan(newY));
  });

  testWidgets('a downloaded model offers use, not another download', (tester) async {
    cubit.show(
      const DictationModelStatus(
        isPlatformSupported: true,
        isReady: true,
        selectedModelId: 'small',
        models: [
          DictationModelOption(
            id: 'small',
            name: 'Whisper Base Int8',
            installed: true,
          ),
          DictationModelOption(
            id: 'medium',
            name: 'Egyptian Whisper Turbo Q8',
            hosted: true,
            installed: true,
          ),
        ],
      ),
    );

    await pumpPicker(tester);

    await tester.tap(find.byKey(const Key('dictation_use_medium')));
    await tester.pump();

    expect(cubit.selectedModels, ['medium']);
    expect(find.byKey(const Key('dictation_use_small')), findsNothing);
    // Drain the bounded pending-select wait this fake cubit never answers.
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('second opening shows cached rows in the first frame with the 2px updating line',
      (tester) async {
    await pumpTestApp(
      tester,
      child: Builder(
        builder: (context) => TextButton(
          key: const Key('open_picker'),
          onPressed: () => showTranscriptionPicker(
            context,
            device: device,
            cubit: liveCubit,
          ),
          child: const Text('open'),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open_picker')));
    await tester.pump();
    await tester.pump();
    final transport = latestTransport();
    transport.emit(
      status(
        selected: 'whisper-ar',
        ready: true,
        models: [
          model(id: 'whisper-ar', name: 'Whisper Arabic', installed: true),
          model(id: 'whisper-en', name: 'Whisper English', installed: true),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(ModelsChangeKeys.transcriptionOption('whisper-ar')), findsOneWidget);

    await tester.tap(find.byKey(const Key('picker_window_close_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(ModelsChangeKeys.transcriptionSheet), findsNothing);

    // Second opening: the refresh is slow (no answer yet), yet the first
    // frame already carries the cached rows and the thin updating line.
    await tester.tap(find.byKey(const Key('open_picker')));
    await tester.pump();
    expect(find.byKey(ModelsChangeKeys.transcriptionOption('whisper-ar')), findsOneWidget);
    expect(find.byKey(ModelsChangeKeys.transcriptionOption('whisper-en')), findsOneWidget);
    expect(find.byType(ModelsChangeLoading), findsNothing);
    final line = find.descendant(
      of: find.byKey(ModelsChangeKeys.transcriptionSheet),
      matching: find.byType(LinearProgressIndicator),
    );
    expect(line, findsOneWidget);
    expect(tester.widget<LinearProgressIndicator>(line).minHeight, 2);
    final refresh = tester.widget<IconButton>(
      find.byKey(const Key('picker_window_refresh_btn')),
    );
    expect(refresh.onPressed, isNull, reason: 'the line is the progress sign');

    // The new answer replaces the rows in place and ends the line.
    transport.emit(
      status(
        selected: 'whisper-en',
        ready: true,
        models: [
          model(id: 'whisper-en', name: 'Whisper English', installed: true),
          model(id: 'whisper-ar', name: 'Whisper Arabic', installed: false),
        ],
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(ModelsChangeKeys.transcriptionSheet),
        matching: find.byType(LinearProgressIndicator),
      ),
      findsNothing,
    );
    expect(find.byKey(ModelsChangeKeys.transcriptionOption('whisper-ar')), findsOneWidget);
  });

  testWidgets('a failed quiet read keeps the cached list and shows no spinner', (tester) async {
    await pumpTestApp(
      tester,
      child: Builder(
        builder: (context) => TextButton(
          key: const Key('open_picker'),
          onPressed: () => showTranscriptionPicker(
            context,
            device: device,
            cubit: liveCubit,
          ),
          child: const Text('open'),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open_picker')));
    await tester.pump();
    await tester.pump();
    final transport = latestTransport();
    transport.emit(
      status(
        selected: 'whisper-ar',
        ready: true,
        models: [model(id: 'whisper-ar', name: 'Whisper Arabic', installed: true)],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const Key('picker_window_close_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.byKey(const Key('open_picker')));
    await tester.pump();
    // No answer arrives: the bounded read times out and the list stays.
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(find.byKey(ModelsChangeKeys.transcriptionOption('whisper-ar')), findsOneWidget);
    expect(find.byType(ModelsChangeLoading), findsNothing);
    expect(find.byKey(ModelsChangeKeys.retry), findsNothing);
  });

  testWidgets('deleting one hosted unused model asks first and removes it on the answer',
      (tester) async {
    final transport = await pumpLivePicker(tester);
    transport.emit(
      status(
        selected: 'whisper-ar',
        ready: true,
        models: [
          model(id: 'whisper-ar', name: 'Whisper Arabic', installed: true, sizeBytes: 874000000),
          model(id: 'whisper-en', name: 'Whisper English', installed: true, sizeBytes: 264241152),
          model(id: 'path-custom', name: 'Custom local model', installed: true, hosted: false, badge: 'custom'),
          model(id: 'whisper-small', name: 'Whisper Arabic Small', sizeBytes: 574000000),
        ],
      ),
    );
    await tester.pump();
    await tester.pump();

    final l10n = AppLocalizations.of(
      tester.element(find.byKey(const Key('dictation_model_sheet'))),
    )!;
    expect(find.byKey(ModelsChangeKeys.sanadUsed('whisper-ar')), findsOneWidget);
    expect(find.byKey(ModelsChangeKeys.sanadDelete('whisper-ar')), findsNothing);
    expect(find.byKey(ModelsChangeKeys.sanadDelete('whisper-en')), findsOneWidget);
    expect(find.byKey(ModelsChangeKeys.sanadDelete('path-custom')), findsNothing);
    expect(find.byKey(const Key('dictation_download_whisper-small')), findsOneWidget);

    await tester.tap(find.byKey(ModelsChangeKeys.sanadDelete('whisper-en')));
    await tester.pumpAndSettle();
    expect(find.text(l10n.modelsSanadDeleteTitle), findsOneWidget);
    expect(find.text(l10n.modelsSanadDeleteConfirm('Whisper English')), findsOneWidget);
    await tester.tap(find.byKey(ModelsChangeKeys.sanadConfirmDelete));
    await tester.pump();
    await tester.pump();
    expect(transport.commandNames, contains('deleteModel'));
    final index = transport.commandNames.indexOf('deleteModel');
    expect(transport.commands[index].$2, {'model_id': 'whisper-en'});

    transport.emit(
      status(
        selected: 'whisper-ar',
        ready: true,
        models: [
          model(id: 'whisper-ar', name: 'Whisper Arabic', installed: true, sizeBytes: 874000000),
          model(id: 'path-custom', name: 'Custom local model', installed: true, hosted: false, badge: 'custom'),
          model(id: 'whisper-small', name: 'Whisper Arabic Small', sizeBytes: 574000000),
        ],
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.byKey(ModelsChangeKeys.sanadRow('whisper-en')), findsNothing);
  });

  testWidgets('a refused delete names the refusal and keeps the row', (tester) async {
    final transport = await pumpLivePicker(tester);
    transport.emit(
      status(
        selected: 'whisper-ar',
        ready: true,
        models: [
          model(id: 'whisper-ar', name: 'Whisper Arabic', installed: true),
          model(id: 'whisper-en', name: 'Whisper English', installed: true),
        ],
      ),
    );
    await tester.pump();
    await tester.pump();
    final l10n = AppLocalizations.of(
      tester.element(find.byKey(const Key('dictation_model_sheet'))),
    )!;

    await tester.tap(find.byKey(ModelsChangeKeys.sanadDelete('whisper-en')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ModelsChangeKeys.sanadConfirmDelete));
    await tester.pump();
    await tester.pump();

    transport.emit({'event': 'dictation_error', 'code': 'unavailable', 'reason': 'model_in_use'});
    await tester.pump();
    await tester.pump();
    expect(find.text(l10n.modelsSanadDeleteInUse), findsOneWidget);
    expect(find.byKey(ModelsChangeKeys.sanadRow('whisper-en')), findsOneWidget);

    await tester.tap(find.byKey(ModelsChangeKeys.sanadDelete('whisper-en')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ModelsChangeKeys.sanadConfirmDelete));
    await tester.pump();
    await tester.pump();
    transport.emit({'event': 'dictation_error', 'code': 'internal_error'});
    await tester.pump();
    await tester.pump();
    expect(find.text(l10n.modelsSanadDeleteFailed), findsOneWidget);
  });

  testWidgets('the close button pops the route without choosing', (tester) async {
    await pumpTestApp(
      tester,
      child: Builder(
        builder: (context) => TextButton(
          key: const Key('open_picker'),
          onPressed: () => showTranscriptionPicker(
            context,
            device: device,
            cubit: cubit,
          ),
          child: const Text('open'),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open_picker')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('dictation_model_sheet')), findsOneWidget);
    await tester.tap(find.byKey(const Key('picker_window_close_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('dictation_model_sheet')), findsNothing);
  });
}
