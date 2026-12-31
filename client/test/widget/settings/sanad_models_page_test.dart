import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/core/presentation/widgets/app_background_wrapper.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_change_shell.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_page_widgets.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

import 'support/models_page_fixtures.dart';

Map<String, dynamic> _status({
  String? selected,
  List<Map<String, dynamic>> models = const [],
}) => {
  'event': 'stt_status',
  'selected': selected,
  'models': models,
};

Map<String, dynamic> _model({
  required String id,
  required String name,
  bool installed = false,
  bool hosted = true,
  int sizeBytes = 100 * 1024 * 1024,
  String? badge,
}) => {
  'id': id,
  'name': name,
  'installed': installed,
  'hosted': hosted,
  'size_bytes': sizeBytes,
  if (badge != null) 'badge': badge,
};

List<Map<String, dynamic>> _catalog() => [
  _model(
    id: 'whisper-ar',
    name: 'Whisper Arabic',
    installed: true,
    sizeBytes: 874000000,
  ),
  _model(
    id: 'whisper-en',
    name: 'Whisper English',
    installed: true,
    sizeBytes: 264241152,
  ),
  _model(
    id: 'path-custom',
    name: 'Custom local model',
    installed: true,
    hosted: false,
    badge: 'custom',
  ),
  _model(
    id: 'whisper-small',
    name: 'Whisper Arabic Small',
    sizeBytes: 574000000,
  ),
];

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

Future<void> _openSanadModels(WidgetTester tester) async {
  final action = find.byKey(ModelsPageKeys.providerAction('sanad'));
  await tester.ensureVisible(action);
  await tester.pump();
  await tester.tap(action);
  await _frames(tester);
}

AppLocalizations _l10n(WidgetTester tester) => AppLocalizations.of(tester.element(find.byType(Scaffold).first))!;

void main() {
  testWidgets('phone Sanad models page shows the app background', (tester) async {
    final dictation = modelsDictation();
    await pumpModelsPage(
      tester,
      size: const Size(402, 844),
      dictation: dictation.cubit,
    );
    await _openSanadModels(tester);
    dictation.transport.controller.add(_status());
    await _frames(tester);

    expect(find.byType(AppBackgroundWrapper), findsOneWidget);
    expect(find.byType(GlassDialogSurface), findsNothing);

    await tester.tap(find.byKey(ModelsChangeKeys.sanadBack));
    await _frames(tester);
  });

  testWidgets('Arabic Sanad models back arrow mirrors the back glyph', (tester) async {
    final dictation = modelsDictation();
    await pumpModelsPage(
      tester,
      size: const Size(402, 844),
      locale: const Locale('ar'),
      dictation: dictation.cubit,
    );
    await _openSanadModels(tester);
    dictation.transport.controller.add(_status());
    await _frames(tester);
    final back = find.byKey(ModelsChangeKeys.sanadBack);
    final icon = tester.widget<Icon>(
      find.descendant(of: back, matching: find.byType(Icon)),
    );
    expect(icon.icon, Symbols.arrow_back);
    expect(icon.icon!.matchTextDirection, isTrue);
    expect(Directionality.of(tester.element(back)), TextDirection.rtl);
  });

  testWidgets('phone Sanad models page marks used, deletes hosted others, and offers downloads', (tester) async {
    final dictation = modelsDictation();
    await pumpModelsPage(
      tester,
      size: const Size(390, 844),
      dictation: dictation.cubit,
    );
    await _openSanadModels(tester);

    expect(find.byKey(ModelsChangeKeys.sanadModelsPage), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
    expect(find.byType(ModelsChangeLoading), findsOneWidget);

    dictation.transport.controller.add(
      _status(selected: 'whisper-ar', models: _catalog()),
    );
    await _frames(tester);

    final l10n = _l10n(tester);
    expect(find.text(l10n.modelsSanadInstalled), findsOneWidget);
    expect(find.text(l10n.modelsSanadAvailable), findsOneWidget);
    expect(find.byKey(ModelsChangeKeys.sanadUsed('whisper-ar')), findsOneWidget);
    expect(find.byKey(ModelsChangeKeys.sanadDelete('whisper-ar')), findsNothing);
    expect(find.byKey(ModelsChangeKeys.sanadDelete('whisper-en')), findsOneWidget);
    expect(find.byKey(ModelsChangeKeys.sanadDelete('path-custom')), findsNothing);
    expect(find.byKey(ModelsChangeKeys.sanadRow('path-custom')), findsOneWidget);
    expect(find.byKey(const Key('dictation_download_whisper-small')), findsOneWidget);
    expect(find.text(l10n.modelsSanadNote), findsOneWidget);

    final usedTop = tester.getTopLeft(find.byKey(ModelsChangeKeys.sanadRow('whisper-ar'))).dy;
    final otherTop = tester.getTopLeft(find.byKey(ModelsChangeKeys.sanadRow('whisper-en'))).dy;
    expect(usedTop, lessThan(otherTop));

    await tester.tap(find.byKey(const Key('dictation_download_whisper-small')));
    await tester.pump();
    expect(dictation.transport.commands, contains('install'));
    final installIndex = dictation.transport.commands.indexOf('install');
    expect(dictation.transport.commandPayloads[installIndex], {
      'model_id': 'whisper-small',
    });
  });

  testWidgets('desktop Sanad models opens a 480 wide centered window', (tester) async {
    final dictation = modelsDictation();
    await pumpModelsPage(tester, dictation: dictation.cubit);
    await _openSanadModels(tester);

    expect(find.byKey(ModelsChangeKeys.sanadModelsPage), findsOneWidget);
    expect(find.byType(Scaffold), findsOneWidget);
    expect(
      tester.getSize(find.byKey(ModelsChangeKeys.sanadModelsPage)).width,
      480,
    );
    // The desktop window is the shared dialog glass, one blur 15.
    expect(find.byType(GlassDialogSurface), findsOneWidget);
    final blur = tester.widgetList<BackdropFilter>(
      find.descendant(
        of: find.byType(GlassDialogSurface),
        matching: find.byType(BackdropFilter),
      ),
    );
    expect(blur, hasLength(1));
    expect(blur.single.filter, AppGlass.dialogFilter);
    dictation.transport.controller.add(
      _status(selected: 'whisper-ar', models: _catalog()),
    );
    await _frames(tester);
    expect(find.byKey(ModelsChangeKeys.sanadRow('whisper-ar')), findsOneWidget);

    await tester.tap(find.byKey(ModelsChangeKeys.sanadBack));
    await _frames(tester);
    expect(find.byKey(ModelsChangeKeys.sanadModelsPage), findsNothing);
  });

  testWidgets('delete asks for confirmation, cancel sends nothing, confirm deletes after stt_status', (tester) async {
    final dictation = modelsDictation();
    await pumpModelsPage(
      tester,
      size: const Size(390, 844),
      dictation: dictation.cubit,
    );
    await _openSanadModels(tester);
    dictation.transport.controller.add(
      _status(selected: 'whisper-ar', models: _catalog()),
    );
    await _frames(tester);

    final l10n = _l10n(tester);
    await tester.tap(find.byKey(ModelsChangeKeys.sanadDelete('whisper-en')));
    await _frames(tester);
    expect(find.byType(GlassAlertDialog), findsOneWidget);
    final alertSize = tester.getSize(find.byType(GlassDialogSurface));
    expect(alertSize.width, lessThan(390));
    expect(alertSize.height, lessThan(844));
    expect(find.text(l10n.modelsSanadDeleteTitle), findsOneWidget);
    expect(find.text(l10n.modelsSanadDeleteConfirm('Whisper English')), findsOneWidget);

    await tester.tap(find.text(l10n.cancel));
    await _frames(tester);
    expect(find.byType(GlassAlertDialog), findsNothing);
    expect(dictation.transport.commands, isNot(contains('deleteModel')));
    expect(find.byKey(ModelsChangeKeys.sanadRow('whisper-en')), findsOneWidget);

    await tester.tap(find.byKey(ModelsChangeKeys.sanadDelete('whisper-en')));
    await _frames(tester);
    await tester.tap(find.byKey(ModelsChangeKeys.sanadConfirmDelete));
    await _frames(tester);
    expect(dictation.transport.commands, contains('deleteModel'));
    final deleteIndex = dictation.transport.commands.indexOf('deleteModel');
    expect(dictation.transport.commandPayloads[deleteIndex], {
      'model_id': 'whisper-en',
    });

    dictation.transport.controller.add(
      _status(
        selected: 'whisper-ar',
        models: _catalog().where((model) => model['id'] != 'whisper-en').toList(),
      ),
    );
    await _frames(tester);
    expect(find.byKey(ModelsChangeKeys.sanadRow('whisper-en')), findsNothing);
    expect(find.byKey(ModelsChangeKeys.sanadRow('whisper-ar')), findsOneWidget);
  });

  testWidgets('delete refusal maps model_in_use and generic failures without removing the row', (tester) async {
    final dictation = modelsDictation();
    await pumpModelsPage(
      tester,
      size: const Size(390, 844),
      dictation: dictation.cubit,
    );
    await _openSanadModels(tester);
    dictation.transport.controller.add(
      _status(selected: 'whisper-ar', models: _catalog()),
    );
    await _frames(tester);
    final l10n = _l10n(tester);

    await tester.tap(find.byKey(ModelsChangeKeys.sanadDelete('whisper-en')));
    await _frames(tester);
    await tester.tap(find.byKey(ModelsChangeKeys.sanadConfirmDelete));
    await _frames(tester);
    dictation.transport.controller.add({
      'event': 'dictation_error',
      'code': 'model_in_use',
    });
    await _frames(tester);

    expect(find.text(l10n.modelsSanadDeleteInUse), findsOneWidget);
    expect(find.byKey(ModelsChangeKeys.sanadRow('whisper-en')), findsOneWidget);

    // The refusal kept the transport and projection, so another delete attempt
    // still carries the row and can be retried.
    await tester.tap(find.byKey(ModelsChangeKeys.sanadDelete('whisper-en')));
    await _frames(tester);
    await tester.tap(find.byKey(ModelsChangeKeys.sanadConfirmDelete));
    await _frames(tester);
    expect(
      dictation.transport.commands.where((c) => c == 'deleteModel').length,
      2,
    );
  });

  testWidgets('generic delete refusal maps to delete failed and keeps the row', (tester) async {
    final dictation = modelsDictation();
    await pumpModelsPage(
      tester,
      size: const Size(390, 844),
      dictation: dictation.cubit,
    );
    await _openSanadModels(tester);
    dictation.transport.controller.add(
      _status(selected: 'whisper-ar', models: _catalog()),
    );
    await _frames(tester);
    final l10n = _l10n(tester);

    await tester.tap(find.byKey(ModelsChangeKeys.sanadDelete('whisper-en')));
    await _frames(tester);
    await tester.tap(find.byKey(ModelsChangeKeys.sanadConfirmDelete));
    await _frames(tester);
    dictation.transport.controller.add({
      'event': 'dictation_error',
      'code': 'unexpected_refusal',
    });
    await _frames(tester);

    expect(find.text(l10n.modelsSanadDeleteFailed), findsOneWidget);
    expect(find.byKey(ModelsChangeKeys.sanadRow('whisper-en')), findsOneWidget);
  });

  testWidgets('loading or failure keeps the page visible and Retry re-asks the daemon', (tester) async {
    final dictation = modelsDictation();
    await pumpModelsPage(
      tester,
      size: const Size(390, 844),
      dictation: dictation.cubit,
    );
    await _openSanadModels(tester);
    expect(find.byType(ModelsChangeLoading), findsOneWidget);

    dictation.transport.controller.add(_status(selected: null, models: const []));
    await _frames(tester);
    dictation.transport.controller.add({
      'event': 'dictation_error',
      'code': 'relay_unavailable',
    });
    await _frames(tester);

    expect(find.byKey(ModelsChangeKeys.sanadModelsPage), findsOneWidget);
    expect(find.byKey(ModelsChangeKeys.retry), findsOneWidget);

    final beforeStatus = dictation.transport.commands.where((c) => c == 'status').length;
    await tester.tap(find.byKey(ModelsChangeKeys.retry));
    await _frames(tester);
    final afterStatus = dictation.transport.commands.where((c) => c == 'status').length;
    expect(afterStatus, beforeStatus + 1);

    dictation.transport.controller.add(
      _status(selected: 'whisper-ar', models: _catalog()),
    );
    await _frames(tester);
    expect(find.byKey(ModelsChangeKeys.sanadRow('whisper-ar')), findsOneWidget);
    expect(find.byKey(ModelsChangeKeys.retry), findsNothing);
  });
}
