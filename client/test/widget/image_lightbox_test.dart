import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart' show kDoubleTapMinTime;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/media/image_download_saver.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/media/conversation_image_catalog.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/media/image_lightbox.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/responsive_media_gallery.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/view_image_tool_card.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/user_message_tile.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/app_platform.dart';

final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

/// A 400x300 picture, so a gesture lands on a picture that is fitted to the
/// test window rather than on a single pixel.
final Uint8List _fittedPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAZAAAAEsCAIAAABi1XKVAAAC90lEQVR42u3UQQ0AAAjEsPOEJ/w7AB2QJlWwx1I9ACdEAsCwAAwLMCwAwwIwLMCwAAwLwLAAwwIwLADDAgwLwLAADAswLADDAjAswLAADAvAsADDAjAsAMMCDAvAsAAMCzAsAMMCDEsFwLAADAswLADDAjAswLAADAvAsADDAjAsAMMCDAvAsAAMCzAsAMMCMCzAsAAMC8CwAMMCMCwAwwIMC8CwAAwLMCwAwwIMSwXAsAAMCzAsAMMCMCzAsAAMC8CwAMMCMCwAwwIMC8CwAAwLMCwAwwIwLMCwAAwLwLAAwwIwLADDAgwLwLAADAswLADDAgwLwLAADAswLADDAjAswLAADAvAsADDAjAsAMMCDAvAsAAMCzAsAMMCMCzAsAAMC8CwAMMCMCwAwwIMC8CwAAwLMCwAwwIMC8CwAAwLMCwAwwIwLMCwAAwLwLAAwwIwLADDAgwLwLAADAswLADDAjAswLAADAvAsADDAjAsAMMCDAvAsAAMCzAsAMMCDAvAsAAMCzAsAMMCMCzAsAAMC8CwAMMCMCwAwwIMC8CwAAwLMCwAwwIwLMCwAAwLwLAAwwIwLADDAgwLwLAADAswLADDAgwLwLAADAswLADDAjAswLAADAvAsADDAjAsAMMCDAvAsAAMCzAsAMMCMCzAsAAMC8CwAMMCMCwAwwIMC8CwAAwLMCwAwwIMC8CwAAwLMCwAwwIwLMCwAAwLwLAAwwIwLADDAgwLwLAADAswLADDAjAswLAADAvAsADDAjAsAMMCDAvAsAAMCzAsAMMCDAvAsAAMCzAsAMMCMCzAsAAMC8CwAMMCMCwAwwIMC8CwAAwLMCwAwwIwLMCwAAwLwLAAwwIwLADDAgwLwLAAw5IAMCwAwwIMC8CwAAwLMCwAwwIwLMCwAAwLwLAAwwIwLADDAgwLwLAADAswLADDAjAswLAADAvAsADDAjAsAMMCDAvAsADDUgEwLADDAgwLwLAADAswLADDAjAswLAADAvAsIDPFrllPcZIy615AAAAAElFTkSuQmCC',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const prev = ImageLightbox.previousKey;
  const next = ImageLightbox.nextKey;
  const download = ImageLightbox.downloadKey;
  const counter = ImageLightbox.counterKey;
  const message = ImageLightbox.messageKey;
  const lightbox = Key('view_image_lightbox');

  String counterText(WidgetTester tester) => tester.widget<Text>(find.byKey(counter)).data!;
  bool enabled(WidgetTester tester, Key key) => tester.widget<IconButton>(find.byKey(key)).onPressed != null;
  Uint8List shownBytes(WidgetTester tester) {
    final image = tester.widget<Image>(
      find.descendant(of: find.byKey(lightbox), matching: find.byType(Image)),
    );
    return (image.image as MemoryImage).bytes;
  }

  Future<_GalleryLoader> pumpGallery(
    WidgetTester tester, {
    int count = 3,
    TextDirection direction = TextDirection.ltr,
    ImageDownloadSaver? saver,
    bool provideSaver = true,
  }) async {
    final loader = _GalleryLoader();
    final events = [for (var i = 0; i < count; i++) _viewImageEvent('img-$i', String.fromCharCode(0x61 + i))];
    await tester.pumpWidget(
      _app(
        direction: direction,
        saver: saver,
        provideSaver: provideSaver,
        child: _conversation(events, loader, ResponsiveMediaGallery(events: events, viewImageMediaLoader: loader)),
      ),
    );
    await tester.pumpAndSettle();
    return loader;
  }

  Future<void> openThumbnail(WidgetTester tester, int index) async {
    await tester.tap(find.byKey(const Key('view_image_thumbnail')).at(index));
    await tester.pumpAndSettle();
    expect(find.byKey(lightbox), findsOneWidget);
  }

  group('lightbox group navigation', () {
    testWidgets('arrows move through the gallery and stop at the ends', (tester) async {
      final loader = await pumpGallery(tester);
      await openThumbnail(tester, 1);

      expect(counterText(tester), '2 / 3');
      expect(shownBytes(tester), same(loader.bytesFor('b')));

      await tester.tap(find.byKey(next));
      await tester.pumpAndSettle();
      expect(counterText(tester), '3 / 3');
      expect(shownBytes(tester), same(loader.bytesFor('c')));
      expect(enabled(tester, next), isFalse, reason: 'stops at the last image (no wrap)');

      await tester.tap(find.byKey(prev));
      await tester.tap(find.byKey(prev));
      await tester.pumpAndSettle();
      expect(counterText(tester), '1 / 3');
      expect(shownBytes(tester), same(loader.bytesFor('a')));
      expect(enabled(tester, prev), isFalse, reason: 'stops at the first image (no wrap)');

      // The pressed card's own load is reused; a neighbour the viewer has to
      // show loads once more through the same loader, and never again.
      expect(loader.loads, {'a': 2, 'b': 1, 'c': 2});
    });

    testWidgets('a single image shows no arrows and no counter', (tester) async {
      await tester.pumpWidget(
        _app(
          saver: _FakeSaver(),
          child: ViewImageToolCard(event: _viewImageEvent('only', 'a'), loader: _GalleryLoader()),
        ),
      );
      await tester.pumpAndSettle();
      await openThumbnail(tester, 0);

      expect(find.byKey(prev), findsNothing);
      expect(find.byKey(next), findsNothing);
      expect(find.byKey(counter), findsNothing);
      expect(find.byKey(download), findsOneWidget);
      expect(find.byKey(const Key('view_image_lightbox_close')), findsOneWidget);
    });

    testWidgets('a one-image gallery also hides the arrows', (tester) async {
      await pumpGallery(tester, count: 1);
      await openThumbnail(tester, 0);
      expect(find.byKey(prev), findsNothing);
      expect(find.byKey(next), findsNothing);
    });

    testWidgets('keyboard arrows navigate in LTR', (tester) async {
      await pumpGallery(tester);
      await openThumbnail(tester, 0);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(counterText(tester), '2 / 3');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(counterText(tester), '3 / 3');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(counterText(tester), '2 / 3');
    });

    testWidgets('RTL places next on the left and maps keys to reading direction', (tester) async {
      await pumpGallery(tester, direction: TextDirection.rtl);
      await openThumbnail(tester, 0);

      expect(
        tester.getCenter(find.byKey(next)).dx,
        lessThan(tester.getCenter(find.byKey(prev)).dx),
        reason: 'next is on the left in Arabic',
      );
      expect(_pointsLeft(tester, next), isTrue, reason: 'the left edge arrow points left');
      expect(_pointsLeft(tester, prev), isFalse, reason: 'the right edge arrow points right');

      await tester.tap(find.byKey(next));
      await tester.pumpAndSettle();
      expect(counterText(tester), '2 / 3');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(counterText(tester), '3 / 3', reason: 'ArrowLeft is next in RTL');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(counterText(tester), '2 / 3', reason: 'ArrowRight is previous in RTL');
    });

    testWidgets('user attachment images form one group in message order', (tester) async {
      final loader = _AttachmentLoader();
      final event = CanonicalEvent(
        id: 'msg',
        kind: EventKind.userMessage,
        text: '',
        timestamp: DateTime.utc(2026, 10, 21),
        sessionId: 'session-1',
        metadata: {
          'attachments': [
            _attachmentJson(id: 'image-1', kind: 'image', name: 'first.png'),
            _attachmentJson(id: 'file-1', kind: 'file', mimeType: 'text/plain', name: 'notes.txt'),
            _attachmentJson(id: 'image-2', kind: 'image', name: 'second.png'),
          ],
        },
      );
      await tester.pumpWidget(
        _app(
          saver: _FakeSaver(),
          child: ConversationImageCatalogHost(
            events: [event],
            sessionId: 'session-1',
            viewImageMediaLoader: null,
            userAttachmentMediaLoader: loader,
            child: SizedBox(
              width: 600,
              child: UserMessageTile(event: event, attachmentMediaLoader: loader),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('open_user_attachment_image-2')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('user_attachment_lightbox')), findsOneWidget);
      expect(counterText(tester), '2 / 2', reason: 'the file attachment is not part of the image group');
      await tester.tap(find.byKey(prev));
      await tester.pumpAndSettle();
      expect(counterText(tester), '1 / 2');
      // The pressed card's own load is reused; the neighbour the viewer started
      // loads once more through the same loader.
      expect(loader.loads, {'image-1': 2, 'image-2': 1});
    });
  });

  group('lightbox download', () {
    late Directory downloads;

    setUp(() async {
      downloads = await Directory.systemTemp.createTemp('sanad_lightbox_downloads_');
    });

    tearDown(() async {
      if (await downloads.exists()) await downloads.delete(recursive: true);
    });

    testWidgets('writes the shown image to the injected Downloads directory with a clash suffix '
        'and no refetch', (tester) async {
      const base = 'image-20261021-090507';
      await tester.runAsync(() => File('${downloads.path}/$base.png').writeAsBytes(const [1]));
      final loader = await pumpGallery(
        tester,
        saver: DownloadsDirectoryImageSaver(
          downloadsDirectory: () async => downloads,
          clock: () => DateTime(2026, 10, 21, 9, 5, 7),
        ),
      );
      await openThumbnail(tester, 1);

      await tester.tap(find.byKey(download));
      final target = File('${downloads.path}/$base (1).png');
      // Real file I/O completes outside fake time; alternate real waits with
      // pumps until the lightbox reports the outcome.
      for (var i = 0; i < 200 && find.byKey(message).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump();
      }

      expect(await tester.runAsync(target.readAsBytes), _png);
      final original = await tester.runAsync(() => File('${downloads.path}/$base.png').readAsBytes());
      expect(original, [1], reason: 'an existing file is never overwritten');
      final names = await tester.runAsync(
        () => downloads.list().map((entity) => entity.uri.pathSegments.last).toList(),
      );
      expect(names!..sort(), ['$base (1).png', '$base.png']);
      expect(tester.widget<Text>(find.byKey(message)).data, 'Saved $base (1).png to Downloads');
      expect(loader.loads, {'a': 2, 'b': 1, 'c': 2}, reason: 'download reuses the lightbox bytes');
    });

    testWidgets('an attachment downloads under its safe name hint', (tester) async {
      final saver = _FakeSaver();
      final event = CanonicalEvent(
        id: 'msg',
        kind: EventKind.userMessage,
        text: '',
        timestamp: DateTime.utc(2026, 10, 21),
        sessionId: 'session-1',
        metadata: {
          'attachments': [_attachmentJson(id: 'image-1', kind: 'image', name: 'holiday.png')],
        },
      );
      await tester.pumpWidget(
        _app(
          saver: saver,
          child: SizedBox(width: 600, child: UserMessageTile(event: event, attachmentMediaLoader: _AttachmentLoader())),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('open_user_attachment_image-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(download));
      await tester.pumpAndSettle();

      expect(saver.preferredNames, ['holiday.png']);
      expect(saver.savedBytes.single, _png);
      expect(tester.widget<Text>(find.byKey(message)).data, 'Saved image.png to Downloads');
    });

    testWidgets('shows the localized failure message in English and Arabic', (tester) async {
      for (final locale in const [Locale('en'), Locale('ar')]) {
        await tester.pumpWidget(
          _app(
            locale: locale,
            saver: _FakeSaver(error: const ImageDownloadException('disk_full')),
            child: ResponsiveMediaGallery(
              events: [_viewImageEvent('img-0', 'a'), _viewImageEvent('img-1', 'b')],
              viewImageMediaLoader: _GalleryLoader(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await openThumbnail(tester, 0);
        await tester.tap(find.byKey(download));
        await tester.pumpAndSettle();

        final expected = lookupAppLocalizations(locale).lightboxDownloadFailed;
        expect(tester.widget<Text>(find.byKey(message)).data, expected);
        if (locale.languageCode == 'ar') {
          expect(expected, isNot(lookupAppLocalizations(const Locale('en')).lightboxDownloadFailed));
        }
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('Web saver hands the bytes to a browser download and reports the started name', (tester) async {
      String? triggeredName;
      String? triggeredMime;
      final saver = BrowserImageDownloadSaver(
        trigger: (bytes, name, mimeType) async {
          triggeredName = name;
          triggeredMime = mimeType;
        },
        clock: () => DateTime(2026, 10, 21, 9, 5, 7),
      );
      await pumpGallery(tester, saver: saver);
      await openThumbnail(tester, 0);
      await tester.tap(find.byKey(download));
      await tester.pumpAndSettle();

      expect(triggeredName, 'image-20261021-090507.png');
      expect(triggeredMime, 'image/png');
      expect(tester.widget<Text>(find.byKey(message)).data, 'Downloading image-20261021-090507.png');
    });

    testWidgets('an injected null saver still hides the Download control', (tester) async {
      await pumpGallery(tester, saver: null, provideSaver: true);
      await openThumbnail(tester, 0);
      expect(find.byKey(download), findsNothing);
      expect(find.byKey(next), findsOneWidget, reason: 'navigation is independent of download');
    });

    testWidgets('mobile resolves the photo-library saver and renders the Download control', (tester) async {
      addTearDown(() {
        AppPlatform.overrideIsDesktop = null;
        AppPlatform.overrideIsMobile = null;
      });
      AppPlatform.overrideIsDesktop = false;
      AppPlatform.overrideIsMobile = true;

      await pumpGallery(tester, provideSaver: false);
      await openThumbnail(tester, 0);

      expect(find.byKey(download), findsOneWidget);
      expect(ImageDownloadSaverScope.resolve(tester.element(find.byKey(lightbox))), isA<GalImageLibrarySaver>());
    });

    testWidgets('shows the localized photo-library confirmation in English and Arabic', (tester) async {
      for (final locale in const [Locale('en'), Locale('ar')]) {
        await tester.pumpWidget(
          _app(
            locale: locale,
            saver: _FakeSaver(outcome: ImageDownloadOutcome.savedToLibrary, fileName: 'holiday.png'),
            child: ResponsiveMediaGallery(
              events: [_viewImageEvent('img-0', 'a'), _viewImageEvent('img-1', 'b')],
              viewImageMediaLoader: _GalleryLoader(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await openThumbnail(tester, 0);
        await tester.tap(find.byKey(download));
        await tester.pumpAndSettle();

        final expected = lookupAppLocalizations(locale).lightboxDownloadSavedToLibrary('holiday.png');
        expect(tester.widget<Text>(find.byKey(message)).data, expected);
        if (locale.languageCode == 'ar') {
          expect(
            expected,
            isNot(lookupAppLocalizations(const Locale('en')).lightboxDownloadSavedToLibrary('holiday.png')),
          );
        }
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('shows each localized photo-library failure in English and Arabic', (tester) async {
      for (final locale in const [Locale('en'), Locale('ar')]) {
        final l10n = lookupAppLocalizations(locale);
        final en = lookupAppLocalizations(const Locale('en'));
        final messages = <String>{};
        for (final code in const [
          ImageDownloadException.permissionDenied,
          ImageDownloadException.storageFull,
          ImageDownloadException.unsupportedFormat,
        ]) {
          await tester.pumpWidget(
            _app(
              locale: locale,
              saver: _FakeSaver(error: ImageDownloadException(code)),
              child: ResponsiveMediaGallery(
                events: [_viewImageEvent('img-0', 'a'), _viewImageEvent('img-1', 'b')],
                viewImageMediaLoader: _GalleryLoader(),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await openThumbnail(tester, 0);
          await tester.tap(find.byKey(download));
          await tester.pumpAndSettle();

          final expected = switch (code) {
            ImageDownloadException.permissionDenied => l10n.lightboxDownloadPermissionDenied,
            ImageDownloadException.storageFull => l10n.lightboxDownloadStorageFull,
            ImageDownloadException.unsupportedFormat => l10n.lightboxDownloadUnsupportedFormat,
            _ => l10n.lightboxDownloadFailed,
          };
          expect(tester.widget<Text>(find.byKey(message)).data, expected);
          if (locale.languageCode == 'ar') {
            final english = switch (code) {
              ImageDownloadException.permissionDenied => en.lightboxDownloadPermissionDenied,
              ImageDownloadException.storageFull => en.lightboxDownloadStorageFull,
              ImageDownloadException.unsupportedFormat => en.lightboxDownloadUnsupportedFormat,
              _ => en.lightboxDownloadFailed,
            };
            expect(expected, isNot(english));
          }
          messages.add(expected);
          await tester.pumpWidget(const SizedBox());
        }
        expect(messages, hasLength(3), reason: 'each failure has its own message');
        expect(messages, isNot(contains(l10n.lightboxDownloadFailed)));
      }
    });

    test('platform saver: Downloads on desktop, photo library on mobile, none when unknown', () {
      addTearDown(() {
        AppPlatform.overrideIsDesktop = null;
        AppPlatform.overrideIsMobile = null;
      });
      AppPlatform.overrideIsDesktop = true;
      expect(ImageDownloadSaver.forPlatform(), isA<DownloadsDirectoryImageSaver>());
      AppPlatform.overrideIsDesktop = false;
      AppPlatform.overrideIsMobile = true;
      expect(ImageDownloadSaver.forPlatform(), isA<GalImageLibrarySaver>());
      AppPlatform.overrideIsMobile = false;
      expect(ImageDownloadSaver.forPlatform(), isNull);
    });
  });

  group('lightbox viewer', () {
    Future<_GalleryLoader> pumpViewer(
      WidgetTester tester, {
      int count = 3,
      TextDirection direction = TextDirection.ltr,
      Uint8List? image,
      Size? window,
      FakeViewPadding? padding,
    }) async {
      if (window != null) {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = window;
      }
      if (padding != null) tester.view.padding = padding;
      addTearDown(tester.view.reset);
      final loader = _GalleryLoader(source: image);
      final events = [for (var i = 0; i < count; i++) _viewImageEvent('img-$i', String.fromCharCode(0x61 + i))];
      await tester.pumpWidget(
        _app(
          direction: direction,
          saver: _FakeSaver(),
          child: _conversation(events, loader, ResponsiveMediaGallery(events: events, viewImageMediaLoader: loader)),
        ),
      );
      await tester.pumpAndSettle();
      return loader;
    }

    /// Lets the real PNG decode finish outside fake time so the picture has a
    /// fitted hit area.
    Future<void> settlePicture(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
    }

    double zoomScale(WidgetTester tester) => tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer))
        .transformationController!
        .value
        .getMaxScaleOnAxis();

    Uint8List shown(WidgetTester tester, [Key dialog = lightbox]) {
      final image = tester.widget<Image>(find.descendant(of: find.byKey(dialog), matching: find.byType(Image)));
      return (image.image as MemoryImage).bytes;
    }

    Future<void> openAt(WidgetTester tester, int index, {Key dialog = lightbox}) async {
      await tester.tap(find.byKey(const Key('view_image_thumbnail')).at(index));
      await tester.pumpAndSettle();
      expect(find.byKey(dialog), findsOneWidget);
    }

    for (final direction in const [TextDirection.ltr, TextDirection.rtl]) {
      final rtl = direction == TextDirection.rtl;
      testWidgets(
        'in ${direction.name} the left edge arrow points left, the right edge arrow points right, '
        'and each arrow key does what the arrow on its side does',
        (tester) async {
          await pumpViewer(tester, direction: direction);
          await openAt(tester, 1);

          final prevOnLeft = !rtl;
          final left = prevOnLeft ? prev : next;
          final right = prevOnLeft ? next : prev;
          expect(
            tester.getCenter(find.byKey(prev)).dx < tester.getCenter(find.byKey(next)).dx,
            prevOnLeft,
            reason: 'previous sits at the reading-direction start',
          );
          expect(_pointsLeft(tester, left), isTrue, reason: 'the left edge arrow points left');
          expect(_pointsLeft(tester, right), isFalse, reason: 'the right edge arrow points right');

          await tester.tap(find.byKey(left));
          await tester.pumpAndSettle();
          expect(counterText(tester), prevOnLeft ? '1 / 3' : '3 / 3');
          await tester.tap(find.byKey(right));
          await tester.pumpAndSettle();
          expect(counterText(tester), '2 / 3');

          await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
          await tester.pumpAndSettle();
          expect(counterText(tester), prevOnLeft ? '1 / 3' : '3 / 3', reason: 'ArrowLeft matches the left arrow');
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pumpAndSettle();
          expect(counterText(tester), '2 / 3', reason: 'ArrowRight matches the right arrow');
        },
      );
    }

    testWidgets('the viewer covers the whole window and its controls stay inside the safe area', (tester) async {
      await pumpViewer(
        tester,
        image: _fittedPng,
        window: const Size(360, 640),
        padding: const FakeViewPadding(top: 44, bottom: 34),
      );
      await openAt(tester, 0);
      await settlePicture(tester);

      expect(tester.getRect(find.byKey(lightbox)), const Rect.fromLTWH(0, 0, 360, 640));
      for (final control in const [prev, next, download, Key('view_image_lightbox_close')]) {
        final rect = tester.getRect(find.byKey(control));
        expect(rect.top, greaterThanOrEqualTo(44), reason: '$control stays below the notch');
        expect(rect.left, greaterThanOrEqualTo(0), reason: '$control stays on screen');
        expect(rect.right, lessThanOrEqualTo(360), reason: '$control stays on screen');
        expect(rect.bottom, lessThanOrEqualTo(640), reason: '$control stays on screen');
      }

      // A tap on the picture keeps it open; a tap beside the picture closes it.
      await tester.tapAt(const Offset(180, 320));
      await tester.pumpAndSettle();
      expect(find.byKey(lightbox), findsOneWidget, reason: 'a tap on the picture keeps it open');
      await tester.tapAt(const Offset(20, 620));
      await tester.pumpAndSettle();
      expect(find.byKey(lightbox), findsNothing, reason: 'a tap beside the picture closes it');

      await openAt(tester, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(lightbox), findsNothing, reason: 'Escape closes the viewer');

      await openAt(tester, 0);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(lightbox), findsNothing, reason: 'the system back gesture closes the viewer');
    });

    testWidgets('swipe changes the picture in the reading direction and stops at the ends', (tester) async {
      final loader = await pumpViewer(tester);
      await openAt(tester, 1);

      await tester.dragFrom(const Offset(400, 300), const Offset(-200, 0));
      await tester.pumpAndSettle();
      expect(counterText(tester), '3 / 3', reason: 'dragging left reveals the next picture in LTR');
      expect(shown(tester), same(loader.bytesFor('c')));

      await tester.dragFrom(const Offset(400, 300), const Offset(40, 0));
      await tester.pumpAndSettle();
      expect(counterText(tester), '3 / 3', reason: 'a short drag changes nothing');

      await tester.dragFrom(const Offset(400, 300), const Offset(200, 0));
      await tester.pumpAndSettle();
      expect(counterText(tester), '2 / 3');
      await tester.dragFrom(const Offset(400, 300), const Offset(200, 0));
      await tester.pumpAndSettle();
      expect(counterText(tester), '1 / 3');
      await tester.dragFrom(const Offset(400, 300), const Offset(200, 0));
      await tester.pumpAndSettle();
      expect(counterText(tester), '1 / 3', reason: 'the first picture has no previous');
    });

    testWidgets('swipe respects the Arabic reading direction', (tester) async {
      final loader = await pumpViewer(tester, direction: TextDirection.rtl);
      await openAt(tester, 1);
      expect(
        tester.widget<Text>(find.byKey(counter)).textDirection,
        TextDirection.ltr,
        reason: 'the counter keeps position first and total second in Arabic too',
      );

      await tester.dragFrom(const Offset(400, 300), const Offset(-200, 0));
      await tester.pumpAndSettle();
      expect(counterText(tester), '1 / 3', reason: 'the next picture sits to the left in Arabic');
      expect(shown(tester), same(loader.bytesFor('a')));
      await tester.dragFrom(const Offset(400, 300), const Offset(200, 0));
      await tester.pumpAndSettle();
      expect(counterText(tester), '2 / 3');
      await tester.dragFrom(const Offset(400, 300), const Offset(200, 0));
      await tester.pumpAndSettle();
      expect(counterText(tester), '3 / 3');
    });

    testWidgets('double tap zoom and pinch zoom hold the picture: a drag moves it and resets on change', (tester) async {
      final loader = await pumpViewer(tester, image: _fittedPng);
      await openAt(tester, 0);
      await settlePicture(tester);
      const center = Offset(400, 300);

      await tester.tapAt(center);
      await tester.pump(kDoubleTapMinTime);
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(zoomScale(tester), greaterThan(1), reason: 'double tap zooms in');
      expect(counterText(tester), '1 / 3');

      final before = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer)).transformationController!.value.getTranslation().x;
      await tester.dragFrom(center, const Offset(-120, 0));
      await tester.pumpAndSettle();
      expect(counterText(tester), '1 / 3', reason: 'a drag while zoomed never changes the picture');
      expect(shown(tester), same(loader.bytesFor('a')));
      final moved = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer)).transformationController!.value.getTranslation().x;
      expect(moved, isNot(before), reason: 'the drag moves the zoomed picture');

      await tester.tap(find.byKey(next));
      await tester.pumpAndSettle();
      expect(counterText(tester), '2 / 3');
      expect(zoomScale(tester), 1.0, reason: 'the zoom resets when the picture changes');

      final first = await tester.startGesture(center - const Offset(40, 0), pointer: 1);
      final second = await tester.startGesture(center + const Offset(40, 0), pointer: 2);
      await first.moveBy(const Offset(-80, 0));
      await second.moveBy(const Offset(80, 0));
      await tester.pump();
      await first.up();
      await second.up();
      await tester.pumpAndSettle();
      expect(zoomScale(tester), greaterThan(1), reason: 'pinching zooms in');
      expect(counterText(tester), '2 / 3', reason: 'the pinch never changes the picture');
      await tester.dragFrom(center, const Offset(120, 0));
      await tester.pumpAndSettle();
      expect(counterText(tester), '2 / 3', reason: 'a drag while pinch-zoomed never changes the picture');
    });

    testWidgets('a small phone and a wide window render the viewer without overflow', (tester) async {
      for (final window in const [Size(320, 568), Size(568, 320), Size(1600, 900)]) {
        await pumpViewer(
          tester,
          image: _fittedPng,
          window: window,
          padding: const FakeViewPadding(top: 20, bottom: 16),
        );
        await openAt(tester, 1);
        await settlePicture(tester);
        expect(tester.takeException(), isNull, reason: '$window');
        expect(tester.getRect(find.byKey(lightbox)), Offset.zero & window);
        final closeRect = tester.getRect(find.byKey(const Key('view_image_lightbox_close')));
        expect(closeRect.top, greaterThanOrEqualTo(20), reason: '$window');
        expect(closeRect.right, lessThanOrEqualTo(window.width), reason: '$window');
        expect(tester.getRect(find.byKey(prev)).top, greaterThanOrEqualTo(20), reason: '$window');
        expect(tester.getRect(find.byKey(next)).bottom, lessThanOrEqualTo(window.height - 16), reason: '$window');
        expect(find.byKey(counter), findsOneWidget, reason: '$window');
        await tester.tap(find.byKey(const Key('view_image_lightbox_close')));
        await tester.pumpAndSettle();
        expect(find.byKey(lightbox), findsNothing, reason: '$window');
      }
    });
  });
}

/// The conversation's events published around [child], so the viewer lists
/// every picture those events hold.
Widget _conversation(List<CanonicalEvent> events, _GalleryLoader loader, Widget child) =>
    ConversationImageCatalogHost(
      events: events,
      sessionId: 'session-1',
      viewImageMediaLoader: loader,
      userAttachmentMediaLoader: null,
      child: child,
    );

/// Whether the arrow inside [button] paints pointing left, read from the
/// painted glyph and any horizontal flip the icon applies, never from the
/// icon's name.
bool _pointsLeft(WidgetTester tester, Key button) {
  final icon = find.descendant(of: find.byKey(button), matching: find.byType(Icon));
  final glyph = tester
      .widget<RichText>(find.descendant(of: icon, matching: find.byType(RichText)))
      .text
      .toPlainText();
  final codePoint = glyph.runes.single;
  final nativeLeft = codePoint == Icons.chevron_left.codePoint;
  expect(
    nativeLeft || codePoint == Icons.chevron_right.codePoint,
    isTrue,
    reason: 'the button paints a chevron glyph',
  );
  final flipped = tester
      .widgetList<Transform>(find.descendant(of: icon, matching: find.byType(Transform)))
      .any((transform) => transform.transform.storage[0] < 0);
  return nativeLeft != flipped;
}

Widget _app({
  required Widget child,
  TextDirection direction = TextDirection.ltr,
  Locale? locale,
  ImageDownloadSaver? saver,
  bool provideSaver = true,
}) {
  final body = provideSaver ? ImageDownloadSaverScope(saver: saver, child: child) : child;
  return MaterialApp(
    locale: locale,
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    builder: locale == null ? (context, app) => Directionality(textDirection: direction, child: app!) : null,
    home: Scaffold(body: SingleChildScrollView(child: SizedBox(width: 800, child: body))),
  );
}

CanonicalEvent _viewImageEvent(String id, String mediaChar) => CanonicalEvent(
  id: id,
  kind: EventKind.toolCall,
  status: EventStatus.done,
  sessionId: 'session-1',
  tool: {
    'name': 'view_image',
    'output': 'Image Size: 1x1.',
    'media': {
      'media_id': List.filled(64, mediaChar).join(),
      'name': 'view-image.png',
      'mime_type': 'image/png',
      'width': 1,
      'height': 1,
      'availability': 'available',
    },
  },
  timestamp: DateTime.utc(2026, 10, 21),
);

Map<String, dynamic> _attachmentJson({
  required String id,
  required String kind,
  String mimeType = 'image/png',
  String name = 'photo.png',
}) => {
  'schemaVersion': 1,
  'id': id,
  'safeName': name,
  'mimeType': mimeType,
  'sizeBytes': 68,
  'sha256': 'a' * 64,
  'kind': kind,
  'mediaId': 'media-$id',
  'status': 'available',
};

/// Distinct byte instances per media so the shown image is identifiable.
class _GalleryLoader implements ViewImageMediaLoader {
  _GalleryLoader({Uint8List? source}) : _source = source ?? _png;

  final Uint8List _source;
  final Map<String, Uint8List> _bytes = {};
  final Map<String, int> loads = {};

  Uint8List bytesFor(String mediaChar) => _bytes.putIfAbsent(mediaChar, () => Uint8List.fromList(_source));

  @override
  ViewImageMediaLoad load({required ViewImageMedia media, required String sessionId}) {
    final key = media.mediaId[0];
    loads[key] = (loads[key] ?? 0) + 1;
    return ViewImageMediaLoad(bytes: Future.value(bytesFor(key)), cancel: () {});
  }
}

class _AttachmentLoader implements UserAttachmentMediaLoader {
  final Map<String, int> loads = {};

  @override
  ViewImageMediaLoad loadAttachment({required UserMessageAttachment attachment, required String sessionId}) {
    loads[attachment.id] = (loads[attachment.id] ?? 0) + 1;
    return ViewImageMediaLoad(bytes: Future.value(Uint8List.fromList(_png)), cancel: () {});
  }
}

class _FakeSaver implements ImageDownloadSaver {
  _FakeSaver({
    this.error,
    this.outcome = ImageDownloadOutcome.saved,
    this.fileName = 'image.png',
  });

  final Object? error;
  final ImageDownloadOutcome outcome;
  final String fileName;
  final List<String?> preferredNames = [];
  final List<Uint8List> savedBytes = [];

  @override
  Future<ImageDownloadResult> save({required Uint8List bytes, String? preferredName}) async {
    preferredNames.add(preferredName);
    savedBytes.add(bytes);
    if (error != null) throw error!;
    return ImageDownloadResult(fileName: fileName, outcome: outcome);
  }
}
