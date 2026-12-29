/// Task 1004 (card 680) defect 2: the send button's hint names every keyboard
/// shortcut the composer really handles, one line each, and keeps a one-line
/// label for screen readers. Phones without a keyboard keep the short text.
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart' show kSupportedLocales;
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/controllers/slash_command_text_controller.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_send_stop_button.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_slices.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_cubit.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../helpers/pump_app.dart';

void main() {
  final agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);
  final agentSlice = ConversationInputAgentSlice(activeAgent: agent, agents: [agent]);
  late SlashCommandTextController chatController;
  late FakeVoiceStreamCubit voiceCubit;

  setUp(() {
    AppPlatform.overrideIsMobile = null;
    chatController = SlashCommandTextController();
    voiceCubit = FakeVoiceStreamCubit();
  });

  tearDown(() async {
    AppPlatform.overrideIsMobile = null;
    chatController.dispose();
    await voiceCubit.close();
  });

  String modifier() => AppPlatform.isMacOS ? 'Cmd' : 'Ctrl';

  ConversationInputSlice slice({SessionExecutionSnapshot? executionSnapshot}) => ConversationInputSlice(
    isProcessing: false,
    nextMessageModel: null,
    nextMessageProviderId: null,
    nextMessageThinkingMode: null,
    availableWorkspaces: const [],
    selectedWorkspace: null,
    isLoadingWorkspaces: false,
    requiresWorkspace: false,
    permissionMode: WorkspacePermissionMode.defaultMode,
    isLoadingPermissionMode: false,
    pendingSuspendedRequest: null,
    runtimeNotice: null,
    executionSnapshot: executionSnapshot,
    queuedMessages: const [],
  );

  SessionExecutionSnapshot runningSnapshot() => SessionExecutionSnapshot(
    sessionId: 'session-1',
    state: SessionExecutionState.running,
    workItemId: 'work-1',
    requestId: 'request-1',
    revision: 1,
    updatedAt: DateTime.utc(2026, 12, 30),
  );

  Future<void> pumpSendButton(
    WidgetTester tester, {
    required ConversationInputSlice inputSlice,
    required Capability capabilities,
    Locale? locale,
    String text = 'hello',
    Key? boundaryKey,
  }) async {
    chatController.text = text;
    final button = ComposerSendStopButton(
      agentSlice: agentSlice,
      inputSlice: inputSlice,
      capabilities: capabilities,
      chatController: chatController,
      onSendAttempt: ({intent = MessageDeliveryIntent.auto, sendStamp}) {},
      onStop: () {},
      dimTextColor: Colors.black54,
    );
    Widget app = MultiBlocProvider(
      providers: [BlocProvider<VoiceStreamCubit>.value(value: voiceCubit)],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: kSupportedLocales,
        theme: ThemeData(fontFamily: 'Cairo'),
        home: Scaffold(body: Center(child: button)),
      ),
    );
    if (boundaryKey != null) {
      app = RepaintBoundary(key: boundaryKey, child: app);
    }
    await tester.pumpWidget(app);
    await tester.pump();
  }

  String hintOf(WidgetTester tester) => tester.widget<Tooltip>(find.byType(Tooltip)).message!;

  List<String> hintsOf(WidgetTester tester) =>
      tester.widgetList<Tooltip>(find.byType(Tooltip)).map((tooltip) => tooltip.message ?? '').toList();

  testWidgets('idle hint lists Enter and Shift+Enter, one line each, in both locales', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpSendButton(
      tester,
      inputSlice: slice(),
      capabilities: const Capability(supportsVoiceCall: false),
      locale: const Locale('en'),
    );
    expect(hintOf(tester), 'Enter: send message\nShift+Enter: new line');
    expect(
      find.bySemanticsLabel('Enter: send message, Shift+Enter: new line'),
      findsOneWidget,
    );

    await pumpSendButton(
      tester,
      inputSlice: slice(),
      capabilities: const Capability(supportsVoiceCall: false),
      locale: const Locale('ar'),
      text: 'مرحبا',
    );
    expect(hintOf(tester), 'Enter: إرسال الرسالة\nShift+Enter: سطر جديد');
    semantics.dispose();
  });

  testWidgets('running hint lists steer, queue and new line shortcuts in both locales', (tester) async {
    final semantics = tester.ensureSemantics();
    final capabilities = const Capability(supportsVoiceCall: false, supportsStop: true);
    await pumpSendButton(
      tester,
      inputSlice: slice(executionSnapshot: runningSnapshot()),
      capabilities: capabilities,
      locale: const Locale('en'),
    );
    expect(
      hintOf(tester),
      'Enter: steer the reply\n${modifier()}+Enter: add to queue\nShift+Enter: new line',
    );
    expect(
      find.bySemanticsLabel(
        'Enter: steer the reply, ${modifier()}+Enter: add to queue, Shift+Enter: new line',
      ),
      findsOneWidget,
    );

    await pumpSendButton(
      tester,
      inputSlice: slice(executionSnapshot: runningSnapshot()),
      capabilities: capabilities,
      locale: const Locale('ar'),
      text: 'مرحبا',
    );
    expect(
      hintOf(tester),
      'Enter: توجيه الرد\n${modifier()}+Enter: إضافته إلى قائمة الانتظار\nShift+Enter: سطر جديد',
    );
    semantics.dispose();
  });

  testWidgets('a phone without a keyboard keeps the short text', (tester) async {
    AppPlatform.overrideIsMobile = true;
    await pumpSendButton(
      tester,
      inputSlice: slice(),
      capabilities: const Capability(supportsVoiceCall: false),
      locale: const Locale('en'),
    );
    expect(hintOf(tester), 'Send message');

    await pumpSendButton(
      tester,
      inputSlice: slice(executionSnapshot: runningSnapshot()),
      capabilities: const Capability(supportsVoiceCall: false, supportsStop: true),
      locale: const Locale('en'),
    );
    expect(hintOf(tester), 'Press Enter to steer • Ctrl/Cmd+Enter to queue');
  });

  testWidgets('an empty composer while a reply runs shows Stop, not the send hint', (tester) async {
    await pumpSendButton(
      tester,
      inputSlice: slice(executionSnapshot: runningSnapshot()),
      capabilities: const Capability(supportsVoiceCall: false, supportsStop: true),
      locale: const Locale('en'),
      text: '',
    );
    expect(find.byTooltip('Stop response'), findsOneWidget);
    expect(hintsOf(tester).any((hint) => hint.contains('Enter: steer')), isFalse);

    await pumpSendButton(
      tester,
      inputSlice: slice(executionSnapshot: runningSnapshot()),
      capabilities: const Capability(supportsVoiceCall: false, supportsStop: true),
      locale: const Locale('en'),
    );
    expect(find.byKey(const Key('send_message_btn')), findsOneWidget);
    expect(hintOf(tester), startsWith('Enter: steer the reply\n'));
  });

  testWidgets('an empty idle composer offers voice, not the send hint', (tester) async {
    await pumpSendButton(
      tester,
      inputSlice: slice(),
      capabilities: const Capability(supportsVoiceCall: true),
      locale: const Locale('en'),
      text: '',
    );
    expect(find.byKey(const Key('voice_chat_btn')), findsOneWidget);
    expect(find.byKey(const Key('send_message_btn')), findsNothing);

    await pumpSendButton(
      tester,
      inputSlice: slice(),
      capabilities: const Capability(supportsVoiceCall: true),
      locale: const Locale('en'),
    );
    expect(hintOf(tester), 'Enter: send message\nShift+Enter: new line');
  });

  // Real glyph widths: the default test font is a fixed square, so the rendered
  // pictures would not show the app's own type.
  setUpAll(() async {
    final loader = FontLoader('Cairo');
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      loader.addFont(rootBundle.load('assets/fonts/Cairo-$weight.ttf'));
    }
    await loader.load();
    final flutterRoot = Platform.environment['FLUTTER_ROOT'];
    final icons = flutterRoot == null
        ? null
        : File('$flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
    if (icons != null && icons.existsSync()) {
      final iconLoader = FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())));
      await iconLoader.load();
    }
  });

  testWidgets('renders the running hint in English and Arabic', (tester) async {
    final outDir = Directory(
      '/Volumes/Storage/development/sanad-delegate/runs/live-tooling/batch-20261215-p1/write-1004-queued-messages',
    );
    if (!outDir.existsSync()) return;
    tester.view.physicalSize = const Size(1000, 560);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    final boundaryKey = GlobalKey();
    final hover = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await hover.addPointer(location: Offset.zero);
    addTearDown(hover.removePointer);
    for (final locale in const [Locale('en'), Locale('ar')]) {
      await pumpSendButton(
        tester,
        inputSlice: slice(executionSnapshot: runningSnapshot()),
        capabilities: const Capability(supportsVoiceCall: false, supportsStop: true),
        locale: locale,
        text: locale.languageCode == 'ar' ? 'مرحبا' : 'hello',
        boundaryKey: boundaryKey,
      );
      await hover.moveTo(tester.getCenter(find.byKey(const Key('send_message_btn'))));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(Tooltip), findsOneWidget);
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(boundaryKey),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        File('${outDir.path}/send_hint_${locale.languageCode}.png')
            .writeAsBytesSync(bytes!.buffer.asUint8List());
        image.dispose();
      });
      await hover.moveTo(Offset.zero);
      await tester.pump(const Duration(milliseconds: 300));
    }
  });
}
