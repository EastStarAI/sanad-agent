import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:image/image.dart' as img;
import 'package:sanad_agent/capabilities/image/image_worker.dart';
import 'package:sanad_agent/capabilities/runtime/workspace_path_resolver.dart';
import 'package:sanad_agent/capabilities/runtime/workspace_tools/view_image_handler.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/system/screenshot_tool.dart';
import 'package:sanad_agent/core/provider_runtime/route_capability_resolver.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/infrastructure/platform/automation_service_interface.dart';
import 'package:test/test.dart';

final class _GateSpawner {
  _GateSpawner();

  final gate = Completer<void>();
  final started = Completer<void>();
  int spawns = 0;

  Future<Isolate> spawn(
    void Function(List<Object>) entryPoint,
    List<Object> message,
  ) async {
    spawns++;
    if (!started.isCompleted) started.complete();
    await gate.future;
    return Isolate.spawn<List<Object>>(
      entryPoint,
      message,
      errorsAreFatal: true,
    );
  }
}

final class _FakeAutomationService implements AutomationServiceInterface {
  _FakeAutomationService(this.screenshotBytes);

  final List<int> screenshotBytes;

  @override
  Future<bool> checkPermissions() async => true;

  @override
  Future<bool> requestPermissions() async => true;

  @override
  Future<List<int>> takeScreenshot() async => screenshotBytes;

  @override
  Future<void> simulateMouse({
    required String action,
    int? x,
    int? y,
    int? dx,
    int? dy,
  }) async {}

  @override
  Future<void> simulateKeyboard({
    required String action,
    String? text,
    List<String>? keys,
  }) async {}
}

RunCancellationScope _scope() => RunCancellationScope(
  sessionId: 'session-tool-stop',
  runId: 'run-tool-stop',
  workItemId: 'work-tool-stop',
  generation: 1,
);

void main() {
  late Directory root;
  late Directory workspace;
  late List<int> pngBytes;

  setUp(() {
    root = Directory.systemTemp.createTempSync('tool-image-cancel-');
    workspace = Directory('${root.path}/workspace')..createSync();
    final image = img.Image(width: 64, height: 32, numChannels: 3);
    img.fill(image, color: img.ColorRgb8(20, 40, 60));
    pngBytes = img.encodePng(image);
    File('${workspace.path}/image.png').writeAsBytesSync(pngBytes);
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('view_image propagates Stop cancellation instead of a policy failure', () async {
    final gated = _GateSpawner();
    final worker = ImageWorker(spawn: gated.spawn);
    final handler = ViewImageHandler(
      const WorkspacePathResolver(),
      imageWorker: worker,
    );
    final scope = _scope();
    final future = handler.executeResult(
      {'path': 'image.png'},
      workspacePath: workspace.path,
      admittedAttachmentPaths: const [],
      authorizeExternal: (_, _, _) async {},
      context: ToolContext(
        sessionId: scope.sessionId,
        imageSupport: RouteImageSupport.supported,
        cancellationScope: scope,
      ),
    );
    await gated.started.future.timeout(const Duration(seconds: 5));
    final expectation = expectLater(
      future,
      throwsA(isA<ImageProcessingCancelled>()),
    );
    await scope.cancel();
    gated.gate.complete();
    await expectation;
  });

  test('view_image with an already stopped run never spawns image work', () async {
    final gated = _GateSpawner();
    final worker = ImageWorker(spawn: gated.spawn);
    final handler = ViewImageHandler(
      const WorkspacePathResolver(),
      imageWorker: worker,
    );
    final scope = _scope()..invalidate();
    await expectLater(
      handler.executeResult(
        {'path': 'image.png'},
        workspacePath: workspace.path,
        admittedAttachmentPaths: const [],
        authorizeExternal: (_, _, _) async {},
        context: ToolContext(
          sessionId: scope.sessionId,
          imageSupport: RouteImageSupport.supported,
          cancellationScope: scope,
        ),
      ),
      throwsA(isA<ImageProcessingCancelled>()),
    );
    expect(gated.spawns, 0);
  });

  test('system_screenshot propagates Stop cancellation instead of text fallback', () async {
    final gated = _GateSpawner();
    final worker = ImageWorker(spawn: gated.spawn);
    final tool = ScreenshotTool(
      automationService: _FakeAutomationService(pngBytes),
      imageWorker: worker,
      screenshotDirectory: Directory('${root.path}/captures')..createSync(),
    );
    final scope = _scope();
    final future = tool.executeResult(
      const {},
      context: ToolContext(
        sessionId: scope.sessionId,
        imageSupport: RouteImageSupport.supported,
        cancellationScope: scope,
      ),
    );
    await gated.started.future.timeout(const Duration(seconds: 5));
    final expectation = expectLater(
      future,
      throwsA(isA<ImageProcessingCancelled>()),
    );
    await scope.cancel();
    gated.gate.complete();
    await expectation;
  });
}
