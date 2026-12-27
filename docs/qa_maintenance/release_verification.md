---
title: "Release Verification Matrix"
description: "Required local and hosted evidence for Sanad release, signing, installation, update, rollback, and post-release Production surface verification."
---

# Release Verification Matrix

## Candidate invariants

Every candidate must match the release contract for marketing version, increasing build, Stable or numbered RC tag, derived channel, tagged commit, component, platform, architecture, filename, size, and SHA-256. RC filenames must include the full `-rc.N` identity and must not collide with another RC or Stable download. A candidate is
rejected when its source commit differs from the release tag, required outputs
are missing, or generated metadata is not deterministic.

CI and source audits must also prove that no Firebase dependency removed for v1
has returned, no private signing material is tracked, the generated Appcast is
untracked, and pull-request workflows cannot access signing or deployment
environments. The shared FVM setup must activate FVM in its isolated
`PUB_CACHE`, then invoke the explicit `fvm:main` package entrypoint through
Dart. This keeps bootstrap portable when Windows exposes `PUB_CACHE` as a
Git-Bash-incompatible drive path and avoids the implicit package entrypoint
that is absent from current FVM releases.

Hosted evidence is valid only from a step that cannot continue past a failure.
Every `pwsh` release step that runs native commands stops on the first non-zero
exit, and the Agent embedded-skill smoke asserts that `version` — a pure query —
creates no `SANAD_HOME`, then runs the read-only non-pure `skills list --json` in
a throwaway Home. Release run `39728735131` failed the Linux and Windows Agent
jobs because the smoke used `version`, which answers before Home preparation and
therefore extracts no bundled skill; its Windows surface step then reported the
job from its final command instead of the two failing generator checks
(`Unsafe skill source` from Windows path normalization and a `CRLF` checkout
reported as stale generated output). The resulting platform-stability and
fail-fast requirements are owned by
[Release, Signing, and Deployment Architecture](../operations/release_and_signing.md#platform-stable-release-surface-gates)
and the
[Bundled Product Skills QA](bundled_product_skills_qa.md#standalone-release-matrix)
matrix.

The credential scan runs the pinned open-source Gitleaks CLI directly rather
than the organization-licensed GitHub Action. CI downloads the official Linux
archive over HTTPS, verifies its pinned SHA-256 before extraction, scans the
complete checked-out Git history with redaction enabled, and requires no
repository secret or commercial license. The tracked configuration extends the
default rules and narrowly allows only reviewed `generic-api-key` fixtures in
exact credential/redaction test files. `.gitleaksignore` additionally identifies
reviewed synthetic test findings by their complete commit/path/rule/line
fingerprints: the secret-acquisition input and in-memory vault migration
fixtures, plus fixture literals that a superseded feature-branch commit carried
before the published tree started deriving them at runtime. Sanad-dev fixtures
therefore derive hash-like cache keys from their source commit and assemble
credential headers from parts, and a fingerprint exists only where committed
history still holds an old literal.
These entries are not path-wide or value-wide exemptions: future findings in
the same files or other commits remain subject to the default rules. Full
checked-out history scanning, redaction, production paths, and every other rule
remain fail-closed. Validate fixture exceptions against the reported historical
source and rerun the complete scan; a successful release-source-only scan must
not substitute for the workflow's complete checked-out-history scan.

Linux desktop release compatibility is a release gate. The supported binary
baseline is Ubuntu 22.04 or newer. The `client-linux-web` job must therefore
build the packaged Linux x64 Client on `ubuntu-22.04`, not a newer runner, so
the produced executable and native Linux plugins do not raise the runtime
GLib/GLIBC baseline above target systems. After packaging, CI must run
`scripts/release/test_linux_release_bundle.sh` against the generated `tar.gz`;
the smoke rejects any bundled executable or `.so` that imports
`g_once_init_enter_pointer`, verifies the required runtime files exist, and
launches the extracted `./sanad-client` under an isolated D-Bus session and
Xvfb long enough to prove the bundle starts successfully.

This gate regresses the `v1.0.1` Linux artifact built on Ubuntu 24.04. GLib
introduced `g_once_init_enter_pointer` in 2.80; the published executable and
five GTK plugin libraries imported it and consequently failed against Ubuntu
23.04 GLib 2.76. Building on Ubuntu 22.04 GLib 2.72 keeps those generated native
objects below that ABI boundary without bundling or replacing system GLib.
The same job builds the primary `.deb` from that verified bundle, checks package
metadata, standard `/opt`, `/usr/bin`, desktop-entry, and hicolor icon layout,
then installs, launches, and purges it on the clean runner. The Stable Linux
convenience link selects this `.deb`; the `tar.gz` remains a public portable
alternative.

## Automated preparation gate

`prepare-release` must reject malformed, equal, or decreasing Stable versions
and non-increasing build numbers before writing any file. A successful run must
update all package, lockfile, native Windows, `sanad-client` CLI version,
release-contract, artifact-name, release-note identity, changelog-slot, and
current-release documentation surfaces. `check-preparation` must then reject any
stale surface or unfinished `TODO`. Focused tests copy the current 12-file
release surface into an isolated temporary fixture, derive the next patch and
build from its current contract, and prove successful transformation, no
mutation after prevalidation failure, and stale native/prose rejection. Tests
must not pin the release identity that they are designed to advance.

The protected-review exception is valid only for an exact metadata release PR.
`scripts/release/verify_metadata_release_diff.sh` compares the PR merge range
against the fixed 12-file set and inspects every changed line outside release
notes and changelog. Only semantic version/build declarations, the Stable tag,
canonical `sanad-agent`/`sanad-client` filenames, the single current-release
documentation sentence, and the single `sanadClientCliVersion` literal are
accepted. Tests must prove the expected diff passes while an unrelated path, an
installer metadata line, or any other edit to the `sanad-client` CLI version
file fails. CI must also run the
normal release contract, Agent/Client analyzer, tests, secret scan, and release
security lanes; the exception replaces only the early `release-reviewed` label,
not technical validation or final publication approval.

Before creating the immutable tag, automation must prove that the squash-merged
release commit is current public `main`, that every selected included change is
an ancestor, and specifically that PR #129 merge commit
`872a5b75aec8303bf59ea39e25826d017d0ad714` is present in the next and later
release lines. The candidate monitor is bounded and identifies its run by tag
plus source SHA. It may request the final decision only after every prerequisite
job and private Draft succeeds and the sole pending deployment is
`release-publication`; any failed, cancelled, missing, stale, duplicate, timed
out, or ambiguous state blocks approval. While the temporary publication gate
is in force (see `docs/operations/release_and_signing.md`), the owner approves
each release on a decision card before the tag is pushed, and the publish job
runs on that tag push with no pending Environment deployment.

## Platform matrix

Until `flutter/flutter#185394` is fixed in a stable Flutter engine and passes a
macOS foreground/resize soak, the macOS Client release must set
`FLTEnableImpeller` to `false` in its resolved application `Info.plist`. Release
verification must inspect the built `.app`, not only the source plist, so a
build-setting override cannot silently re-enable the affected Metal path.

| Target | Local evidence | Hosted or clean-machine evidence still required |
|---|---|---|
| Agent macOS arm64/x64 | compilation, version, architecture, Developer ID verification, stable signing identifier with a matching designated requirement, accepted notary log with exact architecture/`cdhash` ticket match | both hosted runners, clean install, real upgrade and rollback |
| Agent Linux x64/arm64 | analyzer, installer transaction/failure injection, arm64 asset selection and a named missing-target failure, candidate-manifest hook, version/cloud health verification, and service backend tests | hosted builds on `ubuntu-24.04` and `ubuntu-24.04-arm`, provenance for both artifacts, clean user/system systemd and OpenRC install, logout/reboot reconnect, request, uninstall/reinstall/update/rollback |
| Agent Windows x64 | contract and workflow path | Unsigned Windows build disclosure, SHA-256/manifest/provenance, Defender/SmartScreen and lifecycle on Windows 11, service/update/rollback |
| Client macOS universal | universal Mach-O inspection, Developer ID-signed and notarized DMG, staple, Gatekeeper, Sparkle signature | clean update and rollback |
| Client Linux x64 | Web/Linux workflow definition, compatibility-runner contract, `.deb` metadata/layout audit, portable-bundle smoke, and forbidden-symbol audit | hosted `.deb` install/launch/purge, provenance, clean update |
| Client Windows x64 | installer and current fail-closed signing workflow definition | SANAD-12 unsigned-policy workflow adaptation, disclosure, SHA-256/manifest/provenance, Windows 11 clean installer/update/rollback and Defender/SmartScreen |
| Client Android | signed APK/AAB, package identity, keystore fingerprint, and increasing `versionCode` | signed hosted build, Google Play internal-track install, production-track promotion, and in-place store update |
| Client iOS | signed IPA export for NanoSoft LY LLC; App Store Connect record and API key ready | Internal TestFlight upload; App Store submission and review evidence when the build is promoted to the public listing |
| Client Web | analyzer, startup contract test, real-browser startup composition guard, Production-profile release build, exact source and version markers, Flutter shell/bootstrap/favicon probes, and hosted readability | attested-run/source match, protected immutable deployment, public source probe, automatic selector rollback, cache/SPA checks, and clean-browser visible render with no uncaught startup/CSP/CanvasKit/Wasm error |

The Agent macOS rows above are proved by two different lanes, and neither one
alone is the whole suite. The release Agent job runs the complete suite on Linux
and the macOS platform subset (`scripts/ci/list_test_shard.sh --platform-macos`,
which contains both hard-gated Keychain tests at
`agent/test/core/agent_secret_store_test.dart:500,527`) on each macOS
architecture. The complete agent suite on macOS comes from the full-matrix
`macOS full suite` workflow, which is not a required check for pull requests. A
tag release runs that suite as a reusable job on the tag commit before
`validate` and every artifact job; a publishing dispatch requires a same-commit
run whose actual macOS test jobs succeeded. Release verification therefore
cannot cite "the release was green" alone as whole-suite macOS evidence: cite
the release run's complete macOS suite job (or the verified same-commit run for a
dispatch) instead, and treat a red or gate-only one as a release blocker.

A Linux arm64 Agent is built and published, but the hosted arm64 job proves the
build, the shipped-binary smoke, and provenance, not a host install. Clean
arm64 systemd/OpenRC lifecycle, upgrade, and rollback evidence must be recorded
separately from the x64 evidence and is never inferred from it. The Client keeps
Linux x64 packaging only: a Linux arm64 Client package remains a follow-up, and
no arm64 Client result may be inferred from the arm64 Agent.

Linux candidate installer testing may override manifest and artifact URLs only
with `SANAD_INSTALL_ALLOW_TEST_URL=1`. This explicit harness switch is forbidden
from the generated Add Device command and Production verification. Candidate
manifests still require the canonical repository identity, exactly one matching
public signed artifact, filename, size, SHA-256, and version. The clean-host gate
must use a fresh one-time pairing command and prove expected-version Local
Gateway health plus authoritative cloud registration before accepting success.

For raw macOS Agent installation, runtime verification must accept the exact
Apple-anchored NanoSoft Developer ID requirement (Team ID `UC2824B99G`) after
size and SHA-256 verification, reject any signature or publisher mismatch, and
must not depend on `spctl --type execute` or the local `=notarized` ticket cache.
Release CI remains the authority for accepted notarization and exact ticket
architecture/`cdhash` matching. Runtime and `scripts/install.sh` requirements
stay publisher-anchored and do not pin the Agent signing identifier, because the
installer validates whatever version the selected manifest declares and that can
predate the stable identifier. Release CI is the authority for the stable
identifier `com.eaststarai.sanad.agent` and its designated requirement.

Windows 11 evidence follows the dedicated
[Windows Release Clean-Machine Validation](windows_release_clean_machine.md)
procedure. Its harness downloads the private validation-only candidate, pins
its source run and commit, verifies manifest/hash/attestation/Authenticode
state, keeps Defender enabled, and records lifecycle checkpoints without
collecting credentials. Windows 10 was not tested and is explicitly excluded
from the `1.0.0` release gate by owner scope decision; no Windows 10 validation
claim may be inferred from the shared x64 artifacts.

## Single final approval gate

Hosted release configuration must expose exactly one human decision after the
candidate is complete. `apple-signing`, `apple-testflight`,
`windows-update-signing`, and `android-signing` retain their separate secrets
and exact custom release-ref policies but have no required reviewers.
`release-publication` retains the repository owner as required reviewer and is
reachable only after all builds, signing, notarization, tests, metadata,
checksums, SBOM, attestations, and private Draft creation succeed.

The required reviewer is temporarily unavailable, so under the 2026-12-28
exception the `publish` job does not enter `release-publication`. The owner
approves each release on a decision card before the tag is pushed. The publish
job runs only on a tag push in the canonical repository.
Every other gate is unchanged. The exact restore steps are in
`docs/operations/release_and_signing.md` § Temporary publication gate
(2026-12-28).

A tag run that promotes a validated candidate replaces "all builds" with the
proof that they already succeeded on this exact commit: the `candidate` job
re-verifies the dispatch run's jobs, its artifact, the manifest identity, the
release contract, `SHA256SUMS`, the complete regular-file set and every
attestation, and only then does the Draft exist. File-set negatives cover missing
SBOM/private outputs, hidden or extra entries, undeclared sidecars, native-tree
drift, symlinks and special files. Candidate-job failure must select the rebuild
path, whose assembler names every producing job as a required success; only a
successful candidate job may pair promotion with a skipped assembler. The
approval is therefore still reached after the same evidence; the build steps it
used to wait for are the ones the dispatch run already ran.
The approval decision itself, its Environment and its single-owner reviewer are
unchanged, and a promotion that cannot be proved rebuilds instead.
`client-downloads-production` remains non-interactive and tag-restricted so an
approved Stable publication can deploy aliases and Production assets without a
second human decision. Any missing signing ref restriction, reviewer on a
signing or downstream Production Environment, or absent publication reviewer
fails this gate. Live verification inspects Environment rule metadata only and
never reads or exposes secret values.

## Protected publication rejection probe

The dedicated `Probe release publication guard` workflow validates the
`release-publication` Environment without creating a tag, Draft, candidate, or
Release. Its preflight job is restricted to `contents: read`, requires an exact
40-character public `main` commit, and records the expected counts of `v1` tags
and Releases. The only dependent job enters `release-publication` with the same
read-only permission and can only compare those counts.

For the rejection case, an owner rejects the pending protected deployment. The
run must end without executing the guarded step, and a separate read-only API
inventory must prove the `v1` tag and Release counts remain unchanged. Approval
of this probe is not approval to publish an RC or Stable Release. While the
temporary publication gate is in force, the required reviewer is temporarily
unavailable; do not run the probe until the reviewer returns.

Live probe run `30730348167` pinned public `main` commit `ff22d991` and recorded
zero `v1` tags and zero `v1` Releases before entering the Environment. The
repository owner rejected `release-publication`; the guarded job ended as
rejected without executing its read-only step. A separate post-run API
inventory again found zero `v1` tags and zero `v1` Releases or Drafts. This
closes the rejection/no-partial-publication evidence only; it grants no
approval for RC1 or any later publication.

## Stable Client convenience-link gate

Only an approved, published Stable Release may update the Production convenience links. The post-publication job must reject Drafts, prereleases, non-canonical repositories or URLs, missing or duplicate desktop Client entries, Agent artifacts, and any size, SHA-256, checksum-file, or attestation mismatch. Its generated include contains exactly macOS, Windows, and Linux redirects and is retained as workflow evidence. The Production forced-command broker accepts that file only with an exact bounded length and SHA-256, and the root-owned restricted server command must pass a loopback candidate before atomic activation, verify Production plus Development and Staging regressions, and restore the preceding include on any reload or verification failure. Development and Staging never expose equivalent aliases, and Client bytes continue to download directly from GitHub Releases.

## Stable Production asset handoff gate

A successful Stable publication must deploy the Client aliases first, then call
the reusable Production asset workflow with all three surfaces enabled, the
canonical Stable tag, and the exact producing release run ID. The called jobs
must enter `client-downloads-production`, consume only its restricted deployment
credentials, and retain read-only contents plus attestation permissions. RC and
validation-only runs must not call the Production asset workflow.

Static verification rejects separate `web-production`, `updates-production`, or
`installers-production` references unless those Environments are deliberately
provisioned and protected in a separate reviewed change. Manual recovery from
`main` remains blocked by the Environment branch policy until an operator
explicitly authorizes that ref; tag-restricted automatic releases require no
such exception. Each selector activation and rollback must pass through the
forced-command broker and root-owned controller, which refresh exactly one
Production static service. The workflow must contain no direct remote `rsync`,
selector mutation, live-host path, Docker command, or `sudo` command. Updates
and downloads candidates must inherit the preceding verified static shell
inside the trusted controller, contain `index.html` and `favicon.svg`, and
accept only their exact two-file overlay allowlist before atomic publication.
Runtime acceptance requires the exact public Web commit and version
markers, the public Appcast and Stable manifest SHA-256 values, both public
installer-source SHA-256 values, and a clean browser render. A stale bind mount,
incomplete static root, selector-only success, or HTTP-only shell response fails
the gate. A failed surface must restore and publicly verify all its preceding
release-owned bytes without recreating data or application services. This
includes a controller activation that returns nonzero after changing the
selector: Web, updates, and installer jobs must catch that command result,
invoke rollback, verify the preceding public bytes, and only then report the
failed deployment.

The asset deployment jobs are strictly serialized in the order `updates` →
`web` → `installers` via workflow `needs:` dependencies. This prevents parallel
container restarts on the shared Production host from colliding with health check
sweeps. Downstream jobs require all upstream jobs to have completed with either
`success` or `skipped`, ensuring that skipped surfaces allow remaining surfaces
to deploy while any failure stops subsequent jobs fail-closed. Furthermore, both
activation verification and rollback verification across all three surfaces use a
unified bounded retry policy (12 attempts, 5-second sleep, 60-second deadline per
endpoint). This tolerates transient container startup latency without triggering
unwarranted rollbacks, while ensuring that any persistent failure aborts and fails
closed after the deadline.

### Live Stable asset rehearsal — 2026-08-10

After the one-time Production static-root migration, public workflow run
`31346940281` deployed all three surfaces from `v1.0.1` release run
`31296207510`. Web serves version `1.0.1`, build `2`, and commit
`7bbb88a874011490ee8b0f94dd78f4640e4f718d`. Public Appcast and Stable manifest
bytes matched their GitHub Release SHA-256 values, and both public installer
sources matched the tagged source bytes. The selected updates and downloads
roots also contain their inherited `index.html` and `favicon.svg` files.

A fresh isolated browser reached `/login`, created a full-size Flutter view with
glass pane and semantics host, loaded CanvasKit/Wasm, `main.dart.js`, fonts, and
brand assets with successful responses, and reported no uncaught exception or
console error. The Production, Development, and Staging public verifiers passed;
Production PostgreSQL and Redis volumes remained present. The rehearsal used the
same reusable workflow that every future approved Stable publication calls
automatically.

### Stable Web `v1.0.2` promotion failure — 2026-08-10

Run `31422198524` published and verified the signed Stable packages, update
feed, installer sources, and Client aliases, but its Web job exposed two
deployment-contract defects. The root-owned promotion directory retained
`mktemp -d` mode `0700`, so the unprivileged Nginx worker returned `403` despite
healthy container state and readable files. Controller activation returned
nonzero from its internal smoke after changing the selector; step-level
`set -e` then exited before the external-verification rollback block.

The bounded live recovery changed only the verified `v1.0.2` Web release root
to `0755`; its exact source marker and Flutter bootstrap immediately returned
success. The permanent gate normalizes promoted release roots in the private
controller and requires activation-command failure rollback for all three
public static jobs. Public PR `#72` and private PR `#171` passed their gates and
merged before the live controller update. Web-only recovery run `31425367807`
then passed without redeploying Updates or Installers. Production serves exact
source `79be55372b8cf528a4404871f8c356542576096d` from a `root:root 0755`
immutable root; Development, Staging, and Production verifiers all passed. A
fresh browser rendered the Sanad sign-in view and logo, selected the versioned
`favicon.svg`, created one Flutter view, and reported no warning or error. The
incident is closed; missing Portal favicons remain outside this recovery.

## Update failure coverage

Automated tests cover contract parsing, invalid tag rejection, deterministic
Appcast output, source-managed no-mutation behavior, checksum rejection, client
bootstrap selection, and existing daemon-controller behavior. The native Windows
replacement gate waits for both terminal result publication and detached-script
cleanup, because PowerShell writes the result immediately before its final
self-removal. That wait is deadline-based and generous for slow runners (up to
60 seconds) while still exiting as soon as both observations hold, so the gate
never depends on how fast a hosted runner starts PowerShell.

Hosted validation begins with a `validation_only` full-matrix run from protected `main`. It requires no tag and must leave zero Drafts and Releases while retaining private Agent/Client artifacts, the signed IPA, manifest, checksums, SBOM, Appcast, and attestations. That retained `stable-release-candidate` or `rc-release-candidate` artifact is exactly what a later tag run may promote, and it stays promotable for the artifact retention window: 14 days. A tag cut later than that falls back to a full rebuild. Promotion itself is controlled by the repository variable `RELEASE_CANDIDATE_PROMOTION` (`enabled`, `shadow`, or unset); the tag run's `candidate` job summarises its verdict and reason, and in `shadow` it must report `would-promote` while the run still publishes only its own build. When the tag run promotes that candidate, the automatic store dispatch names the candidate run as `release_run_id`, because the named store artifacts live on the artifact-producing run. Later lifecycle validation additionally exercises interrupted downloads, wrong architecture, corrupted size and checksum, replacement failure, service restart, retained Sanad Home, repeated update requests, and rollback to the prior signed version.

Flutter Web acceptance is runtime evidence, not compilation or HTTP evidence.
The release build must start in a clean browser, create a non-empty Flutter
view, and expose the expected application shell. Any uncaught `dart:io`
platform operation, CSP refusal, CanvasKit/WebAssembly bootstrap failure, or
blank view rejects the candidate even when the build, version marker, health
endpoint, and root document all succeed.

`client/test/web/web_startup_platform_guard_test.dart` is the deterministic
guard for the `dart:io` clause. It composes the real dependency graph inside
Chrome, so `cd client && fvm flutter test --platform chrome
test/web/web_startup_platform_guard_test.dart` fails on the v1.0.18 eager Home
resolution (`Unsupported operation: Platform._environment`). The public `client`
CI job runs it directly after the fast suite, and the `client-linux-web` release
job runs it before the release build, so a candidate cannot be produced from
source that reintroduces the regression. The default `fvm flutter test` run
reports that suite as skipped because it has no browser target; it proves
nothing there, which is why the dedicated browser step exists.

## Task 67A Desktop lifecycle regression matrix

Shared automated coverage must prove exact target matching before download,
rejected downgrade, canonical URL/size/SHA-256, exact signature metadata and
rejected empty, unknown-value, or signed-under-unsigned-policy metadata **for a
known `component:platform`**, Windows Agent `unsigned+github-attestation`,
retained WinSparkle DSA, and unchanged macOS Developer ID/notarization
rejection. Manifest parsing is forward-compatible instead: an additive target
this build does not know is ignored by a runtime and refused by the publisher
gate, as recorded in
[Forward compatibility and the publisher gate](../technical/update_architecture.md#forward-compatibility-and-the-publisher-gate).
Bootstrap preserves an existing executable on checksum/trust/replacement
failure. Agent update keeps an exclusive lock, reports rollback as failure with
a restored runtime, and never treats staging as final health success.

Client tests prove one packaged macOS/Windows startup check, no packaged check in
source mode, no Linux background check, canonical newer-artifact browser launch,
up-to-date behavior, and retry after a failed local socket attempt. macOS
real-machine evidence uses a temporary Sanad Home and records Developer ID,
notarization/Gatekeeper, launchd registration/start, authenticated health,
reported version, local WebSocket readiness, exact-target replacement/reconnect,
and retained Home/old executable on a failure. It must not use Production or the
user's normal Sanad Home.

### Task 67A macOS real-machine evidence — 2026-08-07

The macOS 26 arm64 gate used a temporary Sanad Home, scoped launchd label, and
non-production ports. It produced two Developer ID-signed, Apple-notarized,
stapled Client DMGs with build numbers 1 and 2 and a temporary loopback
Appcast. Sparkle discovered build 2 at startup, rejected the first deliberately
stale signature after stapling, then accepted the corrected post-staple EdDSA
signature, downloaded the DMG, replaced build 1, and relaunched build 2.
`codesign --deep --strict` and Gatekeeper accepted the updated app.

The Agent gate exposed and fixed a real signed-runtime failure: Dart AOT was
killed under Hardened Runtime until the narrowly scoped unsigned-executable-
memory entitlement was added. The corrected arm64 Agent executed, Apple
notarization was accepted, and the raw executable satisfied the explicit
`=notarized` code requirement. A real missing-Agent bootstrap downloaded the
exact official `1.0.0` macOS arm64 artifact to a temporary target after size,
SHA-256, Developer ID, and notarization-ticket verification.

The scoped launchd service then proved authenticated health and WebSocket ready,
an older-to-target atomic replacement, target-version health, reconnect, and
retained `auth.json` plus `state.db`. A replacement that could not execute was
observed as unhealthy; restoring the backup and loading launchd restored
`1.0.0` health and authenticated socket readiness. The scoped service, test
Home, ports, local feed, applications, and artifacts were removed afterward.
The normal user service and Sanad Home were never stopped or modified.

Task 67A does **not** close WinSparkle, NSIS, Scheduled Task, detached PowerShell,
Defender, SmartScreen, reboot, or Windows rollback/start evidence. Those remain
Task 67B native gates even when shared tests pass on macOS.

## Installer coverage

The canonical installer sources accept a creation-time pairing token, Portal
sign-in, or local-only installation; they never accept or expose the durable
device credential. Public manual commands use the conventional
`curl -fsSL ... | bash` and `irm ... | iex` forms. The Client POSIX Add Device
command appends the shell-quoted creation token to `bash -s -- --pairing-token`;
the installer then feeds it to Agent login through stdin rather than Agent
process arguments. Interactive tokenless installs offer sign-in, while
unattended tokenless installs must not block and default to local-only mode.
The installers select the release through the manifest, validate repository
URLs, architecture, size, and SHA-256, preserve Sanad Home, authenticate before
a clean service start, and refresh an existing service after replacement.
Release validation must cover clean pairing, clean Portal sign-in, clean
local-only and unattended installation, pairing-token replay, lost-success
retry, durable reconnect, reinstall, upgrade, failed or cancelled login, failed
verification, interrupted replacement, service refresh, and uninstall on each
supported desktop host.

## First hosted validation-only probe

Run `30723337563` validated the no-tag safety boundary and signing-Environment approvals. It created no tag, Draft, or Release. Agent Linux, Client Linux/Web, and signed Android APK/AAB completed successfully. The remaining jobs exposed workflow defects rather than invalid signing material:

- Windows Agent invoked FVM from Git Bash, where the Windows pub-cache executable was not on PATH; Windows Agent commands now use PowerShell.
- Both signed and notarized macOS Agent binaries reached the final check, where Gatekeeper rejected raw CLI executables as non-app bundles; raw CLIs retain codesign and notary acceptance checks without the inapplicable `spctl` app assessment.
- Client macOS recursively changed all runner-temporary permissions, including GitHub command files; permission hardening is now limited to the three restored signing files.
- Client iOS attempted automatic Development signing during archive; it now creates an unsigned archive and performs the manual App Store Distribution export with the installed profile.
- Client Windows encountered a transient Chocolatey `504` for NSIS and continued into update signing without an installer; NSIS installation now has bounded retries and the packaging helper fails immediately when the build or output is missing.

Run `30724542547` confirmed the first fixes: both macOS Agent architectures, signed iOS IPA, Linux Agent, Linux/Web Client, and signed Android APK/AAB passed. It exposed three remaining hosted issues: Client macOS needed `flutter precache --macos` before manual CocoaPods installation; the Chocolatey NSIS service remained unavailable after all retries, so Windows now downloads the pinned official NSIS 3.12 installer over HTTPS and verifies its reviewed size and SHA-256 before silent installation; and the full Windows Agent suite contains unrelated Windows cleanup/path/timing failures, so the release job runs analyzer plus the focused release/update suite while normal broad CI remains authoritative.

Run `30725502085` then passed the complete Agent matrix plus Linux/Web, iOS, and Android Clients. Client macOS exposed a secret-encoding mismatch, corrected by storing the base64-encoded Sparkle key file as required by the workflow. Client Windows showed that PowerShell's web cmdlet received non-canonical SourceForge redirect bytes; the download now uses bounded `curl.exe` HTTPS redirects and verifies both the exact reviewed byte size and SHA-256. A further validation-only rerun must close these final two hosted defects before the matrix is accepted.

Run `30726573652` confirmed every Agent target and the Linux/Web, iOS, Android,
and Windows Clients. The macOS Client completed Developer ID signing,
notarization, stapling, and Gatekeeper assessment, then remained inside the
same build step before producing its Sparkle update signature. The workflow had
imported the restored Sparkle key with `generate_keys -f` and invoked
`sign_update` indirectly without a key-file argument; Sparkle documents that
this Keychain path may request interactive authorization. Hosted macOS signing
now passes the runner-temporary exported key directly to `sign_update` through
`--ed-key-file`, while preserving the Keychain fallback for operator builds.

Replacement validation-only run `30728515333` at public `main` commit
`c2bd6b3b` passed the complete Agent and Client matrix, including macOS Client
Developer ID signing, notarization, stapling, Gatekeeper assessment, and direct
Sparkle update signing. Assembly generated and attested the manifest,
checksums, Appcast, SBOM, and candidate assets; all 11 retained artifacts remain
private. The Draft and publication jobs were skipped, and the run left no tag,
Draft, or Release. This closes the hosted full-matrix build probe; clean-machine
installation, update, rollback, Windows Defender/SmartScreen, and Internal
TestFlight upload remain separate live gates.

## 1.0.1 validation race follow-up

Validation-only run `31293235254` at `b70bd25` accepted both macOS Agent
submissions but exposed that the local raw-CLI ticket cache can remain
unavailable despite Apple acceptance. Local macOS 26 arm64 submissions
`c15943cf-f9a1-4955-817b-740f83b026e9` and
`62b83964-8910-4f08-9882-8d5f18e31c5c` reproduced failure through 120 seconds
and ten minutes respectively. The authoritative replacement gate passed only
a notary log with status code zero, no issues, SHA-256 ticket metadata, and an
exact architecture/`cdhash` match to the signed executable.

Follow-up validation run `31294256992` at `81de416` then reached the hosted
Windows compile step and exposed a separate PowerShell continuation failure:
Dart received `compile exe` without its define, entry point, or output and
reported `Missing Dart entry point`. The workflow now uses one explicitly quoted
PowerShell command line and statically rejects the former backtick form. The
complete matrix must be rerun after both follow-up fixes; neither failed run is
release evidence.

## SANAD-08 local evidence

The preparation worktree passed both analyzers, the complete Backend suite
(154 passing), the complete fast agent suite (877 passing, 2 skipped), and the
complete fast client suite (724 passing).
Focused release/updater and bootstrap suites also passed after the final trust
boundary changes.

The release fixture validated `v1.0.0+1`, required every contracted candidate,
published only the eight public manifest entries/checksums, rejected
non-canonical URLs, and produced two deterministic Appcast platform entries.
Flutter Web built from the public production profile. YAML, shell, iOS launch
storyboard, documentation, private-material, credential-literal, Firebase
regression, and whitespace checks passed locally.

On macOS, the local agent binary reported version `1.0.0`, matched arm64, and
passed Developer ID validation for NanoSoft LY LLC. The client build produced a
universal arm64/x64 application and Developer ID-signed DMG with a Sparkle
signature. Apple accepted notarization, staple validation passed, and
Gatekeeper reported a notarized Developer ID source. The first submission
exposed an invalid nested Sparkle `Autoupdate` signature; the packaging helper
now signs every nested Mach-O and verifies the expected Team ID before creating
the DMG. A signed iOS IPA for `com.eaststarai.sanad` was exported with the
NanoSoft LY LLC Apple Distribution identity. The generic Flutter launch-image
placeholder was removed after that probe; the resulting plain launch
storyboard passes XML validation and receives its final hosted build check in
the release workflow.

The local Android release produced signed APK and AAB files for
`com.eaststarai.sanad` version `1.0.0`; the APK certificate fingerprint matched
the external `sanad-release` keystore and the AAB JAR signature verified.

### Google Play publication gate

Android is a store-distributed target. A release is verified for Android only
when the AAB signed by the enrolled upload key installs from the Google Play
internal track on a clean device, the listing version matches the intended
`versionCode`, and the OAuth callback returns through the App Links association
after installation from the store. Promoting to the production track requires
explicit owner approval plus a staged rollout; a release that only exists as a
workflow artifact is not published. Verify after every upload that Production
`assetlinks.json` still lists both the upload certificate and the Play
app-signing certificates.

For a Stable release the Approved production upload is automatic: `release.yml`
dispatches `.github/workflows/release-stores.yml` at the released tag in the same
instant it starts the Production Web deploy, passing the verified candidate run id
as `release_run_id` when the tag run promoted its candidate and the current release
run id otherwise; the Play job publishes the release's own bundle to `production`
at 100%, and the App Store job uploads the release's own IPA and submits the
version. The dispatch job summary names the artifact run id it used.
Verify a release on both stores with:

1. `gh run list --workflow release-stores.yml --limit 1` and read the run's summary
   table: it names both switches and the result of each store job.
2. Play Console: the production track shows the contracted `versionCode` as a
   completed release, and the release notes are the curated `en-US` and `ar` text.
3. App Store Connect: the version carries the contracted build number, its What's
   New is the curated `en-US` text, and the version state moved to
   `WAITING_FOR_REVIEW` or later.
4. Re-run safety: dispatching `release-stores.yml` again for the same tag reports
   the already published Play release and the already uploaded build as success
   instead of consuming either identity twice. Use the verified candidate run id
   for a promoted release and the current release run id otherwise; see
   [Store publication recovery](../../operations/release_and_signing.md#store-publication-recovery)
   for the canonical recovery command and artifact-retention fallback. A store
   failure reddens only that store's run; the release run and its announcement
   are unaffected.

The Windows workflow and installer produce the approved unsigned `1.0.0`
artifacts without a PFX requirement, retain WinSparkle DSA for client updates,
and require explicit disclosure plus checksum, manifest, SBOM, and provenance
metadata. Hosted build and Windows 11 clean-machine Defender, SmartScreen,
service, reboot, and uninstall evidence passed. Windows 10 remains untested and
is non-gating for `1.0.0`; Internal TestFlight and the later release lifecycle
remain live evidence. Authenticode/SignPath is post-v1 work.

## Post-release Production surface verification

Every check inside the release pipeline runs while it owns the deployment, and
its public probes add a per-release query marker, so none of them can observe
what a user actually receives after the run. `Verify Production release
surfaces` (`.github/workflows/release-surface-verifier.yml`) closes that gap. It
is the only reader of the live Production surfaces that requests the plain
public URL and fails loudly when a version-bearing surface does not serve the
newest published Stable release.

The workflow is read-only: `contents: read`, no secret, no Environment, no
deployment, and no repository write. It runs after every `Prepare stable
release` run and on demand through `workflow_dispatch`; it has no timer, so it
never fires unattended in a fork or consumes runners while nothing changed.

### Release window

A release is visible on Production only after the `release-publication`
approval (or, while the temporary publication gate is in force, after the tag
push that follows the owner's decision-card approval) and the serialized
`updates` → `web` → `installers` handoff, so during the Draft window Production
must still serve the previous Stable release.
`verify_production_surfaces.sh resolve` therefore selects the newest published
Stable release, ignores prereleases, and reports `release window: open` while a
newer Draft exists. The workflow then records the window in its step summary and
runs no surface comparison, so a Draft is never reported as a defect. A window
that never closes is caught by the next `Prepare stable release` run or by a
manual `Verify Production release surfaces` dispatch after the Draft is
published.

### Verified surfaces

Public hostnames and paths are owned by
`scripts/release/production-surfaces.json`; release filenames, the build
number, and the repository come from `release/release-contract.json` at the
verified tag, and the published installer bytes come from that tag's
`scripts/install.sh` and `scripts/install.ps1`. No host, filename, or build
value is written inside the verifier.

| Surface | Assertion |
|---|---|
| `updates.sanad.eaststarai.com/release-manifest.json` | `.version`, `.tag`, and `.commit` equal the Stable tag, its version, and its tagged commit |
| `updates.sanad.eaststarai.com/appcast.xml` | every `sparkle:shortVersionString` equals the release version; every `sparkle:version` equals the build number or `<version>+<build>` |
| `app.sanad.eaststarai.com/version.json` | `.version` and `.build` equal the release version and build |
| `app.sanad.eaststarai.com/sanad-public-sha.txt` | served commit equals the tagged commit |
| `downloads.sanad.eaststarai.com/install.sh`, `/install.ps1` | SHA-256 equals the tagged installer source bytes |
| `downloads.sanad.eaststarai.com/client/{macos,windows,linux}` | `302` `Location` equals the tagged GitHub Release asset URL for the contract-selected Client artifact |
| `sanad.eaststarai.com/install.sh`, `/install.ps1` | `302` `Location` resolves to the canonical downloads installer URL |

Each surface that is behind produces exactly one `::error::` annotation naming
the surface, its expectation, and what Production actually served, plus one row
in a Markdown summary table written to the run's step summary. Any behind
surface fails the run; the table is still emitted so a single run describes the
whole surface set.

### No cache busting

Both the release pipeline and this verifier must observe the cached path a user
takes. Every request therefore sends `Cache-Control: no-cache` and never adds a
query marker (`?source=`, `?release=`, `?rollback=`); the verifier refuses to
fetch any URL that carries a query string at all, and it never follows a
redirect it is asserting. A stale edge or intermediary cache is a finding, not
something to route around.

### Immutable mutable content

Mutable release paths that are served `Cache-Control: … immutable` are reported
as warnings rather than failures, because correcting a served header is a
private stack change outside this repository. The current Production
`downloads.sanad` root declares `/install.sh` and `/install.ps1` immutable for a
year even though both change on every release, so a warm cache can keep serving
previous installer bytes after a successful handoff. Warnings stay visible in
the summary and as `::warning::` annotations, and each one is expected to
disappear once the static-surface cache policy is corrected; they never fail the
run and must not be silenced without that fix.

### Operator use

```bash
scripts/release/test_verify_production_surfaces.sh

gh api "repos/EastStarAI/sanad-agent/releases?per_page=100" > releases.json
scripts/release/verify_production_surfaces.sh resolve --releases releases.json

tag_tree="$(mktemp -d)"
git archive v1.0.21 release/release-contract.json scripts/install.sh scripts/install.ps1 \
  | tar -x -C "$tag_tree"
scripts/release/verify_production_surfaces.sh verify \
  --tag v1.0.21 \
  --tag-commit "$(git rev-parse 'v1.0.21^{commit}')" \
  --tag-tree "$tag_tree" \
  --surfaces scripts/release/production-surfaces.json
```

Exit codes are `0` for a matching surface set or an open release window, `1`
when at least one surface is behind or no published Stable release exists, and
`2` for a usage or configuration error. `--fixtures <dir>` replays recorded
surface responses instead of HTTP, which is how
`scripts/release/test_verify_production_surfaces.sh` proves a matching set, each
individual behind surface, the Draft window, the immutable warning, and the
request contract offline.

Automated coverage for these fixtures currently runs inside the verifier
workflow, which is not a pull-request trigger. Adding
`scripts/release/test_verify_production_surfaces.sh` to the `release-security`
job in `.github/workflows/ci.yml` is the remaining wiring step for pull-request
gating.

### Live Production verification — 2026-11-08

Run against Production after `v1.0.21` (`a76496d6`) was published. Every
version-bearing surface matched the tag, and both installer paths still declared
immutable caching:

| Surface | Expected | Observed | Result |
| --- | --- | --- | --- |
| updates.sanad.eaststarai.com/release-manifest.json | 1.0.21 / v1.0.21 / a76496d6 | 1.0.21 / v1.0.21 / a76496d6 | ok |
| updates.sanad.eaststarai.com/appcast.xml | shortVersionString 1.0.21, version 22 or 1.0.21+22 | 2 enclosure(s): shortVersionString 1.0.21, 1.0.21 / version 22, 1.0.21+22 | ok |
| app.sanad.eaststarai.com/version.json | 1.0.21 / build 22 | 1.0.21 / build 22 | ok |
| app.sanad.eaststarai.com/sanad-public-sha.txt | a76496d6 | a76496d6 | ok |
| downloads.sanad.eaststarai.com/install.sh | sha256 7181c3d8f3b9 | sha256 7181c3d8f3b9 | ok |
| downloads.sanad.eaststarai.com/install.ps1 | sha256 10818f514b5f | sha256 10818f514b5f | ok |
| downloads.sanad.eaststarai.com/client/macos | 302 …/releases/download/v1.0.21/sanad-client-1.0.21-macos-universal.dmg | same `Location` | ok |
| downloads.sanad.eaststarai.com/client/windows | 302 …/releases/download/v1.0.21/sanad-client-1.0.21-windows-x64.exe | same `Location` | ok |
| downloads.sanad.eaststarai.com/client/linux | 302 …/releases/download/v1.0.21/sanad-client-1.0.21-linux-x64.deb | same `Location` | ok |
| sanad.eaststarai.com/install.sh | 302 https://downloads.sanad.eaststarai.com/install.sh | HTTP 302 https://downloads.sanad.eaststarai.com/install.sh | ok |
| sanad.eaststarai.com/install.ps1 | 302 https://downloads.sanad.eaststarai.com/install.ps1 | HTTP 302 https://downloads.sanad.eaststarai.com/install.ps1 | ok |
| downloads.sanad.eaststarai.com/install.sh | mutable path must not be immutable | `public, max-age=31536000, immutable` | warning |
| downloads.sanad.eaststarai.com/install.ps1 | mutable path must not be immutable | `public, max-age=31536000, immutable` | warning |

The same read on 2026-11-08 between the `v1.0.21` Draft and publication resolved
`v1.0.20` on every one of these surfaces, which is why the window is reported
instead of asserted against.
