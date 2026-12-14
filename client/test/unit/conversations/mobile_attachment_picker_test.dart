import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/media/mobile_attachment_picker.dart';

void main() {
  XFile photo(String name) => XFile.fromData(Uint8List.fromList([1, 2, 3]), name: name);

  setUp(MobileAttachmentPicker.resetLostCaptureState);

  test('camera source returns one file and nothing when the capture is cancelled', () async {
    final captured = photo('camera.jpg');
    final picker = MobileAttachmentPicker(pickCamera: () async => captured);

    expect(await picker.pickFromCamera(), [captured]);

    final cancelled = MobileAttachmentPicker(pickCamera: () async => null);
    expect(await cancelled.pickFromCamera(), isEmpty);
  });

  test('gallery source returns every chosen file in order', () async {
    final first = photo('one.jpg');
    final second = photo('two.png');
    final picker = MobileAttachmentPicker(pickGallery: () async => [first, second]);

    expect(await picker.pickFromGallery(), [first, second]);
  });

  test('a lost capture is delivered once and never re-read from the platform', () async {
    var reads = 0;
    final recovered = photo('recovered.jpg');
    final picker = MobileAttachmentPicker(
      recoverCapture: () async {
        reads += 1;
        return [recovered];
      },
    );

    expect(await picker.recoverLostCapture(), [recovered]);
    expect(await picker.recoverLostCapture(), isEmpty);
    expect(await MobileAttachmentPicker().recoverLostCapture(), isEmpty);
    expect(reads, 1);
  });

  test('a failed capture recovery stays quiet instead of failing the attach flow', () async {
    final picker = MobileAttachmentPicker(
      recoverCapture: () async => throw StateError('platform channel missing'),
    );

    expect(await picker.recoverLostCapture(), isEmpty);
  });
}
