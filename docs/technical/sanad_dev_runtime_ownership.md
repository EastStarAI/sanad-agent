---
title: "sanad-dev Runtime Ownership"
description: "Managed launcher leases, workspace/client ownership, clone isolation, continuous source handoff, agent supervision and identity-verified restart, the reset, apply, refresh, `cli`, status, and doctor runtime tooling, and the read-only `inventory` projection."
---

# sanad-dev Runtime Ownership

## Package module ownership

`scripts/sanad_dev/lib/sanad_dev_cli.dart` is the composition root for the
standalone Pure-Dart CLI. Its implementation is organized under `lib/src/` by
responsibility:

- `cli/` parses typed invocations, renders mutation-free help, resolves the
  selected runtime, and dispatches commands;
- `discovery/` inspects OS processes, correlates Flutter/DDS instances, probes
  authenticated Agents, infers the active Home, and performs exact selection;
- `runtime/ownership/` projects process state and validates managed launcher
  ownership;
- `runtime/lifecycle/` owns run, readiness, status, the read-only `inventory`
  projection, reset with Home fixtures, apply, refresh, the compiled-CLI runner,
  the restart build guard, component stop/control, doctor, orphan cleanup,
  takeover, and bounded wait orchestration;
- `runtime/switch/` owns source-handoff admission, process waits, transaction
  control, target launch, rollback, and terminal result persistence;
- `developer/` owns bounded journals, Client reload/restart/DevTools actions,
  Agent restart/log actions, and UI-driver forwarding;
- `infrastructure/` owns secure files, credentials, runtime context, launch
  profiles, journals, startup records, endpoint configuration, terminal adapters,
  the per-SHA compiled CLI cache, Home fixtures, the foreign-worktree build probe,
  and scheduled refresh plans.

Files in `lib/src/` depend directly on the narrow owning implementation rather
than importing through root compatibility facades. The `lib/` root contains
only the composition root and a thin `runtime_context.dart` forwarder retained
for the tracked Client interactive inspector consumer. Package-owned tests
import `lib/src/` modules directly; an internal test is not evidence that a new
public root facade is required.

Tests mirror these domains below `scripts/sanad_dev/test/`, with reusable fakes
and builders under `test/support/`. A deterministic size guard keeps handwritten
production and ordinary test files at or below 700 lines and keeps the CLI
dispatcher at or below 250 lines.

## Workspace authority

For ordinary `run`, `status`, `stop`, logs, attach, restart, reload, and inspect discovery, the invoking Git workspace is the authority. Its canonical path produces the workspace hash used by daemon health discovery. Inherited `LOCAL_GATEWAY_PORT` and `LOCAL_GATEWAY_URL` values are process context, not ownership evidence, and cannot redirect these commands.

`run --home <absolute-path>` records the resolved Home in the owner-only workspace startup locator. Later commands from that workspace can omit `--home`: discovery validates the locator against its Home-resident startup record and uses the resolved Home only as a Local Gateway credential candidate. A supplied `--home` remains authoritative and restricts credential discovery to its resolved Home. `run` without a selector still chooses the normal checkout/worktree default rather than silently reusing the previous custom Home. Locator state never establishes liveness or mutation authority; all existing launcher lease, process identity, Agent health, Client profile, launcher-id, and runtime-nonce checks still apply.

An explicit port remains a diagnostic selector where accepted. Selecting an endpoint explicitly permits inspection; it does not make a foreign endpoint mutable. The requester endpoint remains available only to the separately authorized `switch --runtime current` flow.

## Runtime identity

A discovered runtime group may contain an Agent, one or more Clients, or both. A live Agent is selected by caller workspace hash. A Client remains classifiable while the Agent is paused by its explicit source, reserved gateway port, workspace marker, Home, preferences namespace, launcher id, and runtime nonce:

- **Owned:** source directory, gateway agent port, workspace hash marker, Home, preferences namespace, and required linked-worktree markers form one consistent launch identity.
- **Cross-owned:** the source matches the caller but the gateway belongs to another workspace, or a client attached to the selected agent comes from another source.
- **Unverifiable:** the process launch profile is missing or any identity field is absent or contradictory.

Client consistency alone does not make a group managed. A mutable group also
requires one live launcher lease containing a random launcher id and runtime
nonce, the launcher PID plus process-start/command identity, workspace/source,
Agent port, Home, preferences namespace, and the exact client PID/VM-port set.
Every lease-owned Agent health response and Client launch profile must present
the same launcher id and nonce. The lease's exact managed Client PID/VM
inventory makes Agent-only and Client-only groups verifiable while rejecting
stale records, PID reuse, copied flags, and unrecorded partial managed groups.
Additional manual or foreign Clients are outside that inventory: discovery may
report them, but ordinary commands continue against the exact proven managed
group and never mutate the extras. Client discovery recognizes both the native
`development-service` entry point and Flutter Web's direct DDS snapshot when
its exact VM URI and bind-port arguments map to a matching Flutter runner.
Flutter Web may generate an external VM authentication code different from the
upstream DDS URI; the managed Client journal can recover that code only for
diagnostic attachment after process/profile correlation. Journal text never
establishes liveness or ownership.

A Web Client (`chrome` or `web-server`) is always served from a stable browser
origin, because browser-stored Web credentials are scoped to origin *and* profile.
The port is derived the same way in every environment, from Home, client slot, and
client `ENVIRONMENT`, inside the reserved `52000-52999` range
(`lib/src/infrastructure/web_origin.dart`); the Portal host never changes it. The
range stays clear of the Agent and VM-service ranges so one runtime can never derive
another's port, and it belongs to deployments that register the origin themselves:
a hosted Portal's credentialed CORS allowlist contains only its own hosted origins,
so no `localhost` port is reachable there. `SANAD_DEV_WEB_PORT` remains the only
override and must parse as a TCP port.

The origin a slot actually serves is recorded at `<Home>/dev/web-origin.json`
through the secure runtime-file boundary, so a restart resumes exactly the origin
whose browser storage holds the session. A busy origin fails the launch with that
origin, the owning environment, and the `SANAD_DEV_WEB_PORT` override; it is never
silently replaced, because a different port is a different browser origin and the
Portal only accepts the origins it was configured with. flutter_tools' own fallback
is `findFreePort()`, which would mint a new origin on every restart and orphan the
stored session. The port is pinned as `--web-port` plus
`--web-hostname=localhost` — the loopback host keeps the origin at
`http://localhost:<port>` and stops the dev server from binding every interface,
which Flutter's own `any` default would do. The owning launcher re-applies both
when starting an additional Web Client, and it carries the already-resolved port in
the component control request (`web_port`) rather than re-deriving it, because
`SANAD_DEV_WEB_PORT` is a launcher-startup variable and the requesting terminal's
environment can differ. Native launches never receive either argument.

A Web Client is legitimate in every environment, so the launch never refuses a
Portal that merely happens to be hosted. It prints exactly one warning instead: the
page cannot sign in to or call that Portal because its CORS allowlist excludes
`localhost`, and Web work with sign-in runs against the local Docker stack
(`sanad-dev run client -d chrome --config config/local.json`), whose Portal
registers this Home's origin. That boundary is the owner decision: hosted sign-in
belongs to the deployed Web app, Production keeps an exact `redirect_uri` allowlist,
and no config-level redirect override is offered because any local page could then
start a real hosted sign-in.

A deployment-owned (loopback) Portal is additionally probed, with the browser's own
unauthenticated CORS preflight (`OPTIONS /auth/client/transactions` with the real
`Origin`); a rejection prints the exact registration variables
(`SANAD_PORTAL_WEB_CLIENT_ORIGIN`, `SANAD_PORTAL_CORS_ORIGINS`,
`BACKEND_CORS_ORIGINS`, and the `<origin>/oauth/callback` Web callback) while the
launch continues, and an unreachable Portal says nothing. `status` reports
`web_origin=` from the live Client's own argument vector, which is evidence rather
than a recorded claim.

That profile is not left to the browser: a Chrome Client always receives
`--web-browser-flag=--user-data-dir=<Home>/dev/chrome-web/<slot|primary>`, so
flutter_tools stops creating its throwaway temporary profile. The directory is
Home-scoped runtime state created through the secure runtime-file boundary
(`0700`), it is excluded from Home fixtures like the rest of `dev/`, and an
inherited profile flag is replaced rather than duplicated. Web storage is keyed
by the browser profile and the origin, so port and profile together are what let
a restarted Web Client resume its signed-in session; the source-handoff switch
reapplies both instead of inheriting them.

`sanad-dev ui`
narrows the exact owned set
again to launch profiles targeting `lib/driver_main.dart`; a regular managed
Client can neither replace nor make a worktree's driver selection ambiguous.

The resulting classes are managed, manual, orphaned, cross-owned,
unverifiable, ambiguous, and stopped. Only managed groups accept ordinary
mutation or source handoff. A conflict inside the lease-owned inventory blocks
the complete operation; an unrelated unmanaged process does not. Source-path
equality, `SANAD_DEV_SWITCH_CAPABLE`, a workspace hash, or an explicit port
never grants mutation authority.

Primary IDE clients remain discoverable when they omit gateway, Home, and
preferences defines only under the existing narrow fallback: primary source,
canonical primary endpoint, canonical primary Home, and no explicit conflict.
They are classified as manual, not managed. `sanad-dev takeover` can convert
exactly one fully proven manual Agent/client pair through the daemon's safe
restart boundary. The accepted checkpoint completes as a permanent supervised
shutdown so the previous source supervisor cannot respawn on the claimed port;
incomplete or Agent-tool-origin takeover is refused. A
failed managed launch attempts to restore the previous manual pair.

The same command also reclaims the orphan class without `--force` when the
expired lease is still evidence of ownership: the launcher identity must have a
live SIGKILL-proven launcher in its process tree, or exactly one dead launcher
lease must be proven by its recorded PID and process identity. Only when both
identities are proven may the daemon on the port be treated as the leaked child
of that launcher. A live foreign launcher, an Agent-only lease, or a dead
launcher served by a daemon whose lineage is unproven stays refused with a
named next action; `doctor` names `takeover` only after the same read-only
assessment succeeds, so a listed next action is never a blind permission.

Reclaim prints the collected evidence block (lease identity, listening
daemon, Home holder record, cross-Home port claims, and owned clients) and
requires no interactive prompt, so it stays usable from a script. Its ladder is
strictly ordered: (A1, default) ask the foreign daemon for its own permanent
restart and require a proven exit; (A2, `--force` only) terminate its proven
parent tree after printing the impact; (A3, `--force` only, last resort)
terminate the proven Agent chain outermost first. A2/A3 never run without
`--force`, A3 never runs unless its lineage is proven, and the reclaimed Home
writes a new lease with new launcher identity and nonce rather than adopting the
old one. Reclaim therefore relocates ownership of one Home; it never kills a
process it cannot attribute.

`sanad-dev run [all|agent|client]` is idempotent for components already active
in one healthy managed group. Missing components are started through a
nonce-bound component request consumed by the existing launcher. `run all`
spawns Agent and Client concurrently and verifies each identity independently.
On Windows, environment composition refreshes the Machine+User system PATH
through the shared cached resolver before Agent or Client spawn. This prevents
a stale invoking terminal from hiding newly installed OS tools, normalizes
`Path`/`PATH` casing to one child entry, and falls back to the inherited value
without blocking launch when registry resolution fails. POSIX environments are
unchanged.
`stop [all|agent|client]` uses the same control boundary; the helper CLI never
independently kills discovered children. Client targeting considers only
lease-owned Clients and requires an exact managed device match, optionally
disambiguated by VM-service port. An unmanaged Client with the same device does
not make that managed selection ambiguous.
`doctor` is read-only and prints one concrete next command/action for each
classification. `doctor --fix` removes an invalid/stale record directly only
when its launcher, Agent endpoint, and Clients are all absent. Its only
stale-live recovery is an exact Agent-only record: the launcher is dead, the
record and discovery contain no Clients, and Agent port, workspace, source,
Home, launcher id, and runtime nonce all match. From a human-owned terminal it
requests an authenticated permanent Agent restart, waits for endpoint exit,
rediscovers Agents and Clients, rechecks the launcher, and deletes the record
only after every matching live surface is absent. Agent-tool origin, identity
mismatch, rejection, timeout, or post-drain evidence preserves the lease.
`cleanup-target-orphans` remains the only target Client cleanup operation. It requires a
dead recorded launcher, no target Agent, exact client nonce/profile identity,
and a target Agent port different from the requester/source. IDE-owned,
ambiguous, cross-owned, and source-attached clients are refused.
`cleanup-orphans` is a different scope: it deletes only orphaned dev-area records
and Homes, never a process, and never anything a live runtime still claims.

### Checkout identity and the runtime id

Every worktree has one runtime id. It names the diagnostics record below
`~/.sanad/dev/runtimes/<id>` and nothing else: no port, Home, preferences
namespace, Keychain scope, lease, or endpoint record is derived from it.

- **Non-linked checkout** (the repository's own checkout, or an independent
  clone): `primary-<hash>`, derived from the canonical workspace path alone. A
  branch switch, a detach, or a release checkout cannot rename the namespace
  mid-session, so a record written under one branch is still claimed under the
  next.
- **Linked worktree**: `<branch>-<hash>`, unchanged. Its id is also the name of
  its Home (`~/.sanad/dev/homes/<id>`), and that path is the Keychain account
  scope, the preferences namespace, and the local gateway credential location,
  so a checkout alone must never move it.

`<hash>` is the eight-hex workspace hash derived from the canonical path
(`worktreeHashSuffix`). **The id must end with `-<hash>`**: Agent health,
launcher leases, startup locators, and client launch profiles all read the
workspace hash as the id's final segment, and two worktrees are only ever
distinguished by that segment. A change to the id shape is a change to every
ownership predicate, so it is pinned by a test.

The id is a namespace, never identity. A runtime record that still carries a
branch-derived name belongs to its worktree when its stored `workspace_hash`
matches, or — for a record written before that field existed — when its
directory name ends with the worktree's hash. That alias keeps a pre-change
record attributed instead of appearing as `no matching worktree`, which is how
its pids could otherwise be offered for deletion while the process still ran.
`run` additionally adopts such a directory into `primary-<hash>` on its next
non-dry launch: one same-filesystem rename, skipped when the canonical directory
already exists, and silent on failure because the record is diagnostics. It is
also skipped whenever the legacy record's recorded `agent_pid`/`client_pid`, the
owning Home's endpoint pid, or a launcher lease for the same worktree still names
a running process — a live group is never renamed out from under the launcher
that wrote it, so adoption waits for a launch where the legacy group is provably
stopped. No observation command renames a record. `status` reports a managed
Client of a non-linked checkout as `worktree=primary` rather than the old `main`
fallback, which read like a branch fact.

## Standalone clones

Git identifies both an original checkout and an independent clone as non-linked checkouts, so that fact alone cannot grant primary ownership. A non-linked checkout may use the normal primary Home and canonical endpoint while there is no contradictory active owner. If the canonical endpoint reports another workspace hash, or a foreign-source client already uses the same primary Home, `run` fails closed and asks for an explicit absolute `--home`.

An absolute Home turns the independent clone into an isolated runtime:

- the Home is the supplied absolute directory;
- preferences use a deterministic Home-derived prefix;
- the agent starts from a workspace-hashed candidate in the development range rather than the canonical primary port;
- the VM-service port remains workspace-hashed.

This conflict check is read-only, including in dry-run. A cross-owned client is reported as such, with stop explicitly refused; it is never described as a cleanup candidate.

## Continuous source handoff

`switch --runtime current` requires the complete live launcher lease and embeds
its launcher id and nonce in the versioned handoff transaction. The launcher
retains that identity, Home, Agent port, preferences namespace, devices, and VM
ports while replacing source roots and workspace markers. The target Agent is
spawned with the target workspace hash, worktree name, and branch already in its
environment before health readiness is evaluated. The transaction keeps an exact
snapshot of the previous Agent environment and uses that snapshot for rollback,
so failed target startup cannot leak target markers into the restored source.
The CLI reports that a runtime already uses the target only when the Agent
workspace hash and every
managed Client source path agree with that target; partial agreement is an
inconsistent managed source and fails closed with a diagnostic. A manifest with an
unsupported version or invalid shape remains fail-closed and is not mutated by
the launcher. Polling reports an unchanged invalid on-disk revision only once;
a replaced invalid revision can produce one new diagnostic, and a valid or
absent manifest resets that suppression. Before submitting a new handoff, the
CLI compares any active-status manifest with the validated live launcher id and
runtime nonce. A matching owner remains active and blocks the new request. A
mismatched owner proves the record belongs to a previous launcher, so the CLI
atomically terminalizes it as `failed` without signaling any process and then
continues normal switch preflight. `sanad-dev doctor --fix` applies the same
identity check to repair an orphaned active-status handoff independently of a
new switch request.

For an Agent-origin command, the CLI emits a requester-bound deferred-result
descriptor instead of treating `Switch accepted` as completion. The descriptor
is persisted with the executing tool before the daemon drain. Controlled
restart recognizes only the exact durable requester descriptor. Startup
recovery then reads the port-scoped transaction and persists one terminal
result into the original tool call:

- `complete` means the target group is healthy and the session resumed there;
- `rolled_back` means target startup failed, the previous group is healthy, and
  the same session resumed there;
- `failed` means replacement did not begin or the safe drain was rejected;
- `recovery_failed` means neither target nor previous group was verified.

The switch mutation is never replayed. Checkpoint restoration returns every
requester-bound deferred tool-call id to the runner before trimming history. The
runner preserves that call's complete durable assistant batch, resolves its
launcher manifest through the tool coordinator, and only then continues the
model loop. This prevents a second model-generated `switch` while the target
Agent is healthy but its Clients are still starting. A crash after terminal
persistence reads the already completed tool result. `status` keeps the outcome
as `Last source switch` diagnostics, but the requester does not need a second
command.

Before replacement starts, the launcher waits for every previous managed Client
process and retained VM-service endpoint to disappear. Target or rollback
readiness then requires exactly one discovered Client per reserved VM port whose
workspace source marker, launcher id, and runtime nonce match the expected
group. A stale previous-source Client can neither satisfy readiness nor
supply a PID to the rewritten launcher lease; terminal `complete` or
`rolled_back` is persisted only after this exact identity set is available.

## Resumable development shutdown

The local daemon distinguishes a resumable development shutdown from terminal
cancellation. `POST /shutdown?mode=pause` enters the same global admission
drain used by controlled restart and waits for every active session to reach a
recognized durable checkpoint. A timeout or unsafe blocker rejects the request,
cancels the drain, and leaves the daemon running. After an accepted response is
flushed, the daemon exits its source supervisor permanently without invoking
session-wide Stop, so startup recovery can reclaim checkpoint-safe work and the
existing FIFO queue.

`POST /shutdown?mode=cancel` is the destructive counterpart: it requests
session-wide bounded cancellation before permanent exit. The two modes must not
be inferred from process signals. Component-aware `sanad-dev stop` commands
select the mode explicitly; force is meaningful only for a target that owns the
Agent and never changes Client-only shutdown semantics.

## Fast in-place restart

`restart agent` is the fast path for loading new source into a runtime that is
already running, the development equivalent of a Client hot reload, and it must
stay that way: readiness latency is part of the contract, so a slower ordinary
restart is a defect in this mechanism rather than a reason to relaunch
components. The owning law is `scripts/sanad_dev/AGENTS.md` §10.

The distance between an accepted request and a healthy daemon is one child
process lifetime. The supervisor that owns the runtime is the parent of the
daemon child, so an accepted restart exits only that child and the same
supervisor starts the next one from the source on disk. The launcher lease,
Sanad Home, Agent port, and every attached Client survive unchanged: the
ordinary path performs no supervisor handoff, no fresh launcher, and no Client
restart. Restarting from inside one of the daemon's own sessions is the same
transport with the requester's session and tool-call identity attached, so the
conversations that were running continue after the daemon returns. When the
target active Home is the requester's own Home, that origin cannot be proven
by a blocking probe: the daemon exits only after the requesting tool result is
durable, and the result cannot be persisted until the CLI returns, so a
same-Home requester-bound restart reports the accepted handoff with the
pre-restart owner pid and plainly says it did not wait for the port (calls may
be refused until the supervisor starts the replacement). The supervisor
journal at `<home>/logs/agent-supervisor.log` and `sanad-dev status` own the
replacement proof for that call. A tool-origin restart that targets another
Home, such as an isolated test runtime, has no such dependency and waits for
the replacement port like an external request. Only the source-switch flow
emits a requester-bound deferred result; a plain restart has none.

The CLI's restart transport is `POST /restart`. `force`, `permanent`, and
`timeout_seconds` are validated before anything moves (`invalid_force`,
`invalid_permanent`, `invalid_timeout`), `timeout_seconds` is bounded to
1–3600, and an omitted timeout falls back to
`SessionRunOrchestrator.controlledRestartCheckpointTimeout` — two minutes, which
is also the default for `sanad-dev restart agent` and the supervisor's `r`.
The CLI waits for the ordinary restart response even past the freeze, so a
provider can finish; for explicit force, the response bound is `timeout + 5` s.
After acceptance it waits for authenticated `/health` on the same port and
workspace for at most `timeout`. The one exception is a requester-bound request
whose active Home matches the requester's `SANAD_HOME`, discussed above; a
tool-origin request targeting another Home waits on that target's probe.

An accepted request crosses the same all-session admission drain as a resumable
shutdown: `beginControlledRestartDrain()` followed by
`waitForControlledRestartCheckpoint(...)`. The drain freezes every new tool
start in every session together with new provider requests and new work: work
already started continues, but neither the next tool of a model reply already
received nor a second tool of a running batch starts while the freeze holds it.
A session that was already at a safe checkpoint restarts at once; the outcomes
are explicit:

- `safe` — every session reached a durable checkpoint before the freeze
  expired;
- `tools_interrupted` — the freeze expired with commands still running. The
  daemon stops them, records each result as interrupted by the restart with an
  unknown outcome, and restarts; a tool the freeze held and never started is
  reported to the model plainly as not run — never as an interrupted command,
  and never re-run. A session still not at a safe checkpoint after the stop
  (an unrecognized checkpoint, not a tool) stays reported as `timeout`;
- `timeout` — blockers that no deadline can stop remained at the bound and the
  caller did not select force. The drain is cancelled, the daemon keeps
  running, and the CLI exits nonzero with the daemon's message and its blocker
  list. A resumable pause, a permanent handoff, and the source-switch handoff
  keep this rejection at their deadline and stop no command;
- `provider_requests_interrupted` — an explicit force cut a restart whose only
  remaining blockers were provider requests;
- `already_in_progress`, `cancelled`, and `internal_error` — nothing exits.

A blocker is a session whose active work item is running or resuming without a
recognized checkpoint, with a tool still executing, or — only until the freeze
expires — with a provider request in flight. A provider request is never cut by
an ordinary restart: it is awaited beyond the two minutes, also when tools and
provider requests are both open, and only an explicit force cancels it. A
durable answer or approval wait is not a blocker and is excluded per call,
also when it shares a parallel batch with a running command: the restart
neither waits for it nor cancels it, and the question stays open and answerable
once after the restart. A held tool that never started is not a blocker, and
the requesting tool call is never a blocker of its own restart, which is what
lets the Agent restart itself mid-session. A command approved from a restored
permission card registers a foreground task through the active run's scope.
The restored foreground call does not move to the background; ordinary Stop
and the freeze deadline both reach its execution owner. Only an explicit force
requests the forced outcome;
the supervisor's own manual restart (`r` in the Agent terminal) leaves the child
running when the request is rejected or unavailable. A rejected restart must
never leave the runtime down, and an accepted one must never degrade into an
unconditional kill.

Replacing the supervisor is a separate, authorized operation: source handoff and
`takeover` request a permanent supervised shutdown (exit code 123) so the old
supervisor cannot respawn and race the new owner. Reliability work on restart
preserves the supervised respawn instead of adopting that permanent handoff as
its implementation.

## Bootstrap and source profile

Bootstrap is owned by the platform wrappers because Dart cannot run before FVM
and the pinned Flutter SDK exist. POSIX and PowerShell expose the same layered
command contract. No arguments render static help without mutation. `install`
owns verified FVM, pinned Flutter, and the checkout-owned user shim, then stops.
`setup` ensures tooling, resolves the Release Contract, standalone CLI, Agent,
and Client packages, then compiles the package-owned runtime CLI through FVM
into a checkout-local native artifact, and finally prepares the checkout's native
dictation runtime through the Agent's acquisition tool before stopping. `setup`,
`run`, and
`switch` preserve a functional user shim owned by another checkout; changing
shim ownership remains an explicit `install --force` action. `run` ensures only
missing or stale install/setup/runtime-artifact stages before entering that CLI.
`switch` performs the same idempotent target preparation before submitting its
handoff transaction. Preparation failure occurs before runtime mutation, so the
source group remains unchanged. Other runtime commands never bootstrap implicitly and
fail with the exact setup recovery command when the prepared CLI is missing or
stale.

Dictation preparation is the one stage that is deliberately not fatal: `setup`
awaits it and reports the tool's own machine keys, while `run` starts it
detached so the attempt owns its log and outlives the launcher; `switch`
prepares nothing. A failure only leaves dictation unavailable. Every attempt
appends to `agent/native/.stt-prepare.log`, bounded to 1 MiB per attempt, and a
fresh `agent/native/.stt-preparing` claim whose pid is still running means an
attempt is in progress, so neither `setup`, `run`, nor the daemon's retry starts
a second one. The claim is one atomic exclusive create, so a loser reports
`busy` and no two attempts ever stage the same runtime directory; a claim whose
owner is provably gone is taken over instead of blocking retries for the whole
window. The stage reports the failed stage, its typed cause, that log, and the
`sanad-dev setup` retry rather than a raw developer command. See
[Native Dictation Runtime Platforms](native_stt_runtime_platforms.md#source-checkout-preparation-sanad-dev).

Missing FVM is installed from pinned official release archives after
per-platform SHA-256 verification; detecting ready FVM, Flutter, shim, or package
state is intentionally silent. Work-performing stages stream the child process's
stdout/stderr without buffering, then report elapsed duration and success or
failure. The idempotent dependency stamp binds `.fvmrc` plus all package
lockfiles and package configs. A separate runtime fingerprint binds the
standalone CLI's `lib/`, `pubspec.yaml`, and lockfile to a fingerprint-named
native artifact. That fingerprint covers the same transitive input closure the
compiled-CLI component cache uses: the package `lib/`/`bin`/`hook` trees, both
pubspecs, and every package reached through the `path:` dependency closure
(`shared/**`, the Release Contract). Covering only `scripts/sanad_dev` would keep
the recorded stamp matching after a `shared/` edit, and `run`, `reset`, `switch`,
and `apply` would then execute the pre-edit binary with no message. A changed
source builds beside any still-running artifact.
Windows cleanup removes only stale artifacts that are no longer locked; POSIX
retains prior cache artifacts because an active launcher may need its executable
path for a later child spawn. Setup reuses an existing artifact whose filename
matches the current fingerprint, including after a stamp rollback, so Windows
never tries to overwrite that still-running executable. This lets warm runtime
commands bypass repeated FVM SDK resolution while source changes remain
fail-closed. Failure is terminal for every dependent stage and
runtime launch. Explicit install/setup refuse silent shim replacement; run
accepts an existing functional dispatcher so linked worktrees do not contend
for the user command.

The wrapper resolves the invoking Git worktree before entering the prepared
runtime CLI. If a user-scoped shim or wrapper from another checkout receives the
command, it redispatches once to the invoking worktree's wrapper. This keeps both
bootstrap and runtime CLI source on one checkout instead of combining a foreign
wrapper with the caller's artifact.

The Runtime CLI source is `scripts/sanad_dev/lib/sanad_dev_cli.dart`;
`scripts/sanad_dev.dart` remains a compatibility forwarder only. Its client profile default is
`client/config/prod.json`, with local and Cloud enabled for every checkout type.
The development profile and endpoint overrides are explicit internal integration
choices; `--no-cloud` is the explicit hosted-disable boundary. Automated tests
inject fakes and never connect to Production.

## Runtime tooling commands

`reset`, `apply`, `refresh`, `cli`, `status`, and `doctor` are the worktree-local
tooling surface for live rounds. Every one of them is scoped to the invoking
worktree's own runtime and Test Home; none of them can reach another worktree's
runtime or the primary user Home. `status` and `doctor` are strictly read-only,
and `reset` is the only command that destroys runtime state.

### Compiled CLI cache (`sanad-dev cli`)

`fvm dart run bin/sanad_agent.dart` costs 6.5 s per call on the reference host
(SDK resolution plus kernel compile). `sanad-dev` therefore keeps one native
artifact per component and per runtime commit:

| Component | Entry point | Build command | Cached executable |
| --- | --- | --- | --- |
| Agent | `agent/bin/sanad_agent.dart` | `fvm dart compile exe bin/sanad_agent.dart -o …` | `.sanad-dev/bin/<sha>/agent[.exe]` |
| Client | `client/bin/sanad_client.dart` | `fvm dart build cli -t bin/sanad_client.dart -o …` | `.sanad-dev/bin/<sha>/client-bundle/bin/sanad_client[.exe]` |

The Client CLI cannot use `dart compile exe`: the Client package carries native
build hooks (`cnativeapi`, `objective_c`), so `dart build cli` is used and its
bundle keeps the dynamic libraries beside the executable. The Agent compile
receives `-DSANAD_AGENT_VERSION=<agent/pubspec.yaml version>` so a compiled
binary reports the same version as the `fvm dart run` path.

`<sha>` is the first 12 characters of the runtime source `HEAD` (`nogit` outside
a Git checkout). Beside each artifact, `<component>.stamp` holds a SHA-256 over
that component's `pubspec.yaml`, `pubspec.lock`, every file under `lib/`, `bin/`,
and `hook/`, every transitive `path:` dependency package root (breadth-first over
each path dependency's own pubspec), and the Flutter pin: `.fvmrc` when present,
otherwise the installed `fvm dart --version`. The artifact is reused only when
the stamp matches, so a dirty tree, a changed shared package, a changed native
build hook, or a new Flutter pin rebuilds in place; nothing is ever reused
across commits.

Two callers can race, and an interrupted build must not leave a usable artifact:

- `<component>.build.lock` is held exclusively for a whole build. The lock
  combines an OS file lock with an in-process mutex, because a POSIX record lock
  cannot serialize two callers inside one process. A contending caller waits up
  to 15 minutes, then re-checks the stamp instead of rebuilding.
- Builds are staged (`agent.building`, `.client-bundle-building`) inside the
  commit directory and published with a single rename, so a failed or
  interrupted build leaves neither artifact nor stamp.
- Every publish prunes older commit directories beyond the three most recent and
  never removes the directory it just published.
- `cli path` and `cli <component>` take the shared half of the lock only while
  the artifact is started, so a reader never observes a half-published bundle and
  a long child run never blocks a rebuild. A rebuild publishes into a new
  `<sha>/` directory and never rewrites the inode a running child already exec'd,
  so holding the shared lock for the child's whole lifetime bought nothing and
  blocked every rebuild for up to 15 minutes.

| Command | Effect |
| --- | --- |
| `sanad-dev cli path agent\|client` | Ensures the artifact and prints its path with the cache key and `built in <duration>` or `reused`. |
| `sanad-dev cli agent\|client -- <args>` | Ensures the artifact and runs it with inherited stdio, then prints `call <duration>` on stderr and returns the child exit status. |

Measured on the reference macOS host (Dart 3.13, warm pub cache): Agent build
14.4 s cold, `cli path agent` 0.27 s warm, `sanad-dev cli agent -- --version`
355 ms; Client bundle 47 s with a cold hook build and 2.1 s warm,
`sanad-dev cli client -- --version` 239 ms. `.sanad-dev/` is gitignored.

### `sanad-dev reset` and Home fixtures

`sanad-dev reset [--fixture <name>] [--save-fixture <name>] [--include-mcp-config] [--keep-data]`
is the single command that replaces the hand-written stop/restore/run sequences:

1. Refuse a Home this worktree does not own (see below) before any mutation.
2. Stop this worktree's Agent and Client through the normal managed component
   boundary, then prove the Agent port, the reserved VM-service port, and every
   managed Client endpoint are free (TCP connect plus client discovery).
3. `--save-fixture <name>` snapshots the Home's databases and configuration into
   `<worktree>/.sanad-dev/fixtures/<name>/` through a staging directory.
4. Restore `--fixture <name>` when requested; otherwise keep the data.
5. Launch the matched runtime with `run --driver` in the background, wait for the
   managed state, and print exactly one summary line:
   `reset: worktree=… agent=… vm=… sha=… state=… home=… fixture=…`.

`reset` always launches a driver-enabled runtime, because that is its purpose.
It restarts `all --driver` — one Agent plus one driver-enabled Client — in every
path, including `--keep-data`: there is no reset mode that restarts a single
component. A reset therefore ends either with a managed driver pair or with a
nonzero exit; a Home that cannot start is a failed reset, never a partial
success. `--fixture` and `--keep-data` are mutually exclusive; `--keep-data` is
otherwise the explicit default, since a `reset` without a fixture restarts the
pair and leaves the Home data alone. `--dry-run` prints the plan and touches
nothing.

`--client-instance <slot>` selects which same-device Client instance the restart
brings back, and it is threaded through both halves of the launch: the flag is
repeated on the child `run` command line that actually starts the Client, and the
same slot is handed to the readiness probe. Dropping it restarted the default
instance and verified the wrong component set while the operator watched slot `b`.

The per-Home staging directory exists only while a restore runs, or after a
restore crashed. A restore that succeeds deletes its staging directory and its
backup, so a finished `reset` leaves nothing named
`.sanad-dev-reset-staging-*` beside the Home — finding one means a restore did
not complete, and its contents are the rollback material, not the restored
state. Staging is never inside the Home and never a place to read the state a
successful reset produced. A Home that cannot start also fails fast: readiness
stops within seconds once the Agent child keeps dying, and the reported line
carries the child's own error instead of the CLI waiting out the three-minute
startup window.

Home scope is deliberately narrower than every other command. Only a Home equal
to, or below, `<user home>/.sanad/dev/homes/<worktree id>` is accepted. The
primary user Home `~/.sanad` is always refused, and shared homes such as
`~/.sanad-test*` or another worktree's Test Home are refused as foreign.

A fixture captures an explicit allowlist and nothing else:

| Included | Excluded (never copied, never replaced) |
| --- | --- |
| `state.db`, `state.db-wal`, `state.db-shm` | `.env`, `.env.*` (provider keys) |
| `config.yaml` | `.local_token`, `.local_token.lock` (local gateway credential) |
| `models_dev_cache.json` | `provider_secrets.json`, `provider_auth.json`, `mcp_secrets.json`, `auth.json` |
| `mcp_config.json`, only with `--include-mcp-config` | `agent_credentials.json`, `agent_credential_backend.json` |
| `skills/` (recursive) | OS keychain/SecretVault material |
| `memories/` (recursive) | any file whose name contains `token`, `secret`, `credential`, `vault`, `keyring`, `password`, `apikey` |
| `workspaces/` (recursive) | any file whose name begins with `id_` or ends with `.key`, `.pem`, `.p12`, `.p8`, `.netrc` |
| | any path under a `logs/` or `request_dumps/` directory |
| | `dev/` (leases, journals, control and switch records), `media/`, `attachments/`, `sessions/`, `bin/` |

`mcp_config.json` is opt-in because it can carry provider or tool arguments; the
CLI prints a warning that the saved fixture inherits whatever that file contains.
Capture is by allowlist and every path is filtered again by the exclusion list,
so a secret placed inside `memories/` or `skills/` is still skipped. Symbolic
links are never followed. The fixture manifest (`fixture.json`, schema version 2)
records the creation time, source Home, whether MCP configuration was included,
and the size plus SHA-256 of every file.

Every file and directory the capture or the restore creates is created
owner-only (`0700` directories, `0600` files), including every nested level such
as `memories/`, `skills/<name>/`, or `workspaces/<id>/`, both in the fixture and
when restoring, so a fixture never widens the permissions of the Home.

Restore validates before it writes anything. A manifest entry is rejected unless
its recorded path is relative, contains no `.` or `..` segment, is not Windows
drive-qualified or absolute, still passes the exclusion list, and resolves inside
the Home with no symbolic link in any intermediate segment. The Home target is
validated before the fixture bytes are read, so a Home reached through a symlinked
parent refuses with a symbolic-link error instead of a checksum error.

Restore then stages every captured file into a per-Home sibling directory,
`<home parent>/.sanad-dev-reset-staging-<home label>-<home digest>/` (never inside
the Home, so it can be found again). The staging directory is keyed by the Home's
canonical path because every worktree Test Home shares the `homes/` parent: a
fixed name let crash recovery in one worktree move another Home's backed-up
`state.db` into its own Home and let two parallel resets delete each other's
in-flight backups. Recovery reads and deletes only its own staging directory, and
a `staging-home` marker inside it refuses recovery when the recorded Home differs
from the Home being restored.

The swap removes captured files the fixture does not contain and moves each
top-level group — the `state.db` family travels as one group, matched
case-insensitively so a case-insensitive disk keeps the database and its
WAL/SHM sidecars together — into place with same-filesystem renames. A group that
fails mid-swap is restored from the retained original, and a crashed run is
rolled back on the next attempt from the same staging directory.

The whole Home-touching half of a restore — recovery, the staged writes, the swap,
and any rollback — runs under one exclusive per-Home lock,
`<staging path>.lock`, taken through the shared file-lock helper and held to the
end. Two `reset --fixture` invocations for the same Home therefore take turns
instead of interleaving: without the lock the second one's recovery adopts the
first one's in-flight staging directory, renames its freshly placed files back
over the originals, and deletes the only rollback copy. Because the lock is what
serializes them, any staging directory recovery can see was left by a process that
already finished or died, never by a live one. The lock file sits beside the
staging directory, never inside the Home, and is never read as Home content.

When the rollback itself fails, the staging directory is kept rather than deleted,
and the message names its path together with what to move back by hand, so a
failure never silently discards the only copy of a Home file. The success message
`The Home was rolled back to its previous state.` is therefore always true, and a
failed rollback never prints it. No destination file is ever half-written, and no
excluded path is read, replaced, or deleted — the gateway credential, `.env`,
journals, logs, media, and runtime leases survive a restore untouched. A missing,
partial, or corrupt fixture fails closed before the runtime is started.

### `sanad-dev apply`

`apply` compares the working tree and every commit since the runtime's recorded
start commit with the decision table and executes the lightest correct action. It
prints the action, one reason per matched row, and up to three example paths.
`--dry-run` prints the decision only.

| Changed path | Action |
| --- | --- |
| docs, tests (`*/test/**`), `.github/**`, `**.md` except `client/assets/**` | none |
| `scripts/sanad_dev/**`, `scripts/sanad-dev*` | `stop` + `run` |
| `agent/**` | `restart agent` |
| `client/lib/main.dart`, `client/lib/driver_main.dart`, files containing `bootstrap`/`startup`, and files under a `di/` or `startup/` directory | `restart client` |
| `client/lib/l10n/**`, `client/l10n.yaml`, any `client/**.arb` | `stop` + `run` (localizations must be regenerated) |
| `client/pubspec.yaml`, `client/pubspec.lock`, `client/assets/**` (any extension), `client/{macos,windows,linux,web,ios,android}/**` | `stop` + `run` |
| other `client/lib/**.dart` | `reload client` |
| `shared/**`, `release/contract/**` | `restart agent` + `restart client` |
| anything else | `restart agent` + `restart client` |

`stop + run` subsumes every other action and `restart client` subsumes
`reload client`. Pubspec, asset, plugin, and native changes are compiled into the
desktop bundle, so a hot restart cannot apply them and they select `stop + run`.
An `.arb` or `l10n.yaml` change is build input for the generated
`app_localizations*.dart`, so a hot reload keeps showing the old strings and a hot
restart cannot regenerate them: it selects `stop + run`, and the printed reason
says the strings must be regenerated.
The documentation row deliberately runs before the asset row and matches
`client/assets/**` as an exception, so a `.md` or `.yaml` asset never falls into
`none`. A requested driver-mode change (the running pair has no
`lib/driver_main.dart` Client) also selects `stop + run`. The start commit is the
`source_commit` recorded in the launcher lease at launch; a lease that predates
that field yields a note and inspects the working tree only. A proved-healthy
Agent restart never moves `source_commit`: it writes the restart sidecar below,
which only `status` and `inventory` report, because the running Client may not
have loaded that range yet and no fingerprint covers a committed change it never
applied.

After a successful `apply`, the command records a per-path content snapshot in
`<runtime directory>/apply-baseline.json`: the repository-relative path of every
changed file mapped to a SHA-256 of the bytes that were applied (or the marker
`missing` for a deletion). The next run inspects the union of the working tree,
the commit range since the start commit, and every recorded path, and drops a
candidate only when its current content still hashes to the recorded value. The
union is what makes the baseline authoritative: `git checkout -- <path>` returns
a tracked edit to the start commit's content, an applied untracked file can be
deleted without leaving any Git trace, and in both cases Git reports nothing
while the running Agent still holds the applied code. Comparing against the
recorded fingerprint reports the revert and the deletion, so an already-applied
working-tree edit is not reported twice while a revert, a deletion, or a second
edit of the same file is. The earlier whole-worktree signature could not do this:
`git diff --name-only <start commit>` reports a tracked working-tree edit on
every call regardless of the signature, so a tracked file repeated forever while
only an untracked file appeared idempotent.

The snapshot advances only for the paths whose actions actually ran. An action
skipped because its target — typically the Client — is not running stays
unrecorded, keeps the older commit baseline, and is reported again by the next
`apply`, which prints `Skipped …, start one, then rerun apply`.

A rename counts on **both** sides, and both Git queries run with `--no-renames`, so
a rename is inspected as a delete plus an add. A rename where only the destination
were reported would be silently skipped in the one direction that matters: moving
`agent/lib/x.dart` to `docs/x.md` yields only the destination, which is a
non-runtime path, so `apply` printed `No runtime action is required.` while the
running Agent still held the pre-rename build.

### `status` is read-only

`status` performs discovery, reads the lease, and prints the projection. It never
starts, stops, restarts, repairs, or prepares anything. Before this contract, a
stale prepared runtime CLI triggered a hidden `auto-setup` during `status`; the
wrappers now fail with `Project runtime is stale for <project directory>. Run:
sanad-dev setup` and leave the environment untouched; the message names the
project folder the wrapper resolved so a command run from the wrong checkout or
worktree is visible in the error itself. Only `setup`, `run`, and `switch` prepare the runtime.

`status`, `stop`, and `logs` are read-only observation commands, so they are the
exception: when the prepared runtime CLI is stale they still run the last prepared
artifact, print `running the last prepared CLI` on stderr, and never rewrite the
stamp. Repairing failures stay fail-closed — a mutating command never uses a stale
artifact, and with no prepared artifact at all every command asks for `setup`.

`status` also prints the runtime source commit (`Runtime source commit:`) and the
product version (`Runtime version:`) from the Client pubspec. When the launcher
lease records a commit that value wins; a lease that predates the field, or no
lease at all, falls back to the worktree `HEAD`, so the line always names a commit
instead of a placeholder. A proved-healthy Agent restart wins over the lease:
the restart command reads the worktree `HEAD` just before it sends the restart
request and, once the replacement is proved healthy, writes
`dev/runtime-restart-source-<agent port>.json` beside the lease with the launcher
id, runtime nonce, and commit. Only the restart command writes that sidecar, so
the lease is never rewritten and no launcher write can be lost. `status` and
`inventory` report its commit only while both identities still match the live
lease; a leftover file from another launcher is ignored, and the file is deleted
wherever the lease is deleted. The read-before-request leaves a small window: a
checkout between that read and the supervisor spawning the child can make the
recorded commit differ from the child's actual source. That window is accepted
rather than closed with another lock.

#### Busy Agent `/health` timeouts

`discoverAgentInstances` probes loopback `/health` with a 150 ms default timeout
(covering connect, response headers, and body read) and records only timed-out
ports in `timedOutPorts`; connection refused, HTTP errors, and foreign `200`
responses are not treated as timeouts.

- `status` keeps the single fast probe and never waits. When no matching Agent
  answered on a timed-out port, it prints `alive, did not answer in time` only
  when the Home owner record (`.runtime-owner.json`) matches the launcher lease
  (`launcher_id`, `runtime_nonce`, `agent_port`, `sanad_home`), the recorded PID
  is alive, and its command is an Agent daemon (`isAgentRuntimeCommand`). Cross-owned
  clients remain reported as `ownership conflict (stop refused)`. A gone,
  reused, or foreign process continues to report `stopped`.
- `stop` and `selectAgentInstance` (with `allowStartupGrace`, used by `restart`)
  retry only timed-out ports within one shared 5 s bounded wait (per-attempt
  timeout capped at 2 s) before running the unchanged ownership checks. A
  closed or foreign port never weakens ownership validation or delays refusal.

### `sanad-dev inventory` is one read-only view

`status` answers "what is this worktree running". `inventory` answers the wider
question the coordinator and testers used to rebuild by hand every round —
`git worktree list`, one `lsof` per port, `sanad-dev status` per worktree, and a
hand-kept list of runtimes that goes stale — in one command:

```bash
sanad-dev inventory            # compact table, one line per item
sanad-dev inventory --all      # expands every row with its detail
sanad-dev inventory --json     # stable machine-readable document (schema 2)
sanad-dev inventory --pr       # also ask gh for each worktree pull request
sanad-dev inventory --no-size --no-pr --no-remote  # cheap read-only summary for a watcher
```

`inventory` is strictly read-only: it never starts, stops, restarts, repairs,
deletes, or rewrites runtime state, and it prints the cleanup command for every
orphan instead of running it. Pruning stays a separate, human-owned decision:
`cleanup-orphans` below is dry-run by default and deletes only with `--confirm`.
The optional pull-request column is the single exception to "writes nothing", and
only when `--pr` is passed explicitly (see below).

**Sources.** `git worktree list --porcelain` (identity, branch, HEAD, lock,
prunable), one `git --no-optional-locks status --porcelain` and one
`git rev-list --left-right --count origin/main...HEAD` per worktree, one
`git log -1 --format=%ct` for the commit age, one
`git rev-parse --abbrev-ref --symbolic-full-name @{upstream}` plus
`git rev-list --left-right --count @{upstream}...HEAD` for the upstream state, one
bounded size walk, the deterministic Home derivation, every launcher lease under
each known Home (`readRuntimeLauncherRecord`, a plain read with no permission
repair), every `~/.sanad/dev/runtimes/<worktree id>/startup-attempt.json` locator,
every `~/.sanad-test*` Home, and each Home's `.local_gateway_endpoint.json`.

**Sections.** Empty sections are hidden.

| Section | One line per item |
| --- | --- |
| Worktrees | worktree id, branch, short HEAD, `dirty=`, `ahead=`/`behind=` of `origin/main`, commit `age=`, `disk=`, `upstream=`, `pr=` (only when the lookup ran), `remove=safe|keep`, Home, runtime class |
| Runtimes | live and leased runtime groups: class, Agent port, Agent PID with liveness, VM-service port, source commit, attached Client count and devices, lease owner and status, Home, `primary` marker |
| Clients | every discovered Client attributed to the worktree id it is registered under: device, VM-service port, PID, gateway port, lease ownership, `lease-pid-drift` |
| Test Homes | worktrees whose Home is an absolute `~/.sanad-test*` path, with the recorded port and running/stopped state |
| Orphans | each record that belongs to nothing, with its kind, reason, and the exact cleanup command |

`--all` adds the full HEAD, the absolute path, the lock/prunable reason, the
derived and recorded Home, the lease identity and liveness, the full source
commit, Client source and Home, each orphan's absolute target, detail, and
cleanup command, and the worktree health detail: `last commit:`,
`disk:` with its measurement state, `upstream:` with ahead/behind, the reported
pull request, and `removal:` with its reason.

**Worktree health.** Every worktree row carries four pieces of evidence beside
the Git identity, and every one of them degrades to a marker instead of failing
the report:

- **Disk size.** One bounded walk that never follows a symbolic link and never
  leaves the worktree. A row stops at `inventoryDiskScanRowBudget`, the whole pass
  stops at `inventoryDiskScanBudget`, and a walk that hits either deadline or
  `inventoryDiskScanEntryLimit` reports `disk_scan: skipped` with no byte count.
  The primary checkout is measured last so the shared budget first serves the
  linked worktrees whose removal decision depends on it. A missing directory
  reports `missing`.
- **Last-commit age.** `last_commit_at` is the committer timestamp of `HEAD` and
  `last_commit_age_seconds` is its age at projection time.
- **Upstream state.** `none` when the branch configures no upstream, `tracking`
  when the upstream ref resolves (with `upstream_ahead`/`upstream_behind`), and
  `gone` when the branch still configures an upstream whose ref no longer exists.
- **Pull request (opt-in).** `--pr` asks `gh pr list --head <branch> --state all`
  once per branch under one shared budget
  (`inventoryPullRequestBudget`, `inventoryPullRequestCommandTimeout` per child,
  at most `inventoryPullRequestConcurrency` children). A fresh answer is cached
  in the caller worktree's gitignored `.sanad-dev/inventory/pr-cache.json` for
  `inventoryPullRequestCacheTtl` and reused only while the branch head still
  matches; "no pull request" is cached too. A missing `gh`, an unauthenticated
  `gh`, no network, or a child that overruns each produce
  `pull_request_lookup: unavailable|timeout` and a bounded reason at the top
  level, so the projection keeps working offline. Without `--pr` the lookup is
  `not_requested` and no file is written.

**Removal verdict.** `removal` is advisory: it never removes a worktree. `safe`
means clean, merged or pushed, no live runtime, and no Test Home; every other
case is `keep` with the first blocking reason in operator order:

| Verdict | Reason | Meaning |
| --- | --- | --- |
| `keep` | `primary checkout` | the primary checkout is never a removal candidate |
| `keep` | `worktree directory is missing` | nothing left to measure; `git worktree prune` territory |
| `keep` | `worktree is locked` | Git refuses to remove a locked worktree |
| `keep` | `detached HEAD` | a detached worktree has no branch to verify |
| `keep` | `live runtime` | an Agent or Client is still running for that worktree |
| `keep` | `Test Home` | the worktree uses an absolute `~/.sanad-test*` Home |
| `keep` | `uncommitted changes (N)` | uncommitted work would be lost |
| `keep` | `N commits not pushed to <upstream>` | local commits are not on the upstream |
| `keep` | `upstream <name> is gone` / `… and N commits are not in origin/main` | the tracked remote branch disappeared |
| `keep` | `N commits not pushed` | no upstream and commits are not in `origin/main` |
| `keep` | `tracking state is unknown` | neither `origin/main` nor an upstream could be read |
| `safe` | `clean and merged via PR #N` | a merged pull request proves the work landed |
| `safe` | `clean and merged into origin/main` | no commit is missing from `origin/main` |
| `safe` | `clean and pushed to <upstream>` | the branch is in sync with its pushed upstream |

**Runtime classes.** `managed` requires a live launcher lease whose status is
`running`, `agent-only`, `client-only`, or `switching`; `manual` means live
evidence without that lease; `stopped` means no live Agent and no live Client.
The Agent PID comes from the Home's `.local_gateway_endpoint.json` because
`/health` does not report a process id; when that record is absent the PID stays
unknown rather than guessed. Agent and Client liveness always comes from the
live `/health` probe and the OS process table, never from a cached record:
`runtime.json` contributes configuration (Home, recorded ports) only.

**Primary runtime.** The canonical `~/.sanad` runtime on port `58085` is marked
`primary` and reported with the same read-only rows as any other runtime.

**Client attribution.** A Client is attributed to the worktree id it is
registered under, in this order: the live launcher lease that records its PID,
the lease whose launcher id and runtime nonce match its own launch profile, the
live Agent's workspace hash mapped back to a runtime record or a worktree id, and
finally its source path. A Client whose live PID differs from the PID the lease
recorded still resolves to its worktree and reports `lease_pid_drift`, because a
stale PID in the lease must never hide a running Client from the operator.

**Orphans.** Three kinds, each with a reason and the exact removal command:

| Kind | Reason | Cleanup command printed |
| --- | --- | --- |
| `dev_home` | `no matching worktree` | `rm -rf '<home>'` |
| `runtime_record` | `no matching worktree` | `rm -rf '<runtime record dir>'` |
| `runtime_record` | `dead launcher pid <pid>` | `rm -rf '<runtime record dir>'` (a live worktree's record names `sanad-dev doctor --fix` first) |
| `endpoint_record` | `dead endpoint pid <pid>` | `rm -f '<home>/.local_gateway_endpoint.json'` |

A record that still names a live process is never listed: a `runtime_record` with a running
`agent_pid`/`client_pid`, or an `endpoint_record` with a running `pid`, is live evidence
rather than an orphan, and `cleanup-orphans --confirm` refuses it with
`recorded process pid <pid> is still running` if it reaches the plan anyway.

A Home whose leases are still live is never reported as an orphan, and a runtime
record for another branch of an existing worktree (same path hash) is a stale
record rather than a second runtime. The same hash rule covers an id change: a
record whose stored workspace hash, or whose directory-name suffix, matches a
current worktree belongs to that worktree and is never reported as
`no matching worktree`. Windows prints `Remove-Item` instead of
`rm`. A Test Home slot is reported only for a worktree that still exists, or for
a runtime that is still running; a deleted worktree's Test Home record appears
once as an orphan.

**`--json` schema.** `schema` is `2`; every schema-1 key is unchanged. Top level:
`schema`, `generated_at`, `user_home`, `primary_home`, `repository_root`,
`caller_worktree_id`, `agent_probe_timed_out`, `client_probe_timed_out`,
`pull_request_lookup`, `pull_request_unavailable_reason`, `summary`
(`worktrees`, `runtimes`, `live_runtimes`, `clients`, `test_homes`, `orphans`,
`removal_safe`, `removal_keep`), `worktrees`, `runtimes`, `clients`,
`test_homes`, `orphans`.

| Array | Keys |
| --- | --- |
| `worktrees` | `path`, `branch`, `detached`, `head`, `short_head`, `locked`, `lock_reason`, `prunable`, `prunable_reason`, `missing`, `is_linked`, `primary_checkout`, `dirty_count`, `ahead`, `behind`, `worktree_id`, `home`, `recorded_home`, `disk_bytes`, `disk_scan`, `last_commit_at`, `last_commit_age_seconds`, `upstream`, `upstream_state`, `upstream_ahead`, `upstream_behind`, `pull_request`, `pull_request_source`, `pull_request_lookup`, `removal`, `removal_reason` |
| `runtimes` | `worktree_id`, `worktree_path`, `home`, `primary`, `class`, `agent_port`, `agent_pid`, `agent_alive`, `vm_service_port`, `source_commit`, `lease_owner`, `lease_status`, `lease_pid`, `lease_alive`, `detail`, `clients` |
| `clients` | `worktree_id`, `source`, `device`, `vm_service_port`, `pid`, `gateway_port`, `home`, `managed`, `lease_pid_mismatch` |
| `test_homes` | `worktree_id`, `home`, `agent_port`, `state` |
| `orphans` | `kind`, `target`, `reason`, `cleanup_command`, `detail` |

A `pull_request` object carries `number`, `state` (`OPEN`, `CLOSED`, `MERGED`),
`url`, `source` (`gh` or `cache`), and `checked_at`. `disk_scan` is `measured`,
`skipped`, or `missing`; `upstream_state` is `none`, `tracking`, or `gone`;
`removal` is `safe` or `keep`; `pull_request_lookup` is `not_requested`, `ok`,
`unavailable`, or `timeout`.

The `source_commit` of a runtime row is the reported commit: the restart
sidecar's commit when its launcher id and runtime nonce match the lease,
otherwise the lease's launch commit (or the worktree `HEAD` when neither is
recorded).

The document is stable: a key is added rather than renamed or removed, and the
`class`, `state`, `kind`, and `removal` values are the lowercase names used by
the text table. `worktree_id` and `branch` are `null` when Git reports no branch
(detached) and when no lease, record, or source path identifies the worktree.

**Performance.** The Git, Home, and probe passes stay under two seconds for about
ten worktrees and forty records. Git children and Home reads run through one
bounded pool, only ports named by a lease or a record are probed (capped at
`inventoryMaxProbePorts`), and no request leaves loopback: the only network
traffic is the existing authenticated `GET /health` on each candidate port. The
Agent probe and the Client process scan each carry a deadline
(`inventoryAgentProbeTimeout`), so a hung port is abandoned and reported
(`agent_probe_timed_out` / `client_probe_timed_out`) instead of blocking the
command. Two optional passes are additive and separately capped: the disk walk by
`inventoryDiskScanBudget` and the `gh` lookup by `inventoryPullRequestBudget`.
Neither probe mutates state, and inventory never binds a port of its own: the
runtime it builds for credential discovery carries zero ports.

Discovery accepts additional Homes (`additionalHomes`) so inventory can read the
Test Home and recorded Homes a worktree-scoped command would never consider;
the credential candidate set stays read-only evidence, and no ownership rule is
relaxed.

### `sanad-dev cleanup-orphans` prunes only the dev area, only on demand

`inventory` reports; `cleanup-orphans` deletes. The two are separate commands on
purpose, and the second one is inert until the operator types `--confirm`:

```bash
sanad-dev cleanup-orphans              # dry run: list and refuse, delete nothing
sanad-dev cleanup-orphans --confirm    # delete exactly the listed targets
sanad-dev cleanup-orphans --json       # the same plan as a stable document
```

The plan is built from the same read-only projection, so the two commands can
never disagree about what an orphan is. One target is deletable only when all of
the following hold:

- it is strictly inside `<primary home>/dev` (the sanad-dev dev area) and at
  least one segment below the `homes`/`runtimes` group directory;
- it is not the primary Home, not the dev area itself, not a group directory, and
  not inside a `~/.sanad-test*` Test Home (the Home directory and everything in
  it stay untouched);
- it is not a symbolic link, and its parent resolves consistently, so a link
  created after the plan cannot redirect the deletion;
- no live runtime group claims the same Home or worktree id;
- it names no running process: a `runtime_record` whose recorded `agent_pid`/`client_pid`,
  or an `endpoint_record` whose recorded `pid`, is alive is refused by pid.

Every other target is listed as `refuse` with its named reason —
`target is the primary Home`, `target is a Test Home`, `outside the sanad-dev
dev area`, `target is the dev area itself`, `target is a dev-area group
directory`, `target is a symbolic link`, or `live runtime (<agent port>)`. A
refusal is never retried and never becomes a deletion.

`--confirm` re-reads the projection immediately before deleting, so a runtime,
lease, or worktree that appeared after the dry run is honoured instead of
removed. Deletion stops at the first failure, reports the error, reports every
remaining target as not attempted, and returns nonzero; a target that is already
absent is reported as `absent` and is not a failure. Nothing is signalled: no
process, Test Home, or runtime is started or stopped by either command.

### `doctor` driver-host checks

`doctor` keeps its ownership diagnosis and adds report-only driver-host checks
after the ownership next-action line:

- **Driver entry point:** whether `client/lib/driver_main.dart` exists in the
  runtime source and how many lease-owned Clients were started from it.
- **Port and Home ownership:** the Agent and VM-service ports selected for this
  worktree with the current ownership class, plus the Home and whether it is
  worktree-scoped.
- **macOS grants:** Accessibility (`AXIsProcessTrusted`) and Screen Recording
  (`CGPreflightScreenCaptureAccess`) for the host that runs the driver, read
  through `dart:ffi` bindings on `ApplicationServices` and `CoreGraphics` in
  `scripts/sanad_dev/lib/src/infrastructure/macos_privacy_grants.dart`.

Both grants are passive preflight queries: they report the current grant without
prompting, so `doctor` never opens a TCC dialog and never needs an FVM, Dart, or
AppleScript subprocess. A grant that is absent reports `unknown — check System
Settings > Privacy & Security`; another platform reports `not applicable`.

The new checks never mutate state. `doctor --fix` keeps its existing narrow
stale-record repair and does not attempt to grant or change OS permissions.

### `sanad-dev refresh --at <+duration>`

`refresh` schedules an out-of-tree refresh that survives the tree it refreshes,
for remote test devices. `--at` accepts `+<n>s`, `+<n>m`, or `+<n>h` between one
minute and twelve hours; a bare `2m`, a zero delay, a negative or non-numeric
value, and anything above twelve hours are usage errors that schedule nothing. The
lower bound exists because the schedulers cannot represent a finer fire time, and
the upper bound keeps a stale schedule from outliving the source it was created
for.

| Platform | Scheduler |
| --- | --- |
| macOS | detached `sh` child (`ProcessStartMode.detached`), never launchd |
| Linux | `systemd-run --user --collect --unit=<task> --on-active=<seconds>` |
| Windows | `schtasks /Create /SC ONCE /ST <hh:mm>` with a script that deletes the task and itself |

The scheduled script receives the repository, branch, expected commit, runtime CLI
path, and Home as positional arguments (`$1`…`$6`) instead of interpolating them
into shell text, and every exit path deletes the script. Signals cancel the run:
`HUP`/`INT`/`TERM` delete the script and exit `129`/`130`/`143`, and the delay
itself runs as a background `sleep` that the script `wait`s on, so the trap fires
immediately instead of after the remaining delay. A trap that only deleted the
script would let the shell resume the interrupted command and still pull and
restart. Before touching anything the script refuses to continue when the branch
is not the recorded one or `HEAD` is no longer the commit that was current when
the schedule was created, so a schedule cannot land on unrelated new work.
Every git call runs with `GIT_TERMINAL_PROMPT=0` (and a `BatchMode` SSH command),
because a scheduled job has no terminal to answer a credential prompt.

A successful run performs `git -C <repo> pull --ff-only`, then `sanad-dev setup`
(the prepared runtime CLI must match the new source), then `sanad-dev restart
agent` and `sanad-dev restart client`, appending everything to
`<runtime directory>/refresh/<task>.log`, and finally deletes itself. When the
scheduler itself fails (`systemd-run`/`schtasks` non-zero, or a value `cmd.exe`
cannot represent), `refresh` prints the scheduler error, deletes the script it
just wrote, returns non-zero, and prints none of the success lines; a leftover
script with no schedule would look like a pending refresh. A Windows `/TR`
command line refuses a value containing `%` or `&`, because `cmd.exe` expands
`%NAME%` inside quotes and has no reliable escape for it. After scheduling,
`refresh` prints the task name, fire time, script path, log path, and the exact
verification commands (`git -C <repo> rev-parse HEAD`, `sanad-dev status`, bounded
Agent/Client logs).

### Restart build guard

A managed Client `restart client` or `reload client` only writes `R` or `r` to the
owning Flutter process and returns as soon as the launcher flushes it; the build
or hot reload continues inside Flutter. The command therefore prints plainly that
it did not wait for the rebuild to finish and points at
`sanad-dev logs client --port <selected VM service port>`, so a caller never
mistakes acceptance for a live new build, sees the exact Client that accepted the
key even when an explicit `--port` selected a non-default Client, and does not
edit source while a rebuild is in flight.

`restart client`, `reload client`, `restart agent`, and the restart actions of
`apply` first check for a foreign build or test in the same worktree: one `ps`
(POSIX) or `Get-CimInstance Win32_Process` (Windows) query, filtered for a
command line that invokes `flutter test`, `dart test`, `flutter build`,
`dart build`, `dart compile`, `flutter assemble`, `xcodebuild`, `cargokit`,
`flutter pub get`, or `dart pub get`. A path match must fall on a real path
boundary, and a quoted occurrence (a search pattern) is ignored.

To prevent a nested worktree under `.agent/worktrees/` from blocking its parent
checkout, each matching process's owner is resolved to the most specific known
worktree root from `git worktree list --porcelain` rather than a raw path
prefix, resolving symlinked spellings of caller, command, and working-directory
paths in both directions. A readable process working directory
(`/proc/<pid>/cwd` on Linux, `lsof` on macOS/other POSIX) is also an owner:
when a command names one worktree and runs from another, both worktrees are
blocked. An ambiguous command naming multiple worktrees is settled by the
working directory when readable; if the working directory cannot settle it, the
guard fails closed only when the caller's worktree is among the matched owners
(a command naming only other worktrees does not block the caller). When
`git worktree list` is unavailable, any process whose command or working
directory lies under the caller's root fails closed, refuses the restart, and
marks that PID line with `(worktree owner unknown)`.

When something is running, the command prints `Refusing to restart <worktree>`
with every matching PID and command line and returns nonzero instead of waiting
for an unbounded rebuild. `--force` skips the check.

Command lines are redacted before they are printed or logged. A token that looks
like a secret assignment (`--dart-define=SANAD_TOKEN=…`, `--api-key=…`,
`*PASSWORD*=`…) keeps its name and loses its value, including when the value is
nested inside a `--dart-define` payload, and a `--flag value` pair with a
secret-like flag name loses the separate value too. A header flag (`-H`,
`--header`, `-b`, `--cookie`) names no secret itself, so its value is redacted when
the header name before the first `:` is secret-like — `-H "Authorization: Bearer
…"`, `-H 'X-Api-Key: …'`, and a shell-split `-H Authorization: …` all lose the
value while `-H "Accept: application/json"` keeps it. The detector is a pure
function, so the printed list can be asserted in tests without spawning a build.

## Detached background launch


`sanad-dev run --background` is the official detached source-runtime command.
On POSIX hosts, the foreground requester starts the pinned runtime entry point in
`ProcessStartMode.detached`, preserving the caller worktree and arguments while
replacing the public flag with a private child marker. On Windows, standard
detached process creation inherits the caller's Job Object; when invoked from
short-lived tool shells or subagents subject to `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`,
closing the tool shell kills the detached launcher. Windows therefore launches the
background child through the CIM/WMI service (`Win32_Process.Create`), creating a
service-owned process that survives tool-shell closure without weakening lease,
ownership, or credential boundaries. The detached launcher—not the requester
shell—owns the Agent, Clients, journals, lease, and component control files.
Background mode suppresses terminal sidecars and stdout mirroring; component
output remains in the normal managed journals.

The requester does not claim success merely because spawn returned or because a
startup attempt diagnostic file records `managed`. To prevent premature success
declarations when a launcher is killed or components fail immediately after
attempt publication, the requester verifies that the child launcher process is
running and that the requested components are actively managed (with a valid
launcher lease, matching launcher process identity, and healthy target components).
After observing launcher death, the requester keeps a bounded two-second publication
grace so the child's atomic attempt and locator writes win over PID polling; it
then reports the staged result rather than a generic exit. Missing publication and
overall handshake timeout are nonzero failures with a direct `status` recovery
action. `--background` cannot be combined with `--dry-run`.

## Startup-attempt diagnostics

Before the launcher creates a managed lease, `run` creates a versioned startup
attempt under the resolved Sanad Home and a worktree-scoped locator under the
runtime metadata root. The attempt is diagnostic state, never ownership or
liveness evidence. It advances through `preflight`, `recordCreated`,
`componentsSpawned`, `readiness`, and `managed`; spawn/readiness failure records
`cleanup`, a bounded non-secret reason, and the CLI exit status after owned
process-tree cleanup. Journal attachment, terminal-adapter setup, and readiness
probing share the same orchestration guard, so an exception after spawn cannot
bypass tree cleanup. During startup, SIGINT and POSIX SIGTERM/SIGHUP enter one
idempotent abort path that terminates every spawned tree, closes journals,
deletes the lease, persists a staged interruption failure, then exits nonzero.
Once managed, POSIX SIGHUP follows the controller's normal complete-pair cleanup
rather than leaving supervised children behind.

The record preserves both the requested Home selector/path and the resolved
Home. Therefore later workspace-scoped commands can recover the resolved Home
as an authenticated discovery candidate, and `status` can explain a failed
explicit-Home launch without presenting the default worktree Home as if it were
the failed request. The locator is accepted only when its schema, worktree hash,
attempt id, Home record, and Agent port agree. Invalid or stale locators are
reported as diagnostics and cannot authorize mutation. A fresh `starting`
attempt projects its exact stage in `status` for at most the six-minute
component-control window, suppressing premature manual/orphaned/unverifiable
labels without granting mutation. Expired or terminal attempts defer entirely
to current process and lease evidence.

The Agent runs under the in-process `HotRestartManager` supervisor, so a Home it
cannot open does not end the launch: the supervisor keeps the process alive and
restarts the dying child. Readiness therefore watches two terminal signals —
the Agent child exiting non-zero twice while the supervisor keeps restarting it,
or the spawned Agent process itself exiting — and ends the wait instead of
running out the three-minute Agent window. Twice is the threshold because one
restart is a child failure the supervisor can absorb. The failure reason in the
startup record carries that signal plus the Agent's last output line that
explains it: the exception's first line (`SqliteException(26): … file is not a
database`), taken after the supervisor chatter and stack frames are dropped,
after a continuation line is refused in favour of the line it continues, and after
secret-shaped text is redacted, bounded to 300 characters. Refusing the
continuation is what keeps the useful line: Dart prints the cause first and then
indents the detail, so keeping the last line reported
`last error: Causing statement: PRAGMA journal_mode = WAL` and hid the exception
identity. Redaction is by *name* — every `name=value` and `name: value` pair whose
name matches the shared secret-like fragments loses its value, and an
`Authorization: Bearer …` credential keeps its own rule — so the header this tool
actually handles, `x-sanad-gateway-token`, no longer reaches the readiness message
or the persisted startup record verbatim. The launch
keeps exit 1, and the background launcher and `status` report that stored reason,
so `sanad-dev reset` names the child's error instead of only
`agent readiness failed`. The paired Client readiness ends with the same signal,
because an Agent that cannot start makes that Client useless.

## Agent supervision and restart identity

The restart contract itself — purpose, safety boundary, refusal, and self-restart
continuity — is owned by *Fast in-place restart*; this section owns the supervisor and how
a completed restart is proven.

The Agent runs under the in-process `HotRestartManager` supervisor. That supervisor is a
process owner, so every rule below exists to keep it from becoming a second owner of the
runtime — the failure mode where a supervisor outlives its launcher, keeps respawning a
child against a Home it can never own, and wins the Home lock on the next managed restart.

**The supervisor belongs to its launcher.** A managed launcher injects
`SANAD_DEV_LAUNCHER_ID` and `SANAD_DEV_RUNTIME_NONCE`. Before every respawn the supervisor
reads the `dev/runtime-launcher-<port>.json` lease family for its Home and requires a lease
whose `launcher_id` and `runtime_nonce` match its own and whose `launcher_pid` is still
running; otherwise it prints one bounded reason and exits without spawning. The port
variable is a hint (the lease is looked up by identity), an unknown schema version is
ignored, and a launch with no `SANAD_DEV_LAUNCHER_ID` — a deliberate manual
`fvm dart run … bin/sanad_agent.dart daemon` — keeps the unmanaged behaviour. The
supervisor also treats end-of-file on its stdin as that launcher's death: a managed launch
receives a pipe from the launcher, so EOF shuts the child down and ends the supervisor,
while an interactive or unmanaged run never sees an automatic end-of-file shutdown.

**The breaker counts failures, not time.** Five consecutive child failures end the
supervisor with one bounded reason and a nonzero exit. The delay before each respawn is
capped exponential — 0.5, 1, 2, 5, 10 s — and a clean exit (`/restart`), or a child that ran
for at least 60 s, clears the count. Wall-clock spacing is deliberate non-input: the
previous policy allowed five failures inside a 15-second window, so a child that died every
~5.3 s could only ever place three failures in a window and the supervisor restarted it
forever (28 restarts in 150 s, observed). The retained window value is reported beside the
count as flapping density and never decides the exit.

**Restart success requires a replacement generation, not just the lease identity.** The
lease identity is inherited across a supervised respawn: the supervisor and its environment
survive the child, so the daemon that accepted `/restart` still presents the right
`launcher_id` and `runtime_nonce` while it is shutting down. `sanad-dev restart agent`
therefore captures the pre-restart owner pid (`readRestartBaselineDaemonPid`: the Home
`.runtime-owner.json` pid, falling back to `.local_gateway_endpoint.json`) *before* posting
the request, and accepts success only when all three hold:

1. `.runtime-owner.json` names a pid different from the captured baseline;
2. that record carries the lease's `launcher_id` and `runtime_nonce`;
3. `/health` reports the same identity (`matchesSanadDevAgentHealth`).

One live run returned `restarted and healthy` 17–20 ms after the request — 5.9 s before the
replacement existed — because a bare identity match was the whole check; in the original
incident that false success hid the Home being taken by a foreign daemon. Three terminal
outcomes are distinct now. A healthy answer with another identity is a foreign owner of the
port: the command fails immediately, names the port and the foreign Agent's recorded pid
(from the Home's `.local_gateway_endpoint.json`), and states the restart did not take effect.
A *live* recorded owner that is not this lease — an unmanaged holder, or another
`launcher_id`/`runtime_nonce` — fails immediately as a foreign Home holder and is named by
pid, where the description says `unmanaged` for an empty launcher identity, so the operator
never has to reconstruct who held the state root from a process list. A dead recorded holder
is history rather than an owner, so it never ends the wait early. Anything else keeps
polling to the bounded timeout, and the timeout line names the pre-restart owner and the
current Home owner (`describeStalledRestart`) instead of reporting only that nothing proved
the lease. A Home with no readable owner record can never prove a replacement and therefore
never reports success; that is the safe direction, and it only affects a daemon predating
the record. The workspace hash alone is only used where adopting an unmanaged Agent is the
point (`takeover`). A tool-origin restart is requester-bound only when its
target active Home matches the requester's `SANAD_HOME`; targeting another Home
keeps the blocking probe, and the same-Home requester-bound path prints plainly
that it did not wait for the port, so acceptance is never mistaken for a
listening replacement.

**A refusal names the Home holder.** Refusing to restart an unmanaged runtime used to report
the ownership classification alone, leaving ownership class as the only subject. It now also
prints `Home holder: pid <pid> (launcher <id>, nonce <nonce>)` from `.runtime-owner.json`
(omitted when the record is unreadable). The same rule applies when no Agent answers for the
worktree: `selectAgentInstance` prints one line per candidate Home — the runtime Home plus
every discovered instance Home, de-duplicated — naming each recorded holder before it lists
unrelated instances. Client selection has no silent branch left: the only state that removes
the failure reason is an actually-owned Client, so a managed Agent with no attached Client
reports that no launched Client carries the worktree's launcher identity instead of printing
an error with no reason at all.

**The same lease has a face on the daemon side.** `SanadRuntimeOwnership` records the lock
holder — pid plus the inherited launcher id/nonce and acquisition time — in
`.runtime-owner.json` beside `.runtime-owner.lock`, written atomically through the Home
boundary and carrying no credential. It is best-effort diagnostics, never a second
authority: the exclusive lock decides, a record whose pid is gone is reported as stale, and
the daemon prints one bounded conflict line naming the holder instead of an unhandled
exception. `SanadRuntimeOwnershipConflict` keeps its base sentence and appends the holder
when it is readable.

**Supervisor lifecycle is one rotated file.** Each transition — `start`, `respawn` with its
attempt number, `childStop`, `breakerExit`, `leaseMismatchExit`, `launcherExit`, `shutdown`
— is one line in `<home>/logs/agent-supervisor.log`, capped at 256 KiB per segment with two
segments retained. stdout stays a terminal surface, and the launcher-owned component journal
is not a substitute: it dies with the launcher, which is exactly when the supervisor's
record matters. A Home that does not exist yet is never created by the supervisor.

**Records are evidence.** `cleanup-orphans` never projects a `runtime_record` whose legacy
`agent_pid`/`client_pid`, or an `endpoint_record` whose `pid`, is still running, and the plan
re-reads the record immediately before deleting it: a live pid is a refusal named
`recorded process pid <pid> is still running`. Neither record family carries a
process-start identity, so pid existence is the strongest check the record allows; a
recycled pid therefore errs towards keeping the record, which is the safe direction.

## Managed component journals

The launcher owns one bounded journal stream for the Agent and one for each
Client VM-service port. Capture begins immediately after `Process.start`, before
health or VM readiness, and includes both process stdout and stderr. Records keep
source, timestamp, sequence, and raw encoded bytes so ANSI and partial text are
not changed by storage. Readers render original bytes without exposing metadata.
Generation markers preserve continuity across Agent restart and source handoff.

Journals live below the selected runtime Home and correlation identity consists
of launcher id, runtime nonce, component, Agent port, and optional Client VM
port. They are diagnostics only: lease/process/health/VM evidence remains the
sole liveness and mutation authority. Four 2 MiB segments are retained per
component, stale files are removed after 14 days, POSIX permissions are
`0700/0600`, and Windows ACL inheritance is replaced by an owner-only grant.
On Windows, the secure-file layer performs this hardening in process: it reads
and caches only the current process-token SID, builds a protected DACL containing
one full-control ACE for that SID, and applies it with `SetNamedSecurityInfoW`.
Atomic publication uses `MoveFileExW` with replace-existing and write-through
flags. It does not start PowerShell, and native failures retain the existing
typed ownership, replacement, or atomic-write outcomes.

Before creating or hardening a requested descendant, the layer lexically
normalizes both root and target and proves exact-root or descendant containment.
It then walks every segment without following links and rejects symlinks,
junctions, reparse points, and unsafe file types. A textual prefix such as
`home/../outside` therefore cannot escape and cannot cause an ancestor outside
the selected Home to be hardened. Temporary files are restricted before content
is written; successful replacement is followed by destination hardening on
Windows, while POSIX rename preserves the already-restricted inode.

Recognized credential-shaped output is redacted and each stored record is
bounded.

Managed `logs` takes a history snapshot with exact segment byte offsets, applies
`-n` to rendered lines, then follows only bytes after that cursor. Rotation uses
monotonic segments rather than rewriting the active file. Client watchers can
open before VM readiness using Home, Agent port, and reserved VM port. Ordinary
Client log reads derive the journal Home and Agent port from the selected live
Client launch profile rather than assuming the caller's candidate runtime port. A manual
runtime has no complete process journal; its Agent HTTP and Client VM logger
fallbacks state that boot/build/process output may be unavailable.

When `run client` joins an Agent-only runtime, its interactive surface begins
with the last 50 retained lines and then follows new output. Explicit `logs`
continues to honor the caller's `-n` choice or full retained history.

## Terminal ownership

For `run all`, Agent output remains in the launcher terminal and every Client
gets an independent journal terminal. `run client` never opens a second terminal;
its output and controls stay in the invoking terminal even when an existing
Agent launcher creates the Client. Starting another Client as part of an
all-component request opens one additional Client terminal; closing a Client
closes only that surface. Client terminals route Flutter's complete interactive
set through the owning launcher: `r` reloads, `R` restarts, `h` lists help, `d`
detaches, `c` clears, and `q` quits the Client. Agent terminals route `r`/`R` to
the supervised daemon restart endpoint and `s`/`q` to the resumable managed
Agent stop operation; stopping the Agent does not stop sibling Clients. These
terminals never acquire process ownership: the launcher remains the sole
stdin/process owner.

An automatically opened Client terminal renders only the latest 50 retained
lines before following live output. Its pre-identity follow grace matches the
six-minute component-control window, so it remains attached throughout the
five-minute Client cold-build decision. Explicit `logs` invocations retain the
caller's own history selection.

Component control waits six minutes, longer than both bounded cold-start
windows. A slow Agent or Client start therefore cannot time out the requesting
command or terminate an already-running sibling. Completed control files are
published atomically with owner-only permissions; on POSIX the restricted
temporary inode's mode survives rename, so an immediate consumer delete cannot
race a redundant post-publication permission change.

CLI Client reload and restart first validate the exact managed launch profile,
PID, VM endpoint, Home, and launcher lease, then publish a bounded component-
control request to that launcher. The launcher revalidates the VM port against
its lease-owned process map and writes `r` or `R` to the original Flutter
process it owns. No second Flutter attach process is created, and an unrelated
or stale Client cannot receive the action.

Every managed Client launch, source switch, rollback, and manual restoration
uses one bounded five-minute readiness window. This accommodates slow desktop
cold builds without treating dependency resolution or native compilation that
exceeds 90 seconds as a failed Client identity probe.

Terminal capability is platform-adapted: macOS Terminal via AppleScript, a
detected supported Linux terminal, and Windows Terminal or PowerShell with
platform-safe quoting. Non-interactive/headless execution and adapter failure do
not change process ownership or launch success and emit a bounded copyable logs
command instead.

## Privacy

Absolute paths remain local process-discovery and CLI presentation data. Agent
health exposes workspace hash, abstract state, and the development launcher
id/nonce over loopback. The id and nonce are correlation evidence rather than
credentials and grant no authority without the complete local lease and client
agreement. No Home or source path crosses the health protocol.

Agent discovery and lifecycle calls are authenticated with the credential read
from the candidate runtime Home. It is added only to Agent HTTP and WebSocket
headers; VM-service transports remain separate. The credential is excluded from
leases, journals, URLs, queries, process arguments, and rendered diagnostics.
