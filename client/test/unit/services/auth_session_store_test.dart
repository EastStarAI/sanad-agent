import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sanad_client/features/auth/infrastructure/auth_session_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late FileAuthSessionStore store;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('sanad_auth_store');
    store = FileAuthSessionStore(directoryPath: directory.path);
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  test('writes atomically and advances the generation on every rotation', () async {
    final first = await store.write(accessToken: 'access-1', refreshToken: 'refresh-1');
    expect(first.generation, 1);
    expect(first.refreshToken, 'refresh-1');

    final second = await store.write(accessToken: 'access-2', refreshToken: 'refresh-2');
    expect(second.generation, 2);

    final restored = await store.read();
    expect(restored!.accessToken, 'access-2');
    expect(restored.refreshToken, 'refresh-2');
    expect(restored.generation, 2);

    final leftovers = directory
        .listSync()
        .map((entry) => entry.path)
        .where((path) => path.endsWith('.tmp'))
        .toList();
    expect(leftovers, isEmpty, reason: 'the temporary file is renamed into place');
  });

  test('a temporary file that never reached the rename is ignored', () async {
    await store.write(accessToken: 'access-1', refreshToken: 'refresh-1');
    final file = File('${directory.path}/${FileAuthSessionStore.fileName}');
    await File('${file.path}.tmp').writeAsString('{"access_token":"torn"');

    final restored = await store.read();

    expect(restored!.accessToken, 'access-1');
    expect(restored.refreshToken, 'refresh-1');
  });

  test('a corrupt session file reads as absent instead of the previous token', () async {
    await store.write(accessToken: 'access-1', refreshToken: 'refresh-1');
    final file = File('${directory.path}/${FileAuthSessionStore.fileName}');
    await file.writeAsString('not-json');

    expect(await store.read(), isNull);
  });

  test('clear removes the durable pair', () async {
    await store.write(accessToken: 'access-1', refreshToken: 'refresh-1');

    await store.clear();

    expect(await store.read(), isNull);
    expect(File('${directory.path}/${FileAuthSessionStore.fileName}').existsSync(), isFalse);
  });

  test('migrates a legacy preferences pair once and then owns it', () async {
    final prefs = await SharedPreferences.getInstance();
    final legacy = PreferencesAuthSessionStore(prefs);
    await legacy.write(accessToken: 'legacy-access', refreshToken: 'legacy-refresh');

    final migrating = FileAuthSessionStore(directoryPath: directory.path, fallback: legacy);

    final firstRead = await migrating.read();
    expect(firstRead!.accessToken, 'legacy-access');

    final secondRead = await migrating.read();
    expect(secondRead!.accessToken, 'legacy-access');
    expect(secondRead.generation, firstRead.generation);

    final rotated = await migrating.write(accessToken: 'access-2', refreshToken: 'refresh-2');
    expect(rotated.generation, greaterThan(firstRead.generation));
    expect((await legacy.read())!.refreshToken, 'refresh-2');
  });
}
