import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/core/update/agent_update_service.dart';
import 'package:sanad_release_contract/release_contract.dart';
import 'package:test/test.dart';

void main() {
  group('ReleaseManifest', () {
    test('resolves immutable RC artifact filenames from marketing names', () {
      expect(
        releaseArtifactFilename(
          'sanad-agent-1.0.0-windows-x64.exe',
          marketingVersion: '1.0.0',
          releaseVersion: ReleaseVersion.parse('1.0.0-rc.2'),
        ),
        'sanad-agent-1.0.0-rc.2-windows-x64.exe',
      );
    });

    test('accepts a canonical stable manifest', () {
      final manifest = ReleaseManifest.fromJson(
        _manifestJson(bytes: [1, 2, 3]),
      );

      expect(manifest.tag, 'v1.1.0');
      expect(
        manifest.findArtifact(
          component: 'agent',
          platform: 'linux',
          architecture: 'x64',
        ),
        isNotNull,
      );
    });

    test('accepts a canonical RC manifest and orders it before stable', () {
      final json = _manifestJson(bytes: [1, 2, 3]);
      json['version'] = '1.1.0-rc.2';
      json['tag'] = 'v1.1.0-rc.2';
      json['channel'] = 'rc';
      final artifacts = json['artifacts']! as List<dynamic>;
      (artifacts.single as Map<String, dynamic>)['url'] =
          'https://github.com/EastStarAI/sanad-agent/releases/download/v1.1.0-rc.2/sanad-agent-1.1.0-linux-x64';

      final manifest = ReleaseManifest.fromJson(json);

      expect(manifest.channel, ReleaseChannel.rc);
      expect(
        manifest.version.compareTo(ReleaseVersion.parse('1.1.0')),
        lessThan(0),
      );
      expect(
        ReleaseVersion.parse(
          '1.1.0-rc.2',
        ).compareTo(ReleaseVersion.parse('1.1.0-rc.1')),
        greaterThan(0),
      );
    });

    test('rejects RC version on the stable channel', () {
      final json = _manifestJson(bytes: [1, 2, 3]);
      json['version'] = '1.1.0-rc.1';
      json['tag'] = 'v1.1.0-rc.1';
      final artifacts = json['artifacts']! as List<dynamic>;
      (artifacts.single as Map<String, dynamic>)['url'] =
          'https://github.com/EastStarAI/sanad-agent/releases/download/v1.1.0-rc.1/sanad-agent-1.1.0-linux-x64';

      expect(
        () => ReleaseManifest.fromJson(json),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects a tag that differs from the marketing version', () {
      final json = _manifestJson(bytes: [1, 2, 3]);
      json['tag'] = 'v2.0.0';

      expect(
        () => ReleaseManifest.fromJson(json),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects a non-canonical artifact URL', () {
      final json = _manifestJson(bytes: [1, 2, 3]);
      final artifacts = json['artifacts']! as List<dynamic>;
      (artifacts.single as Map<String, dynamic>)['url'] =
          'https://example.com/sanad-agent-1.1.0-linux-x64';

      expect(
        () => ReleaseManifest.fromJson(json),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects empty and unknown signature metadata', () {
      for (final signature in ['', 'authenticode']) {
        final json = _manifestJson(bytes: [1, 2, 3]);
        final artifact =
            (json['artifacts']! as List).single as Map<String, dynamic>;
        artifact['signature_type'] = signature;
        expect(
          () => ReleaseManifest.fromJson(json),
          throwsA(isA<FormatException>()),
        );
      }
    });

    test('accepts only the declared unsigned Windows agent policy', () async {
      final json = _manifestJson(bytes: [1, 2, 3]);
      final artifactJson =
          (json['artifacts']! as List).single as Map<String, dynamic>;
      artifactJson
        ..['platform'] = 'windows'
        ..['filename'] = 'sanad-agent-1.1.0-windows-x64.exe'
        ..['url'] =
            'https://github.com/EastStarAI/sanad-agent/releases/download/v1.1.0/sanad-agent-1.1.0-windows-x64.exe'
        ..['signature_type'] = 'unsigned+github-attestation';
      final artifact = ReleaseManifest.fromJson(json).artifacts.single;
      final file = File('${Directory.systemTemp.path}/sanad-trust-test.exe');
      addTearDown(() async {
        if (file.existsSync()) await file.delete();
      });
      await file.writeAsBytes([1, 2, 3]);

      expect(
        await verifyReleaseArtifactTrust(file, artifact: artifact),
        isTrue,
      );

      artifactJson['signature_type'] = 'authenticode';
      expect(
        () => ReleaseManifest.fromJson(json),
        throwsA(isA<FormatException>()),
      );
    });

    test('generates deterministic platform-specific Appcast entries', () {
      final json = _manifestJson(bytes: [1, 2, 3]);
      json['artifacts'] = [
        _clientArtifact(
          platform: 'macos',
          architecture: 'universal',
          extension: 'dmg',
          signatureType: 'developer-id+notarization+sparkle-ed25519',
          updateSignature: 'mac-signature',
        ),
        _clientArtifact(
          platform: 'windows',
          architecture: 'x64',
          extension: 'exe',
          signatureType: 'unsigned+winsparkle-dsa',
          updateSignature: 'windows-signature',
        ),
      ];
      final xml = generateAppcastXml(
        ReleaseManifest.fromJson(json),
        DateTime.utc(2026, 7, 27),
      );

      expect('<item>'.allMatches(xml), hasLength(2));
      expect('<enclosure '.allMatches(xml), hasLength(2));
      expect(xml, contains('sparkle:edSignature="mac-signature"'));
      expect(xml, contains('sparkle:dsaSignature="windows-signature"'));
    });
  });

  // A release may add a component or platform after an Agent or Client was
  // compiled, and that install can never self-update past a parse failure. The
  // manifest therefore parses forward-compatibly while every artifact that is
  // actually installed is still verified strictly.
  group('forward-compatible parsing', () {
    Map<String, dynamic> artifact({
      required String component,
      required String platform,
      required String filename,
      String format = 'executable',
      String signatureType = 'github-attestation',
    }) => {
      'component': component,
      'platform': platform,
      'architecture': 'x64',
      'format': format,
      'filename': filename,
      'url':
          'https://github.com/EastStarAI/sanad-agent/releases/download/'
          'v1.1.0/$filename',
      'sha256': _sha256ForTest([1, 2, 3]),
      'size': 3,
      'public': true,
      'signature_type': signatureType,
    };

    /// A component no shipping build knows: the exact shape of a target added
    /// after this code was compiled.
    Map<String, dynamic> futureTarget() => artifact(
      component: 'agent-launcher',
      platform: 'macos',
      filename: 'sanad-agent-launcher-1.1.0-macos-x64',
    );

    Map<String, dynamic> manifestWith(List<Map<String, dynamic>> artifacts) {
      final json = _manifestJson(bytes: [1, 2, 3]);
      json['artifacts'] = artifacts;
      return json;
    }

    Map<String, dynamic> localAgent() => Map<String, dynamic>.from(
      (_manifestJson(bytes: [1, 2, 3])['artifacts']! as List).single as Map,
    );

    test('parses the component set that first shipped the native runtime', () {
      final manifest = ReleaseManifest.fromJson(
        manifestWith([
          localAgent(),
          artifact(
            component: 'agent-runtime',
            platform: 'linux',
            filename: 'sanad-agent-runtime-1.1.0-linux-x64.tar.gz',
            format: 'tar.gz',
          ),
        ]),
      );

      expect(manifest.unrecognizedTrustTargets, isEmpty);
      expect(
        manifest.findArtifact(
          component: 'agent',
          platform: 'linux',
          architecture: 'x64',
        ),
        isNotNull,
      );
      expect(
        manifest.findArtifact(
          component: 'agent-runtime',
          platform: 'linux',
          architecture: 'x64',
        ),
        isNotNull,
      );
    });

    test('ignores a trust target this build was compiled before', () {
      final manifest = ReleaseManifest.fromJson(
        manifestWith([
          localAgent(),
          futureTarget(),
          artifact(
            component: 'agent',
            platform: 'freebsd',
            filename: 'sanad-agent-1.1.0-freebsd-x64',
          ),
        ]),
      );

      expect(manifest.artifacts, hasLength(3));
      expect(manifest.unrecognizedTrustTargets, [
        'agent-launcher:macos',
        'agent:freebsd',
      ]);
      expect(
        manifest.findArtifact(
          component: 'agent',
          platform: 'linux',
          architecture: 'x64',
        ),
        isNotNull,
      );
    });

    test('still fails closed for a known target with wrong trust metadata', () {
      expect(
        () => ReleaseManifest.fromJson(
          manifestWith([
            {...localAgent(), 'signature_type': 'authenticode'},
            futureTarget(),
          ]),
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('still fails closed for a known target with no trust metadata', () {
      final agent = localAgent()..remove('signature_type');

      expect(
        () => ReleaseManifest.fromJson(manifestWith([agent])),
        throwsA(isA<FormatException>()),
      );
    });

    test('still applies every structural rule to an unknown target', () {
      // Each case must fail for its own structural reason, never for the trust
      // target, so this test keeps proving that an ignored target is still
      // structurally checked instead of passing vacuously on a re-hardened
      // parser.
      final broken = [
        (
          label: 'non-canonical URL',
          entry: {
            ...futureTarget(),
            'url': 'https://example.com/sanad-agent-launcher-1.1.0-macos-x64',
          },
          message: 'Artifact URL is not canonical',
        ),
        (
          label: 'invalid SHA-256',
          entry: {...futureTarget(), 'sha256': '1234'},
          message: 'Invalid SHA-256',
        ),
        (
          label: 'invalid size',
          entry: {...futureTarget(), 'size': 0},
          message: 'Invalid size',
        ),
        (
          label: 'duplicate filename',
          entry: {
            ...futureTarget(),
            'filename': 'sanad-agent-1.1.0-linux-x64',
          },
          message: 'Duplicate artifact',
        ),
      ];

      for (final brokenCase in broken) {
        expect(
          () => ReleaseManifest.fromJson(
            manifestWith([localAgent(), brokenCase.entry]),
          ),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains(brokenCase.message),
            ),
          ),
          reason: brokenCase.label,
        );
      }
    });

    test('never trusts an unknown target for installation', () async {
      final manifest = ReleaseManifest.fromJson(
        manifestWith([futureTarget()]),
      );
      final file = File(
        '${Directory.systemTemp.path}/sanad-forward-compat-trust',
      );
      addTearDown(() async {
        if (file.existsSync()) await file.delete();
      });
      await file.writeAsBytes([1, 2, 3]);

      final result = await verifyReleaseArtifactTrustDetailed(
        file,
        artifact: manifest.artifacts.single,
      );

      expect(result.isTrusted, isFalse);
      expect(result.stage, PlatformTrustStage.metadataValidation);
    });

    test('the publisher gate refuses to publish an unknown target', () {
      final accepted = ReleaseManifest.fromJson(
        _manifestJson(bytes: [1, 2, 3]),
      );
      expect(accepted.requireKnownTrustTargets, returnsNormally);

      final manifest = ReleaseManifest.fromJson(
        manifestWith([localAgent(), futureTarget()]),
      );
      expect(manifest.requireKnownTrustTargets, throwsA(isA<FormatException>()));
    });
  });

  group('macOS platform trust', () {
    test(
      'uses the exact Apple-anchored NanoSoft publisher requirement',
      () async {
        String? executable;
        List<String>? arguments;

        final trusted = await verifyPlatformCodeSignature(
          File('/tmp/sanad-agent-candidate'),
          'macos',
          processRunner: (command, commandArguments) async {
            executable = command;
            arguments = commandArguments;
            return ProcessResult(1, 0, '', '');
          },
        );

        expect(trusted, isTrue);
        expect(executable, '/usr/bin/codesign');
        expect(arguments, [
          '--verify',
          '--strict',
          '--verbose=2',
          '--test-requirement',
          macosAgentPublisherRequirement,
          '/tmp/sanad-agent-candidate',
        ]);
        expect(
          macosAgentPublisherRequirement,
          allOf(
            contains('anchor apple generic'),
            contains('certificate leaf[subject.OU] = "UC2824B99G"'),
            contains('Developer ID Application: NanoSoft LY LLC (UC2824B99G)'),
            isNot(contains('notarized')),
          ),
        );
      },
    );

    test('fails closed when the publisher requirement is rejected', () async {
      final trusted = await verifyPlatformCodeSignature(
        File('/tmp/untrusted-agent-candidate'),
        'macos',
        processRunner: (_, _) async => ProcessResult(1, 3, '', 'rejected'),
      );

      expect(trusted, isFalse);
    });
  });

  group('AgentUpdateService', () {
    late Directory temporaryDirectory;

    setUp(() async {
      temporaryDirectory = await Directory.systemTemp.createTemp(
        'sanad-update-test-',
      );
    });

    tearDown(() async {
      if (temporaryDirectory.existsSync()) {
        await temporaryDirectory.delete(recursive: true);
      }
    });

    test(
      'source-managed mode reports status without changing the checkout',
      () async {
        final executable = File('${temporaryDirectory.path}/sanad')
          ..writeAsStringSync('old');
        final manifest = jsonEncode(_manifestJson(bytes: [1, 2, 3]));
        final service = AgentUpdateService(
          currentVersion: '1.0.0',
          executablePath: executable.path,
          isSourceManaged: true,
          operatingSystem: 'linux',
          architecture: 'x64',
          client: MockClient((_) async => http.Response(manifest, 200)),
        );

        final result = await service.update();

        expect(result.status, AgentUpdateStatus.sourceManaged);
        expect(executable.readAsStringSync(), 'old');
      },
    );

    test('installs an exact verified target', () async {
      final executable = File('${temporaryDirectory.path}/sanad')
        ..writeAsStringSync('old');
      final bytes = utf8.encode('new-agent');
      final artifactFile = File('${temporaryDirectory.path}/artifact')
        ..writeAsBytesSync(bytes);
      final manifestJson = _manifestJson(bytes: bytes);
      final artifact =
          (manifestJson['artifacts']! as List).single as Map<String, dynamic>;
      artifact
        ..['size'] = bytes.length
        ..['sha256'] = await sha256OfFile(artifactFile);
      Uri? requestedArtifact;
      final service = AgentUpdateService(
        currentVersion: '1.0.0',
        executablePath: executable.path,
        isSourceManaged: false,
        operatingSystem: 'linux',
        architecture: 'x64',
        artifactMirrorUri: Uri.parse('http://127.0.0.1/artifacts/'),
        client: MockClient((request) async {
          if (request.url.path.endsWith('release-manifest.json')) {
            return http.Response(jsonEncode(manifestJson), 200);
          }
          requestedArtifact = request.url;
          return http.Response.bytes(bytes, 200);
        }),
      );

      final result = await service.update(targetVersion: '1.1.0');

      expect(result.status, AgentUpdateStatus.restartRequired);
      expect(executable.readAsBytesSync(), bytes);
      expect(
        requestedArtifact?.toString(),
        'http://127.0.0.1/artifacts/sanad-agent-1.1.0-linux-x64',
      );
    });

    test('rejects a manifest revision changed after confirmation', () async {
      final executable = File('${temporaryDirectory.path}/sanad')
        ..writeAsStringSync('old');
      var artifactRequested = false;
      final service = AgentUpdateService(
        currentVersion: '1.0.0',
        executablePath: executable.path,
        isSourceManaged: false,
        operatingSystem: 'linux',
        architecture: 'x64',
        client: MockClient((request) async {
          if (!request.url.path.endsWith('release-manifest.json')) {
            artifactRequested = true;
          }
          return http.Response(
            jsonEncode(_manifestJson(bytes: [1, 2, 3])),
            200,
          );
        }),
      );

      final result = await service.update(
        targetVersion: '1.1.0',
        expectedManifestTag: 'v1.1.0',
        expectedManifestCommit: 'superseded-commit',
      );

      expect(result.status, AgentUpdateStatus.targetMismatch);
      expect(result.message, contains('changed after confirmation'));
      expect(artifactRequested, isFalse);
      expect(executable.readAsStringSync(), 'old');
    });

    test('rejects latest when it differs from the exact target', () async {
      final executable = File('${temporaryDirectory.path}/sanad')
        ..writeAsStringSync('old');
      var artifactRequested = false;
      final service = AgentUpdateService(
        currentVersion: '1.0.0',
        executablePath: executable.path,
        isSourceManaged: false,
        operatingSystem: 'linux',
        architecture: 'x64',
        client: MockClient((request) async {
          if (!request.url.path.endsWith('release-manifest.json')) {
            artifactRequested = true;
          }
          return http.Response(
            jsonEncode(_manifestJson(bytes: [1, 2, 3])),
            200,
          );
        }),
      );

      final result = await service.update(targetVersion: '1.2.0');

      expect(result.status, AgentUpdateStatus.targetMismatch);
      expect(artifactRequested, isFalse);
      expect(executable.readAsStringSync(), 'old');
    });

    test('rejects automatic downgrade without fetching a manifest', () async {
      var requestCount = 0;
      final service = AgentUpdateService(
        currentVersion: '1.2.0',
        executablePath: '${temporaryDirectory.path}/sanad',
        isSourceManaged: false,
        operatingSystem: 'linux',
        architecture: 'x64',
        client: MockClient((_) async {
          requestCount++;
          return http.Response('', 500);
        }),
      );

      final result = await service.update(targetVersion: '1.1.0');

      expect(result.status, AgentUpdateStatus.downgradeRejected);
      expect(requestCount, 0);
    });

    test('coalesces concurrent update requests for one executable', () async {
      final executable = File('${temporaryDirectory.path}/sanad')
        ..writeAsStringSync('old');
      var requestCount = 0;
      final service = AgentUpdateService(
        currentVersion: '1.0.0',
        executablePath: executable.path,
        isSourceManaged: false,
        operatingSystem: 'linux',
        architecture: 'x64',
        client: MockClient((request) async {
          requestCount++;
          if (request.url.path.endsWith('release-manifest.json')) {
            return http.Response(
              jsonEncode(_manifestJson(bytes: [1, 2, 3])),
              200,
            );
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
          return http.Response.bytes([9, 9, 9], 200);
        }),
      );

      final results = await Future.wait([
        service.update(targetVersion: '1.1.0'),
        service.update(targetVersion: '1.1.0'),
      ]);

      expect(
        results.map((result) => result.status),
        everyElement(AgentUpdateStatus.checksumFailed),
      );
      expect(requestCount, 2);
      expect(executable.readAsStringSync(), 'old');
    });

    test(
      'classifies an unavailable manifest endpoint as a network failure',
      () async {
        final executable = File('${temporaryDirectory.path}/sanad')
          ..writeAsStringSync('old');
        final service = AgentUpdateService(
          currentVersion: '1.0.0',
          executablePath: executable.path,
          isSourceManaged: false,
          operatingSystem: 'windows',
          architecture: 'x64',
          client: MockClient((request) async {
            throw http.ClientException('Connection refused.', request.url);
          }),
        );

        final result = await service.update(targetVersion: '1.1.0');

        expect(result.status, AgentUpdateStatus.networkFailed);
        expect(executable.readAsStringSync(), 'old');
      },
    );

    test('rejects an artifact whose checksum differs', () async {
      final executable = File('${temporaryDirectory.path}/sanad')
        ..writeAsStringSync('old');
      final expectedBytes = [1, 2, 3];
      final manifest = jsonEncode(_manifestJson(bytes: expectedBytes));
      final service = AgentUpdateService(
        currentVersion: '1.0.0',
        executablePath: executable.path,
        isSourceManaged: false,
        operatingSystem: 'linux',
        architecture: 'x64',
        client: MockClient((request) async {
          if (request.url.path.endsWith('release-manifest.json')) {
            return http.Response(manifest, 200);
          }
          return http.Response.bytes([9, 9, 9], 200);
        }),
      );

      final result = await service.update();

      expect(result.status, AgentUpdateStatus.checksumFailed);
      expect(executable.readAsStringSync(), 'old');
    });

    test(
      'reports Windows scheduling failure without replacing the running file',
      () async {
        final executable = File('${temporaryDirectory.path}/sanad.exe')
          ..writeAsStringSync('running');
        final staged = File('${temporaryDirectory.path}/sanad.staged')
          ..writeAsStringSync('candidate');
        final service = AgentUpdateService(
          currentVersion: '1.0.0',
          executablePath: executable.path,
          isSourceManaged: false,
          operatingSystem: 'windows',
          architecture: 'x64',
          replacementScheduler: (_) async => false,
        );
        final result = AgentUpdateResult(
          status: AgentUpdateStatus.restartRequired,
          currentVersion: '1.0.0',
          availableVersion: '1.1.0',
          stagedPath: staged.path,
        );

        expect(await service.scheduleWindowsReplacement(result), isFalse);
        expect(executable.readAsStringSync(), 'running');
        expect(staged.existsSync(), isFalse);
      },
    );

    test(
      'schedules a Windows replacement and accepts the staged script',
      () async {
        final executable = File('${temporaryDirectory.path}/sanad.exe')
          ..writeAsStringSync('running');
        final staged = File('${temporaryDirectory.path}/sanad.staged')
          ..writeAsStringSync('candidate');
        var receivedScript = '';
        final service = AgentUpdateService(
          currentVersion: '1.0.0',
          executablePath: executable.path,
          isSourceManaged: false,
          operatingSystem: 'windows',
          architecture: 'x64',
          replacementScheduler: (script) async {
            receivedScript = script;
            return true;
          },
        );
        final result = AgentUpdateResult(
          status: AgentUpdateStatus.restartRequired,
          currentVersion: '1.0.0',
          availableVersion: '1.1.0',
          stagedPath: staged.path,
        );

        expect(await service.scheduleWindowsReplacement(result), isTrue);
        expect(receivedScript, contains("\$target = '${executable.path}'"));
        expect(receivedScript, contains("\$staged = '${staged.path}'"));
        expect(
          receivedScript,
          contains(r'Move-Item -LiteralPath $staged -Destination $target'),
        );
        expect(receivedScript, contains(r'& $target service install'));
        expect(staged.existsSync(), isTrue);
      },
    );

    test(
      'runs the native detached PowerShell replacement handshake on Windows',
      () async {
        final target = File('${temporaryDirectory.path}/sanad-test.cmd')
          ..writeAsStringSync('@exit /b 0\r\n');
        final staged = File('${target.path}.1.1.0.staged')
          ..writeAsStringSync('@exit /b 0\r\n');
        final runtimeRoot = Directory('${temporaryDirectory.path}/native')
          ..createSync(recursive: true);
        final runtimeTarget = Directory('${runtimeRoot.path}/windows-x64')
          ..createSync(recursive: true);
        File('${runtimeTarget.path}/onnxruntime.dll').writeAsStringSync('old');
        final runtimeStaged = Directory('${runtimeRoot.path}/windows-x64.staged')
          ..createSync(recursive: true);
        File('${runtimeStaged.path}/onnxruntime.dll').writeAsStringSync('new');
        File('${runtimeRoot.path}/.runtime-install-failed').writeAsStringSync('failed');
        File('${runtimeRoot.path}/.runtime-install-failed.detail').writeAsStringSync('detail');
        final service = AgentUpdateService(
          currentVersion: '1.0.0',
          executablePath: target.path,
          isSourceManaged: false,
          operatingSystem: 'windows',
          architecture: 'x64',
        );
        final result = AgentUpdateResult(
          status: AgentUpdateStatus.restartRequired,
          currentVersion: '1.0.0',
          availableVersion: '1.1.0',
          stagedPath: staged.path,
          runtimeStagedPath: runtimeStaged.path,
        );

        expect(await service.scheduleWindowsReplacement(result), isTrue);
        final resultFile = File('${target.path}.update-result.json');
        await _awaitDetachedHandshake(
          resultFile: resultFile,
          staged: staged,
        );
        expect(
          resultFile.existsSync(),
          isTrue,
          reason:
              'no detached replacement result within '
              '${_detachedHandshakeBudget.inSeconds}s',
        );
        expect(jsonDecode(resultFile.readAsStringSync())['status'], 'started');
        expect(_replacementFiles(staged), isEmpty);
        expect(
          File('${runtimeTarget.path}/onnxruntime.dll').readAsStringSync(),
          'new',
          reason: 'the staged runtime branch must run on native Windows PowerShell.',
        );
        expect(runtimeStaged.existsSync(), isFalse);
        expect(
          File('${runtimeRoot.path}/.runtime-install-failed').existsSync(),
          isFalse,
        );
        expect(
          File('${runtimeRoot.path}/.runtime-install-failed.detail').existsSync(),
          isFalse,
        );
      },
      timeout: _detachedHandshakeTestTimeout,
      skip: Platform.isWindows ? false : 'Windows native PowerShell gate.',
    );

    test(
      'starts the Windows replacement script through WMI outside the agent process tree',
      () async {
        final spacedDirectory = Directory(
          "${temporaryDirectory.path}/Sanad O'Brien Data/bin",
        )..createSync(recursive: true);
        final executable = File('${spacedDirectory.path}/sanad.exe')
          ..writeAsStringSync('running');
        final staged = File('${executable.path}.1.1.0.staged')
          ..writeAsStringSync('candidate');
        String? launcher;
        List<String>? launcherArguments;
        final service = AgentUpdateService(
          currentVersion: '1.0.0',
          executablePath: executable.path,
          isSourceManaged: false,
          operatingSystem: 'windows',
          architecture: 'x64',
          sanadHome: "C:\\Users\\O'Brien\\Sanad Home",
          serviceInstance: "qa'instance",
          windowsReplacementStarter: (name, arguments) async {
            launcher = name;
            launcherArguments = arguments;
            _writeAttemptReadyMarker(staged, arguments);
            return 0;
          },
        );
        final result = AgentUpdateResult(
          status: AgentUpdateStatus.restartRequired,
          currentVersion: '1.0.0',
          availableVersion: '1.1.0',
          stagedPath: staged.path,
        );

        expect(await service.scheduleWindowsReplacement(result), isTrue);
        final attemptId = _attemptIdFromLauncher(launcherArguments!.last);
        final goMarker = File('${staged.path}.replacement-go-$attemptId');
        expect(
          goMarker.existsSync(),
          isTrue,
          reason: 'the go signal is written only after accepting the schedule',
        );
        expect(
          File('${goMarker.path}.tmp').existsSync(),
          isFalse,
          reason: 'go is published by renaming a temporary file.',
        );
        expect(_replacementFiles(staged), hasLength(2));
        expect(launcher, 'powershell.exe');
        expect(
          launcherArguments,
          containsAllInOrder([
            '-NoProfile',
            '-NonInteractive',
            '-ExecutionPolicy',
            'Bypass',
            '-EncodedCommand',
          ]),
        );
        final decoded = _decodePowerShellCommand(launcherArguments!.last);
        expect(decoded, contains('Invoke-CimMethod'));
        expect(decoded, contains('Win32_Process'));
        expect(decoded, contains('MethodName Create'));
        expect(decoded, contains('Win32_ProcessStartup'));
        expect(decoded, contains('-ClientOnly'));
        expect(decoded, contains('ShowWindow'));
        expect(decoded, contains('[uint16]0'));
        expect(decoded, contains('ProcessStartupInformation'));
        final scriptFile = File(_launcherScriptPath(launcherArguments!.last));
        final expectedCommandLine =
            'powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden '
            '-ExecutionPolicy Bypass -File "${scriptFile.path}"';
        expect(
          decoded,
          contains("'${expectedCommandLine.replaceAll("'", "''")}'"),
        );
      },
    );

    test(
      'a failed Windows WMI launch answers schedule_failed and deletes staging',
      () async {
        final executable = File('${temporaryDirectory.path}/sanad.exe')
          ..writeAsStringSync('running');
        final staged = File('${executable.path}.1.1.0.staged')
          ..writeAsStringSync('candidate');
        final result = AgentUpdateResult(
          status: AgentUpdateStatus.restartRequired,
          currentVersion: '1.0.0',
          availableVersion: '1.1.0',
          stagedPath: staged.path,
        );
        for (final starter in <
          Future<int> Function(String, List<String>)
        >[
          (_, _) async => 5,
          (_, _) async =>
              throw ProcessException('powershell.exe', [], 'missing'),
        ]) {
          if (!staged.existsSync()) staged.writeAsStringSync('candidate');
          final service = AgentUpdateService(
            currentVersion: '1.0.0',
            executablePath: executable.path,
            isSourceManaged: false,
            operatingSystem: 'windows',
            architecture: 'x64',
            windowsReplacementStarter: starter,
          );

          expect(await service.scheduleWindowsReplacement(result), isFalse);
          final resultFile = File('${executable.path}.update-result.json');
          expect(
            jsonDecode(resultFile.readAsStringSync())['status'],
            'schedule_failed',
          );
          expect(staged.existsSync(), isFalse);
          expect(
            _replacementFiles(staged),
            isEmpty,
            reason: 'a failed schedule never leaves its attempt files or go signal',
          );
          expect(executable.readAsStringSync(), 'running');
        }
      },
    );

    test(
      'writes the Windows replacement script with a UTF-8 BOM for non-ASCII paths',
      () async {
        final unicodeDirectory = Directory(
          '${temporaryDirectory.path}/Sanad Üser 测试/bin',
        )..createSync(recursive: true);
        final executable = File('${unicodeDirectory.path}/sanad.exe')
          ..writeAsStringSync('running');
        final staged = File('${executable.path}.1.1.0.staged')
          ..writeAsStringSync('candidate');
        final service = AgentUpdateService(
          currentVersion: '1.0.0',
          executablePath: executable.path,
          isSourceManaged: false,
          operatingSystem: 'windows',
          architecture: 'x64',
          sanadHome: '${unicodeDirectory.path}/Sanad Üser',
          serviceInstance: '',
          windowsReplacementStarter: (name, arguments) async {
            _writeAttemptReadyMarker(staged, arguments);
            return 0;
          },
        );
        final result = AgentUpdateResult(
          status: AgentUpdateStatus.restartRequired,
          currentVersion: '1.0.0',
          availableVersion: '1.1.0',
          stagedPath: staged.path,
        );

        expect(await service.scheduleWindowsReplacement(result), isTrue);
        final scriptFile = _replacementFiles(
          staged,
        ).singleWhere((file) => file.path.contains('.replace-'));
        final scriptBytes = scriptFile.readAsBytesSync();
        expect(scriptBytes.sublist(0, 3), [0xEF, 0xBB, 0xBF]);
        final scriptText = utf8.decode(scriptBytes.sublist(3));
        expect(scriptText, contains(executable.path));
        expect(scriptText, contains('${unicodeDirectory.path}/Sanad Üser'));
        expect(scriptText, isNot(contains('\uFFFD')));
      },
    );

    test(
      'Windows replacement attempts keep script and marker paths unique',
      () async {
        final directory = Directory(
          "${temporaryDirectory.path}/Sanad O'Brien Data/bin",
        )..createSync(recursive: true);
        final executable = File('${directory.path}/sanad.exe')
          ..writeAsStringSync('running');
        final staged = File('${executable.path}.1.1.0.staged')
          ..writeAsStringSync('candidate');
        final attempts = <String>[];
        final scripts = <File>[];
        final service = AgentUpdateService(
          currentVersion: '1.0.0',
          executablePath: executable.path,
          isSourceManaged: false,
          operatingSystem: 'windows',
          architecture: 'x64',
          windowsReplacementStarter: (name, arguments) async {
            final scriptFile = File(_launcherScriptPath(arguments.last));
            scripts.add(scriptFile);
            final attemptId = _attemptIdFromScriptFile(scriptFile);
            if (attemptId == null) {
              File('${staged.path}.replacement-ready').writeAsStringSync(
                'staged',
              );
            } else {
              attempts.add(attemptId);
              File(
                '${staged.path}.replacement-ready-$attemptId',
              ).writeAsStringSync('accepted');
            }
            return 0;
          },
        );
        final result = AgentUpdateResult(
          status: AgentUpdateStatus.restartRequired,
          currentVersion: '1.0.0',
          availableVersion: '1.1.0',
          stagedPath: staged.path,
        );

        expect(await service.scheduleWindowsReplacement(result), isTrue);
        expect(await service.scheduleWindowsReplacement(result), isTrue);
        expect(attempts, hasLength(2));
        expect(attempts.first, isNot(attempts.last));
        expect(scripts, hasLength(2));
        expect(scripts.first.path, isNot(scripts.last.path));
        final secondScriptText = utf8.decode(
          scripts.last.readAsBytesSync().sublist(3),
        );
        expect(
          secondScriptText,
          contains('replacement-go-${attempts.last}'),
        );
        expect(
          secondScriptText,
          isNot(contains('replacement-go-${attempts.first}')),
          reason: 'a surviving earlier go file cannot release this worker.',
        );
        expect(
          File('${staged.path}.replacement-go-${attempts.last}').existsSync(),
          isTrue,
        );
      },
    );

    test(
      'passes the effective Home and service instance into both Windows service installs',
      () async {
        final executable = File('${temporaryDirectory.path}/sanad.exe')
          ..writeAsStringSync('running');
        final staged = File('${executable.path}.1.1.0.staged')
          ..writeAsStringSync('candidate');
        var receivedScript = '';
        final service = AgentUpdateService(
          currentVersion: '1.0.0',
          executablePath: executable.path,
          isSourceManaged: false,
          operatingSystem: 'windows',
          architecture: 'x64',
          sanadHome: "C:\\Users\\O'Brien\\Sanad Home",
          serviceInstance: "qa'instance",
          replacementScheduler: (script) async {
            receivedScript = script;
            return true;
          },
        );
        final result = AgentUpdateResult(
          status: AgentUpdateStatus.restartRequired,
          currentVersion: '1.0.0',
          availableVersion: '1.1.0',
          stagedPath: staged.path,
        );

        expect(await service.scheduleWindowsReplacement(result), isTrue);
        expect(
          receivedScript,
          contains(r"$env:SANAD_HOME = 'C:\Users\O''Brien\Sanad Home'"),
        );
        expect(
          receivedScript,
          contains(r"$env:SANAD_SERVICE_INSTANCE = 'qa''instance'"),
        );
        final installs = RegExp(
          r'&\s*\$target\s+service install',
        ).allMatches(receivedScript).map((match) => match.start).toList();
        expect(installs, hasLength(2));
        final homeAssignment = receivedScript.indexOf(r'$env:SANAD_HOME = ');
        final instanceAssignment = receivedScript.indexOf(
          r'$env:SANAD_SERVICE_INSTANCE = ',
        );
        expect(homeAssignment, lessThan(installs.first));
        expect(instanceAssignment, lessThan(installs.first));
        expect(homeAssignment, lessThan(installs.last));
        expect(instanceAssignment, lessThan(installs.last));
      },
    );

    test(
      'does not schedule a Windows replacement on a non-Windows service',
      () async {
        final service = AgentUpdateService(
          currentVersion: '1.0.0',
          executablePath: '/tmp/sanad',
          isSourceManaged: false,
          operatingSystem: 'macos',
          architecture: 'arm64',
          replacementScheduler: (_) async => true,
        );
        final result = AgentUpdateResult(
          status: AgentUpdateStatus.restartRequired,
          currentVersion: '1.0.0',
          availableVersion: '1.1.0',
          stagedPath: '/tmp/sanad.staged',
        );

        expect(await service.scheduleWindowsReplacement(result), isFalse);
      },
    );

    test(
      'buildWindowsReplacementScript restores and starts the backup path',
      () {
        final script = AgentUpdateService.buildWindowsReplacementScript(
          target: "C:\\path\\sanad.exe",
          staged: "C:\\path\\sanad.1.1.0.staged",
          attemptId: 'abc123',
        );
        expect(script, contains(r'$backup = "$target.rollback"'));
        expect(script, contains(r'$lockPath = "$target.update.lock"'));
        expect(script, contains('[System.IO.File]::Open'));
        expect(script, contains(r'Set-Content -LiteralPath $readyMarker'));
        expect(script, isNot(contains(r'Test-Path $')));
        expect(script, contains(r'$readyMarker = "$staged.replacement-ready-abc123"'));
        expect(script, contains(r'$goMarker = "$staged.replacement-go-abc123"'));
        final readyIndex = script.indexOf(r'Set-Content -LiteralPath $readyMarker');
        final goWaitIndex = script.indexOf(
          r'-not (Test-Path -LiteralPath $goMarker)',
        );
        final swapLoopIndex = script.indexOf(
          r'$deadline = (Get-Date).AddSeconds(120)',
        );
        final backupMoveIndex = script.indexOf(
          r'Move-Item -LiteralPath $target -Destination $backup',
        );
        expect(goWaitIndex, greaterThan(readyIndex));
        expect(goWaitIndex, lessThan(swapLoopIndex));
        expect(goWaitIndex, lessThan(backupMoveIndex));
        expect(script, contains("Write-UpdateResult 'started'"));
        expect(script, contains("Write-UpdateResult 'rollback_completed'"));
        expect(script, contains(r'Remove-Item -LiteralPath $staged -Force'));
        expect(script, contains(r'& $target service install'));
        expect(r'& $target service install'.allMatches(script).length, 2);
        expect(script, contains(r'Remove-Item -LiteralPath $staged -Force'));
      },
    );

    test(
      'buildWindowsReplacementScript clears the runtime failure marker after commit',
      () {
        final script = AgentUpdateService.buildWindowsReplacementScript(
          target: r"C:\path\sanad.exe",
          staged: r"C:\path\sanad.1.1.0.staged",
          runtimeStaged: r"C:\path\native\windows-x64.staged",
          runtimeTarget: r"C:\path\native\windows-x64",
          attemptId: 'abc123',
        );
        expect(
          script,
          contains(
            r'Move-Item -LiteralPath $runtimeStaged -Destination $runtimeTarget -Force',
          ),
        );
        expect(script, contains(r"$runtimeFailureMarker = ''"));
        expect(
          script,
          contains(
            r"Join-Path (Split-Path -LiteralPath $runtimeTarget) '.runtime-install-failed'",
          ),
        );
        expect(
          script,
          isNot(contains(RegExp(r'-LiteralPath\b[^;\r\n]*-Parent'))),
        );
        expect(
          script,
          contains(r'$runtimeFailureDetail = "$runtimeFailureMarker.detail"'),
        );
        final markerCleanup = script.indexOf(
          r'Remove-Item -LiteralPath $runtimeFailureMarker -Force',
        );
        final detailCleanup = script.indexOf(
          r'Remove-Item -LiteralPath $runtimeFailureDetail -Force',
        );
        final serviceInstall = script.indexOf(r'& $target service install');
        expect(markerCleanup, greaterThan(serviceInstall));
        expect(detailCleanup, greaterThan(serviceInstall));
        expect(
          script,
          contains(r'-ErrorAction SilentlyContinue'),
          reason: 'cleanup must not turn a committed replacement into a rollback',
        );
      },
    );

    test('check offers an update from a manifest with an unknown target', () async {
      final executable = File('${temporaryDirectory.path}/sanad')
        ..writeAsStringSync('old');
      final json = _manifestJson(bytes: [1, 2, 3]);
      json['artifacts'] = [
        (json['artifacts']! as List).single,
        {
          'component': 'agent-launcher',
          'platform': 'macos',
          'architecture': 'x64',
          'format': 'executable',
          'filename': 'sanad-agent-launcher-1.1.0-macos-x64',
          'url':
              'https://github.com/EastStarAI/sanad-agent/releases/download/'
              'v1.1.0/sanad-agent-launcher-1.1.0-macos-x64',
          'sha256': _sha256ForTest([4, 5, 6]),
          'size': 3,
          'public': true,
          'signature_type': 'github-attestation',
        },
      ];
      final service = AgentUpdateService(
        currentVersion: '1.0.0',
        executablePath: executable.path,
        isSourceManaged: false,
        operatingSystem: 'linux',
        architecture: 'x64',
        client: MockClient((_) async => http.Response(jsonEncode(json), 200)),
      );

      final result = await service.check();

      expect(result.status, AgentUpdateStatus.updateAvailable);
      expect(result.availableVersion, '1.1.0');
    });

    test('check still rejects broken trust on the local artifact', () async {
      final executable = File('${temporaryDirectory.path}/sanad')
        ..writeAsStringSync('old');
      final json = _manifestJson(bytes: [1, 2, 3]);
      ((json['artifacts']! as List).single as Map<String, dynamic>)
          ['signature_type'] = 'authenticode';
      final service = AgentUpdateService(
        currentVersion: '1.0.0',
        executablePath: executable.path,
        isSourceManaged: false,
        operatingSystem: 'linux',
        architecture: 'x64',
        client: MockClient((_) async => http.Response(jsonEncode(json), 200)),
      );

      final result = await service.check();

      expect(result.status, AgentUpdateStatus.manifestInvalid);
      expect(result.message, contains('signature type'));
    });
  });
}

String _decodePowerShellCommand(String encoded) {
  final bytes = base64Decode(encoded);
  final units = <int>[];
  for (var index = 0; index + 1 < bytes.length; index += 2) {
    units.add(bytes[index] | (bytes[index + 1] << 8));
  }
  return String.fromCharCodes(units);
}

/// The replacement runs in a detached PowerShell process outside this test's
/// control, so its only observable contract is the result file it writes.
/// Wait on a generous wall-clock deadline and exit as soon as the handshake is
/// visible; the poll interval only samples that OS boundary.
const _detachedHandshakeBudget = Duration(seconds: 60);
const _detachedHandshakePollInterval = Duration(milliseconds: 100);

/// Stays above [_detachedHandshakeBudget] so a stalled detached process reports
/// the bounded handshake reason instead of a test-runner timeout.
const _detachedHandshakeTestTimeout = Timeout(Duration(seconds: 120));

Future<void> _awaitDetachedHandshake({
  required File resultFile,
  required File staged,
}) async {
  final deadline = DateTime.now().add(_detachedHandshakeBudget);
  while (DateTime.now().isBefore(deadline)) {
    if (resultFile.existsSync() && _replacementFiles(staged).isEmpty) return;
    await Future<void>.delayed(_detachedHandshakePollInterval);
  }
}

List<File> _replacementFiles(File staged) => staged.parent
    .listSync()
    .whereType<File>()
    .where(
      (file) =>
          file.path.startsWith('${staged.path}.') &&
          (file.path.contains('.replace-') ||
              file.path.contains('.replacement-')),
    )
    .toList();

String _launcherScriptPath(String encodedCommand) {
  final command = _decodePowerShellCommand(encodedCommand);
  final match = RegExp(
    r'-File (?:"([^"]+)"|([^\s]+))',
  ).firstMatch(command);
  expect(match, isNotNull, reason: 'launcher command names the script file');
  final path = match!.group(1) ?? match.group(2)!;
  return path.replaceAll("''", "'");
}

String? _attemptIdFromScriptFile(File scriptFile) {
  final bytes = scriptFile.readAsBytesSync();
  final text = utf8.decode(bytes.sublist(3));
  final match = RegExp(
    r'\$readyMarker = "\$staged\.replacement-ready-([0-9a-f]+)"',
  ).firstMatch(text);
  return match?.group(1);
}

String _attemptIdFromLauncher(String encodedCommand) {
  final attemptId = _attemptIdFromScriptFile(
    File(_launcherScriptPath(encodedCommand)),
  );
  expect(attemptId, isNotNull, reason: 'launcher uses an attempt-specific script');
  return attemptId!;
}

void _writeAttemptReadyMarker(File staged, List<String> arguments) {
  final scriptFile = File(_launcherScriptPath(arguments.last));
  final attemptId = _attemptIdFromScriptFile(scriptFile);
  final marker = attemptId == null
      ? '${staged.path}.replacement-ready'
      : '${staged.path}.replacement-ready-$attemptId';
  File(marker).writeAsStringSync('accepted');
}

Map<String, dynamic> _manifestJson({required List<int> bytes}) => {
  'schema_version': 1,
  'version': '1.1.0',
  'build_number': 2,
  'tag': 'v1.1.0',
  'commit': '1234567890abcdef',
  'channel': 'stable',
  'repository': 'EastStarAI/sanad-agent',
  'artifacts': [
    {
      'component': 'agent',
      'platform': 'linux',
      'architecture': 'x64',
      'format': 'executable',
      'filename': 'sanad-agent-1.1.0-linux-x64',
      'url':
          'https://github.com/EastStarAI/sanad-agent/releases/download/v1.1.0/sanad-agent-1.1.0-linux-x64',
      'sha256': _sha256ForTest(bytes),
      'size': bytes.length,
      'public': true,
      'signature_type': 'github-attestation',
    },
  ],
};

String _sha256ForTest(List<int> bytes) {
  const values = '0123456789abcdef';
  var seed = bytes.fold<int>(0, (value, byte) => (value + byte) & 0xff);
  final output = StringBuffer();
  for (var index = 0; index < 64; index++) {
    output.write(values[(seed + index) & 0xf]);
    seed = (seed * 33 + index) & 0xff;
  }
  return output.toString();
}

Map<String, dynamic> _clientArtifact({
  required String platform,
  required String architecture,
  required String extension,
  required String signatureType,
  required String updateSignature,
}) => {
  'component': 'client',
  'platform': platform,
  'architecture': architecture,
  'format': extension,
  'filename': 'sanad-client-1.1.0-$platform-$architecture.$extension',
  'url':
      'https://github.com/EastStarAI/sanad-agent/releases/download/v1.1.0/sanad-client-1.1.0-$platform-$architecture.$extension',
  'sha256': List.filled(64, 'a').join(),
  'size': 42,
  'public': true,
  'signature_type': signatureType,
  'update_signature': updateSignature,
};
