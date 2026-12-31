import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:sanad_agent/capabilities/image/image_policy.dart';
import 'package:sanad_agent/capabilities/image/image_worker.dart';
import 'package:sanad_agent/capabilities/runtime/workspace_path_resolver.dart';
import 'package:sanad_agent/capabilities/runtime/workspace_tools/view_image_handler.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/provider_runtime/route_capability_resolver.dart';
import 'package:test/test.dart';

final class _FakeImageWorker extends ImageWorker {
  _FakeImageWorker({this.failure});

  final ImagePolicyFailure? failure;

  @override
  Future<ImagePolicyResult> process(
    Uint8List bytes, {
    required ToolImageDetail detail,
    ImageProcessingCancellation? cancellation,
    String? sourceMimeType,
  }) async =>
      failure ??
      ImagePolicySuccess(
        bytes: Uint8List.fromList([0xff, 0xd8, 0xff, 0xd9]),
        mimeType: 'image/jpeg',
        width: 4,
        height: 2,
      );
}

void main() {
  group('ViewImageHandler', () {
    late Directory root;
    late Directory workspace;
    late Directory external;
    late File internalImage;
    late File externalImage;
    late int reads;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('view-image-handler-test');
      workspace = Directory('${root.path}/workspace')..createSync();
      external = Directory('${root.path}/external')..createSync();
      final imageBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
        'z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
      );
      internalImage = File('${workspace.path}/inside.bin')
        ..writeAsBytesSync(imageBytes);
      externalImage = File('${external.path}/outside.bin')
        ..writeAsBytesSync(imageBytes);
      reads = 0;
    });

    tearDown(() => root.delete(recursive: true));

    ViewImageHandler handler({_FakeImageWorker? worker}) => ViewImageHandler(
      const WorkspacePathResolver(),
      imageWorker: worker ?? _FakeImageWorker(),
      readBytes: (path) async {
        reads++;
        return File(path).readAsBytes();
      },
    );

    final supportedContext = ToolContext(
      sessionId: 'test-session',
      imageSupport: RouteImageSupport.supported,
    );

    test(
      'returns safe text then truthful image for an internal path',
      () async {
        var approvalCalled = false;
        final result = await handler().executeResult(
          {'path': 'inside.bin'},
          workspacePath: workspace.path,
          admittedAttachmentPaths: const [],
          authorizeExternal: (path, arguments, context) async {
            approvalCalled = true;
          },
          context: supportedContext,
        );

        expect(result.isError, isFalse);
        expect(result.blocks, [isA<ToolTextBlock>(), isA<ToolImageBlock>()]);
        expect(result.displayText, contains('4×2'));
        expect(result.displayText, isNot(contains(workspace.path)));
        expect(approvalCalled, isFalse);
        expect(reads, 1);
      },
    );

    test(
      'authorizes the canonical external target before reading bytes',
      () async {
        var authorizedPath = '';
        final result = await handler().executeResult(
          {'path': externalImage.path, 'detail': 'high'},
          workspacePath: workspace.path,
          admittedAttachmentPaths: const [],
          authorizeExternal: (path, arguments, context) async {
            expect(reads, 0);
            authorizedPath = path;
          },
          context: supportedContext,
        );

        expect(result.isError, isFalse);
        expect(authorizedPath, externalImage.resolveSymbolicLinksSync());
        expect(reads, 1);
      },
    );

    group('local file links', () {
      Future<(ToolExecutionResult, List<String>)> view(
        String path, {
        bool deny = false,
      }) async {
        final asked = <String>[];
        final result = await handler().executeResult(
          {'path': path},
          workspacePath: workspace.path,
          admittedAttachmentPaths: const [],
          authorizeExternal: (path, arguments, context) async {
            asked.add(path);
            if (deny) throw Exception('denied');
          },
          context: supportedContext,
        );
        return (result, asked);
      }

      test('open the same workspace file as the plain path', () async {
        // Arabic letters, a space and a literal percent sign.
        final image = File(
          '${workspace.path}/\u0635\u0648\u0631\u0629 100%.png',
        )..writeAsBytesSync(internalImage.readAsBytesSync());
        final encoded = Uri.file(image.path).toString();
        for (final link in [
          encoded,
          encoded.replaceFirst('file://', 'FILE://localhost'),
          'file://${image.path}',
        ]) {
          final (result, asked) = await view(link);
          expect(result.isError, isFalse, reason: link);
          expect(asked, isEmpty, reason: link);
        }
      });

      test('outside the workspace ask or refuse like the plain path', () async {
        final canonical = externalImage.resolveSymbolicLinksSync();
        for (final link in [
          Uri.file(externalImage.path).toString(),
          'file://${workspace.path}/../external/outside.bin',
          'file://${workspace.path}/%2e%2e/external/outside.bin',
          'file://${workspace.path}/%2E%2E%2Fexternal%2Foutside.bin',
        ]) {
          final (allowed, asked) = await view(link);
          expect(allowed.isError, isFalse, reason: link);
          expect(asked, [canonical], reason: link);

          reads = 0;
          final (denied, askedAgain) = await view(link, deny: true);
          expect(denied.errorCode, ToolResultErrorCode.permissionDenied);
          expect(askedAgain, [canonical], reason: link);
          expect(reads, 0, reason: link);
        }
      });

      test('honor exactly the attachment grant', () async {
        Future<ToolExecutionResult> viewGranted(String link) =>
            handler().executeResult(
              {'path': link},
              workspacePath: null,
              admittedAttachmentPaths: [externalImage.path],
              authorizeExternal: (path, arguments, context) async =>
                  fail('attachment scope must not ask'),
              context: supportedContext,
            );
        final granted = await viewGranted('${Uri.file(externalImage.path)}');
        expect(granted.isError, isFalse);
        final other = await viewGranted('${Uri.file(internalImage.path)}');
        expect(other.errorCode, ToolResultErrorCode.permissionDenied);
      });

      test('with another host or no usable path are refused', () async {
        for (final link in [
          'file://server${internalImage.path}',
          'file://user@localhost${internalImage.path}',
          'file://localhost:80${internalImage.path}',
          'file://',
          'file://${internalImage.path}?x=1',
          'file://${internalImage.path}#part',
          'file://${internalImage.path}%00',
          'file:///%FF',
          'http://example.test/image.png',
          'data:image/png;base64,AAAA',
        ]) {
          final (result, asked) = await view(link);
          expect(
            result.errorCode,
            ToolResultErrorCode.invalidInput,
            reason: link,
          );
          expect(asked, isEmpty, reason: link);
        }
        expect(reads, 0);
      });

      test('use the Windows drive form and refuse a network share', () {
        String? windowsPath(String link) =>
            ViewImageHandler.localPathFromFileLink(link, windows: true);
        expect(windowsPath('file:///C:/My%20Pics/a.png'), 'C:/My Pics/a.png');
        expect(windowsPath('file://localhost/c%3A/a.png'), 'c:/a.png');
        expect(windowsPath('file:////server/share/a.png'), isNull);
        expect(windowsPath('file:///%5C%5Cserver/share/a.png'), isNull);
        expect(windowsPath('file://server/share/a.png'), isNull);
      });
    });

    test('denial and symlink escape fail before byte read', () async {
      final link = Link('${workspace.path}/linked-image')
        ..createSync(externalImage.path);
      var approvalPath = '';
      final result = await handler().executeResult(
        {'path': link.path},
        workspacePath: workspace.path,
        admittedAttachmentPaths: const [],
        authorizeExternal: (path, arguments, context) async {
          approvalPath = path;
          throw Exception('denied');
        },
        context: supportedContext,
      );

      expect(approvalPath, externalImage.resolveSymbolicLinksSync());
      expect(result.isError, isTrue);
      expect(result.errorCode, ToolResultErrorCode.permissionDenied);
      expect(result.blocks, everyElement(isA<ToolTextBlock>()));
      expect(reads, 0);
    });

    test(
      'attachment-only scope allows exactly the canonical granted file',
      () async {
        final granted = await handler().executeResult(
          {'path': externalImage.path},
          workspacePath: null,
          admittedAttachmentPaths: [externalImage.path],
          authorizeExternal: (path, arguments, context) async =>
              fail('attachment grants must not request workspace approval'),
          context: supportedContext,
        );
        expect(granted.isError, isFalse);
        expect(reads, 1);

        reads = 0;
        final sibling = File('${external.path}/sibling.bin')
          ..writeAsBytesSync(internalImage.readAsBytesSync());
        final denied = await handler().executeResult(
          {'path': sibling.path},
          workspacePath: null,
          admittedAttachmentPaths: [externalImage.path],
          authorizeExternal: (path, arguments, context) async {},
          context: supportedContext,
        );
        expect(denied.errorCode, ToolResultErrorCode.permissionDenied);
        expect(reads, 0);
      },
    );

    test(
      'rejects remote, invalid detail, directory, and worker failures',
      () async {
        for (final arguments in [
          {'path': 'https://example.test/image.png'},
          {'path': internalImage.path, 'detail': 'maximum'},
        ]) {
          final result = await handler().executeResult(
            arguments,
            workspacePath: workspace.path,
            admittedAttachmentPaths: const [],
            authorizeExternal: (path, arguments, context) async {},
            context: supportedContext,
          );
          expect(result.errorCode, ToolResultErrorCode.invalidInput);
        }

        final directoryResult = await handler().executeResult(
          {'path': workspace.path},
          workspacePath: workspace.path,
          admittedAttachmentPaths: const [],
          authorizeExternal: (path, arguments, context) async {},
          context: supportedContext,
        );
        expect(directoryResult.errorCode, ToolResultErrorCode.invalidInput);

        final failed =
            await handler(
              worker: _FakeImageWorker(
                failure: const ImagePolicyFailure(
                  code: ToolResultErrorCode.unsupportedFormat,
                  message: 'Unsupported image.',
                ),
              ),
            ).executeResult(
              {'path': internalImage.path},
              workspacePath: workspace.path,
              admittedAttachmentPaths: const [],
              authorizeExternal: (path, arguments, context) async {},
              context: supportedContext,
            );
        expect(failed.errorCode, ToolResultErrorCode.unsupportedFormat);
        expect(failed.blocks, everyElement(isA<ToolTextBlock>()));
      },
    );

    test(
      'unsupported image capability returns typed error without reading bytes',
      () async {
        final context = ToolContext(
          sessionId: 'test-session',
          imageSupport: RouteImageSupport.unsupported,
        );
        final result = await handler().executeResult(
          {'path': internalImage.path},
          workspacePath: workspace.path,
          admittedAttachmentPaths: const [],
          authorizeExternal: (path, arguments, context) async {},
          context: context,
        );

        expect(result.isError, isTrue);
        expect(result.errorCode, ToolResultErrorCode.executionFailed);
        expect(
          result.displayText,
          'Image inspection is not supported because the active model route does not support image input.',
        );
        expect(result.blocks.whereType<ToolImageBlock>(), isEmpty);
        expect(reads, 0);
      },
    );

    test(
      'unknown image capability returns actionable config guidance without reading bytes',
      () async {
        final context = ToolContext(
          sessionId: 'test-session',
          imageSupport: RouteImageSupport.unknown,
        );
        final result = await handler().executeResult(
          {'path': internalImage.path},
          workspacePath: workspace.path,
          admittedAttachmentPaths: const [],
          authorizeExternal: (path, arguments, context) async {},
          context: context,
        );

        expect(result.isError, isTrue);
        expect(result.errorCode, ToolResultErrorCode.executionFailed);
        expect(
          result.displayText,
          'Image inspection is unavailable because image input capability is unknown for the active model route. Specify supports_image_input in config.yaml under model_capabilities.',
        );
        expect(result.blocks.whereType<ToolImageBlock>(), isEmpty);
        expect(reads, 0);
      },
    );

    test('missing context defaults to unknown capability', () async {
      final result = await handler().executeResult(
        {'path': internalImage.path},
        workspacePath: workspace.path,
        admittedAttachmentPaths: const [],
        authorizeExternal: (path, arguments, context) async {},
        context: null,
      );

      expect(result.isError, isTrue);
      expect(result.errorCode, ToolResultErrorCode.executionFailed);
      expect(
        result.displayText,
        'Image inspection is unavailable because image input capability is unknown for the active model route. Specify supports_image_input in config.yaml under model_capabilities.',
      );
      expect(result.blocks.whereType<ToolImageBlock>(), isEmpty);
      expect(reads, 0);
    });
  });
}
