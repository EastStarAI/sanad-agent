/// Presentation coverage for temporary, permanent, and unclassified media
/// failures on the tool-image card and the user-attachment card.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/view_image_tool_card.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/user_attachment_grid.dart';
import 'package:sanad_client/infrastructure/socket/hosted_conversation_media.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

Map<String, dynamic> _mediaJson({String availability = 'available'}) => {
  'media_id': 'm' * 64,
  'name': 'view-image.png',
  'mime_type': 'image/png',
  'width': 1,
  'height': 1,
  'availability': availability,
};

CanonicalEvent _viewImageEvent({String availability = 'available'}) => CanonicalEvent(
  id: 'tool-1',
  kind: EventKind.toolCall,
  status: EventStatus.done,
  sessionId: 'session-1',
  tool: {'name': 'view_image', 'media': _mediaJson(availability: availability)},
  timestamp: DateTime.utc(2026, 12, 6),
);

UserMessageAttachment _attachment({String status = 'available'}) => UserMessageAttachment.fromJson({
  'schemaVersion': 1,
  'id': 'image-1',
  'safeName': 'photo.png',
  'mimeType': 'image/png',
  'sizeBytes': 1,
  'sha256': 'a' * 64,
  'kind': 'image',
  'mediaId': 'media-image-1',
  'status': status,
})!;

/// A loader whose first attempt fails with [error] and whose later attempts
/// succeed, so a retry path can be observed end to end.
final class _FailingThenSucceeding implements ViewImageMediaLoader, UserAttachmentMediaLoader {
  _FailingThenSucceeding(this.error);

  final Object error;
  int attempts = 0;
  int cancels = 0;

  ViewImageMediaLoad _load() {
    attempts += 1;
    final attempt = attempts;
    return ViewImageMediaLoad(
      bytes: attempt == 1 ? Future<Uint8List>.error(error) : Future<Uint8List>.value(_png),
      cancel: () => cancels += 1,
    );
  }

  @override
  ViewImageMediaLoad load({required ViewImageMedia media, required String sessionId}) => _load();

  @override
  ViewImageMediaLoad loadAttachment({required UserMessageAttachment attachment, required String sessionId}) => _load();
}

Widget _app(Widget child, {Locale locale = const Locale('en')}) => MaterialApp(
  locale: locale,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: Center(child: SizedBox(width: 400, child: child))),
);

void main() {
  group('tool image card', () {
    testWidgets('a temporary failure states it and retries on demand', (tester) async {
      final loader = _FailingThenSucceeding(
        const HostedMediaFailure(HostedMediaFailureKind.rateLimited, wireCode: 'rate_limited'),
      );
      await tester.pumpWidget(
        _app(ViewImageToolCard(event: _viewImageEvent(), loader: loader)),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('view_image_retry')), findsOneWidget);
      expect(find.text('This image couldn\'t be loaded right now.'), findsOneWidget);
      expect(find.byKey(const Key('view_image_unavailable')), findsNothing);
      expect(find.byKey(const Key('view_image_no_longer_available')), findsNothing);
      expect(loader.attempts, 1);

      await tester.tap(find.byKey(const Key('view_image_retry')));
      await tester.pumpAndSettle();

      expect(loader.attempts, 2, reason: 'the retry issues exactly one new load');
      expect(find.byKey(const Key('view_image_thumbnail')), findsOneWidget);
      expect(find.byKey(const Key('view_image_retry')), findsNothing);
    });

    testWidgets('a known permanent absence offers no action', (tester) async {
      final loader = _FailingThenSucceeding(Exception('must not load'));
      await tester.pumpWidget(
        _app(
          ViewImageToolCard(
            event: _viewImageEvent(availability: 'unavailable'),
            loader: loader,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('view_image_no_longer_available')), findsOneWidget);
      expect(find.text('Image no longer available'), findsOneWidget);
      expect(find.byKey(const Key('view_image_retry')), findsNothing);
      expect(loader.attempts, 0, reason: 'an unavailable descriptor never loads');
    });

    testWidgets('an ambiguous or integrity failure keeps the generic unavailable state', (tester) async {
      for (final error in <Object>[
        const HostedMediaFailure(HostedMediaFailureKind.unavailable, wireCode: 'unavailable'),
        const FormatException('Invalid media payload.'),
        const ViewImageMediaException('media_too_large'),
      ]) {
        final loader = _FailingThenSucceeding(error);
        await tester.pumpWidget(
          _app(
            ViewImageToolCard(
              key: ValueKey('$error'),
              event: _viewImageEvent(),
              loader: loader,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('view_image_unavailable')), findsOneWidget, reason: '$error');
        expect(find.byKey(const Key('view_image_retry')), findsNothing, reason: '$error');
        expect(find.byKey(const Key('view_image_no_longer_available')), findsNothing, reason: '$error');
        expect(loader.attempts, 1);
      }
    });

    testWidgets('a deadline expiry offers the temporary retry and never retries itself', (tester) async {
      final loader = _FailingThenSucceeding(
        const HostedMediaFailure(HostedMediaFailureKind.deadlineExceeded),
      );
      await tester.pumpWidget(
        _app(ViewImageToolCard(event: _viewImageEvent(), loader: loader)),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('view_image_retry')), findsOneWidget);
      expect(find.text('This image couldn\'t be loaded right now.'), findsOneWidget);
      expect(find.byKey(const Key('view_image_unavailable')), findsNothing);
      expect(loader.attempts, 1, reason: 'a silent route is never retried without the user');

      await tester.tap(find.byKey(const Key('view_image_retry')));
      await tester.pumpAndSettle();

      expect(loader.attempts, 2, reason: 'the manual retry issues exactly one new load');
      expect(find.byKey(const Key('view_image_thumbnail')), findsOneWidget);
    });

    testWidgets('a definite 404 states the permanent absence', (tester) async {
      final loader = _FailingThenSucceeding(const ViewImageMediaException('http_404'));
      await tester.pumpWidget(
        _app(ViewImageToolCard(event: _viewImageEvent(), loader: loader)),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('view_image_no_longer_available')), findsOneWidget);
      expect(find.byKey(const Key('view_image_retry')), findsNothing);
    });

    testWidgets('the temporary surface is localized in Arabic', (tester) async {
      final loader = _FailingThenSucceeding(
        const HostedMediaFailure(HostedMediaFailureKind.disconnected),
      );
      await tester.pumpWidget(
        _app(
          ViewImageToolCard(event: _viewImageEvent(), loader: loader),
          locale: const Locale('ar'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('view_image_retry')), findsOneWidget);
      expect(find.text('تعذّر تحميل هذه الصورة الآن.'), findsOneWidget);
      expect(find.text('إعادة المحاولة'), findsOneWidget);
    });
  });

  group('attachment card', () {
    testWidgets('a temporary failure retries the attached image', (tester) async {
      final loader = _FailingThenSucceeding(
        const HostedMediaFailure(HostedMediaFailureKind.rateLimited, wireCode: 'rate_limited'),
      );
      await tester.pumpWidget(
        _app(
          UserAttachmentCard(
            attachment: _attachment(),
            sessionId: 'session-1',
            loader: loader,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final retry = find.byKey(const ValueKey('user_attachment_retry_image-1'));
      expect(retry, findsOneWidget);
      expect(find.text('This attachment couldn\'t be loaded right now.'), findsOneWidget);

      await tester.tap(retry);
      await tester.pumpAndSettle();

      expect(loader.attempts, 2);
      expect(find.byKey(const ValueKey('open_user_attachment_image-1')), findsOneWidget);
    });

    testWidgets('a known permanent absence offers no action', (tester) async {
      final loader = _FailingThenSucceeding(Exception('must not load'));
      await tester.pumpWidget(
        _app(
          UserAttachmentCard(
            attachment: _attachment(status: 'unavailable'),
            sessionId: 'session-1',
            loader: loader,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('user_attachment_no_longer_available_image-1')),
        findsOneWidget,
      );
      expect(find.text('Attachment no longer available'), findsOneWidget);
      expect(find.byKey(const ValueKey('user_attachment_unavailable_image-1')), findsNothing);
      expect(find.byKey(const ValueKey('user_attachment_retry_image-1')), findsNothing);
      expect(loader.attempts, 0);
    });

    testWidgets('an ambiguous failure keeps the generic unavailable state', (tester) async {
      final loader = _FailingThenSucceeding(
        const HostedMediaFailure(HostedMediaFailureKind.unavailable, wireCode: 'unavailable'),
      );
      await tester.pumpWidget(
        _app(
          UserAttachmentCard(
            attachment: _attachment(),
            sessionId: 'session-1',
            loader: loader,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('user_attachment_unavailable_image-1')), findsOneWidget);
      expect(find.text('Attachment unavailable'), findsOneWidget);
      expect(find.byKey(const ValueKey('user_attachment_retry_image-1')), findsNothing);
    });
  });
}
