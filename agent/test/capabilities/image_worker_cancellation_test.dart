import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:sanad_agent/capabilities/image/image_policy.dart';
import 'package:sanad_agent/capabilities/image/image_worker.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:test/test.dart';

Uint8List _buildLarge16BitPng() {
  final image = img.Image(
    width: 1320,
    height: 2868,
    format: img.Format.uint16,
    numChannels: 3,
  );
  final data = (image.data as img.ImageDataUint16).data;
  final noisyValues = 620 * 1320 * 3;
  var state = 0x12345678;
  for (var i = 0; i < noisyValues && i < data.length; i++) {
    state = (state * 1664525 + 1013904223) & 0xffffffff;
    data[i] = (state >> 16) & 0xffff;
  }
  return Uint8List.fromList(img.encodePng(image, level: 6));
}

void main() {
  group('ImageWorker cancellation', () {
    late Uint8List largePng;
    late Uint8List smallJpeg;

    setUpAll(() {
      largePng = _buildLarge16BitPng();
      final small = img.Image(width: 8, height: 4, numChannels: 3);
      img.fill(small, color: img.ColorRgb8(10, 20, 30));
      smallJpeg = img.encodeJpg(small, quality: 90);
    });

    test('pre-cancelled token never spawns and throws cancellation', () async {
      final cancellation = ImageProcessingCancellation()..cancel();
      await expectLater(
        ImageWorker().process(
          smallJpeg,
          detail: ToolImageDetail.auto,
          cancellation: cancellation,
        ),
        throwsA(isA<ImageProcessingCancelled>()),
      );
    });

    test('cancellation during isolate spawn never leaks an unhandled error', () async {
      final gate = Completer<void>();
      final worker = ImageWorker(
        spawn: (entryPoint, message) async {
          await gate.future;
          return Isolate.spawn<List<Object>>(
            entryPoint,
            message,
            errorsAreFatal: true,
          );
        },
      );
      final cancellation = ImageProcessingCancellation();
      final zoneErrors = <Object>[];
      await runZonedGuarded(() async {
        final result = worker.process(
          largePng,
          detail: ToolImageDetail.auto,
          cancellation: cancellation,
        );
        final expectation = expectLater(
          result,
          throwsA(isA<ImageProcessingCancelled>()),
        );
        await Future<void>.delayed(Duration.zero);
        cancellation.cancel();
        await Future<void>.delayed(Duration.zero);
        gate.complete();
        await expectation;
      }, (error, stack) {
        zoneErrors.add(error);
      });
      await Future<void>.delayed(Duration.zero);
      expect(zoneErrors, isEmpty);
      final next = await worker.process(
        smallJpeg,
        detail: ToolImageDetail.auto,
      );
      expect(next, isA<ImagePolicySuccess>());
    });

    test('cancels queued and active jobs and releases permits', () async {
      final worker = ImageWorker(timeout: const Duration(seconds: 30));
      final activeOne = ImageProcessingCancellation();
      final activeTwo = ImageProcessingCancellation();
      final queued = ImageProcessingCancellation();

      final first = worker.process(
        largePng,
        detail: ToolImageDetail.auto,
        cancellation: activeOne,
      );
      final second = worker.process(
        largePng,
        detail: ToolImageDetail.auto,
        cancellation: activeTwo,
      );
      final third = worker.process(
        largePng,
        detail: ToolImageDetail.auto,
        cancellation: queued,
      );

      final queuedExpectation = expectLater(
        third,
        throwsA(isA<ImageProcessingCancelled>()),
      );
      queued.cancel();
      await queuedExpectation;

      final activeExpectation = expectLater(
        first,
        throwsA(isA<ImageProcessingCancelled>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 25));
      activeOne.cancel();
      await activeExpectation;

      final secondResult = await second;
      expect(secondResult, isA<ImagePolicySuccess>());
      expect(
        (secondResult as ImagePolicySuccess).width,
        lessThanOrEqualTo(ImagePolicy.detailMaxEdge(ToolImageDetail.auto)),
      );

      // Both permits are available again: two concurrent jobs both complete.
      final results = await Future.wait([
        worker.process(smallJpeg, detail: ToolImageDetail.auto),
        worker.process(smallJpeg, detail: ToolImageDetail.auto),
      ]);
      expect(results, everyElement(isA<ImagePolicySuccess>()));
    });
  });
}
