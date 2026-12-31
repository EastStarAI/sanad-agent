import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:sanad_agent/capabilities/image/image_policy.dart';
import 'package:sanad_agent/capabilities/image/image_worker.dart';
import 'package:sanad_agent/capabilities/runtime/workspace_path_resolver.dart';
import 'package:sanad_agent/capabilities/runtime/workspace_tools/local_file_link.dart';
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
    late File storeImage;
    late int reads;
    late List<String> readPaths;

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
      storeImage = File('${root.path}/attachments/id1/payload.bin')
        ..createSync(recursive: true)
        ..writeAsBytesSync(imageBytes);
      reads = 0;
      readPaths = [];
    });

    tearDown(() => root.delete(recursive: true));

    ViewImageHandler handler({_FakeImageWorker? worker}) => ViewImageHandler(
      const WorkspacePathResolver(),
      imageWorker: worker ?? _FakeImageWorker(),
      readBytes: (path) async {
        reads++;
        readPaths.add(path);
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
        // The encoded and localhost forms open; a raw link carrying a
        // literal lone `%` is a malformed escape and is refused below.
        for (final link in [
          encoded,
          encoded.replaceFirst('file://', 'FILE://localhost'),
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

      test('reach exactly the target of the once-decoded plain path', () async {
        final bytes = internalImage.readAsBytesSync();
        // Same-named files, so a wrong target still opens and is caught.
        for (final path in [
          '${root.path}/same.png',
          '${workspace.path}/same.png',
          '${workspace.path}/nested/same.png',
          '${workspace.path}/a%20b.png',
          '${workspace.path}/a b.png',
          '${external.path}/same.png',
        ]) {
          File(path)
            ..createSync(recursive: true)
            ..writeAsBytesSync(bytes);
        }
        Directory('${workspace.path}/nested/deep').createSync();
        Link('${workspace.path}/linked').createSync(external.path);
        final w = workspace.path;
        for (final (link, plain, target, asks) in [
          // An encoded separator before a parent segment.
          (
            'file://$w/nested%2Fdeep/../same.png',
            '$w/nested/deep/../same.png',
            '$w/nested/same.png',
            false,
          ),
          (
            'file://${root.path}/workspace%2Fnested/../same.png',
            '${root.path}/workspace/nested/../same.png',
            '$w/same.png',
            false,
          ),
          (
            'file://$w/nested%2F..%2F../external%2fsame.png',
            '$w/nested/../../external/same.png',
            '${external.path}/same.png',
            true,
          ),
          // A percent escape in the name itself is decoded only once.
          ('file://$w/a%2520b.png', '$w/a%20b.png', '$w/a%20b.png', false),
          // Symlinks, directly and through parent segments.
          (
            'file://$w/linked%2Fsame.png',
            '$w/linked/same.png',
            '${external.path}/same.png',
            true,
          ),
          (
            'file://$w/linked%2Fx/../../same.png',
            '$w/linked/x/../../same.png',
            '$w/same.png',
            false,
          ),
        ]) {
          final canonical = File(target).resolveSymbolicLinksSync();
          for (final deny in [false, true]) {
            for (final input in [link, plain]) {
              readPaths = [];
              final (result, asked) = await view(input, deny: deny);
              final refused = asks && deny;
              expect(asked, asks ? [canonical] : isEmpty, reason: input);
              expect(
                result.errorCode,
                refused ? ToolResultErrorCode.permissionDenied : isNull,
                reason: input,
              );
              expect(readPaths, refused ? isEmpty : [canonical], reason: input);
            }
          }
        }
      });

      test('honor exactly the attachment grant', () async {
        Future<ToolExecutionResult> viewGranted(String link) =>
            handler().executeResult(
              {'path': link},
              workspacePath: null,
              admittedAttachmentPaths: [storeImage.path],
              authorizeExternal: (path, arguments, context) async =>
                  fail('attachment scope must not ask'),
              context: supportedContext,
            );
        final granted = await viewGranted('${Uri.file(storeImage.path)}');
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
          'file://localhost',
          'file://localhost.example${internalImage.path}',
          'file://${internalImage.path}?x=1',
          'file://${internalImage.path}#part',
          'file://${internalImage.path}%00',
          'file:///%FF',
          'file://${internalImage.path.replaceFirst('inside.bin', '100%/inside.bin')}',
          'file://${internalImage.path.replaceFirst('inside.bin', '%zz/inside.bin')}',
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
            localPathFromFileLink(link, windows: true);
        expect(windowsPath('file:///C:/My%20Pics/a.png'), 'C:/My Pics/a.png');
        expect(windowsPath('file://localhost/c%3A/a.png'), 'c:/a.png');
        expect(windowsPath('file:///C:/a%5Cb/../c.png'), r'C:/a\b/../c.png');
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
          {'path': storeImage.path},
          workspacePath: null,
          admittedAttachmentPaths: [storeImage.path],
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
          admittedAttachmentPaths: [storeImage.path],
          authorizeExternal: (path, arguments, context) async {},
          context: supportedContext,
        );
        expect(denied.errorCode, ToolResultErrorCode.permissionDenied);
        expect(reads, 0);
      },
    );

    test(
      'an admitted payload replaced by a link or a folder is not available',
      () async {
        Future<ToolExecutionResult> viewStore() => handler().executeResult(
          {'path': storeImage.path},
          workspacePath: null,
          admittedAttachmentPaths: [storeImage.path],
          authorizeExternal: (path, arguments, context) async =>
              fail('replaced payload must not ask or read'),
          context: supportedContext,
        );
        storeImage.deleteSync();
        Link(storeImage.path).createSync(externalImage.path);
        reads = 0;
        final linked = await viewStore();
        expect(linked.errorCode, ToolResultErrorCode.notFound);
        expect(linked.displayText, contains('Attachment is not available'));
        expect(reads, 0);

        Link(storeImage.path).deleteSync();
        Directory(storeImage.path).createSync();
        final inside = File('${storeImage.path}/inside.bin');
        inside.writeAsBytesSync(internalImage.readAsBytesSync());
        final folder = await viewStore();
        expect(folder.errorCode, ToolResultErrorCode.notFound);
        expect(folder.displayText, contains('Attachment is not available'));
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
