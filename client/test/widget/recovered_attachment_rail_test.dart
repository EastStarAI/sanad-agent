import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart' show kSupportedLocales;
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_draft.dart';
import 'package:sanad_client/features/conversations/domain/models/recovered_draft_attachment.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_attachment_rail.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../helpers/composer_conversation_scope.dart';
import '../helpers/fake_conversation_repository.dart';

void main() {
  late ConversationCacheStore store;
  late ConversationCacheRepository cacheRepository;
  late FakeConversationRepository transport;
  late StubSessionMessagesCubit messagesCubit;
  late ConversationInputCubit inputCubit;

  RecoveredDraftAttachment recovered({
    required String id,
    required bool restorable,
    required int order,
  }) => RecoveredDraftAttachment(
    stopRequestId: 'stop-1',
    grantId: restorable ? 'grant-1' : '',
    actorToken: restorable ? 'owner-1' : '',
    actorKind: restorable ? RecoveredAttachmentActor.owner : null,
    attachmentId: id,
    safeName: '$id.pdf',
    mimeType: 'application/pdf',
    kind: 'file',
    byteSize: 2048,
    order: order,
  );

  setUp(() {
    store = ConversationCacheStore();
    transport = FakeConversationRepository();
    cacheRepository = ConversationCacheRepository(
      cache: store,
      transport: transport,
    );
    messagesCubit = StubSessionMessagesCubit();
    inputCubit = ConversationInputCubit(
      messagesCubit: messagesCubit,
      conversationCacheRepository: cacheRepository,
    );
    store.setSessionDraft(
      'agent-1',
      'session-1',
      ConversationDraft(
        text: 'explain this file',
        workspaceId: null,
        providerId: null,
        model: null,
        thinkingMode: null,
        permissionMode: null,
        recoveredAttachments: [
          recovered(id: 'att-1', restorable: true, order: 1),
          recovered(id: 'att-2', restorable: false, order: 2),
        ],
        updatedAt: DateTime.utc(2026, 7, 15),
      ),
    );
    inputCubit.setDraftScope(deviceId: 'agent-1', sessionId: 'session-1');
  });

  tearDown(() async {
    await inputCubit.close();
    await messagesCubit.close();
    await transport.dispose();
    store.dispose();
  });

  Future<void> pumpRail(WidgetTester tester) async {
    await tester.pumpWidget(
      BlocProvider<ConversationInputCubit>.value(
        value: inputCubit,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: kSupportedLocales,
          home: Scaffold(
            body: BlocBuilder<ConversationInputCubit, dynamic>(
              bloc: inputCubit,
              builder: (context, _) => ComposerAttachmentRail(
                attachments: const [],
                recovered: inputCubit.state.recoveredAttachments,
                error: inputCubit.state.attachmentError,
                borderColor: Colors.grey,
                dimTextColor: Colors.black54,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('renders restored files with their state and no bytes', (tester) async {
    await pumpRail(tester);

    expect(find.byKey(const ValueKey('recovered_attachment_att-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('recovered_attachment_att-2')), findsOneWidget);
    expect(find.textContaining('Restored'), findsOneWidget);
    expect(find.textContaining('Not restored'), findsOneWidget);
    expect(find.text('att-1.pdf'), findsOneWidget);
    // A restored file never renders an image or reads a local handle.
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('removing a restored file drops only that file', (tester) async {
    await pumpRail(tester);

    await tester.tap(
      find.byKey(const ValueKey('remove_recovered_attachment_att-1')),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('recovered_attachment_att-1')), findsNothing);
    expect(find.byKey(const ValueKey('recovered_attachment_att-2')), findsOneWidget);
    expect(
      store.sessionDraft('agent-1', 'session-1')?.recoveredAttachments
          .map((row) => row.attachmentId)
          .toList(),
      ['att-2'],
    );
    expect(store.sessionDraft('agent-1', 'session-1')?.text, 'explain this file');
  });
}
