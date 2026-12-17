import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sanad_agent/capabilities/image/image_policy.dart';
import 'package:sanad_agent/capabilities/image/image_preparation.dart';
import 'package:sanad_agent/capabilities/image/image_worker.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/models/user_attachment.dart';
import 'package:sanad_agent/engine/adapters/image_preparation_context.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:test/test.dart';

final class _RecordingPreparation extends ImagePreparation {
  _RecordingPreparation({this.hold}) : super(worker: ImageWorker());

  final Completer<void>? hold;
  int prepareCalls = 0;
  bool failFirst = false;
  ImageProcessingCancellation? lastCancellation;

  @override
  Future<ImagePreparationResult> prepareBytes(
    Uint8List bytes, {
    required ToolImageDetail detail,
    ImageProcessingCancellation? cancellation,
    bool allowGifWireCompatibility = false,
  }) async {
    prepareCalls++;
    lastCancellation = cancellation;
    if (failFirst && prepareCalls == 1) {
      return const ImagePreparationFailure(
        code: ToolResultErrorCode.processingFailed,
        message: 'first attempt failed',
      );
    }
    final held = hold;
    if (held != null) await held.future;
    return ImagePreparationSuccess(
      PreparedImage.fromBytes(
        bytes: bytes,
        mimeType: 'image/png',
        width: 1,
        height: 1,
        detail: detail,
      ),
    );
  }
}

void main() {
  late Uint8List tinyPng;
  late Directory scratch;
  late AgentStateDatabase db;
  late AttachmentStore store;
  late UserAttachment attachment;

  setUp(() {
    final image = [
      0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d,
      0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1f, 0x15, 0xc4, 0x89, 0x00, 0x00, 0x00,
      0x0a, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9c, 0x63, 0x00, 0x01, 0x00, 0x00,
      0x05, 0x00, 0x01, 0x0d, 0x0a, 0x2d, 0xb4, 0x00, 0x00, 0x00, 0x00, 0x49,
      0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82,
    ];
    tinyPng = Uint8List.fromList(image);
    scratch = Directory.systemTemp.createTempSync('sanad-635-context-');
    db = AgentStateDatabase.inMemory();
    store = AttachmentStore(db, stateHome: scratch.path);
    final dir = Directory('${scratch.path}/attachments/att-1')
      ..createSync(recursive: true);
    File('${dir.path}/payload').writeAsBytesSync(tinyPng);
    attachment = UserAttachment(
      id: 'att-1',
      safeName: 'tiny.png',
      mimeType: 'image/png',
      sizeBytes: tinyPng.length,
      sha256: sha256.convert(tinyPng).toString(),
      kind: UserAttachmentKind.image,
      agentLocalReference: 'attachments/att-1/payload',
      mediaId: 'media-1',
    );
  });

  tearDown(() {
    db.dispose();
    if (scratch.existsSync()) scratch.deleteSync(recursive: true);
  });

  test('memoizes in-flight preparation once and keeps it across duplicates', () async {
    final preparation = _RecordingPreparation(hold: Completer<void>());
    final context = ImagePreparationContext(
      attachmentStore: store,
      generation: 1,
      preparation: preparation,
    );

    final first = context.prepareVerifiedAttachment(
      attachment,
      attachmentStore: store,
    );
    final second = context.prepareVerifiedAttachment(
      attachment,
      attachmentStore: store,
    );
    expect(identical(first, second), isTrue);
    for (var i = 0; i < 200 && preparation.prepareCalls == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(preparation.prepareCalls, 1);

    preparation.hold!.complete();
    final a = await first;
    final b = await second;
    expect(identical(a, b), isTrue);
    expect(a.base64, base64Encode(tinyPng));
    expect(a.dataUri, 'data:image/png;base64,${base64Encode(tinyPng)}');
    expect(a.base64.length, lessThanOrEqualTo(ImagePolicy.maxBase64Chars));

    final third = await context.prepareVerifiedAttachment(
      attachment,
      attachmentStore: store,
    );
    expect(identical(a, third), isTrue);
    expect(preparation.prepareCalls, 1);

    context.dispose();
    expect(context.isDisposed, isTrue);
    expect(preparation.lastCancellation?.isCancelled, isTrue);
  });

  test('cold context prepares again and conflicting claims fail closed', () async {
    final prepOne = _RecordingPreparation();
    final firstContext = ImagePreparationContext(
      attachmentStore: store,
      generation: 1,
      preparation: prepOne,
    );
    await firstContext.prepareVerifiedAttachment(
      attachment,
      attachmentStore: store,
    );
    firstContext.dispose();

    final prepTwo = _RecordingPreparation();
    final secondContext = ImagePreparationContext(
      attachmentStore: store,
      generation: 2,
      preparation: prepTwo,
    );
    await secondContext.prepareVerifiedAttachment(
      attachment,
      attachmentStore: store,
    );
    expect(prepOne.prepareCalls, 1);
    expect(prepTwo.prepareCalls, 1);

    final conflicting = UserAttachment(
      id: attachment.id,
      safeName: attachment.safeName,
      mimeType: attachment.mimeType,
      sizeBytes: attachment.sizeBytes + 1,
      sha256: attachment.sha256,
      kind: attachment.kind,
      agentLocalReference: attachment.agentLocalReference,
      mediaId: attachment.mediaId,
    );
    expect(
      () => secondContext.prepareVerifiedAttachment(
        conflicting,
        attachmentStore: store,
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('Conflicting attachment claims'),
        ),
      ),
    );

    expect(
      () => secondContext.prepareVerifiedAttachment(
        attachment,
        attachmentStore: null,
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('bound to one verified attachment store'),
        ),
      ),
    );
    secondContext.dispose();
  });

  test('failed preparation is not memoized and retries on next call', () async {
    final preparation = _RecordingPreparation()..failFirst = true;
    final context = ImagePreparationContext(
      attachmentStore: store,
      generation: 1,
      preparation: preparation,
    );
    await expectLater(
      context.prepareVerifiedAttachment(attachment, attachmentStore: store),
      throwsA(isA<ImagePreparationException>()),
    );
    final image = await context.prepareVerifiedAttachment(
      attachment,
      attachmentStore: store,
    );
    expect(preparation.prepareCalls, 2);
    expect(image.mimeType, 'image/png');
    context.dispose();
  });

  test('cancel and dispose reject late results and block reuse', () async {
    final hold = Completer<void>();
    final preparation = _RecordingPreparation(hold: hold);
    final context = ImagePreparationContext(
      attachmentStore: store,
      generation: 1,
      preparation: preparation,
    );
    final pending = context.prepareVerifiedAttachment(
      attachment,
      attachmentStore: store,
    );
    await Future<void>.delayed(Duration.zero);
    final expectation = expectLater(
      pending,
      throwsA(isA<ImageProcessingCancelled>()),
    );
    context.cancel();
    hold.complete();
    await expectation;
    expect(context.cancellation.isCancelled, isTrue);

    context.dispose();
    expect(
      () => context.prepareVerifiedAttachment(attachment, attachmentStore: store),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('disposed'),
        ),
      ),
    );
  });
}
