// Card 892 / Task 1441: the composer row order, the fixed model chip width,
// measured one-line/two-line names, neutral thinking/mic colours and full
// access warning amber.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart' show kSupportedLocales;
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/composer_slash_commands_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/conversations/presentation/controllers/slash_command_text_controller.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_composer.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_input_slices.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/dictation/presentation/bloc/dictation_cubit.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_cubit.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../helpers/dictation_fakes.dart';
import '../helpers/pump_app.dart' show FakeVoiceStreamCubit;

const _dim = Color(0xFFA9A9A9);
const _chipBg = Color(0xFF323232);
const _border = Color(0xFF3B3B3B);

Future<void> _loadFonts() async {
  final cairo = FontLoader('Cairo');
  for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
    cairo.addFont(rootBundle.load('assets/fonts/Cairo-$weight.ttf'));
  }
  await cairo.load();
  final materialIcons = FontLoader('MaterialIcons');
  materialIcons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
  await materialIcons.load();
}

void main() {
  var fontsLoaded = false;
  final agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);
  const workspace = DeviceWorkspace(
    id: 'workspace-1',
    name: 'Project',
    path: '/project',
  );
  const capabilities = Capability(
    supportsModelChange: true,
    supportsWorkspaces: true,
    supportsWorkspaceSelection: true,
    supportsToolPermissions: true,
    supportsThinkingModeChange: false,
  );

  late SlashCommandTextController chatController;
  late FocusNode focusNode;
  late ComposerSlashCommandsCubit slashCubit;
  late FakeVoiceStreamCubit voiceCubit;
  late DictationCubit dictationCubit;
  late _StubSessionCubit sessionCubit;
  late _StubSessionMessagesCubit messagesCubit;

  setUp(() {
    AppPlatform.overrideIsMobile = true;
    chatController = SlashCommandTextController();
    focusNode = FocusNode();
    slashCubit = ComposerSlashCommandsCubit(
      searcher: ({query, workspaceId}) async => const [],
    );
    voiceCubit = FakeVoiceStreamCubit();
    dictationCubit = DictationCubit(
      resolver: FakeDictationResolver(),
      capture: SilentDictationCapture(),
      sessionIdFactory: () => 'session-1',
    );
    sessionCubit = _StubSessionCubit();
    messagesCubit = _StubSessionMessagesCubit();
  });

  tearDown(() async {
    AppPlatform.overrideIsMobile = null;
    chatController.dispose();
    focusNode.dispose();
    await slashCubit.close();
    await voiceCubit.close();
    await dictationCubit.close().timeout(
      const Duration(seconds: 2),
      onTimeout: () {},
    );
    await sessionCubit.close();
    await messagesCubit.close();
  });

  Widget composer({
    required double screenWidth,
    required String providerId,
    required String modelId,
    Locale locale = const Locale('en'),
  }) {
    return MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: kSupportedLocales,
      theme: AppThemes.themeForStyle(
        AppThemeStyle.dark,
        fontFamily: AppFontFamily.cairo,
      ),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: screenWidth,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: MultiBlocProvider(
                providers: [
                  BlocProvider<ComposerSlashCommandsCubit>.value(
                    value: slashCubit,
                  ),
                  BlocProvider<VoiceStreamCubit>.value(value: voiceCubit),
                  BlocProvider<DictationCubit>.value(value: dictationCubit),
                  BlocProvider<SessionCubit>.value(value: sessionCubit),
                  BlocProvider<SessionMessagesCubit>.value(
                    value: messagesCubit,
                  ),
                ],
                child: ConversationInputComposer(
                  chatController: chatController,
                  chatFocusNode: focusNode,
                  agentSlice: ConversationInputAgentSlice(
                    activeAgent: agent,
                    agents: [agent],
                  ),
                  inputSlice: ConversationInputSlice(
                    isProcessing: false,
                    nextMessageModel: modelId,
                    nextMessageProviderId: providerId,
                    nextMessageThinkingMode: null,
                    availableWorkspaces: const [workspace],
                    selectedWorkspace: workspace,
                    isLoadingWorkspaces: false,
                    requiresWorkspace: false,
                    permissionMode: WorkspacePermissionMode.defaultMode,
                    isLoadingPermissionMode: false,
                    pendingSuspendedRequest: null,
                    runtimeNotice: null,
                    queuedMessages: const [],
                  ),
                  capabilities: capabilities,
                  inputBgColor: Colors.white,
                  borderColor: _border,
                  dimTextColor: _dim,
                  chipBgColor: _chipBg,
                  onSelectSlashSuggestion: (_) {},
                  onSendAttempt:
                      ({
                        MessageDeliveryIntent intent = MessageDeliveryIntent.auto,
                        sendStamp,
                      }) {},
                  onStop: () {},
                  sessionId: 'session-1',
                  onConfirmFullAccess: () async => true,
                  agentSelectorKey: GlobalKey<PopupMenuButtonState<String>>(),
                  onPickAndCreateWorkspace: (_) async {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> pumpComposer(
    WidgetTester tester, {
    required double screenWidth,
    required String providerId,
    required String modelId,
    Locale locale = const Locale('en'),
  }) async {
    if (!fontsLoaded) {
      await tester.runAsync(() async {
        await _loadFonts();
      });
      fontsLoaded = true;
    }
    await tester.pumpWidget(
      composer(
        screenWidth: screenWidth,
        providerId: providerId,
        modelId: modelId,
        locale: locale,
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  Rect rectOf(WidgetTester tester, Finder finder) => tester.getRect(finder);

  testWidgets(
    'thinking sits beside model, permission beside add, and free space separates them in both directions',
    (tester) async {
      for (final locale in [const Locale('en'), const Locale('ar')]) {
        for (final mobile in [true, false]) {
          AppPlatform.overrideIsMobile = mobile;
          await pumpComposer(
            tester,
            screenWidth: mobile ? 440 : 800,
            providerId: 'groq',
            modelId: 'kimi-k3',
            locale: locale,
          );
          expect(tester.takeException(), isNull);

          final add = rectOf(
            tester,
            find.byKey(const Key('composer_add_attachment')),
          );
          final permission = rectOf(
            tester,
            find.byKey(const Key('permission_mode_selector_button')),
          );
          final thinking = rectOf(
            tester,
            find.byKey(const Key('route_thinking_mode_unavailable')),
          );
          final model = rectOf(
            tester,
            find.byKey(const Key('model_selector_btn')),
          );
          final mic = rectOf(
            tester,
            find.byKey(const Key('dictation_mic_btn')),
          );

          final rtl = locale.languageCode == 'ar';
          if (!rtl) {
            expect(add.right, closeTo(permission.left - 5, 0.01));
            expect(
              permission.right,
              lessThan(thinking.left - 20),
              reason: 'free space sits between permission and thinking',
            );
            expect(
              thinking.right,
              closeTo(model.left - 5, 0.01),
              reason: 'thinking sits directly beside model',
            );
            expect(model.right, closeTo(mic.left - 5, 0.01));
            expect(mic.left, greaterThan(add.right));
          } else {
            expect(add.left, closeTo(permission.right + 5, 0.01));
            expect(
              permission.left,
              greaterThan(thinking.right + 20),
              reason: 'free space sits between permission and thinking',
            );
            expect(
              thinking.left,
              closeTo(model.right + 5, 0.01),
              reason: 'thinking sits directly beside model',
            );
            expect(model.left, closeTo(mic.right + 5, 0.01));
            expect(mic.right, lessThan(add.left));
          }
        }
      }
    },
  );

  testWidgets(
    'model button width is fixed for short, two-line and cut names at phone and wide widths',
    (tester) async {
      const names = [
        ('groq', 'kimi-k3'),
        ('opencode-go', 'deepseek-v4.1-flash'),
        ('openrouter', 'gemini-3.1-flash-lite-preview'),
      ];
      for (final (mobile, screenWidth, expectedWidth) in [
        (true, 440.0, 168.0),
        (true, 800.0, 168.0),
        (false, 800.0, 240.0),
      ]) {
        AppPlatform.overrideIsMobile = mobile;
        final widths = <double>[];
        for (final (providerId, modelId) in names) {
          await pumpComposer(
            tester,
            screenWidth: screenWidth,
            providerId: providerId,
            modelId: modelId,
          );
          expect(tester.takeException(), isNull);
          final modelWidth = tester.getSize(find.byKey(const Key('model_selector_btn'))).width;
          widths.add(modelWidth);
          expect(
            modelWidth,
            closeTo(expectedWidth, 0.01),
            reason: '$modelId at $screenWidth',
          );
          expect(
            tester.getSize(find.byKey(const Key('composer_bottom_row'))).height,
            48,
          );
        }
        expect(widths.toSet(), {
          expectedWidth,
        }, reason: 'the width never changes with the model name');
      }
    },
  );

  testWidgets('model button shrinks only when a 393 pt phone row has no room', (
    tester,
  ) async {
    AppPlatform.overrideIsMobile = true;
    final widths = <double>[];
    for (final (providerId, modelId) in [
      ('groq', 'kimi-k3'),
      ('opencode-go', 'deepseek-v4.1-flash'),
      ('openrouter', 'gemini-3.1-flash-lite-preview'),
    ]) {
      await pumpComposer(
        tester,
        screenWidth: 393,
        providerId: providerId,
        modelId: modelId,
      );
      expect(tester.takeException(), isNull);
      widths.add(
        tester.getSize(find.byKey(const Key('model_selector_btn'))).width,
      );
    }
    expect(widths.toSet(), hasLength(1));
    expect(widths.first, lessThan(168));
    expect(
      widths.first,
      inInclusiveRange(145, 165),
      reason: 'about 150 pt at 393 pt',
    );
  });

  testWidgets(
    'short names fit one provider | model line with full tooltip and semantics',
    (tester) async {
      AppPlatform.overrideIsMobile = true;
      final handle = tester.ensureSemantics();
      await pumpComposer(
        tester,
        screenWidth: 440,
        providerId: 'groq',
        modelId: 'kimi-k3',
      );
      expect(tester.takeException(), isNull);

      const full = 'Groq | kimi-k3';
      expect(find.text(full, findRichText: true), findsOneWidget);
      expect(find.text('kimi-k3'), findsNothing);
      expect(find.byTooltip(full), findsOneWidget);
      expect(find.bySemanticsLabel(full), findsOneWidget);
      handle.dispose();
    },
  );

  testWidgets(
    'names that do not fit one line stack model over the smaller provider',
    (tester) async {
      AppPlatform.overrideIsMobile = true;
      await pumpComposer(
        tester,
        screenWidth: 440,
        providerId: 'opencode-go',
        modelId: 'deepseek-v4.1-flash',
      );
      expect(tester.takeException(), isNull);

      expect(find.text('deepseek-v4.1-flash'), findsOneWidget);
      expect(find.text('Opencode Go'), findsOneWidget);
      expect(
        find.text('Opencode Go | deepseek-v4.1-flash', findRichText: true),
        findsNothing,
      );
      expect(
        tester.getTopLeft(find.text('deepseek-v4.1-flash')).dy,
        lessThan(tester.getTopLeft(find.text('Opencode Go')).dy),
      );
      expect(
        find.byTooltip('Opencode Go | deepseek-v4.1-flash'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'a longer model shows its start with an ellipsis and keeps its full names in tooltip and semantics',
    (tester) async {
      AppPlatform.overrideIsMobile = true;
      final handle = tester.ensureSemantics();
      await pumpComposer(
        tester,
        screenWidth: 440,
        providerId: 'openrouter',
        modelId: 'gemini-3.1-flash-lite-preview',
      );
      expect(tester.takeException(), isNull);

      const full = 'Openrouter | gemini-3.1-flash-lite-preview';
      final modelText = find.text('gemini-3.1-flash-lite-preview');
      expect(modelText, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(modelText);
      expect(paragraph.textDirection, TextDirection.ltr);
      expect(paragraph.didExceedMaxLines, isTrue);
      expect(tester.widget<Text>(modelText).overflow, TextOverflow.ellipsis);
      expect(find.byTooltip(full), findsOneWidget);
      expect(find.bySemanticsLabel(full), findsOneWidget);
      handle.dispose();
    },
  );

  testWidgets(
    'text scale 2 keeps the fixed width, row height and real scaling without overflow',
    (tester) async {
      AppPlatform.overrideIsMobile = true;
      tester.binding.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(
        tester.binding.platformDispatcher.clearTextScaleFactorTestValue,
      );
      await pumpComposer(
        tester,
        screenWidth: 440,
        providerId: 'openrouter',
        modelId: 'gemini-3.1-flash-lite-preview',
      );
      expect(tester.takeException(), isNull);

      expect(
        tester.getSize(find.byKey(const Key('model_selector_btn'))).width,
        closeTo(168, 0.01),
      );
      expect(
        tester.getSize(find.byKey(const Key('composer_bottom_row'))).height,
        48,
      );
      final modelText = find.text('gemini-3.1-flash-lite-preview');
      expect(modelText, findsOneWidget);
      expect(tester.widget<Text>(modelText).textScaler!.scale(11), 22);
      expect(
        tester.renderObject<RenderParagraph>(modelText).didExceedMaxLines,
        isTrue,
      );
    },
  );

  testWidgets(
    'thinking and microphone use the default-permission neutral grey',
    (tester) async {
      AppPlatform.overrideIsMobile = true;
      await pumpComposer(
        tester,
        screenWidth: 440,
        providerId: 'opencode-go',
        modelId: 'deepseek-v4.1-flash',
      );
      expect(tester.takeException(), isNull);

      Color iconColor(Finder ancestor) => tester
          .widget<Icon>(
            find.descendant(of: ancestor, matching: find.byType(Icon)).first,
          )
          .color!;

      expect(
        iconColor(find.byKey(const Key('permission_mode_selector_button'))),
        _dim,
      );
      expect(
        iconColor(find.byKey(const Key('route_thinking_mode_unavailable'))),
        _dim,
      );
      expect(iconColor(find.byKey(const Key('dictation_mic_btn'))), _dim);
    },
  );
}

class _StubSessionCubit extends Cubit<SessionState> implements SessionCubit {
  _StubSessionCubit() : super(const SessionState());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubSessionMessagesCubit extends Cubit<SessionMessagesState> implements SessionMessagesCubit {
  _StubSessionMessagesCubit() : super(const SessionMessagesState());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
