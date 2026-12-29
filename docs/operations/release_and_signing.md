---
title: "Release, Signing, and Deployment Architecture"
description: "The stable release pipeline, protected signing boundaries, artifact publication, and live-release handoff."
---

# Release, Signing, and Deployment Architecture

## Release boundary

The public `EastStarAI/sanad-agent` repository owns CI, artifact construction,
signing orchestration, the release manifest, update-feed generation, and the
canonical installer sources. The current patch release uses marketing version `1.0.30` and build number `30` for both Sanad Agent and Sanad Client. RC tags use `v1.0.30-rc.N`; Stable uses `v1.0.30`. The unpublished `v1.0.3` candidate tag is retained as failed provenance after its Windows smoke gate rejected a PowerShell reserved-variable collision; it owns no GitHub Release or Production asset. Each later candidate records its increasing build number in the checked-in contract.

Pull-request CI is read-only and never receives signing or deployment credentials. A protected validation-only dispatch from `main` can build the complete signed Agent/Client matrix, including a private IPA, as retained private artifacts without a tag, Draft, Release, TestFlight upload, or deployment. Signing jobs use protected GitHub Environments. Assembly remains contents-read; only the separate Draft and publication jobs receive contents-write.

## Automated release preparation

Future releases use the release-delivery reference loaded on demand by the
repository `Sanad Pull Request Lifecycle` skill and the FVM-managed
`agent/tool/release_tool.dart prepare-release` command. The command
accepts one increasing Stable semantic version and build number, validates every
source surface before writing, and updates Agent/Client package metadata, the
`sanad-client` CLI version literal, release-contract package lock entries, native
Windows version resources, the canonical contract/tag/artifact filenames,
release-note identity, changelog slot, and this current-release statement.
`check-preparation` then rejects stale or unfinished release identity before a
pull request can pass CI. The artifact filenames it owns include the
`agent-runtime` archives (`sanad-agent-runtime-<version>-<platform>-<arch>.tar.gz`),
which are published by the native-runtime workflow rather than the Agent
installer: they are renamed with every other versioned artifact, and a stale
literal is rejected by name instead of surfacing later as a duplicate-filename
contract error. Release prose remains derived from merged Git history
by the skill rather than invented by the mechanical command.

A release-preparation pull request may pass without `release-reviewed` only when
`scripts/release/verify_metadata_release_diff.sh` proves the diff is exactly the
12 established metadata/prose files and every changed mechanical line is a
version, build, tag, or canonical artifact-filename substitution. The twelfth
path, `client/lib/features/client_cli/domain/models/client_cli_version.dart`,
is accepted only when the sole changed line is
`const String sanadClientCliVersion = '<X.Y.Z>';`; any other change to that file
stays a source change that needs protected review. The normal protected review
remains fail-closed for any workflow, signing, deployment,
script, installer-logic, task-plan, unrelated-file, or unexpected-line change.
This narrow exception permits the explicitly requested release-delivery
extension to prepare, push, and squash-merge the metadata PR without introducing
an early publication decision. It grants no Environment, secret, tag rewrite, or publication access.

After merge, the skill creates the immutable tag only on the verified public
`main` commit, requires PR #129 merge commit
`872a5b75aec8303bf59ea39e25826d017d0ad714` and every selected merged change to
be ancestors, and identifies the release workflow by both tag and source SHA.
It uses bounded polling and stops on any failed or ambiguous prerequisite. The
one final human decision is requested only when the complete signed candidate,
metadata, attestations, and private Draft have succeeded and the sole pending
protected deployment is `release-publication`. While the temporary publication
gate below is in force, that final decision is the owner's decision-card
approval obtained before the tag is pushed, and the `publish` job runs on the
tag push without a pending Environment deployment.

### The tag run publishes the validated candidate

A release is not built twice. The tag run's `candidate` job looks for the newest
`workflow_dispatch` run of `release.yml` on `main` for the tag's exact commit and
proves, before using anything from it, that the run built this commit on `main`
with this workflow file, that `validate`, every `agent` lane, every `client-*`
lane and `assemble` succeeded in its latest attempt, that exactly one
`<channel>-release-candidate` artifact appears in a bounded one-page response and
is unexpired with more than an hour left, and that the downloaded bytes still
match the manifest, the release contract at
this commit, `SHA256SUMS` and one attestation per attested subject that names
that run, that workflow, `refs/heads/main` and this commit on a GitHub-hosted
runner. The manifest identity is the one a tag run would itself produce: `.tag`,
`.channel`, `.commit` and `.build_number` equal this tag run's, and `.version`
equals the tag without its leading `v` — `1.0.24` for `v1.0.24` and
`1.0.24-rc.1` for `v1.0.24-rc.1`, because `generate-manifest` derives it from the
tag and not from the contract's marketing version. That contract version must
equal the tag's marketing version, which is what still binds the candidate to
this commit's release contract. The file-set proof also requires the SBOM, every private contract
artifact, exactly the sidecars declared by the manifest, and exactly the native
staging tree declared by its per-target descriptors; hidden entries, missing
entries, symlinks, special files, and any extra file or directory are refused.
It then re-uploads the verified bytes into the tag run under the same
artifact name, so the Draft, the Client-alias job and the Production deployment
read one artifact from `github.run_id` exactly as before. Store publication is
the exception that names the artifact-producing run: under promotion the tag run
skipped the Client build lanes and has no `client-android` or
`client-ios-private` artifact, so `store-publication-dispatch` passes the
verified candidate run id as `release_run_id`; on the rebuild path it passes the
current release run id.

The rollout switch is the repository variable `RELEASE_CANDIDATE_PROMOTION`:
`enabled` promotes, `shadow` runs every check and reports `would-promote` in the
job summary but always rebuilds, and unset or any other value skips selection
entirely. Any failure — an unreadable API, candidate-job infrastructure, a
missing or expired artifact, a mismatched manifest, a changed byte, a failed
attestation, or a defect in `scripts/release/promote_release_candidate.sh` —
leaves the tag run on its ordinary rebuild path. Promotion alone requires the
candidate job to succeed; rebuild assembly instead requires every producing
Agent and Client job explicitly, so selector failure cannot suppress the normal
release. Deleting the variable is the instant rollback and needs
no pull request. Because the credential scan, the tag-equals-commit check, the
macOS full-suite gate, `--verify-tag`, the single publication decision (the
`release-publication` approval, or the owner's decision-card approval while the
temporary publication gate is in force), the alias verification and every
`deploy.yml` check still run, promotion removes
a duplicate build rather than a gate.

## Platform-stable release surface gates

The Agent job validates the same release surface on macOS, Linux, and Windows,
so every gate has to mean the same thing on all three.

### Release test scope

A release run proves the complete agent suite on **Linux only** (x64 and arm64),
and the platform-sensitive **macOS subset** plus the CWD-sensitive suites on both
macOS architectures. `scripts/ci/list_test_shard.sh --platform-macos` is the one
declaration of that subset; it covers the real Keychain and file credential
stores, launchd service management, POSIX permissions and atomic rollback, file
locks and Home ownership, native dictation, build-tool paths, and the process and
filesystem owners that use POSIX-only primitives. The Windows lane runs no Agent
suite; it runs the one release-contract test its packaging needs.

The rest of the suite is not unproven, it is proven elsewhere: Public CI runs all
381 agent test files on four Ubuntu shards whenever the Agent lane is selected,
and `.github/workflows/macos-full-suite.yml` runs the same complete suite on
`macos-26` and `macos-15-intel`:

- standalone for platform-path pushes to `main`, `workflow_dispatch`, and pull
  requests carrying the `ci-full` opt-in label;
- as a reusable job in the daily scheduled Public CI run, bound to that
  scheduled run's exact commit and required by `All required checks pass`;
- as a reusable job in `release.yml` on a tag commit without complete
  same-commit proof, before `validate` and every artifact job.

That workflow is deliberately not a branch-protection required check for pull
requests — standalone runs report on the requested commit and are fixed forward
— so a red standalone `macOS full suite` run is not release proof, but does
not block a merge. A tag release does **not** wait for a
pre-existing standalone run: when no complete same-commit proof already exists,
`release.yml` runs the complete suite itself on the tag commit and requires its
macOS test jobs before any artifact is built; when such proof exists, the
reusable suite job is skipped and `validate` verifies that proof again. A
publishing dispatch (`workflow_dispatch` that can publish) requires a
same-commit external run whose actual macOS test jobs succeeded; a
`validation_only` dispatch reports that external evidence as a warning only.
`docs/operations/continuous_integration.md` owns the split and the reasons
behind it.

Two consequences are worth stating explicitly, because they are easy to get
wrong:

- "The release is green" is never evidence that the whole macOS suite is green.
  Only the platform subset runs in the release Agent job; the complete suite is
  the reusable `macOS full suite` job (tag fallback) or a verified external
  same-commit run (tag reuse or publishing dispatch).
- A macOS-only regression stops a tag release before any artifact is built: the
  tag run requires complete macOS proof, running the complete suite on the tag
  commit when no complete same-commit proof already exists. If a
  validation-only dispatch has no green external run, it warns without failing;
  the tag release still requires complete macOS proof before any artifact.

### Release gate on the macOS full suite

The release gate refuses to let a release proceed without complete macOS test
jobs succeeding on the **exact commit** being released. It has two proof paths,
plus the warning-only validation dispatch:

- **Tag push:** a cheap `preflight` job first validates the release contract,
  the tag/commit identity, and that no immutable or Draft release already
  exists; a failure there skips the suite and stops the release. In that same
  job, before the suite can start, one decision step queries the
  `macOS full suite` runs for the tag commit through the shared rule
  `scripts/ci/check_macos_suite_proof.sh` (the same rule the dispatch path
  uses) and skips the reusable suite only on complete same-commit proof. When
  proof exists, `validate` verifies that external proof itself again just as
  the dispatch path does; a skipped suite without proof still refuses the
  release. When no proof exists (no run, another commit, gate-only run,
  incomplete list, a run still in progress, or an unreadable API), the
  reusable `.github/workflows/macos-full-suite.yml` job
  (`needs: preflight`) runs as before and `validate` waits for it. The called
  workflow forces its gate to run for `workflow_call`, so the sharded and
  isolated macOS jobs cannot all skip while the workflow reports success. After
  the reusable job succeeds, `validate` also reads the current run's jobs and
  requires successful jobs in both test families (`Test agent macOS (...)` and
  `Test CWD-sensitive suites macOS (...)`), judging every macOS job by its last
  attempt only. The suite runs in the same workflow run on the tag SHA, so
  there is no race, and the proof lookup never waits or polls.
- **Publishing dispatch:** `validate` queries the Actions API by `head_sha`,
  accepts only a **completed, successful same-commit run**, and checks that run's job list:
  both macOS test families must contain successful jobs, and every test job's
  last attempt must have succeeded. External proof comes from a push or manual
  dispatch of `macos-full-suite.yml`. Pull-request runs report the PR head SHA
  but check out a synthetic merge commit, so even green PR jobs are not proof
  of the reported SHA. A gate-only run, a run for another commit, or the
  candidate's own release lanes never count.
- **`validation_only` dispatch:** publishes nothing, so missing or unsatisfied
  external evidence is reported as a warning and not enforced.

The gate runs in `validate`, which `draft`, `publish`, `client-download-aliases`,
and `production-assets` all depend on, so a failure stops the release before any
artifact is built. It refuses on every state that is not proof:

| Observed state | Tagged release | Publishing dispatch | `validation_only` dispatch |
| --- | --- | --- | --- |
| Complete macOS test jobs succeed on this commit | same-run reusable job passes and current-run jobs are verified, or with pre-existing proof the suite job is skipped and `validate` re-verifies that proof | passes | passes |
| An earlier attempt was cancelled, but the last attempt of every macOS test job succeeded and both families are present | passes once the reusable suite succeeds, or with that proof the suite job is skipped and `validate` re-verifies it | passes if the same-commit run concluded `success` | passes if the same-commit run concluded `success`; otherwise warning only |
| Gate-only external run, or no external run with green macOS test jobs | not proof: the reusable suite runs and its jobs must pass | **fails** | warning only |
| No run for this commit | **fails** unless the reusable suite runs and passes in this run (not proof, so the suite is not skipped) | **fails** | warning only |
| Run still queued or in progress | not applicable: no proof, so the reusable suite runs and `validate` waits for that same-run job | **fails** | warning only |
| Run concluded `failure`, `cancelled`, or `timed_out` | **fails** unless the reusable suite runs and passes in this run (that run is not proof) | **fails** | warning only |
| Actions API or job list unreadable, with no other qualifying evidence | **fails** unless the reusable suite runs and passes in this run (unreadable proof means the suite runs) | **fails** | warning only |
| Suite job skipped without a successful preflight proof decision or fresh complete same-commit proof | **fails** | not applicable | not applicable |

Five details matter for reading the failure:

- **Proof reuse is decided once, before the suite.** `preflight` reads the
  same-commit runs through `scripts/ci/check_macos_suite_proof.sh`, the single
  shared rule also called by `validate` (no second copy of the job rule). Only
  complete proof skips the reusable suite; no proof, another commit, a gate-only
  run, an incomplete job list, a run still in progress, or an unreadable API
  leaves the suite running as before, and the lookup never waits or polls.
  `validate` requires the preflight decision for a skipped tag suite and
  independently rechecks the paginated external run and job lists, even on a
  failed-job rerun that reuses preflight output. For tag fallback it calls the
  same job rule on the current run. `validate` loads that rule from the commit
  that supplied the workflow, not from the dispatch `release_tag` input.
- **The last attempt of each job is what counts.** The gate reads every job of
  every attempt (`filter=all`, paginated). It requires a readable, complete
  list and keeps, for each full job name (including the runner in matrix job
  names), the entry with the highest `run_attempt` (the larger job ID on a tie).
  Shards not rerun still count from their earlier attempt. The gate ignores a
  non-successful job only if its name ends in the test family's unexpanded
  matrix placeholder and that family has an expanded job with a strictly
  higher `run_attempt`. Every remaining macOS test job must conclude `success`;
  failure, cancellation, timeout, skipping, or no conclusion is not proof.
  If a hosted runner never acquired a shard in a tag run, use
  `gh run rerun <run> --failed` on that release run.
  This reruns unsuccessful jobs and their downstream jobs in the same run,
  not the already-successful independent shards.
- **A cancelled duplicate does not un-prove the commit.** For external proof,
  any qualifying completed, successful same-commit run is accepted even when
  a later run on the same commit was cancelled.
  `macos-full-suite.yml` keys every run by ref and commit SHA with
  `cancel-in-progress: false`, so a later `main` push cannot cancel an earlier
  commit's suite; the failure message names the newest run so the operator can
  see what happened.
- **"Still running" is a refusal for a publishing dispatch, not a wait.** The
  gate does not poll. Wait for the external suite to finish, then re-run the
  dispatch; a tag release never waits either: a run still in progress is not
  proof, so the reusable suite runs in the same run and `validate` waits for
  that job.
- **No successful run on the commit for a publishing dispatch.** A failed suite
  stays failed, and a commit that never got a run has no run at all. Dispatch
  the suite on a ref whose head is exactly that commit (`gh workflow run
  macos-full-suite.yml --ref <tag>`); its concurrency group includes the commit
  SHA, so it cannot replace or be cancelled by another `main` push. Then re-run
  the release dispatch. A tag push needs no manual dispatch: its release run
  invokes the suite automatically before `validate` when no complete
  same-commit proof exists.

`validation_only` dispatches publish nothing and are the normal way to build the
matrix before a tag exists, so for them the external evidence is reported as a
warning. A tagged run and a dispatch that requests publication
(`request_publication`) still require that evidence. While the temporary gate
below is in force, no dispatch can publish, regardless of that input.

### Release run concurrency

A release run is cancellable only when it cannot publish anything.

| Run | Concurrency group | Cancellable |
| --- | --- | --- |
| Tagged run (`push` of `v*`) | `protected-<ref name>` | never while running; a pending one only by a newer protected run on the same ref |
| Dispatch with `request_publication` | `protected-<ref name>` | never while running; a pending one only by a newer protected run on the same ref |
| Dispatch with `validation_only` | `validation-<ref>` | superseded by a newer one |

The two conditions are the same three-part test, so a run that can reach
`publish` can never land in the cancellable group: it must be a
`workflow_dispatch`, with `validation_only` true and `request_publication` not
true. A contradictory dispatch (`validation_only` with `request_publication`)
stays in the protected group and then fails at `validate`, where that combination
is already rejected.

The separation matters because a validation dispatch and a publishable run can
share a ref: before this split both were `release-candidate-<ref>` with
`cancel-in-progress: false`, so a validation dispatch queued behind a running
publishable run, and a fresh validation dispatch replaced any publishable run
still *pending* in that group. Publishing runs are now serialized only against
each other: a newer one waits for the older one and supersedes only a *pending*
run, never a running one, and a validation dispatch can no longer touch either.

The suite a release lane *does* run must stay priced: a fixed per-case
`dart run` compilation is the largest avoidable cost on the slowest runner, so
real-CLI tests spawn one compiled kernel artifact per suite
(`agent/test/support/compiled_agent_cli.dart`), and a cross-process wait is a
state observation with a measured deadline rather than a short fixed timer.

Linux arm64 is a supported Agent target and uses the GitHub-hosted
`ubuntu-24.04-arm` runner with the same steps, `release-build` Environment, and
trust policy as Linux x64: both carry SHA-256 plus GitHub attestation and no
platform code signature. `requiredAgentReleaseTargets` in
`release/contract/lib/release_contract.dart` is the single declaration of that
matrix; `validate-contract` and `check-preparation` fail when a contract omits a
declared target, and the release-security CI job fails when the release matrix
and that list disagree. Adding an architecture therefore means adding the
contract row and the release job together. The public installer resolves the
Agent by platform plus architecture only, so it reports the requested target
instead of substituting a different architecture's binary.

The pinned Flutter SDK publishes no Linux arm64 archive, so the arm64 job cannot
use the FVM-managed Flutter SDK that every other Agent job installs. The Agent
build needs the Dart AOT compiler only, so that job installs the standalone Dart
SDK through `.github/actions/setup-dart`: the version comes from
`scripts/ci/dart_sdk_version.txt`, the archive is the publisher's
`dartsdk-linux-arm64-release.zip` verified against the checksum pinned in that
action, and the action fails unless `dart --version` reports the pin. The pin and
the Dart SDK bundled with `.fvmrc`'s Flutter must match, and
`agent/test/guards/dart_sdk_pin_test.dart` fails on the ordinary lanes as soon as
they diverge. No lane may install an unpinned or architecture-mismatched SDK.

That lane produces the whole Agent payload, not just the executable: it builds
and verifies the whisper runtime with its own Dart, stages it into the same
`dist/`, archives `sanad-agent-runtime-<release>-linux-arm64.tar.gz`, and loads
the packaged library in a real process before the artifact is uploaded. Every
runtime step in that job therefore selects the executable through the job's
`DART` variable instead of naming `fvm dart`, and the whisper build cache is
keyed by the runner label so an arm64 slice is never restored from an x64 build.
The contract row for that archive is `linux`/`arm64`, and
`agent/test/tool/native_runtime_package_contract_test.dart` fails when a
published Agent target has no matching `agent-runtime` row.

The official Agent target list is a build-matrix statement, not a statement
about packaging. A Linux arm64 **Client** package (`.deb` and portable `tar.gz`)
remains a separate follow-up: it needs an arm64 Linux build gate, an arm64
`flutter build linux` verification, and its own manifest and alias handling,
and it cannot reuse this Dart-only path because the Flutter SDK itself has no
Linux arm64 distribution.

Generated sources are compared and hashed as canonical LF text.
`agent/tool/generate_bundled_skills.dart` and
`agent/tool/generate_model_capability_defaults.dart` compare the rendered output
with the on-disk file after collapsing `CRLF` to `LF`, hash and embed bundled
skill content in that canonical form, and validate every manifest path in the
POSIX context before joining it with the platform separator. `.gitattributes`
pins `eol=lf` for `agent/bundled_skills.json`,
`agent/model_capability_defaults.yaml`, the two generated Dart outputs, and
`.agents/skills/**`, because Git for Windows checks text files out with `CRLF`
by default. Without that pin a clean Windows checkout was reported as stale
output, a clean LF-only manifest entry was rejected as `Unsafe skill source`
once the platform path context rewrote its separators, and a Windows build would
have embedded `CRLF` skill bytes that the committed hashes never described.

The embedded-skill smoke proves that the compiled artifact extracts its bundled
skills into a throwaway `SANAD_HOME` without a daemon, network, or sidecar
assets. `version` and the other `SanadCommandRunner.isPureQuery` queries answer
before Home preparation, so they cannot provide that evidence. The smoke first
asserts that the pure query creates no Home, then runs the read-only non-pure
`skills list --json`, which performs Home bootstrap and the bundled-skill
reconcile, and finally requires the main file from every skill, one nested
reference, and each license.

Every `pwsh` step that runs native commands sets
`$ErrorActionPreference = 'Stop'` together with
`$PSNativeCommandUseErrorActionPreference = $true`, or checks `$LASTEXITCODE`
explicitly. PowerShell does not stop on a non-zero native exit by default, so
the Windows release surface step previously continued past both failing
generator checks and was reported only by its final command. The Windows
running-client upgrade guard remains the deliberate exception: that script
asserts specific native calls are rejected and throws on every unexpected
result, so it keeps its own exit-code handling.

## Artifact channels

| Component | Target | Public channel | Authenticity boundary |
|---|---|---|---|
| Agent | macOS arm64/x64 | GitHub Release | Developer ID, notarization, and GitHub attestation |
| Agent | Linux x64 | GitHub Release | SHA-256 plus GitHub attestation |
| Agent | Linux arm64 | GitHub Release | SHA-256 plus GitHub attestation |
| Agent | Windows x64 | GitHub Release | Temporarily unsigned Windows build for every release; canonical manifest/URL/size/SHA-256 and protected GitHub provenance |
| Client | macOS universal | GitHub Release | Developer ID, notarization, Sparkle EdDSA |
| Client | Linux x64 `.deb` and portable `tar.gz` | GitHub Release | SHA-256 plus GitHub attestation |
| Client | Windows x64 | GitHub Release | Temporarily unsigned Windows build for every release; WinSparkle DSA plus canonical manifest/URL/size/SHA-256 and protected GitHub provenance |
| Client | Android universal APK | GitHub Release | Android release signature; not a supported user install channel |
| Client | Android AAB | Google Play (`com.eaststarai.sanad`) | Android upload signature plus Play App Signing |
| Client | iOS | App Store public release; Internal TestFlight remains the pre-release lane | Apple Distribution and provisioning profile |
| Client | Web | EastStar AI server | Manifest checksum and atomic deployment |

The exact filenames are defined in `release/release-contract.json`. Generated
manifests, checksums, SBOMs, attestations, and Appcast files are release outputs,
not source files.

The Windows exception is policy-based, not version-based. Empty, unknown, or
signed metadata is rejected while `unsigned+github-attestation` for Agent and
`unsigned+winsparkle-dsa` for Client are active. Runtime checksum checks do not
claim to reproduce GitHub attestation verification. When Authenticode becomes
available, a separately reviewed transition changes the centralized contract to
signed-only and rejects newly produced unsigned artifacts; the two policies are
never accepted concurrently by default.

### Verifying a published asset

Published assets carry the Sigstore attestation of the run that built them. When
the release was promoted on tag, that run is the `workflow_dispatch` validation
run on `main`, not the tag run: promotion publishes the proved bytes rather than
rebuilding them, so the provenance names `refs/heads/main` together with the
commit the tag points at. Both cases verify with the same command, and the commit
is always the tag's commit:

```bash
gh attestation verify <file> \
  --repo EastStarAI/sanad-agent \
  --signer-workflow EastStarAI/sanad-agent/.github/workflows/release.yml \
  --source-digest <tag commit>
```

`SHA256SUMS`, the manifest and the Appcast are attested the same way. A
non-reproducible artifact (the macOS and Windows Agents, the DMG, the Windows
exe, the APK) has one attestation per releasing run, so a file that was built and
published twice keeps the earlier attestation only when its bytes were
identical. The tag-run promotion path never adds a second, unproved build to
these assets.

Android debug builds never require or consume the release keystore. Gradle only
requires the external `android/key.properties` file when the requested task is
a release task; a missing file must fail release configuration before an
unsigned APK or AAB can be produced.

The macOS Agent uses Hardened Runtime with the narrowly scoped
`com.apple.security.cs.allow-unsigned-executable-memory` entitlement required by
Dart AOT runtime stubs. The workflow injects the validated release-contract
version at compilation, signs with that entitlement, executes the signed binary,
and submits it for notarization. After Apple accepts the submission, the
workflow fetches the authoritative notary log with a bounded retry and requires
`Accepted`, status code zero, no issues, SHA-256 ticket metadata, and an exact
architecture plus `cdhash` match to the signed executable. This avoids relying
on the local `codesign --test-requirement '=notarized'` online-ticket cache,
which remained unavailable for more than ten minutes despite an accepted ticket
for the exact raw CLI. Runtime installers instead require the canonical size and
SHA-256 plus a valid Apple-anchored Developer ID signature with exact Team ID
`UC2824B99G` and publisher name. They do not repeat the nondeterministic ticket
lookup. A runtime rejection reports a typed, sanitized stage such as
`publisher_requirement`; Agents before v1.0.6 still performed the `=notarized`
lookup during `sanad update` and recover through the official installer, as
described in [Release and Update Architecture](../technical/update_architecture.md#legacy-agent-recovery). `spctl --type execute` is not used because it rejects valid notarized
non-bundle executables.

The hosted macOS Client job restores the exported Sparkle Ed25519 key to a
runner-temporary file and passes that file directly to Sparkle `sign_update`.
It does not import the key through `generate_keys` or depend on interactive
Keychain authorization. Local operator builds may continue using the existing
Keychain when no explicit Sparkle key-file path is supplied. Windows signing
likewise passes `WINSPARKLE_PRIVATE_KEY_PATH` directly to `sign_update`; the DSA
private key is never copied into the Client checkout.

## Stable macOS Agent signing identifier

`codesign` derives the signing identifier from the file name when a call omits
`--identifier`, and the Agent artifact name carries the release version. The
identifier is part of the designated requirement, so every release used to
publish a different requirement. macOS records that requirement as the trusted
code of the Keychain items an application creates, which made each release look
like a different program to the login Keychain: an ACL granted to one version
never covered the next one, and an Agent without a user present could block on a
prompt nobody could answer.

The workflow therefore defines one workflow-level
`SANAD_AGENT_CODESIGN_IDENTIFIER` (`com.eaststarai.sanad.agent`) and passes it to
the macOS Agent `codesign` call. The value contains neither the release version
nor the architecture, because both change per artifact while the identifier must
not. After signing, the workflow fails unless `codesign -d --verbose=2` reports
exactly that `Identifier` and `codesign -d -r-` reports a designated requirement
that names the same identifier and the `UC2824B99G` team OU. The
`release-security` CI job additionally guards the env definition, the
`--identifier` argument, and the requirement assertion as static checks that run
on pull requests, so a future edit cannot silently drop them.

The signed Client `.app`, its nested frameworks, helpers, and bundles, and the
signed disk image stay unchanged. A bundle takes its identifier from its own
bundle identifier, and a bare helper executable inside one keeps the stable file
name its bundle layout gives it; neither carries a release version. A disk image
is not an executable whose requirement can become a Keychain ACL entry. Those are
the only other macOS `codesign` calls in the release surface, so no version-named
standalone executable is signed anywhere else.

### Upgrade behaviour

- Keychain items created by v1.0.18 and v1.0.19 carry authorized-application ACL
  entries for those binaries' exact requirements, which contain
  `identifier "sanad-agent-<version>-macos-<arch>"`.
- The first release with the stable identifier can therefore still prompt once
  for such an item. Choosing **Always Allow** adds the new, now
  version-independent requirement to that item, so every later release with the
  same identifier and team is already authorized for it. Users on the x64 and
  arm64 builds share that outcome, because the identifier does not encode the
  architecture.
- A fresh installation creates its items with the stable requirement directly
  and never prompts.
- `MacOsKeychainAgentSecretStore.write` in `agent/lib/core/auth/agent_secret_store.dart`
  performs `SecItemAdd` with only the item class, the service
  `ai.eaststar.sanad.agent`, the account `<scope>:<key>`, the value, and
  `kSecAttrAccessibleAfterFirstUnlock`. It sets no `kSecAttrAccess` ACL and no
  `kSecAttrAccessGroup`, so macOS defaults the item's authorized applications to
  the creating application, matched by its designated requirement. A later
  `SecItemUpdate` rewrites only the value and leaves that ACL untouched, which is
  why an existing item keeps its old requirement until the new binary is
  authorized once.
- Commands that never open the vault never reach this prompt; the prompt can only
  appear on an actual secret read or write.
- A daemon never reaches it either. `SecretVaultPolicy.daemonEntryDecision` is
  `forbidden` (`daemon_background`), so a daemon either opens its vault without a
  dialog or reports it closed; the one interactive path is `sanad vault authorize`,
  which a person runs in a terminal and which prints no value. A daemon also starts
  its vault without waiting for the store (`SecretVaults.beginOpen()`), so an
  authorization requirement cannot delay its listener or `/health`.
- A source checkout still reads the same `ai.eaststar.sanad.agent` service and the
  same per-Home account as the packaged Agent, so the two identities compete for
  one item. Separating them by runtime kind is the follow-up tracked in
  `docs/plans/tasks/151-vault-startup-and-runtime-isolation.md`; until it lands, a
  development runtime is expected to report `authorization_denied` instead of
  prompting.

### Installer and runtime verification

`scripts/install.sh` and the runtime updater keep verifying the Apple-anchored
NanoSoft publisher requirement — team `UC2824B99G` and the exact
`Developer ID Application: NanoSoft LY LLC` common name — instead of pinning the
identifier. `install.sh` resolves its manifest from `SANAD_RELEASE_MANIFEST_URL`
and validates whatever version that manifest declares, so it must still accept an
older artifact that was signed before the stable identifier existed; pinning the
identifier would reject exactly those installer runs. The identifier is also not
a trust boundary: any signer can assert any identifier, while the Apple anchor,
team, and publisher name decide who is allowed to sign. Release CI pins the
identifier so the ACL continuity above holds; installation and update keep
proving the publisher.

## Protected environments

| Environment | Responsibility |
|---|---|
| `release-build` | Non-secret release builds and candidate retention |
| `apple-signing` | Developer ID signing, notarization, and Sparkle signing |
| `apple-testflight` | Apple Distribution export, optional Internal TestFlight upload, and App Store submission |
| `windows-update-signing` | WinSparkle DSA update signing only; it does not provide Authenticode publisher identity |
| `android-signing` | Android APK/AAB release signing |
| `google-play-publishing` | Google Play Developer API upload to a testing or production track |
| `release-publication` | Atomic publication of an already reviewed Draft RC or Stable Release (temporarily not entered; see Temporary publication gate) |
| `client-downloads-production` | Restricted Production deployment of Stable Client redirects, Web, Appcast, and canonical installer sources |

No environment is added for store publication: `.github/workflows/release-stores.yml`
reuses `google-play-publishing` and `apple-testflight`, and the job that dispatches
it enters none of them.

Signing Environments keep signing secrets isolated and accept deployments only from their exact custom release refs, but they do not require a human reviewer. The one human release decision belongs to `release-publication`, which requires the repository owner after the complete signed candidate, metadata, checksums, SBOM, attestations, and private Draft exist; while the temporary publication gate below is in force, that decision is the owner's approval on a decision card before the tag is pushed. The release owner may additionally add required reviewers to any signing Environment outside Git; that remains an optional protection and no workflow depends on it. `release-build` has no signing responsibility. Repository secret scanning and push protection are enabled. Signing secrets were transferred directly from the validated local signing store to their owning Environments without exposing values in Git, logs, or durable temporary files. The restricted SSH deployment credential set belongs only to `client-downloads-production`; that Environment remains non-interactive and tag-restricted so the already approved Stable release can deploy aliases and Production assets without a second approval. Separate per-surface Environment names must not be introduced without provisioning and protecting them first. Fork, pull-request, and Dependabot workflows remain read-only and cannot trigger the tag/manual release workflow or enter protected environments.

### Temporary publication gate (2026-12-28)

The required reviewer is temporarily unavailable, so the release workflow's
`publish` job does not enter `release-publication`. Until the reviewer returns,
the repository owner approves each release on a decision card before the tag
is pushed. Only a tag push in the canonical repository can publish; no manual
dispatch or fork can publish. Every other gate — Draft creation, checks,
attestations, aliases, Production assets, and store publication — is unchanged,
and no other release path is loosened.

Restore the gate before the next release after the reviewer returns:

1. In GitHub settings, confirm `release-publication` requires exactly the
   available owner reviewer and allows only branch `main` and tags matching `v*`.
2. Revert the standalone temporary gate commit, not the version or store-copy
   commits. If the release PR was squash-merged, reverse only the gate diff
   from that commit. This restores `environment: release-publication`, the
   protected tag-or-explicit-dispatch condition, both original guard assertions,
   and the pre-exception procedures. Preserve newer edits and completed task history.
3. After the restore lands on `main`, run `Probe release publication guard`
   there and verify the owner is prompted before any guarded step runs.

## Secret inventory

Secret values never belong in Git, documentation, logs, release archives, or
unprotected artifacts.

| Secret name | Purpose | Owner and rotation |
|---|---|---|
| `MACOS_DEVELOPER_ID_P12_BASE64` / `MACOS_DEVELOPER_ID_P12_PASSWORD` | macOS application and agent signing | NanoSoft LY LLC; rotate on expiry, compromise, or publisher change |
| `APPLE_API_PRIVATE_KEY_P8_BASE64` / `APPLE_API_KEY_ID` / `APPLE_API_ISSUER_ID` | notarization and App Store Connect uploads | NanoSoft LY LLC; scoped CI key, revoke and replace on compromise |
| `APPLE_DISTRIBUTION_P12_BASE64` / `APPLE_DISTRIBUTION_P12_PASSWORD` | iOS distribution signing | NanoSoft LY LLC; rotate on expiry or compromise |
| `IOS_APP_STORE_PROFILE_BASE64` | `com.eaststarai.sanad` App Store profile | NanoSoft LY LLC; regenerate when certificate, entitlement, or App ID changes |
| `WINDOWS_SIGNING_PFX_BASE64` / `WINDOWS_SIGNING_PFX_PASSWORD` | Future Windows Authenticode signed-only transition | Release owner; not yet available and not required while the temporary unsigned policy is active |
| `ANDROID_KEYSTORE_BASE64` / passwords / `ANDROID_KEY_ALIAS` | Android APK/AAB signing | Release owner; retain encrypted recovery copy for the lifetime of the package ID |
| `PLAY_SERVICE_ACCOUNT_JSON_BASE64` | Google Play Developer API uploads of the signed AAB | Release owner; service account `sanad-play-publisher` with testing-track uploads and the Play release-to-production permission used only by the explicit Play upload dispatch; revoke and replace its JSON key on compromise |
| `SPARKLE_ED25519_PRIVATE_KEY_BASE64` | macOS update signatures | Release owner; rotate only with a documented public-key transition |
| `WINSPARKLE_DSA_PRIVATE_KEY_BASE64` | Windows update signatures | Release owner; rotate only with a documented public-key transition |
| `DEPLOY_SSH_PRIVATE_KEY` / host / user / known-hosts | Web, Appcast, and installer deployment | Server operator; dedicated restricted account and pinned host key |

`GITHUB_TOKEN` is workflow-scoped and receives only the permissions declared by
the owning job.

### iOS Universal Link entitlement

The installed iOS app can only claim `applinks:app.sanad.eaststarai.com` (and the
Development/Staging hosts) when two independent conditions both hold:

1. The **archive is signed**. Exporting an unsigned `--no-codesign` archive with
   a separate `xcodebuild -exportArchive` re-signs the app from the profile alone
   and drops its own `CODE_SIGN_ENTITLEMENTS`, so
   `com.apple.developer.associated-domains` disappears from the IPA even when the
   profile grants it.
2. The **distribution profile grants the capability**. Provisioning profiles
   snapshot App ID capabilities at creation time, and signing is manual with the
   profile named in `client/release/ios/ExportOptions.plist`.

When either is missing, iOS keeps the authentication return in Safari, the
Public edge answers `303 /oauth/ios/callback-failed`, and login fails with
"Authentication return failed" even though the portal, PKCE, and callback code
are correct.

`client/release/ios/build_signed_ipa.sh` is the single owner of the iOS binary:
both the private release `client-ios` job and `Internal TestFlight` call it, and
neither workflow builds or exports an IPA itself. It generates the Flutter
artifacts with `--no-codesign`, then archives through `xcodebuild archive` with
`CODE_SIGN_STYLE=Manual` and the profile named in the export options, because a
hosted runner has no Apple ID account for automatic signing, and an unsigned
archive loses the app entitlements on export. It then exports with
`-exportOptionsPlist` and fails the job unless the exported app claims every host
listed in `client/ios/Runner/Runner.entitlements`, its embedded profile grants the
capability, and that profile is the one the export options name. The Store app
and its embedded profile must both carry `aps-environment=production`. It reads the
profile name from the export options, so the reviewed profile has a single
declaration. Enable the capability on `UC2824B99G.com.eaststarai.sanad`,
create the `Sanad App Store Push` profile, which also carries push, and update
`IOS_APP_STORE_PROFILE_BASE64` before the next upload.

The iOS and macOS Client build jobs and `Internal TestFlight` run on the
GitHub-hosted `xcode-27` image. `.github/actions/select-xcode` reads
`client/release/ios/sdk-requirement.txt` (minimum Xcode 27 and iOS 27 SDK),
selects the newest installed Xcode that satisfies it, exports `DEVELOPER_DIR`,
and fails closed when the image carries no qualifying Xcode, so an image update
cannot silently downgrade the SDK. `client/release/ios/ios_sdk_assertion.sh`
proves the exported app's `DTXcode` is at least `2700` and its `DTSDKName` is an
`iphoneos` SDK with major version at least `27` (a numeric minimum, so
`iphoneos27.0` and later SDKs such as `iphoneos28.0` pass) in both
`build_signed_ipa.sh` (before artifact upload) and `upload_ipa.sh` (before
`xcrun altool`), catching an App Store Connect `ITMS-90725` rejection before
upload. `MinimumOSVersion` remains `15.0`. The offline guards
`client/release/ios/test_ios_sdk_guard.sh` and
`client/release/ios/test_select_xcode_guard.sh` run in the `release-security`
CI lane.

## Apple publisher

Apple signing and Internal TestFlight distribution use the NanoSoft LY LLC
team. The display name is `Sanad` and the bundle identifier is
`com.eaststarai.sanad`. The App Store Connect record is named `Sanad Remote`
because the shorter product names were unavailable; this does not change the
installed display name. The App Store is the public iOS/iPadOS distribution
channel; Internal TestFlight remains the pre-release lane for signed builds that
have not reached App Store review yet.

### App Store review submission

`client/ios/fastlane/Fastfile` owns the App Store version record and the review
submission, and `.github/workflows/appstore-submit.yml` is its only entry point.
The lane never builds, signs, or uploads a binary: `Internal TestFlight` uploads
the build, and this lane waits for App Store Connect to finish processing it,
writes the version's `releaseNotes` for the locales the live App Store listing
already has (`en-US` today) from the curated store copy Google Play also
publishes, sets the version to release automatically after approval, and submits
it. One dispatch with `submit` disabled prepares the version
for inspection; the same dispatch with `submit` enabled submits it. The version
and build come from `release/release-contract.json`, and a dispatch that names
anything else is refused before a credential is used. fastlane is pinned in
`client/ios/Gemfile` and resolved in the committed `client/ios/Gemfile.lock`; the
workflow is limited to `EastStarAI/sanad-agent` on `main` or a `v*` tag because
this lane publishes without a further approval step, and it reuses the
`apple-testflight` Environment and the three App Store Connect API secrets the
TestFlight lane already owns, so it adds no credential.

For a published Stable release, `.github/workflows/release-stores.yml` reuses the
release's own IPA: it downloads the `client-ios-private` artifact from the
workflow run named by the store dispatch — the promoted candidate run when the
tag run promoted its candidate, otherwise the current release run — uploads it
through `client/release/ios/upload_ipa.sh` — the same script `Internal TestFlight`
uses — and then calls this workflow. The lane still never builds, signs, or
uploads a binary.

Each App Store Connect behaviour the previous bespoke submission client
hand-rolled belongs to fastlane instead:

| Behaviour | Owning mechanism |
|---|---|
| Token renewal | `Spaceship::ConnectAPI::TokenRefreshMiddleware` refreshes an expired JWT before each request, and `APIClient#with_asc_retry` refreshes and retries on 401 |
| Throttling and server errors | `APIClient#with_asc_retry` retries 429 with exponential backoff and 500/504 up to five attempts |
| Build processing | `FastlaneCore::BuildWatcher` polls the exact version and build number and stops at the configured timeout |
| Listing languages | The lane reads the localizations of `App#get_live_app_store_version` and hands `deliver` notes only for those locales, because `Deliver::UploadMetadata` enables every other language in the notes map as an empty localization |

Screenshots are deliberately untouched: `skip_screenshots: true` skips fastlane's
screenshot upload, its deletion pass, and its upload-completion wait, so a version
keeps exactly the media App Store Connect already holds and the lane never adds,
replaces, or removes a screenshot. The version must therefore already carry its
screenshots before the first submission, because Apple's submission validation
fails closed when they are missing. A new version inherits the localizations of
the live version, so the version this lane prepares already carries the listing
text of every locale the listing publishes and the lane only writes `releaseNotes`
into those locales. The lane never adds a language: a version localization enabled
by a notes map entry carries no description, keywords, or support URL, and App
Review refuses to submit a version that has one. Arabic therefore stays absent
from What's New until the full `ar-SA` listing is filled in App Store Connect, at
which point the lane picks the locale up on its own and the curated Arabic copy
ships with it. If no curated locale is on the live listing the lane stops instead
of creating one. Before writing metadata the lane also deletes a localization that
the live listing does not publish and that has no description, which is the empty
record an earlier run of this lane created, and it logs one line per deletion.
Apple shows no What's New on an app's first App Store version, so fastlane logs
that it is skipping the notes and continues; every later version publishes them.

fastlane submits from a version in `PREPARE_FOR_SUBMISSION`, `DEVELOPER_REJECTED`,
`REJECTED`, `METADATA_REJECTED`, `WAITING_FOR_REVIEW`, or `INVALID_BINARY`. A
version already in `READY_FOR_REVIEW` is outside that set, so preparing or
submitting it stops on App Store Connect's duplicate-version error instead; submit
such a version in App Store Connect. `submission_information` carries only
`export_compliance_uses_encryption: false`, which matches
`ITSAppUsesNonExemptEncryption` in `client/ios/Runner/Info.plist`. The App Store
Connect API exposes no IDFA field and deliver ignores `add_id_info_uses_idfa`, so
the App Privacy answers in App Store Connect own that declaration; the binary
links no advertising or tracking API and declares no tracking usage.

## Google Play publisher

Android is published only through Google Play under the package identity
`com.eaststarai.sanad`. The store display name is `Sanad Remote` because the
shorter product names were unavailable; the installed product is still Sanad
Client.

- **Signing boundary:** Play App Signing is enabled, so Google owns the app
  signing key and every upload must be signed by the registered upload
  certificate. The release keystore remains the upload key; it must keep
  matching the certificate enrolled in Play Console.
- **App Links:** Production `assetlinks.json` must list the Play app-signing
  certificate fingerprints together with the upload certificate fingerprint.
  Dropping either set silently breaks the OAuth callback association.
- **Version identity:** `versionCode` must strictly increase per upload and is
  never reused. A rejected or superseded upload still consumes its
  `versionCode`, so the pubspec build number always moves forward.
- **Promotion:** internal test track first, then closed testing, then the
  production track with a staged rollout. Production is reached by a dispatch of
  the Play upload lane, or by the release pipeline calling that same lane for a
  specific release; it is never a side effect of a testing upload, and the
  service account's production release permission is used only by that lane.
- **Publication scope:** the AAB is a build output and handoff artifact only. It
  is not attached to public releases and is not a user install source.
- **Automation:** uploading from CI is permitted only as a job that enters a
  protected Environment holding the Play service-account credential. Publication
  is unattended, and each production upload carries the staged rollout fraction it
  was dispatched or called with; no workflow publishes to production as an
  unreviewed side effect of another job.

### Play upload lane

`.github/workflows/play-upload.yml` is the store lane. It is dispatchable
(`workflow_dispatch`) and callable (`workflow_call`), and both jobs are restricted
to `EastStarAI/sanad-agent` so a foreign caller cannot enter the signing or Play
Environments through the reusable entry point. It accepts an explicit
`build_number`, an optional `build_name`, a `track`, a `status`, a
`rollout_fraction`, and a `prebuilt_run_id`. Every input reaches the shell
through `env:` and is re-validated in the step that uses it, because a called
workflow receives free-form strings instead of a choice menu. `prebuilt_run_id`
exists only for a caller: a dispatch always builds.

`track` is one of `internal`, `alpha`, `beta`, or `production`.

- **Testing tracks:** `status: auto` resolves to `completed` on `internal` and
  `draft` on `alpha` and `beta`, so a closed-testing upload is never published by
  default. A different status may be chosen explicitly.
- **Production:** `rollout_fraction` decides the release. A fraction below `1`
  stages an `inProgress` release with that `userFraction`; exactly `1` publishes
  a `completed` release. `status` must stay `auto` on this track, so a production
  upload always carries the staged rollout the operator chose.

The build job resolves the identity from `release/release-contract.json`. An
empty `build_name` is accepted only when `build_number` equals the contract build
number; any other manual build number is refused, because it would record a
permanent store release such as `1.0.23 (27)` under the contract version without
that version ever being released. Bump the contract first, or pass `build_name`
explicitly.

The lane publishes the bundle the release already built. When a caller passes
`prebuilt_run_id`, the build job downloads that run's `client-android` artifact
and verifies it instead of building a second bundle; a dispatch, or a call with
no run id, builds the bundle itself. Both paths end in the same publication step,
so one workflow still owns the Play upload.

`client/release/android/verify_android_release.sh` is the single owner of the
Android identity proof. It proves the `applicationId` declared by
`android/app/build.gradle`, refuses a missing bundle or APK, verifies the APK
signature and reads its badging, and requires the bundle's signer certificate to
match the APK's. The bundle carries no readable manifest without bundletool, so
the version identity comes from the universal APK Gradle signs in the same
invocation, and the certificate comparison carries that provenance onto the
bundle; Play proves the `versionCode` once more from the upload response.
`.github/workflows/release.yml`'s `client-android` job,
`client/release/android/build_signed_aab.sh`, and the lane's reuse step all call
this script (no workflow invokes `apksigner` directly), and the build script runs
it twice: `--preflight` before Gradle so a
wrong package never costs a build, and the full proof afterwards. The proof reads
the newest stable Android `build-tools` and never a preview directory, and it
accepts either certificate digest shape `apksigner` emits for one key
(`Signer #1 certificate SHA-256 digest:` and `V2 Signer: certificate SHA-256
digest:`). A tool that refuses, or prints a shape the parser does not recognize,
is reported verbatim so a failure names the tool instead of an empty fingerprint.
The build script itself keeps the keystore, `--build-name`/`--build-number`, and
environment-config guards.

For a published Stable release, `.github/workflows/release-stores.yml` calls this
lane with `track: production`, `rollout_fraction: 1`, and `upload: true`. The lane
always passes `--if-present skip`, so re-running the store workflow for the same tag
reports the release that is already there instead of consuming the `versionCode`
a second time (see [Stable release store publication](#stable-release-store-publication)).

`scripts/release/publish_play_bundle.py` opens one edit, uploads the bundle,
refuses to commit when the accepted `versionCode` differs from the contracted
one, and only then updates the track. Existing releases on the target track are
read first: completed releases that do not carry the incoming `versionCode` are
kept, so an upload never drops the previously available version. Play permits one
active release per track, so an existing `draft` or `inProgress` release that
cannot be kept is reported on stderr and replaced rather than removed silently.
After the commit the tool re-reads the tracks and fails unless the target track
carries the expected `versionCode`. Transport failures, timeouts, HTTP errors,
unusable bodies, and a failed discard all stay inside the same error path, so
every failure discards the edit instead of leaving it open. The lane creates no
tag and no GitHub Release.

Store publication is unattended: the lane runs to completion without a human
approval step. The release owner may optionally add required reviewers to
`google-play-publishing` outside Git, which changes no part of this workflow.

Every store release carries the curated `release/store-whats-new.en.txt` and
`release/store-whats-new.ar.txt` text as its `releaseNotes` for `en-US` and `ar`.
The files are shared with the App Store listing, must name the built version on
their first line, and must stay within the Play limit of 500 characters per
language. A missing file, a stale version line, empty text, or text over the limit
refuses the run before any credential is loaded, and the build job proves the same
text before it spends time on Gradle.

`client/release/android/test_build_signed_aab.sh`,
`client/release/android/test_verify_android_release.sh`, and
`scripts/release/test_publish_play_bundle.py` run in the `release-security` CI
job. They assert the guard messages rather than the exit status alone, so a case
cannot pass by failing on an unrelated step first, and they run offline with no
network and no credentials.

The bundle is JAR-signed, so `keytool` can read its signer certificate even
though its manifest stays binary, and that signer must equal the signer of the
APK in the same artifact set. Because `versionCode` is consumed by an upload and
never reused, every dispatch must pick a number above the highest uploaded one.

## Stable release store publication

A published Stable release is also published to both stores, with no manual
dispatch. It is still one deliberate step with one owner approval: nothing reaches
a store before publication has made the Draft public (normally through the
`release-publication` Environment; through the tag push while the temporary
publication gate is in force).

`.github/workflows/release.yml` ends with a short `store-publication-dispatch` job
that shares the Production Web deploy's publication prerequisites — a successful
`publish` and `client-download-aliases` on the Stable channel — and starts in
parallel with it. It also depends on the already-resolved `candidate` job on a tag
run so it can name the run that holds the store binaries: when the candidate job
reports `mode=promote`, its verified candidate run id is passed as
`release_run_id`; on every other path, including a skipped `candidate` job and a
non-tag publication dispatch, the current release run id (`github.run_id`) is
passed regardless of any selected candidate run id. It only dispatches
`.github/workflows/release-stores.yml` at the released tag
(`gh workflow run … --ref "$RELEASE_TAG" -f release_run_id=…`) and finishes in
seconds. The one extra dependency is already resolved, so the stores still start
at the same instant as the Web deploy: the stores never wait for the Web deploy
and the Web deploy never waits for them.

That indirection is the design, not an accident. App Store Connect build
processing alone is bounded at 30 minutes, and `release.yml`'s completion is what
the Discord announcement and the Production surface verifier wait for, so store
work must never extend that run. Dispatching also selects code by ref: the store
workflow and every lane it calls run the tag's `release/release-contract.json`,
`release/store-whats-new.*.txt`, `scripts/release/*`, and `client/ios/fastlane/Fastfile`,
not `main`'s next release. Publishing is therefore reproducible from the tag alone.

`gh workflow run` is used because it is the only event a `GITHUB_TOKEN` still
starts; the retired `release: published` subscription starts nothing, which is why
the Discord announcement follows the completing run instead.

Each store is switched by a repository variable and skips silently when it is not
`enabled`:

| Variable | `enabled` | unset or any other value |
|---|---|---|
| `RELEASE_PLAY_PUBLICATION` | Google Play, `production` track, `completed` at 100% | Play job is skipped: nothing is built, no credential is read |
| `RELEASE_APPSTORE_PUBLICATION` | App Store upload plus review submission | Both Apple jobs are skipped |

There is no rehearsal mode: `publish_play_bundle.py --dry-run` still uploads the
bundle and permanently consumes its `versionCode`, so "off" means do nothing. A
real rehearsal is a manual dispatch of `release-stores.yml` with the switch off.

The two stores are independent jobs with no dependency between them, so a Play
failure cannot skip or fail the App Store chain and neither can delay the release
run. `release-stores.yml` creates no tag, no Release, and no approval gate of its
own; it can only move an already published release into the stores.

| Surface | Source of the binary | Why |
|---|---|---|
| Google Play | the release's own `client-android` artifact | `client-android` builds both the bundle and the universal APK with the restored upload keystore, and a release build refuses to start without it (`android/app/build.gradle` throws for every release task), so the lane downloads that artifact and proves it with the shared `verify_android_release.sh` instead of building the same release a second time |
| App Store | the release's own `client-ios-private` artifact | `client-ios` already runs the single-owner `build_signed_ipa.sh` with the same Apple Distribution identity and the reviewed App Store profile, and `ExportOptions.plist` exports `method = app-store-connect` with `manageAppVersionAndBuildNumber = false`, so the IPA is the store binary with the contracted build number |

Both store jobs read their artifacts from the workflow run named by the dispatch's
`release_run_id` (`actions/download-artifact` with `run-id`): the promoted
candidate run when the release was promoted, otherwise the producing release run.
`release-stores.yml` refuses a named run whose `head_sha` is not the tag's commit,
and the App Store upload passes the downloaded IPA to
`client/release/ios/upload_ipa.sh`. That script is the single owner of the upload
for both `Internal TestFlight` and this lane: it proves the IPA's bundle
identifier, marketing version, build number, signing team, and absence of
`get-task-allow` before it writes the App Store Connect key or calls `altool`.
Private release artifacts are retained for 14 days
(`RELEASE_ARTIFACT_RETENTION_DAYS`) on the artifact-producing run, not for a new
window starting at promotion. When that run's artifacts expire, a stale
`release_run_id` does not trigger a Play rebuild; omit the input so the Play lane
rebuilds the bundle itself. The input is optional: an empty value rebuilds the
Play bundle and skips the App Store upload. A direct `appstore-submit.yml`
dispatch can only submit a build already uploaded and processed in App Store
Connect; it cannot recreate or upload the IPA.

### Store publication recovery

The tag run's `candidate` job summary names the verified candidate run
(`candidate_run_id`) when the release was promoted. Repeat a failed or missed
store dispatch for the same tag with the verified candidate run id under
promotion or the current release workflow run id under rebuild or non-tag
publication:

```bash
gh workflow run release-stores.yml \
  --repo EastStarAI/sanad-agent \
  --ref "$RELEASE_TAG" \
  -f release_run_id="$ARTIFACT_RUN_ID"
```

### Re-running one store for the same tag

A `release.yml` run cannot be repeated for a published tag, but the store workflow
can, and every store lane treats "already done" as success instead of a failure:

| Lane | Re-run behaviour |
|---|---|
| Google Play | `--if-present skip` reads the target track before uploading and reports success when the contracted `versionCode` already carries the requested status and rollout fraction. A rejection naming an already-used `versionCode` is rewritten into the action that fixes it — bump `release/release-contract.json`, because Google never reuses one |
| App Store upload | `fastlane ios build_upload_state` asks fastlane for the latest build in the same marketing version and skips the upload when it is at or above the contracted build, which App Store Connect would reject as a duplicate |
| App Store submission | `fastlane ios submit_review` returns success for a version that is already `WAITING_FOR_REVIEW`, `IN_REVIEW`, approved, processing, or live, instead of failing on the duplicate-version error; the decision lives in `client/ios/fastlane/store_state.rb` and is proven offline by `test_store_state.rb` |

Duplicate protection also comes from identity, not only from state: the Play
workflow re-validates the contracted `versionCode` against the upload response, and
the App Store lanes refuse any version or build that differs from the tag's
contract.

### Accepted ordering risk

Stores start with the Web deploy rather than after it, so a `deploy.yml` failure
can land after a store has already shipped. That is accepted deliberately:

- **Google Play at 100% is irreversible.** A `completed` production release has no
  documented halt or unpublish path; the remedy is a new, higher `versionCode`.
- **The App Store is recoverable.** A version can be withdrawn while it is
  `WAITING_FOR_REVIEW`, and with `.github/workflows/appstore-submit.yml` releasing
automatically only after approval it can still be removed from sale afterwards.
- **The risk is about delivery, not the binary.** Both store binaries are the
  release's own artifacts from a commit that already passed the complete release
  matrix and the macOS suite, and a released Android bundle meeting the
  previously deployed Web is the ordinary state of every install that has not
  updated yet.

A store failure is reported by the store workflow's own job summaries and its red
run; it never reddens the release run and never blocks the Discord announcement or
the Production surface verification.

## Atomic publication and rollback

A separate read-only publication-guard probe may enter the protected
`release-publication` Environment only to verify approval or rejection behavior.
It requires an exact public `main` commit, inventories existing `v1` tags and
Releases before the gate, has no write permission, and never creates a candidate.
Probe approval is not Release publication approval. While the temporary
publication gate is in force, the required reviewer is temporarily unavailable;
do not run the probe until the reviewer returns.

The candidate workflow creates a private Draft and fails if the tag already owns any Draft or published Release. On a tag whose commit already carries a proved `workflow_dispatch` candidate, the Draft is built from that candidate's exact bytes (see [The tag run publishes the validated candidate](#the-tag-run-publishes-the-validated-candidate)); otherwise the tag run builds them itself. A separate least-privilege publication job can make that reviewed Draft public only after the required owner approval on `release-publication`; while the temporary publication gate is in force, that job enters no Environment and runs only on a tag push, after the owner's decision-card approval obtained before the tag was pushed. Rejected or cancelled approval leaves no partial public Release. Public release files use published checksums. After an approved Stable publication, the protected Client-download job downloads the public manifest, checksum file, and three desktop Client artifacts; verifies canonical URLs, byte sizes, SHA-256 values, and GitHub attestations; generates a deterministic Nginx redirect include; and uploads only that bounded include through the Production forced-command deployment broker. The broker verifies the exact byte count and digest, and the root-owned controller invokes the fixed alias validator with the verified payload. The Stable release then calls the reusable Production asset workflow with Web, Appcast, and installers enabled and its own release run ID. This ordering serializes the redirect deployment before the remaining Production assets and prevents an asset handoff when publication or redirect verification fails. RC and validation-only runs never enter either Production path. The server remains a redirector rather than an artifact mirror and owns candidate validation, atomic activation, public regression verification, and automatic rollback.

Every static-surface job captures the preceding identity before activation and
must enter the same verified rollback path when the controller activation
command itself returns nonzero or when later public-byte verification fails.
Shell fail-fast behavior must not exit between a selector-changing activation
and rollback. Rollback command failure is reported separately from rollback
verification failure, and the release job remains failed in either case.

A manual `Deploy prepared release assets` dispatch is recovery-only. It must identify an existing immutable Stable tag and its completed producing release run. Because a default-branch dispatch has `main` as its deployment ref, the `client-downloads-production` Environment must explicitly allow the reviewed `main` recovery ref before credentials are available; normal automatic deployment remains tag-restricted. Changing that policy is a repository-setting mutation and is not implied by a workflow edit.

The producing release run may be completed with `success` or `failure`, because
an asset deployment failure can make the parent release run fail after the
immutable Release and attested Web handoff already exist. A run with no final
conclusion is accepted only when its ID is the current reusable-workflow run;
manual recovery cannot consume an unrelated queued or in-progress run.

The public workflow never names, creates, reads, or selects a live-host release
directory. The private Web handoff is downloaded from the explicitly selected
producing release-workflow run and verified against its GitHub build
attestation. It is packaged with its exact public commit identity and sent to
the Production forced-command broker. The root-owned controller safely extracts
the bounded archive, rejects links, traversal, secret-shaped paths, unexpected
static-overlay files, changed manifests, or non-root-writable promoted content,
and creates the immutable release and selector. Activation recreates exactly
the affected Web, updates, or downloads container because Docker bind mounts
resolve the selected directory when the container is created; selector change
alone does not update a running container.

The Web handoff records its exact public commit and validates the Flutter shell,
bootstrap, favicon, version marker, and hosted readability. Updates releases
publish both attested Stable Appcast and manifest files; installer releases
publish both canonical source files. For each updates or downloads candidate,
the root-owned controller first reverifies and copies the preceding immutable
static release so `index.html` and `favicon.svg` remain present, then overlays
exactly the two allowlisted release-owned files. The workflow cannot request any
other overlay path. The controller manifests and reverifies the complete
candidate before atomic publication. Any public mismatch restores the preceding
selector, refreshes only the affected static container, and verifies all prior
release-owned bytes against hashes read through a filename allowlist. Rollback
never rebuilds or mutates a published release, and the public workflow receives
neither Docker access, filesystem traversal, an interactive shell, nor general
host authority.

Web assets use content-hashed Flutter output plus a small no-cache
`version.json`. The server must route unknown application paths to
`index.html`, serve immutable hashed assets with long-lived caching, and serve
the shell, version marker, and Appcast without stale caching.

### Asset deployment serialization and health sweep resilience

In release v1.0.20 (run `39881789408`), the three Production asset deployment jobs
(`web`, `updates`, and `installers`) ran in parallel on the same Production host.
Workflow-level `concurrency: production-assets` serializes separate workflow
runs against the host, but jobs within a single run ran concurrently. When
`installers` finished promoting its source files, its post-promotion health sweep
checked every Production service. At that exact instant, the parallel `updates`
job was recreating its Docker container, causing a transient connection refusal
on loopback port 8299 (`curl: (7) Failed to connect to 127.0.0.1 port 8299`).
`installers` treated this transient refusal as an immediate verification failure
and executed an automated rollback, even though `updates` became healthy 10
seconds later.

To eliminate cross-job interference while maintaining strict safety boundaries:

1. **Deterministic job serialization:** In `.github/workflows/deploy.yml`, the
   jobs are strictly serialized in the deterministic order:
   `updates` → `web` → `installers`.
2. **Explicit skip and failure propagation:** Jobs must still execute when an
   upstream job is intentionally skipped (for example when `deploy_updates` is
   false), but any job failure must stop all subsequent jobs immediately. This
   is enforced using explicit `needs:` dependencies and fail-closed conditionals:
   - `web`: `needs: updates` with
     `if: always() && inputs.deploy_web == true && (needs.updates.result == 'success' || needs.updates.result == 'skipped')`
   - `installers`: `needs: [updates, web]` with
     `if: always() && inputs.deploy_installers == true && (needs.updates.result == 'success' || needs.updates.result == 'skipped') && (needs.web.result == 'success' || needs.web.result == 'skipped')`
3. **Bounded fail-closed verification sweeps:** Both activation verification
   and rollback verification across all three surfaces (`updates`, `web`, and
   `installers`) use bounded retry loops: up to 12 attempts with a 5-second sleep
   between attempts (a 60-second total deadline per checked endpoint). A single
   transient connection refusal or container restart blip will not trigger an
   immediate rollback. If an endpoint fails to return the expected status or bytes
   within the 60-second deadline, the sweep fails closed and initiates rollback.
   The job's own release surface verification (exact payload bytes, SHA-256
   digests, version markers) is strictly verified and never relaxed.

## Release announcement handoff

`discord-notifications.yml` publishes the Discord release announcement, and it
never announces a Release before Production. A GitHub Release is published with
the repository `GITHUB_TOKEN`, and GitHub starts no workflow from an event that
token produced, so the previous `release: published` subscription announced
nothing after `v1.0.0-rc.1`.

The workflow therefore follows the completing `Prepare stable release` run
(`workflow_run`, `completed`) on the default branch instead of a Release event,
and it sends an announcement only when every condition below holds:

- the release run concluded `success`;
- that same run published a Stable Release: the newest Release that is neither a
  Draft nor a pre-release, whose tag matches `vX.Y.Z`, whose tag commit equals
  the run's commit, and whose `published_at` falls inside the run's lifetime;
- the reusable Production deployment of that run reported `success` for all
  three serialized asset jobs, `Deploy Stable Production assets / updates`,
  `/ web`, and `/ installers`.

An RC candidate, a validation-only dispatch, a rejected publication approval, a
failed release run, and a Production asset failure therefore never announce. A
Production failure is recovered by re-running the failed jobs of the same
release run, and the announcement then fires once, for the successful attempt.

Announcements are idempotent per tag. After a successful send the workflow
stores a `discord-announcement-<tag>` ledger artifact, and any later re-run of
the release workflow or of the announcement workflow skips a tag that already
owns a live ledger entry. The ledger is retained for 90 days, so a manual re-run
of the same successful release run after that window is the only path that could
repeat a notification.

The notification contract itself is unchanged: one embed, mentions suppressed,
`DISCORD_WEBHOOK_URL` read only by the final send step, and no protected
environment, signing credential, or deployment authority. The completing-run
checks add only `actions: read` to the existing `contents: read` and
`pull-requests: read` scopes.

## Local production build on the owner's Mac

`scripts/local_primary/build_macos.sh` builds the pair for one full SHA; installing it is this attended runbook (decision D, card 285), not code. Run one command at a time in an external zsh terminal with no concurrent update, official-feed action or app relaunch; stop on any mismatch.

`client/macos/Podfile` disables Cargo's implicit release stripping for the Client's Rust pod builds. On macOS 27 with Xcode 27, Rust 1.92 and a macOS 12.0 deployment target, the stripped `proc_macro_error_attr` host dylib had a misaligned LINKEDIT string pool and dyld refused to load it (card 257). With `CARGO_PROFILE_RELEASE_STRIP=none`, the clean unsigned arm64/x86_64 Release build completed in 2m38s. Xcode still stripped the linked `super_native_extensions` framework; no local symbols or embedded DWARF were found in either bundled slice. No comparable before/after app-size measurement or iOS build was made.

Set once: `H=$HOME/.sanad`; `BIN=$H/bin/sanad`; `APP=/Applications/Sanad.app`; `LABEL=com.eaststarai.sanad.agent`; `JOB=gui/$(id -u)/$LABEL`; `PL=$HOME/Library/LaunchAgents/$LABEL.plist`; `export SANAD_HOME="$H"`; `unset SANAD_STATE_HOME SANAD_SERVICE_INSTANCE`; `read -r 'PORT?Actual Home gateway port (normally 58085): '`.

After the owner's Finder certificate import and Always Allow prompt, enter the exact commit whose required checks passed: `read -r 'SHA?Green full commit SHA: '`. Set `TMPDIR` to an existing scratch directory with room for the checkout and build products, then run `scripts/local_primary/build_macos.sh --commit "$SHA" --identity 'Developer ID Application: NanoSoft LY LLC (UC2824B99G)'`. An existing SHA is never replaced.

1. Verify `BUILD="$H/local-build/$SHA"`: read (never source) `cat "$BUILD/manifest"`; compare SHA/version with `"$BUILD/sanad" version`, digest with `shasum -a 256 "$BUILD/sanad"` and Client version with `/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$BUILD/Sanad.app/Contents/Info.plist"`. Run `codesign --verify --strict "$BUILD/sanad"` and `codesign --verify --deep --strict "$BUILD/Sanad.app"`; `codesign -dv --verbose=2 "$BUILD/sanad"` and `codesign -dv --verbose=2 "$BUILD/Sanad.app"` must each report team `UC2824B99G`.
   Record and refuse anything unknown: `launchctl print "$JOB"`; `plutil -p "$PL"`; `lsof -nP -iTCP:"$PORT" -sTCP:LISTEN`; `read -r 'PID?Recorded listener or supervisor PID: '`; `ps -ww -p "$PID" -o pid=,ppid=,lstart=,command=`; `pgrep -fx "$APP/Contents/MacOS/Sanad"`. Record each path's presence and whether each process runs. On a first switch only the known source pair may run, with no plist or job.
2. Back up before stopping: `umask 077`; `mkdir -p "$H/local-build-backups"`; `BK=$(mktemp -d "$H/local-build-backups/backup.XXXXXXXX")`. Record the absolute backup path and absences. For each existing file: `cp -p "$BIN" "$BK/sanad"`; `cp -p "$PL" "$BK/$LABEL.plist"`; `ditto "$APP" "$BK/Sanad.app"`. Verify files with `cmp` and the bundle with `diff -qr` and, for a signed original, deep-strict signature verification. Keep the profile baseline here separately on first install.
   Stage into sibling directories: `mkdir -p "$H/bin"`; `BD=$(mktemp -d "$H/bin/.local-build.XXXXXXXX")`; `AD=$(mktemp -d "${APP:h}/.local-build.XXXXXXXX")`; `cp -p "$BUILD/sanad" "$BD/sanad"`; `ditto "$BUILD/Sanad.app" "$AD/Sanad.app"`. Recheck digest, permissions and signatures on staged paths.
3. First switch only: `sanad-dev status`, then `sanad-dev stop` in the source checkout; confirm its pair is gone and the port is free.
4. Stop: quit the app by its exact path and verify it exited. If the Agent runs, turn off shell tracing (`set +x`) and pause it: `printf 'header = "x-sanad-local-token: %s"\n' "$(cat "$H/.local_token")" | curl -q -fsS --noproxy '*' --max-time 90 --config - -X POST "http://127.0.0.1:$PORT/shutdown?mode=pause&timeout_seconds=60"`; require `success:true` and `outcome:safe`, then confirm no listener, no supervisor and no job PID. On refusal or ambiguity move nothing.
5. Swap and start: `mv -f "$BD/sanad" "$BIN"`; if the old app exists, `mv "$APP" "$AD/previous.app"`; only if `[[ ! -e "$APP" && ! -L "$APP" ]]` succeeds, `mv "$AD/Sanad.app" "$APP"`. First switch: `"$BIN" service install` after consenting to and recording its possible profile writes (`~/.zshrc`, `~/.bash_profile`, `~/.bashrc`, `~/.profile`, `~/.zprofile` and a `~/.local/bin/sanad` link); diff afterwards even on failure. Update: `"$BIN" service start` on the unchanged plist. Keep the backups.
6. Prove: repeat step 1's job/listener checks; require a fresh supervisor and one new listener with exact argv `$BIN daemon --child-process` and that supervisor as parent. Recheck installed digest, version and commit as in step 1. With tracing off: `printf 'header = "x-sanad-local-token: %s"\n' "$(cat "$H/.local_token")" | curl -q -fsS --noproxy '*' --max-time 10 --config - "http://127.0.0.1:$PORT/health"`. Require `status:ok`, matching Agent version, `is_source:false` and `home_id` matching `printf '%s' "$(cd -P -- "$H" && pwd -P)" | shasum -a 256 | cut -c 1-16`. `open "$APP"` and check that the same session resumes.
7. Failure: before a move the old files are intact (restart or reopen only what was already paused or quit); after it keep the backups and roll back. Quit the app and pause the candidate as in step 4; if its identity or a safe stop cannot be proved, leave everything and escalate. Without an original plist, `"$BIN" service uninstall` while the stopped candidate is still in place, then verify the job and plist are gone.
8. Restore: copy the backups into fresh staging, verify, rename as in step 5, moving aside only proven candidate files. Start the old job only if it ran, reopen the app only if it ran, and prove the old listener, digest and health. On a first-switch rollback, `sanad-dev run` from the recorded checkout. Report down or unproven if any step fails, keeping the backup paths.
9. Way back: pause and uninstall the stopped installed service as in steps 4 and 7, restore the first-switch file presence, and remove only this install's profile block/link (no overwriting intervening edits). Confirm no job and a free port, then `sanad-dev run` from the recorded checkout on the same Home with the original flags. Keep the baseline and the last good build; nothing is pruned automatically.

## Readiness and live handoff

Local verification proves the release contract, manifest/checksum generation,
macOS universal packaging and Developer ID signatures, iOS signed export,
Sparkle signatures, Web packaging, analyzers, and updater tests.

Production rehearsal run `31346940281` completed the reusable Stable asset
handoff from `v1.0.1` release run `31296207510`. Web, Appcast, Stable manifest,
and both installer sources matched their immutable source identities; clean
Flutter rendering and all three environment regressions passed. The same
workflow is called automatically after every future approved Stable publication.

The protected validation-only run at public `main` commit `c2bd6b3b` passed the
complete hosted Agent and Client matrix. It exercised the protected signing
Environments, generated the assembled manifest, checksums, Appcast, SBOM, and
attestations as private retained artifacts, and created no tag, Draft, or
Release. Read-only guard probe `30730348167` was then rejected by the repository
owner at `release-publication`; the protected step did not run and post-run
inventory remained at zero `v1` tags and zero Releases or Drafts.

The following remain live-release gates:

- the workflow and installer implement the approved unsigned Windows `1.0.0`
  policy while retaining WinSparkle DSA, manifest, checksum, SBOM, provenance,
  and disclosure checks; Windows 11 Defender, SmartScreen, and lifecycle evidence
  passed. Windows 10 clean-machine validation is not part of the `1.0.0` release
  gate and must not be represented as tested;
- use the completed App Store Connect API key and application record for
  Internal TestFlight uploads and App Store submission; hosted notarization,
  staple, and Gatekeeper verification have passed;
- build and review tagged RC candidates, publish each immutable Release only
  after its separate owner approval, stage Web/Appcast/installers, and exercise
  clean installation, real upgrade, failure recovery, and rollback paths.

Those actions are owned by the later public-release task and do not weaken the
prepared workflows.
