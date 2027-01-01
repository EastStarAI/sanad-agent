---
title: "Release and Update Architecture"
description: "The shared release manifest and the update ownership of the Sanad agent and client on every runtime."
---

# Release and Update Architecture

## Shared release contract

`release/release-contract.json` defines the release identity, repository,
canonical artifact names, supported platform/architecture pairs, and exact
signature metadata. `release/contract/` parses both that contract and generated
manifests. A manifest is accepted only when its schema, repository, tag,
channel, version, commit, canonical URL, positive size, and SHA-256 are valid
for every artifact, and when every artifact whose `component:platform` this
build knows carries its exact signature metadata.

`ReleaseArtifactTrustPolicy` is the shared metadata authority used by manifest
validation, Client bootstrap, and Agent update. Unknown or empty signature
metadata fails closed. Runtime checksum verification is distinct from protected
release-pipeline provenance verification: a runtime never claims to validate a
GitHub attestation locally.

### Forward compatibility and the publisher gate

A release may add a component or platform after an Agent or Client was
compiled, and an installed binary cannot self-update past a parse failure. The
manifest is therefore split into two rules that never trade one for the other:

- **Parsing is forward-compatible.** `ReleaseManifest.validate()` resolves trust
  metadata only for a target `ReleaseArtifactTrustPolicy.isKnownTarget`
  recognizes. An additive target is ignored, never trusted: it stays listed in
  `ReleaseManifest.unrecognizedTrustTargets`, and every structural rule
  (repository, tag/version/channel, commit shape, duplicate filename, SHA-256
  shape, positive size, HTTPS, marketing version, canonical URL) still applies
  to it.
- **Verification of what is installed is unchanged and mandatory.** A runtime
  selects only the components it knows (`agent`, then `agent-runtime`), and
  `validateMetadata` plus `verifyReleaseArtifactTrustDetailed` still run on the
  selected artifact before download and before replacement. A known target with
  a wrong, empty, or missing `signature_type` therefore still fails closed at
  the same diagnostic stage as before.
- **Publishing stays strict.** `validate-contract` refuses a declared public
  target that has no policy entry, and `generate-manifest`/`verify-manifest`
  call `ReleaseManifest.requireKnownTrustTargets()`, so an assembled manifest
  that carries one cannot be written or published. A new component or platform
  is therefore introduced together with its policy entry in the same change, and
  PR CI rejects the omission at the earliest contract check.

The remaining boundary is deliberate and documented rather than fixed: an
install **older than a newly introduced target** still cannot parse a manifest
that carries it, so it needs out-of-band recovery (see
[Legacy Agent recovery](#legacy-agent-recovery)). The same applies to changing
an existing target's trust metadata — for example the documented Windows
Authenticode transition — which a pre-change binary correctly rejects and which
needs its own bridge or recovery path.

## Trust by platform

| Component/platform | Required manifest trust metadata | Runtime proof |
|---|---|---|
| Agent macOS | `developer-id+notarization+github-attestation` | canonical URL, size, SHA-256, Developer ID identity, plus protected CI matching Apple’s accepted notary-log architecture and `cdhash` ticket to the exact signed executable |
| Agent Windows | `unsigned+github-attestation` | canonical URL, size, and SHA-256; provenance is proved by protected release CI |
| Agent Linux | `github-attestation` | canonical URL, size, and SHA-256 |
| Client macOS | `developer-id+notarization+sparkle-ed25519` | Sparkle EdDSA plus Apple package trust |
| Client Windows | `unsigned+winsparkle-dsa` | WinSparkle DSA plus manifest/checksum/provenance release gates |
| Client Linux | `github-attestation` | manual discovery of the canonical x64 `.deb`; portable `tar.gz` remains an alternative |

### Platform trust diagnostics

`verifyReleaseArtifactTrustDetailed` returns a `PlatformTrustResult` instead of
a bare boolean; `verifyReleaseArtifactTrust` remains as a boolean wrapper for
existing callers. Every untrusted result is fail-closed and names one stage:

| Stage | Meaning |
|---|---|
| `metadata_validation` | The manifest artifact violates `ReleaseArtifactTrustPolicy`. |
| `codesign_verification` | `codesign` rejected the signature itself (any non-zero exit other than 3). |
| `publisher_requirement` | The signature is valid but does not satisfy the exact Apple-anchored NanoSoft requirement (`codesign` exit 3). |
| `authenticode_signature` | The Windows Authenticode status was not `Valid`. |
| `verifier_unavailable` | The verifier could not run or threw; the artifact is still rejected. |
| `platform_verifier` | A caller-supplied boolean verifier rejected the artifact without detail. |

The detail is the verifier output passed through
`sanitizePlatformVerifierOutput`: the staged artifact path (including its
resolved `/private` form) becomes `<artifact>`, the current `HOME`/`USERPROFILE`
and temporary roots become `<home>`/`<temp>`, `/var/folders` paths become
`<temp>`, any other per-user directory segment becomes `<user>`, and ANSI and
control characters collapse to one line of at most 500 characters. The summary
`stage=<stage>: exit=<code>: <detail>` is carried in the Agent update message
and the Client bootstrap result. The publisher requirement itself is unchanged.

Windows remains intentionally unsigned for every release until an explicit
signed-only migration changes this centralized policy. Signed and unsigned
Windows types are not accepted together. Acquiring Authenticode requires a
separate policy transition that rejects unsigned artifacts for subsequent
releases.

### Release transport trust

Artifact trust assumes the release metadata and bytes were fetched over a
verified TLS connection. Verification needs the issuer of the release host's
chain, and `dart:io`/BoringSSL **never fetches a missing intermediate itself**,
while every OS-based client does. The Windows Flutter engine embeds no root list
and imports `CertOpen*`, so it validates against the Windows certificate store;
the failure recorded in Issue #434 came from a machine whose store lacked
`Sectigo Public Server Authentication Root E46`, which is exactly the
intermediate GitHub's chain needs. Whenever a release edge serves that chain
without the intermediate, the handshake is refused with
`CERTIFICATE_VERIFY_FAILED: unable to get local issuer certificate` while
browsers, `curl`, and the official installer on the same machine succeed. The
same refusal appears whenever anything inspects TLS (antivirus HTTPS scanning, a
network proxy) or the store holds partial or stale anchors.

`VerifiedAgentBootstrapInstaller` reports that as
`AgentBootstrapStatus.tlsTrustFailed`, which the Client maps to
`AgentLifecycleStatus.tlsTrustFailed` and renders from
`agentInstallTlsTrustFailed`. The BoringSSL text never becomes the user-facing
message; it stays in the Client log. Reachability failures keep the separate
`networkFailed` outcome because retrying cannot repair a trust set.

`SANAD_EXTRA_CA_BUNDLE` names a PEM bundle of roots the machine's owner chooses
to trust, which is how an inspected environment is unblocked without weakening
verification:

- The bundle is additive. `createReleaseTrustHttpClient()` keeps
  `SecurityContext(withTrustedRoots: true)` and adds the bundle on top, so
  platform roots stay in effect and every existing version, size, SHA-256, and
  platform-trust requirement still applies.
- There is no bypass path. No `badCertificateCallback`, no certificate pinning
  exemption, no plain-HTTP fallback, and no unverified download.
- An unreadable or malformed bundle is logged and ignored; it never fails an
  install, because the request still verifies against the platform roots. The
  path itself is never logged.

The Client also keeps a **hosted copy of the same manifest** as a resilience
path, because a refused chain is host-specific rather than a general outage:

- `SANAD_RELEASE_MANIFEST_FALLBACK_URL` names it
  (`https://updates.sanad.eaststarai.com/release-manifest.json`), the byte
  identical file that `deploy.yml` publishes and rolls back atomically for
  Stable. An empty value disables the fallback.
- It is tried **only** after the primary release host refuses its chain. A
  refused certificate is host-specific and locally repairable; an HTTP error,
  unparseable manifest, or unreachable network is a real failure and surfaces as
  such without a second request.
- Nothing about verification changes: the mirrored manifest must still declare
  the exact target version, and the downloaded artifact must still pass size,
  SHA-256, and platform trust against its canonical GitHub identity.
- A lagging mirror fails closed as `targetMismatch`; it can never install a
  different Agent than the Client requires.
- Artifact bytes have no fallback. Only the metadata host is mirrored, so an
  unverifiable artifact download is still reported as a trust failure.


## Exact Client–Agent pairing

Packaged Desktop releases pair Client and Agent with one exact release version.
The Client sends `target_version` to the authenticated local `/update` endpoint.
Both bootstrap and Agent update reject a latest manifest whose version differs
from that target before downloading an artifact. An older Agent may move only
to the exact target. A newer Agent is never downgraded automatically.

On Desktop startup the Client pairs before it connects: the gateway bootstrap
asks the connection coordinator to check the local Agent first instead of
treating a running daemon as already usable. A running Agent older than the
Client receives `updateDaemon(targetVersion: <client version>)` through its own
`/update` endpoint. If the Agent is newer, offline, or the update fails, the
Client still connects to the running Agent. Concurrent bootstrap and connection
paths share one lifecycle attempt, so two installs never race on one
executable.

While that startup pairing update runs, the Client splash names the target
version (`splashUpdatingAgentToVersion`) instead of showing the gateway check
text for the whole window; every other startup phase keeps its text. Only a
real update reports the target version: the daemon controller signals
`onUpdateStarted` when a running older Agent is asked to replace itself or
an older installed executable is about to be replaced — never for an
up-to-date, newer, source-managed, or first-install answer, so a plain start
keeps the gateway text. The gateway status carries the version to the splash
through the coordinator's change stream for exactly that window.

When a begun update fails but the old Agent still runs and reports its
version, the app opens as usual with the notice visible: the existing
`LocalAgentLifecycleNotice` shows one message naming the running version in
the local device overview; in the sidebar it is a compact one-line row
(`CompactNoticeRow`) at the top for this computer's own device — short
`agentUpdateFailedShort` text, icon-button retry, spinner while busy, and
the full version detail on hover/long-press (card 749) — and the sidebar
status banner is suppressed for that one cause, never shown twice. The
retry reruns the same pairing update through the connection coordinator —
whose in-flight attempt is the busy state, so a second tap starts nothing —
and reconnects the local socket afterwards; on success the notice
disappears. A lifecycle result whose update never began (for example an
auth refusal or an unreachable first install) carries `updateAttempted ==
false` and is never claimed as a failed update. When no Agent runs after the
failure, no notice is shown and the existing offline flow stands unchanged.
Separately, when the selected device is online with a known Agent version
older than the Client, the sidebar shows an equivalent one-line row
(`agentVersionOldShort`) whose button runs the same shared update flow as
the device overview (check, confirmation, apply, reconnect); it yields to
the failed-update row and to the connection banner, and disappears once the
new version is reported.

A successful lifecycle result means authenticated health reports the target
version and the local WebSocket reaches ready. Download, staging, replacement,
or restart request alone are not success. Typed failures distinguish network,
manifest, target, trust, checksum, replacement/rollback, service registration,
start, health, version, authentication, and socket stages.

## First install and retry

`VerifiedAgentBootstrapInstaller` is used only while the packaged Desktop
Client cannot reach a running Agent and the executable under the managed Sanad
Home is absent, older than the Client, has no parseable `Version:` line, or does
not support a required service option. A compatible executable at the exact
target is reused without a download. A newer executable is never replaced: when
it is compatible, starts, and reports healthy it is in use (`newerAgentInUse`, a
success with an informational notice); when it is incompatible or cannot start
the result is `downgrade_rejected`. A running newer Agent is also
`newerAgentInUse`. The installer
validates the exact manifest and artifact, stages beside the target, preserves
the previous executable as a rollback copy, performs an atomic move, and
restores the previous executable when replacement fails.
`StandaloneDaemonController` then registers the platform service idempotently,
starts it, and polls authenticated health with bounded backoff. If registration,
start, or health fails after an existing executable was replaced, the failed
candidate is stopped, the previous executable is restored and left stopped, and
the result is `rollback_completed` with the original failure appended. The
rollback copy is kept until the replacement reports target-version health and
is removed then.

The connection coordinator proves the authenticated local socket after health.
A failed socket attempt is not cached permanently; a later retry creates a new
attempt without deleting Sanad Home, identity, provider configuration, or a
previous valid executable.

## Legacy Agent recovery

Agents v1.0.0 through v1.0.5 verified macOS update candidates against the
`=notarized` code requirement. A standalone executable can fail that check, so
`sanad update` on those versions may report a platform trust failure even for a
genuine release. v1.0.6 (#105) replaced it with the exact Apple-anchored
Developer ID requirement used today. Those Agents cannot gain new update logic
in place; the supported recovery is the official installer, which verifies the
artifact itself with the current requirement.

A second, permanent case has the same recovery. An install on v1.0.21 or older
predates the `agent-runtime` component, so it rejects every manifest published
from v1.0.22 onward while parsing it and reports `manifest_invalid`. Neither the
Client update action nor `sanad update` can recover it, because the rejecting
parser is inside the installed binary ([Forward compatibility and the publisher
gate](#forward-compatibility-and-the-publisher-gate)). The user guide owns the
user-facing paragraph in
[Update Sanad](../operations/user_guide.md#reinstalling-an-agent-that-cannot-update-itself).

```bash
curl -fsSL https://sanad.eaststarai.com/install.sh -o install.sh && bash install.sh --no-login
```

On Windows PowerShell:

```powershell
& ([scriptblock]::Create((irm https://sanad.eaststarai.com/install.ps1))) -NoLogin
```

The installer replaces the executable and refreshes the background service,
briefly interrupting connected Clients; existing sign-in is kept. A current
Agent prints the same platform-appropriate command after any `trust_failed`
update result. The command text comes from `OfficialAgentInstaller` in the
shared release contract, which is the only host recovery guidance may name. The
Client's **Add device** guide takes its pairing commands from the same class
(`pairingCommand`, POSIX- or PowerShell-quoted token), so CLI and Client
installer text cannot diverge.

## Installed Agent update

`AgentUpdateService` is the sole native replacement owner. Source/FVM runtimes
return `source_managed` and never mutate Git. Standalone runtimes select and
verify the exact target artifact under an exclusive update lock.

On macOS and Linux, replacement is atomic and preserves a rollback executable;
replacement failure restores it before reporting failure. If macOS restart does
not return target-version health, the Client restores the backup and starts the
previous Agent before returning `rollback_completed`. launchd/systemd owns
restart after the daemon returns the typed response. A bounded
`SANAD_SERVICE_INSTANCE` suffix exists for isolated real-machine lifecycle tests
so their launchd/systemd registration cannot replace the user's service.

The macOS Dart AOT executable is signed with Hardened Runtime and only
`com.apple.security.cs.allow-unsigned-executable-memory`, which Dart requires
for runtime stubs. The release workflow supplies the contract version through
`SANAD_AGENT_VERSION`; compiled releases do not retain a hardcoded `1.0.0`
identity. On Windows, verified bytes are staged beside the installed executable. The
updater writes an owned PowerShell replacement file as UTF-8 with a BOM, using
`-LiteralPath` only with Windows PowerShell 5.1 parameter-set members (the
runtime marker parent uses `Split-Path -LiteralPath` without `-Parent`, which
that set does not accept). The script carries the running Agent's
effective `SANAD_HOME` and service instance, safely PowerShell-escaped, into
both `service install` paths; a default installation keeps the same values. It
is started through WMI `Win32_Process.Create` so it runs outside the packaged
launcher's kill-on-close job object, and waits for its explicit acceptance
marker before the daemon may stop. The `Create` call passes a client-only
`Win32_ProcessStartup` instance with `ShowWindow = [uint16]0`, so no console
window is shown before `-WindowStyle Hidden` applies, and the runtime bundle
downloads through the same resolved artifact mirror as the Agent artifact.
One random attempt id names the script,
ready and go paths of each schedule, so no earlier attempt can release this
worker. After its ready marker the worker touches nothing until the Agent
writes that attempt's commit (`go`) file by writing a temporary name and
renaming it; it exits untouched on the short bound or requester cleanup, and
the Agent publishes go only when it accepts the schedule. The script path is
quoted as a Windows command-line argument and
encoded before it is embedded in the WMI PowerShell command; a launch that fails
answers `schedule_failed` and leaves the running Agent untouched, including the
CLI `sanad update` path. The replacement script holds the update lock while it
runs, preserves a rollback executable, reinstalls the user Scheduled Task from
the replacement, and, on start failure, restores and reinstalls the previous
executable. The
single verified Windows Agent artifact carries a SHA-256-bound native launcher
in its PE overlay. `service install` extracts that launcher to a hash-versioned
file beside `sanad.exe`, rejects a missing or non-GUI launcher in packaged
builds, and registers the Scheduled Task against it directly. The launcher
statically links the MSVC runtime so standalone Agent installs do not depend on
a separately installed Visual C++ Redistributable. It uses the Windows GUI
subsystem and starts `sanad.exe daemon` with `CREATE_NO_WINDOW`,
redirects standard streams to Sanad Home logs, and retains process/job ownership
until the Agent exits. The Client still downloads and verifies one Agent
artifact and owns no launcher logic. Source/FVM terminals remain developer-owned
and visible through the established PowerShell fallback. Service-command
failures propagate as nonzero process exits, so the detached replacement cannot
mistake a failed launcher registration for a successful start. The updater
records a typed local result (`started`, `replacement_failed`,
`rollback_completed`, or
`rollback_start_failed`) and removes staged scripts/files on terminal paths.
The Client still decides success only from authenticated target-version health
and a ready local WebSocket. When a running-Agent update does not become
target-version healthy within the bounded wait, one shared held-lock guard
applies to every path that starts, bootstraps, renames or deletes, including a
stopped Agent and a retry, and a held update lock always wins. A result file
written for this update proves the replacement finished; a stale result file is
ignored. Each probe, version command, start, and health wait is capped by the
time left to the one deadline; no start or restore runs once it has passed.
Old scripts from Agents 1.0.28-1.0.30 may still be in their 120 s swap loop
without a lock: Windows therefore uses one elapsed deadline just past that loop,
measured from the start of the whole recovery including version-command time.
When that deadline passes without proof the old worker ended (a result file for
this update), recovery stops without deleting, renaming, or restoring anything.
If health disappears and only the intact old executable remains, the Client
tries to start it within that same deadline, without touching the files. With
completion proof and time remaining, a failed update can restore the rollback. Restoring the
previous dictation runtime together with the executable after a late health
answer and the short console flash before the hidden window applies remain out
of scope.

Runtime refresh follows the same transaction. The extracted-tree verification
normalizes host-reported relative paths to `/` before comparing them with the
archive's POSIX member names, because Windows `Directory.list` reports nested
`sherpa\` paths while the allowlist still refuses any archive member containing
`\`; the strict file allowlist is unchanged. A host archive tool that cannot
list or extract the archive, or produces no runtime root, is recorded as
`runtime_extract_failed`; `runtime_layout_rejected` is reserved for member or
layout violations. The diagnostic message is persisted beside the one-line
cause marker in `<exe dir>/native/.runtime-install-failed.detail` (bounded,
single-line) and both files are cleared by a successful install or a release
that publishes no runtime. On Windows, a staged runtime does not clear a prior
failure record; the replacement script deletes the marker and detail only after
the runtime directory swap and successful `service install`, while a rollback
leaves the marker truthful until a later update or installer commits a verified
runtime. Client bootstrap shares the cause vocabulary and detail record, mapping
an unreadable archive to `runtime_extract_failed`.

## Client self-update

Packaged macOS and Windows clients initialize only the Stable Appcast and let
Sparkle/WinSparkle perform consent-based scheduled checks in the background.
Startup never invokes the interactive check API, so an up-to-date launch shows
no dialog. **Settings → General → Check for Updates** explicitly invokes the
interactive native check, and concurrent manual checks reuse one in-flight
operation. Source clients do not initialize packaged update machinery. macOS
retains Sparkle's native quit,
installation, Developer ID, notarization, and EdDSA handoff. On Windows,
`before-quit-for-update` flushes the conversation cache once, removes its
listener, and exits within a bounded handoff so the already-launched NSIS
installer can replace the application. NSIS waits for that graceful exit and
uses an exact-installed-path fallback only for clients released before the
listener existed; it never terminates source runs or another installation by
process name alone. The installer also fails closed until the installed EXE and
DLL handles can be opened exclusively. It extracts the complete replacement
under the installation root before touching the active payload, then moves the
old EXE, top-level DLLs, and `data/` into a backup and moves the staged payload
into place on the same volume. Every staged file is SHA-256 checked after the
move. A failed move or verification restores the backup; successful
verification removes both temporary directories. This is transactional
multi-file replacement with rollback, not a claim that the whole payload swaps
atomically in one filesystem operation.

Linux has no background poll, download, package replacement, privilege request,
or rollback claim. **Settings → General → Check for Updates** performs a
user-initiated manifest check. Only a newer canonical Linux x64 Client `.deb`
is opened in the external browser; up-to-date and discovery failures remain
non-blocking. Installation and replacement remain user-approved system package
manager actions.

## Isolated candidate verification

Windows real-machine gates may compile private candidates with
`SANAD_APPCAST_URL`, `SANAD_RELEASE_MANIFEST_URL`,
`SANAD_RELEASE_ARTIFACT_MIRROR_URL`, `SANAD_HOME`, and
`SANAD_SERVICE_INSTANCE`. These are build-time overrides only and isolate the
candidate's feed, Home, and Scheduled Task without requiring a launch shell.
NSIS lifecycle tests additionally compile with a dedicated user-level install
directory, display name, HKCU application/uninstall keys, and no shortcuts;
production packages retain the default Program Files location, Sanad keys, and
shortcuts when those test-only defines are absent. The manifest must still carry
canonical GitHub artifact identity and pass the normal
version, size, SHA-256, and trust policy; the mirror changes only where the test
candidate bytes are fetched. The Windows DSA private key remains outside the
checkout and its path is passed directly to the signing tool; release tooling
must not stage a private-key copy in the Client source tree. Public release
builds omit all candidate overrides and retain the Stable endpoints, ordinary
user Home, and default service identity.

## Publication boundary

Stable uses `release-manifest.json` and `appcast.xml`; RC uses isolated RC
surfaces. Stable clients cannot discover RC artifacts. Generated manifests,
checksums, SBOMs, attestations, and Appcasts are release outputs, not tracked
source. No Task 67A verification publishes a tag, Release, Appcast, or artifact.
