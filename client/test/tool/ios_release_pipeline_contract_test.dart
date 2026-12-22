import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// An iOS IPA that is exported from an unsigned `--no-codesign` archive loses
/// the app's own `CODE_SIGN_ENTITLEMENTS`, including
/// `com.apple.developer.associated-domains`. The installed app can then not
/// claim `app.sanad.eaststarai.com/oauth/ios`, iOS keeps the authentication
/// return in Safari, and login fails with "Authentication return failed" while
/// the app code and the portal are correct.
///
/// Both iOS pipelines therefore build and verify through one shared script.
void main() {
  test('both iOS workflows build the IPA through the shared script', () {
    final script = File('release/ios/build_signed_ipa.sh');
    expect(
      script.existsSync(),
      isTrue,
      reason: 'The signed IPA builder is the single owner of the iOS sequence.',
    );
    final scriptBody = script.readAsStringSync();
    expect(scriptBody, contains('--export-options-plist'));
    expect(
      scriptBody,
      isNot(contains('build ipa --release --no-codesign')),
      reason:
          'An unsigned archive loses the app entitlements on export, which is '
          'what broke the iOS authentication return.',
    );
    expect(scriptBody, contains('com.apple.developer.associated-domains'));
    expect(scriptBody, contains('ios/Runner/Runner.entitlements'));
    final entitlements = File('ios/Runner/Runner.entitlements').readAsStringSync();
    expect(
      entitlements,
      contains('<key>aps-environment</key>'),
      reason: 'The app must request the Push entitlement it is signed with.',
    );

    final project = File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync();
    expect(
      'CODE_SIGN_STYLE = Manual;'.allMatches(project),
      hasLength(1),
      reason:
          'Only the Runner Release build signs manually, so a hosted runner '
          'needs no Apple ID account, while Debug and Profile keep automatic '
          'signing for on-device developer runs.',
    );
    expect(
      'PROVISIONING_PROFILE_SPECIFIER = "'.allMatches(project),
      hasLength(1),
      reason:
          'Manual signing must name the reviewed profile for the app target; '
          'the builder fails when it drifts from the export options.',
    );
    expect(scriptBody, contains('Profile drift'));

    for (final workflow in const [
      '../.github/workflows/testflight.yml',
      '../.github/workflows/release.yml',
    ]) {
      final body = File(workflow).readAsStringSync();
      expect(
        body,
        contains('bash release/ios/build_signed_ipa.sh'),
        reason: '$workflow must delegate the iOS IPA sequence to the owner.',
      );
      expect(
        body,
        contains('--build-name='),
        reason:
            '$workflow passes key=value arguments, which the builder must '
            'accept.',
      );
      expect(
        body,
        isNot(contains('--no-codesign')),
        reason:
            '$workflow would archive unsigned and export an app without its '
            'own entitlements.',
      );
      expect(
        body,
        isNot(contains('xcodebuild -exportArchive')),
        reason:
            '$workflow would re-sign from the profile alone and drop the app '
            'entitlements.',
      );
    }
  });

  test(
    'the Store IPA verifier requires production APNs on the app and profile',
    () async {
      // Run only the plist verifier, without building or signing anything.
      final script = File('release/ios/build_signed_ipa.sh').readAsStringSync();
      final verifier = script.split("\"\$expected_profile\" <<'PY'\n").last.split('\nPY\n').first;
      const requested = 'ios/Runner/Runner.entitlements';
      final source = File(requested).readAsStringSync();
      final fixtures = await Directory.systemTemp.createTemp('ios-push-');
      addTearDown(() => fixtures.delete(recursive: true));
      final signed = File('${fixtures.path}/signed.plist');
      final profile = File('${fixtures.path}/profile.plist');
      const name = 'Sanad App Store Push';
      for (final (claim, grant, rejected) in const [
        ('production', 'production', null),
        (null, 'production', 'signed app'),
        ('development', 'production', 'signed app'),
        ('production', null, 'embedded provisioning profile'),
        ('production', 'development', 'embedded provisioning profile'),
      ]) {
        String withEnvironment(String? environment) => source.replaceFirst(
          '<key>aps-environment</key>\n\t<string>development</string>',
          environment == null ? '' : '<key>aps-environment</key><string>$environment</string>',
        );
        await signed.writeAsString(withEnvironment(claim));
        final profileEntitlements = withEnvironment(grant).split('<plist version="1.0">').last.split('</plist>').first;
        await profile.writeAsString(
          '<plist version="1.0"><dict><key>Name</key><string>$name</string>'
          '<key>Entitlements</key>$profileEntitlements</dict></plist>',
        );
        final result = await Process.run('python3', [
          '-c',
          verifier,
          signed.path,
          profile.path,
          requested,
          name,
        ]);
        expect(result.exitCode, rejected == null ? 0 : 1, reason: 'App: $claim; profile: $grant; ${result.stderr}');
        if (rejected != null) {
          expect(result.stderr, contains(rejected));
          expect(result.stderr, contains('aps-environment'));
        }
      }
    },
    skip: Platform.isWindows ? 'The iOS verifier runs on POSIX.' : false,
  );

  test(
    'the shipped builder accepts the key=value form the workflows use',
    () async {
      final result = await Process.run('bash', [
        'release/ios/build_signed_ipa.sh',
        '--build-name=1.0.20',
        '--build-number=21',
        '--export-options=missing/ExportOptions.plist',
      ]);
      expect(
        result.exitCode,
        2,
        reason: 'Argument parsing must reach the argument validation stage.',
      );
      expect(result.stderr, contains('Missing export options'));
      expect(result.stderr, isNot(contains('Unknown argument')));
    },
    skip: Platform.isWindows ? 'The builder is a Bash script exercised on POSIX runners.' : false,
  );
}
