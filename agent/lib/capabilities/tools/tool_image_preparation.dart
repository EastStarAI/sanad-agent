import 'dart:typed_data';

import '../../core/models/tool_execution_result.dart';
import '../../engine/runtime/run_cancellation_scope.dart';
import '../image/image_preparation.dart';
import '../image/image_worker.dart';
import 'base_tool.dart';

/// Shared bridge from a tool run's [ToolContext.cancellationScope] to the image
/// preparation cancellation token. Stop cancels queued or active isolate work
/// and propagates as [ImageProcessingCancelled], never a policy failure.
Future<ImagePreparationResult> prepareToolImageBytes({
  required ImagePreparation preparation,
  required Uint8List bytes,
  required ToolImageDetail detail,
  ToolContext? context,
  bool preserveBytes = false,
}) async {
  final scope = context?.cancellationScope;
  final cancellation = ImageProcessingCancellation();
  RunCancellationResourceHandle? registration;
  if (scope != null) {
    if (!scope.isPublicationOpen) {
      throw const ImageProcessingCancelled();
    }
    registration = scope.register('tool_image_preparation', () async {
      cancellation.cancel();
    });
    if (!scope.isPublicationOpen) {
      cancellation.cancel();
    }
  }
  try {
    if (cancellation.isCancelled) {
      throw const ImageProcessingCancelled();
    }
    return await (preserveBytes
        ? preparation.prepareSourceBytes(bytes, cancellation: cancellation)
        : preparation.prepareBytes(
            bytes,
            detail: detail,
            cancellation: cancellation,
          ));
  } finally {
    registration?.release();
  }
}
