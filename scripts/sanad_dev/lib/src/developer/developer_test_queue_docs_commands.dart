part of '../../sanad_dev_cli.dart';

/// Cheap offline governance and release-integrity checks CI runs.
List<List<String>> testQueueDocsGovernanceCommands() => [
  ['ruby', 'scripts/community/validate_governance.rb'],
  ['ruby', 'scripts/ci/check_plan_numbers.rb'],
  ['bash', 'scripts/ci/test_plan_numbers.sh'],
  ['ruby', 'scripts/ci/check_done_gates.rb'],
  ['bash', 'scripts/ci/test_done_gates.sh'],
  ['ruby', 'scripts/ci/check_workflow_fork_guards.rb'],
  ['bash', 'scripts/ci/test_workflow_fork_guards.sh'],
  [
    'bash',
    '-c',
    r'''! grep -R "[p]ull_request_target" .github/workflows''',
  ],
  [
    'bash',
    '-c',
    r"""! grep -R -E '[f]irebase|[g]oogle-services|[G]oogleService-Info' .github/workflows""",
  ],
  [
    'bash',
    '-c',
    r"""! git ls-files | grep -E '\.(p12|p8|jks|keystore|mobileprovision|provisionprofile)$'""",
  ],
  [
    'bash',
    '-c',
    r"""! git ls-files | grep -E '(^|/)dsa_priv\.pem$|(^|/)appcast(-rc)?\.xml$'""",
  ],
  [
    'bash',
    '-c',
    r"""! grep -E 'WINDOWS_SIGNING_PFX|Prepared Authenticode|Authenticode verification' .github/workflows/release.yml scripts/install.ps1 client/release/windows/release.ps1""",
  ],
  // Temporary publication gate: the required reviewer is temporarily unavailable.
  [
    'bash',
    '-c',
    r"""sed -n '/^  publish:$/,/^  [^ ]/p' .github/workflows/release.yml | grep -F '# Owner decision 2026-12-28: the required reviewer is temporarily unavailable'""",
  ],
  [
    'bash',
    '-c',
    r'''sed -n '/^  publish:$/,/^  [^ ]/p' .github/workflows/release.yml | grep -Fx "    if: \$""{{ always() && !cancelled() && needs.draft.result == 'success' && needs.validate.outputs.validation_only != 'true' && github.event_name == 'push' && github.ref_type == 'tag' && github.repository == 'EastStarAI/sanad-agent' }}"''',
  ],
  [
    'bash',
    '-c',
    r"""if sed -n '/^  publish:$/,/^  [^ ]/p' .github/workflows/release.yml | grep -F 'environment:'; then exit 1; fi""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F 'validation_only:' .github/workflows/release.yml""",
  ],
  [
    'bash',
    '-c',
    r"""test "$(git ls-files '.vscode/*.json' | sort)" = $'.vscode/extensions.json\n.vscode/launch.json\n.vscode/tasks.json'""",
  ],
  [
    'ruby',
    '-rjson',
    '-e',
    'ARGV.each { |path| JSON.parse(File.read(path)) }',
    '.vscode/extensions.json',
    '.vscode/launch.json',
    '.vscode/tasks.json',
  ],
  [
    'bash',
    '-c',
    r"""! grep -R -E '/Users/|/Volumes/|[A-Za-z]:[/\\]' .vscode""",
  ],
  [
    'ruby',
    '-rjson',
    '-e',
    'values = JSON.parse(File.read(".vscode/tasks.json")).fetch("tasks")'
        '.flat_map { |task| [task["label"], task["command"], *Array(task["args"])] }.compact; '
        'abort("ownership-sensitive VS Code task") if values.any? { |value| '
        r'value.match?(/\b(?:switch|stop|restart|takeover)\b|cleanup-target-orphans/i) }',
    '.vscode/tasks.json',
  ],
  ['bash', 'scripts/community/test_sync_labels.sh'],
  ['ruby', 'scripts/community/simulate_workflows.rb'],
  [
    'bash',
    '-c',
    r"""grep -F 'name: Select and verify validated candidate' .github/workflows/release.yml""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F 'name: Publish the verified candidate into this run' .github/workflows/release.yml""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F 'vars.RELEASE_CANDIDATE_PROMOTION' .github/workflows/release.yml""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F "(needs.candidate.outputs.mode == 'promote' && needs.candidate.result == 'success' && needs.assemble.result == 'skipped')" .github/workflows/release.yml""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F "needs.candidate.outputs.mode != 'promote' && needs.assemble.result == 'success'" .github/workflows/release.yml""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F "needs.agent.result == 'success'" .github/workflows/release.yml""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F 'case "$mode" in' .github/workflows/release.yml""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F 'mode=rebuild' scripts/release/promote_release_candidate.sh""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F -- '--signer-workflow "$REPO/$WORKFLOW_PATH"' scripts/release/promote_release_candidate.sh""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F -- '--source-ref "$SIGNER_REF"' scripts/release/promote_release_candidate.sh""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F -- '--source-digest "$SHA"' scripts/release/promote_release_candidate.sh""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F -- '--deny-self-hosted-runners' scripts/release/promote_release_candidate.sh""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F "readonly SIGNER_REF='refs/heads/main'" scripts/release/promote_release_candidate.sh""",
  ],
  ['bash', '-n', 'scripts/release/promote_release_candidate.sh'],
  [
    'bash',
    '-c',
    r"""grep -F 'local tag_version="${TAG#v}"' scripts/release/promote_release_candidate.sh""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F 'local tag_marketing="${tag_version%%-*}"' scripts/release/promote_release_candidate.sh""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F -- '--artifact-version "$ARTIFACT_VERSION"' .github/workflows/release.yml""",
  ],
  [
    'bash',
    '-c',
    r"""! grep -Fq -- '--version' scripts/release/promote_release_candidate.sh""",
  ],
  [
    'bash',
    '-c',
    r"""! grep -Fq -- '--version "$VERSION"' .github/workflows/release.yml""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F 'name: Create immutable Draft candidate' .github/workflows/release.yml""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F 'name: Build and verify signed private IPA' .github/workflows/release.yml""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F 'fvm flutter test test/tool/app_web_startup_contract_test.dart' .github/workflows/release.yml""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F 'fvm flutter test --platform chrome test/web/web_startup_platform_guard_test.dart' .github/workflows/ci.yml""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F 'fvm flutter test --platform chrome test/web/web_startup_platform_guard_test.dart' .github/workflows/release.yml""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F 'build/web/sanad-public-sha.txt' .github/workflows/release.yml""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F 'xcrun notarytool log "$submission_id"' .github/workflows/release.yml""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F '.status == "Accepted"' .github/workflows/release.yml""",
  ],
  [
    'bash',
    '-c',
    r"""grep -F '.ticketContents[]' .github/workflows/release.yml""",
  ],
];
