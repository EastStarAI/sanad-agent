import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_container.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_helpers.dart';

/// Driver-only file attach hook (`ext.sanad_client.attach`).
///
/// Registered from `driver_main.dart` only. It feeds local file paths into the
/// mounted composer through the same [ComposerContainer.attachFiles] entry the
/// picker uses, so the normal draft, attachment, and upload flow runs
/// unchanged. Nothing here is imported by the release `main.dart`.
const String _composerAttachmentKey = 'composer_add_attachment';

/// Typed outcome of one driver attach request.
class DriverAttachOutcome {
  const DriverAttachOutcome({
    required this.ok,
    this.error,
    this.limit,
    required this.requested,
    required this.admitted,
    required this.alreadyPresent,
    required this.pathTokens,
    required this.names,
  });

  final bool ok;
  final String? error;
  final int? limit;
  final int requested;
  final int admitted;
  final int alreadyPresent;
  final int pathTokens;
  final List<String> names;

  Map<String, Object?> toJson() => {
    'status': ok ? 'ok' : 'error',
    if (!ok) 'error': error,
    if (limit != null) 'limit': limit,
    'requested': requested,
    'admitted': admitted,
    'already_present': alreadyPresent,
    'path_tokens': pathTokens,
    'names': names,
  };
}

DriverAttachOutcome _failure(
  String code, {
  required int requested,
  int? limit,
}) => DriverAttachOutcome(
  ok: false,
  error: code,
  limit: limit,
  requested: requested,
  admitted: 0,
  alreadyPresent: 0,
  pathTokens: 0,
  names: const [],
);

/// Validates [paths] and routes them through the mounted composer's picker
/// entry. All paths are validated before any draft mutation.
Future<DriverAttachOutcome> attachLocalPathsToComposer(
  List<String> paths, {
  Element? root,
}) async {
  if (paths.isEmpty) {
    return _failure('invalid_path', requested: 0);
  }
  final rootElement = root ?? WidgetsBinding.instance.rootElement;
  if (rootElement == null) {
    return _failure('composer_not_mounted', requested: paths.length);
  }
  final targets = _collectElementsByKey(rootElement, _composerAttachmentKey);
  if (targets.isEmpty) {
    return _failure('composer_not_mounted', requested: paths.length);
  }
  if (targets.length > 1) {
    return _failure('composer_ambiguous', requested: paths.length);
  }
  final attachElement = targets.single;
  final composer = attachElement.findAncestorWidgetOfExactType<ComposerContainer>();
  if (composer == null) {
    return _failure('composer_not_mounted', requested: paths.length);
  }

  final capability = composer.capabilities;
  final maxFileBytes = DraftAttachmentPolicy.maxFileBytes(capability);
  final trimmedPaths = <String>[];
  for (final raw in paths) {
    final path = raw.trim();
    if (path.isEmpty || !p.isAbsolute(path)) {
      return _failure('invalid_path', requested: paths.length);
    }
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      return _failure('path_not_found', requested: paths.length);
    }
    if (type != FileSystemEntityType.file) {
      return _failure('not_regular_file', requested: paths.length);
    }
    if (!capability.supportsAttachments) {
      return _failure('attachments_unsupported', requested: paths.length);
    }
    if (File(path).lengthSync() > maxFileBytes) {
      return _failure(
        'too_large',
        requested: paths.length,
        limit: maxFileBytes,
      );
    }
    trimmedPaths.add(path);
  }

  final cubit = maybeInputCubit(attachElement);
  if (cubit == null) {
    return _failure('composer_not_mounted', requested: paths.length);
  }
  final scope = ConversationInputCubit.draftScopeKey(
    deviceId: composer.agentSlice.activeAgent?.id,
    sessionId: composer.sessionId,
  );
  final errorScopeIsActive = cubit.draftScope == scope;
  if (errorScopeIsActive) cubit.clearAttachmentError();

  final beforeIds = cubit
      .scopedDraftAttachments(scope)
      .map((item) => item.id)
      .toSet();
  final beforeText = composer.chatController.text;

  await composer.attachFiles(
    attachElement,
    [for (final path in trimmedPaths) XFile(path)],
  );

  final afterAttachments = cubit.scopedDraftAttachments(scope);
  final newItems = afterAttachments
      .where((item) => !beforeIds.contains(item.id))
      .toList(growable: false);
  final admitted = newItems.length;
  final names = [for (final item in newItems) p.basename(item.name)];
  final controllerChanged = composer.chatController.text != beforeText;
  final pathTokens = controllerChanged ? paths.length - admitted : 0;

  final attachmentError = errorScopeIsActive
      ? cubit.state.attachmentError
      : null;
  if (attachmentError != null) {
    return DriverAttachOutcome(
      ok: false,
      error: _attachmentErrorCode(attachmentError.kind),
      limit: attachmentError.limit > 0 ? attachmentError.limit : null,
      requested: paths.length,
      admitted: admitted,
      alreadyPresent: 0,
      pathTokens: pathTokens < 0 ? 0 : pathTokens,
      names: names,
    );
  }

  return DriverAttachOutcome(
    ok: true,
    requested: paths.length,
    admitted: admitted,
    alreadyPresent:
        (admitted == 0 && pathTokens == 0) ? paths.length : 0,
    pathTokens: pathTokens < 0 ? 0 : pathTokens,
    names: names,
  );
}

List<Element> _collectElementsByKey(Element root, String key) {
  final found = <Element>[];
  final pending = <Element>[root];
  while (pending.isNotEmpty) {
    final element = pending.removeLast();
    final widgetKey = element.widget.key;
    if (widgetKey is ValueKey<String> && widgetKey.value == key) {
      found.add(element);
    }
    element.visitChildren(pending.add);
  }
  return found;
}

String _attachmentErrorCode(DraftAttachmentErrorKind kind) => switch (kind) {
  DraftAttachmentErrorKind.tooLarge => 'too_large',
  DraftAttachmentErrorKind.tooMany => 'too_many',
  DraftAttachmentErrorKind.totalTooLarge => 'total_too_large',
  DraftAttachmentErrorKind.unsupported => 'attachments_unsupported',
  DraftAttachmentErrorKind.sendFailed => 'send_failed',
  DraftAttachmentErrorKind.readFailed => 'read_failed',
};

/// Registers `ext.sanad_client.attach` on the driver entry only.
void registerAttachExtension() {
  developer.registerExtension('ext.sanad_client.attach', (method, parameters) async {
    try {
      final raw = parameters['paths'];
      if (raw == null || raw.trim().isEmpty) {
        return _encode(_failure('invalid_path', requested: 0));
      }
      final decoded = jsonDecode(raw);
      if (decoded is! List || decoded.any((entry) => entry is! String)) {
        return _encode(_failure('invalid_path', requested: 0));
      }
      final outcome = await attachLocalPathsToComposer(
        decoded.cast<String>(),
      );
      return _encode(outcome);
    } on FormatException {
      return _encode(_failure('invalid_path', requested: 0));
    } on Object {
      return _encode(_failure('attach_unavailable', requested: 0));
    }
  });
}

developer.ServiceExtensionResponse _encode(DriverAttachOutcome outcome) {
  final payload = json.encode(outcome.toJson());
  if (outcome.ok) {
    return developer.ServiceExtensionResponse.result(payload);
  }
  return developer.ServiceExtensionResponse.error(
    developer.ServiceExtensionResponse.extensionError,
    payload,
  );
}
