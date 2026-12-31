import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/bloc/appearance/appearance_state.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart' show kSupportedLocales;
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input_panel.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_status_bar.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/voice/presentation/bloc/voice_stream_cubit.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/file_extension_icon.dart';

import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_device_preferences_repository.dart';
import '../helpers/fake_device_repository.dart';
import '../helpers/fake_socket.dart';
import '../helpers/pump_app.dart' show FakeVoiceStreamCubit;

const _capability = Capability(
  supportsAttachments: true,
  attachmentMaxFileBytes: 5 * 1024 * 1024,
  attachmentMaxFilesPerMessage: 4,
  attachmentMaxTotalBytesPerMessage: 20 * 1024 * 1024,
);

final Uint8List _firstPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAEUlEQVR4nGN4dmIiVsQwtCQAQFCPwV8uYScAAAAASUVORK5CYII=',
);
final Uint8List _secondPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAEUlEQVR4nGOIzp+KFTEMLQkAO0ZXwQ0mfCkAAAAASUVORK5CYII=',
);

class _FakeAttachmentMediaLoader implements UserAttachmentMediaLoader {
  @override
  ViewImageMediaLoad loadAttachment({
    required UserMessageAttachment attachment,
    required String sessionId,
  }) => ViewImageMediaLoad(
    bytes: Future<Uint8List>.error(const FormatException('none')),
    cancel: () {},
  );
}

void main() {
  late FakeSanadSocketService socket;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late TestDeviceCubit agentCubit;
  late DeviceCapabilitiesStore capabilities;
  late DeviceConnectionCoordinator resolver;
  late FakeConversationRepository conversationRepository;
  late ConversationCacheStore cacheStore;
  late ConversationCacheRepository cacheRepository;
  late SessionCubit sessionCubit;
  late SessionMessagesCubit sessionMessagesCubit;
  late ConversationInputCubit inputCubit;
  late DeviceConfig agent;
  late GlobalKey boundaryKey;
  late ValueNotifier<DateTime> clock;

  Future<void> loadFonts() async {
    final cairo = FontLoader('Cairo');
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      cairo.addFont(rootBundle.load('assets/fonts/Cairo-$weight.ttf'));
    }
    await cairo.load();
    final materialIcons = FontLoader('MaterialIcons');
    materialIcons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await materialIcons.load();
    for (final family in ['MaterialSymbolsOutlined', 'MaterialSymbolsRounded', 'MaterialSymbolsSharp']) {
      final font = rootBundle.load('packages/material_symbols_icons/lib/fonts/$family.ttf');
      for (final registered in [family, 'packages/material_symbols_icons/$family']) {
        final loader = FontLoader(registered);
        loader.addFont(font);
        await loader.load();
      }
    }
  }

  setUpAll(loadFonts);

  setUp(() async {
    boundaryKey = GlobalKey();
    clock = ValueNotifier<DateTime>(DateTime.utc(2026, 1, 1, 12));
    socket = FakeSanadSocketService();
    socket.autoCapabilitiesPayload = const {
      'supports_workspaces': false,
      'supports_attachments': true,
      'workspace_required': false,
    };
    agentRepository = FakeDeviceRepository();
    agentClientRegistry = FakeDeviceClientRegistry();
    agentCubit = TestDeviceCubit(
      socketService: socket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    resolver = createTestResolver(cloudSocket: socket, localSocket: socket);
    capabilities = DeviceCapabilitiesStore(resolver);
    conversationRepository = FakeConversationRepository();
    cacheStore = ConversationCacheStore();
    cacheRepository = ConversationCacheRepository(cache: cacheStore, transport: conversationRepository);
    agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);
    agentRepository.seedAgents([agent], activeAgentId: agent.id);
    agentCubit.emitState(DeviceActive(activeAgent: agent, agents: [agent]));
    sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: socket,
      conversationRepository: conversationRepository,
    );
    sessionMessagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
      preferencesRepository: FakeDevicePreferencesRepository(),
    );
  });

  tearDown(() async {
    unawaited(inputCubit.close());
    clock.dispose();
    await sessionMessagesCubit.close();
    await sessionCubit.close();
    await agentCubit.close();
    capabilities.dispose();
    resolver.dispose();
    await conversationRepository.dispose();
    cacheStore.dispose();
    socket.dispose();
  });

  Future<void> pumpEvidence(
    WidgetTester tester, {
    required double width,
    required double height,
    Locale locale = const Locale('ar'),
    List<CanonicalEvent> messages = const [],
  }) async {
    inputCubit = ConversationInputCubit(
      messagesCubit: sessionMessagesCubit,
      attachmentMediaLoaderFor: (_) => _FakeAttachmentMediaLoader(),
    );
    sessionMessagesCubit.setNextMessagePreferences(providerId: 'provider-1', model: 'model-1');
    final theme = AppThemes.themeForStyle(AppThemeStyle.dark, fontFamily: AppFontFamily.cairo);
    final scheme = theme.colorScheme;
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = Size(width, height);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<ConversationCacheRepository>.value(value: cacheRepository),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider<VoiceStreamCubit>(create: (_) => FakeVoiceStreamCubit()),
            BlocProvider<DeviceCubit>.value(value: agentCubit),
            BlocProvider<DeviceCapabilitiesCubit>(
              create: (_) => DeviceCapabilitiesCubit(capabilities: capabilities, agentCubit: agentCubit),
            ),
            BlocProvider<SessionCubit>.value(value: sessionCubit),
            BlocProvider<SessionMessagesCubit>.value(value: sessionMessagesCubit),
            BlocProvider<ConversationInputCubit>.value(value: inputCubit),
          ],
          child: MaterialApp(
            locale: locale,
            theme: theme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: kSupportedLocales,
            home: Scaffold(
              backgroundColor: scheme.surface,
              body: Center(
                child: RepaintBoundary(
                  key: boundaryKey,
                  child: Container(
                    width: width,
                    height: height,
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topRight,
                        end: Alignment.bottomLeft,
                        colors: [Color(0xFF3A2F28), Color(0xFF2B2625), Color(0xFF1C2629)],
                        stops: [0, 0.45, 1],
                      ),
                    ),
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        BlocBuilder<ConversationInputCubit, ConversationInputState>(
                          buildWhen: (previous, current) =>
                              previous.draftAttachments.length != current.draftAttachments.length,
                          builder: (context, state) => ConversationStatusBar(
                            clock: clock,
                            messages: messages,
                            activityEligible: messages.isNotEmpty,
                            executionSnapshot: null,
                            attachmentCount: state.draftAttachments.length,
                          ),
                        ),
                        ConversationInputPanel(
                          sessionId: 'session-1',
                          showBlur: true,
                          onSendMessage: (text, {intent = MessageDeliveryIntent.auto, sendStamp}) {
                            unawaited(inputCubit.sendMessage(text, intent: intent, sendStamp: sendStamp));
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> addAttachment(WidgetTester tester, String name, Uint8List bytes) async {
    unawaited(
      inputCubit.addDraftAttachment(
        name: name,
        bytes: bytes,
        source: DraftAttachmentSource.picker,
        capability: _capability,
      ),
    );
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
  }

  Future<void> addMainPath(WidgetTester tester) async {
    await addAttachment(tester, 'photo.png', _firstPng);
    await addAttachment(tester, 'second.png', _secondPng);
    await addAttachment(tester, 'report.pdf', Uint8List.fromList(const [0x25, 0x50, 0x44, 0x46]));
  }

  Future<void> capture(WidgetTester tester, String? fileName) async {
    final evidenceDir = Platform.environment['SANAD_ATTACHMENT_EVIDENCE_DIR']?.trim();
    if (fileName == null || evidenceDir == null || evidenceDir.isEmpty) return;
    // Let SVG icons and Image.memory decodes finish outside fake time.
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pump();
    final boundary = boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2.0);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      final dir = Directory(evidenceDir);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      File('${dir.path}/$fileName').writeAsBytesSync(data!.buffer.asUint8List());
    });
  }

  CanonicalEvent workingEvent() => CanonicalEvent(
    id: 'reasoning-1',
    kind: EventKind.reasoning,
    text: 'أعمل على إنجاز طلبك…',
    status: EventStatus.running,
    timestamp: DateTime.utc(2026, 1, 1, 12),
  );

  for (final width in [402.0, 360.0]) {
    testWidgets(
      'two pictures and a PDF make three tiles and a ${width.toInt()} pt Arabic count',
      (tester) async {
        await pumpEvidence(tester, width: width, height: 340, messages: [workingEvent()]);
        await addMainPath(tester);

        final attachments = inputCubit.state.draftAttachments;
        expect(attachments, hasLength(3));
        for (final attachment in attachments) {
          expect(
            find.byKey(ValueKey('draft_attachment_${attachment.id}')),
            findsOneWidget,
          );
          expect(
            tester.getSize(find.byKey(ValueKey('draft_attachment_${attachment.id}'))),
            const Size(72, 72),
          );
        }
        final pdf = attachments.last;
        final pdfTile = find.byKey(ValueKey('draft_attachment_${pdf.id}'));
        final pdfIcon = find.descendant(of: pdfTile, matching: find.byType(FileExtensionIcon));
        expect(tester.widget<FileExtensionIcon>(pdfIcon).fileName, 'report.pdf');
        expect(tester.widget<FileExtensionIcon>(pdfIcon).size, 30);
        expect(find.descendant(of: pdfTile, matching: find.text('report.pdf')), findsOneWidget);
        expect(find.text('3 مرفقات'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Tiles start on the reading side: in Arabic the oldest tile is rightmost.
        final firstRect = tester.getRect(find.byKey(ValueKey('draft_attachment_${attachments[0].id}')));
        final secondRect = tester.getRect(find.byKey(ValueKey('draft_attachment_${attachments[1].id}')));
        expect(firstRect.right, greaterThan(secondRect.right));

        await capture(tester, width == 402 ? 'ar-402-main.png' : 'ar-360-main.png');

        await tester.tap(find.byKey(ValueKey('remove_attachment_${pdf.id}')));
        await tester.pump();
        expect(inputCubit.state.draftAttachments, hasLength(2));
        expect(find.text('مرفقان'), findsOneWidget);
        expect(find.byKey(ValueKey('draft_attachment_${pdf.id}')), findsNothing);
      },
      timeout: const Timeout(Duration(seconds: 60)),
    );
  }

  testWidgets(
    'wide desktop idle bar names the count',
    (tester) async {
      await pumpEvidence(tester, width: 1000, height: 400);
      await addMainPath(tester);
      expect(find.text('3 مرفقات'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await capture(tester, 'desktop-wide-main.png');
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  testWidgets(
    'uploading and failed tile states',
    (tester) async {
      await pumpEvidence(tester, width: 402, height: 400);
      await addAttachment(tester, 'photo.png', _firstPng);
      await addAttachment(tester, 'second.png', _secondPng);
      final gate = Completer<void>();
      conversationRepository.beforeAttachmentAdmission = () => gate.future;
      conversationRepository.failAttachmentAdmission = true;

      await tester.tap(find.byKey(const Key('send_message_btn')));
      await tester.pump();
      expect(inputCubit.state.draftAttachments.every((a) => a.status == DraftAttachmentStatus.uploading), isTrue);
      conversationRepository.lastAttachmentUploadProgress!(0, 0.65);
      await tester.pump();
      for (final attachment in inputCubit.state.draftAttachments) {
        expect(find.byKey(ValueKey('attachment_upload_progress_${attachment.id}')), findsOneWidget);
      }
      await capture(tester, 'ar-402-uploading.png');

      gate.complete();
      await tester.pump();
      await tester.pump();
      expect(inputCubit.state.draftAttachments.every((a) => a.status == DraftAttachmentStatus.failed), isTrue);
      expect(find.byKey(ValueKey('retry_attachment_${inputCubit.state.draftAttachments.first.id}')), findsOneWidget);
      await capture(tester, 'ar-402-failed.png');
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
