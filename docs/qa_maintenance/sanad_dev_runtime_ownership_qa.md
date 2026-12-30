---
title: "sanad-dev Runtime Ownership QA"
description: "Regression matrix for managed launcher ownership, reconciliation, clone isolation, continuous source handoff, agent supervision and identity-verified restart, the read-only inventory projection with its worktree health columns, the confirmed dev-area orphan cleanup, the pre-restart operator checklist, and the reset, apply, refresh, cli, status, and doctor runtime tooling."
---

# sanad-dev Runtime Ownership QA

## Package architecture regression matrix

| Scenario | Expected result |
|---|---|
| Analyze the standalone package after module decomposition | `fvm dart analyze` reports no issues and no `lib/src/` module imports the composition root or a root compatibility facade. |
| Run the complete recursive package suite | All domain-organized tests under `test/` are discovered; no test is lost because it moved from the flat root. |
| Run the cross-platform `sanad-dev bootstrap` CI selection | The bootstrap, component-journal, terminal-launcher, command-options, and cloud-endpoint tests resolve from their domain directories and pass on each supported runner. |
| Execute the size guard | Every handwritten production and ordinary test file is at most 700 lines, and `lib/src/cli/cli.dart` is at most 250 lines. |
| Inspect root `lib/` Dart files | Only `sanad_dev_cli.dart` and a thin facade with a tracked external consumer remain; package-owned tests alone cannot justify a facade. |
| Inspect package-owned test imports | Tests import the narrow `lib/src/` owner directly except when explicitly testing the aggregate CLI composition surface. |
| Inspect contracts recursively | Every production domain has the intended nearest `AGENTS.md`, all contracts are indexed by `docs/llms.txt`, and no contract exists under `test/`. |
| Run wrapper help before runtime discovery | Help remains mutation-free and retains the baseline command and option surface. |
| Run default and explicit-Home dry runs | Default worktree selection and explicit absolute Home selection match the pre-refactor behavior. |
| Run an isolated managed Agent/Client pair after refactor | Status, bounded Agent/Client logs, UI snapshot, Client reload/restart, safe Agent restart, complete stop, post-stop status, and retained journals succeed without a live source handoff. |
| Run `restart agent` while a foreign Agent answers on the port | The command fails, names the port, the foreign `dev_launcher_id`/`dev_runtime_nonce`, and its recorded pid from the Home endpoint record, and says the restart did not take effect; it never prints `restarted and healthy`, and it does not wait out the full timeout. |
| Run `restart agent` and watch the first second after the request | The old daemon still answers `/health` with the lease identity while it shuts down; the command keeps waiting instead of printing `restarted and healthy`, and the healthy line appears only after `.runtime-owner.json` names a new pid that carries the lease identity and `/health` agrees. Capture the request timestamps to prove no success line lands before the replacement exists. |
| Run `restart agent` and let the daemon come back with the lease identity | The probe accepts only a replacement owner (new recorded pid) whose launcher id and runtime nonce match the lease and whose `/health` agrees, then prints the healthy line once. |
| Hold the Home with a live foreign or unmanaged daemon, then run `restart agent` | The command fails immediately — without waiting out the timeout and without any `/health` request — and names the holder pid plus its launcher identity, or `unmanaged` when the record carries no launcher; a dead recorded holder is ignored as history and does not fail the restart. |
| Run `restart agent` where no replacement appears before the timeout | The timeout line names both the pre-restart owner pid and the current recorded Home owner (or says a record is not readable), not only the launcher identity. |
| Run a tool-origin `restart agent` against another Home (isolated test runtime) | The command waits through the replacement identity probe and returns only when the target port answers with a new owner pid and matching health; it does not take the same-Home early return. |
| Run a same-Home requester-bound `restart agent` | It returns accepted with the pre-restart owner pid and states plainly that it did not wait for a new Agent to listen on the port and that calls may be refused until the supervisor starts the replacement; `status` and the supervisor journal own proof. |
| Run `restart agent` against a manually started Agent | The refusal prints the ownership classification and then `Home holder: pid … (launcher …)`, omitting the holder line only when the record is unreadable. |
| Run `restart client` when a managed Agent owns the worktree but no Client attached | The refusal names the port and states that no launched Client reports the worktree's launcher identity; no failure path prints an error without a reason. |
| Run `restart client` when no discovered Client is owned | The refusal names the predicate — no Agent on the expected port, an Agent without a managed launcher identity, a Client launched by another launcher (both identities named), a nonce mismatch, or an incomplete launch profile — plus the active instances, instead of only `no clients`. |
| Inspect `.runtime-owner.json` while a daemon owns the Home | It holds the holding pid, the inherited launcher id/nonce, and the acquisition time, is owner-only, and carries no credential. |
| Start a second daemon against an owned Home | It fails with one bounded line that names the recorded holder (or reports the record as stale when its pid is gone); no unhandled stack trace, and no second SQLite owner. |

## Regression matrix

| Scenario | Expected result |
|---|---|
| Primary checkout, no contradictory active owner | User Home and canonical primary endpoint behavior remain available. |
| Linked worktree | Home, agent port, VM-service port, and preferences are isolated. |
| Independent clone while another workspace owns the primary endpoint | Run and dry-run fail closed and request an absolute Home; no process or runtime state changes. |
| Independent clone with an absolute Home | Home and preferences derive from the override; agent and VM-service ports use workspace-hashed isolation. |
| `LOCAL_GATEWAY_PORT` or `LOCAL_GATEWAY_URL` inherited from another runtime | Ordinary status, stop, and developer discovery ignore it and select by workspace hash. |
| Status with an explicit supported port | The endpoint is selected for diagnostics but foreign clients remain cross-owned and non-mutable. |
| Client source matches but gateway agent belongs to another workspace | Status labels it cross-owned; run does not recommend stop; stop refuses the complete operation. |
| Client launch profile is missing | Client is unverifiable and stop refuses before signaling anything. |
| Client Home, preferences, workspace hash, gateway, or source is contradictory | Client is unverifiable or cross-owned and the complete stop preflight fails. |
| Client/Agent fields agree but no live launcher lease exists | Group remains manual and ordinary mutation is refused. |
| Healthy launcher lease, available Agent identity, and exact lease-owned Client nonce/PID/VM set agree | Complete, Agent-only, and Client-only runtimes remain managed; repeated component run is idempotent. |
| Exact managed runtime plus additional manual, IDE-owned, foreign, or incomplete Client processes | Status remains managed; run/stop/reload/restart target only the lease-owned inventory and leave every extra process untouched. |
| Warm `sanad-dev ui` after a previous successful resolution | The remembered target is accepted only when the endpoint answers on loopback, the recorded development-service and runner processes still present the same argument vectors, the Agent answers health on the recorded port, and the launcher lease still names exactly that Client and VM-service port. Any mismatch falls back to the complete discovery scan and drops the entry. Covered by `scripts/sanad_dev/test/developer/sanad_dev_ui_driver_target_cache_test.dart`. |
| A cached `ui` target whose Client stopped, restarted, or changed its VM-service port | The entry is discarded and the full scan runs; the command reports the standard missing-Client message instead of attaching to a stale or reused pid. |
| A second driver Client starts after a `ui` target was cached | The lease's client set no longer matches the entry, so the full scan runs and the command requires an explicit `--vm-url`, exactly as without a cache. |
| `sanad-dev ui` runs from another worktree or with another `--home` | The entry belongs to one worktree and Home, so it is rejected before any use; no cross-worktree or cross-Home reuse is possible. |
| `sanad-dev ui snapshot`/`tap` in a warm checkout | No port-resolution prelude and no full process scan run before the driver child; the action's JSON payload is unchanged apart from generation and timing fields. |
| Edit, add, delete, or switch branches in `scripts/sanad_dev/lib` | The wrapper rebuilds the runtime CLI; reverting to already-prepared content reuses the earlier artifact. Covered by `scripts/sanad_dev/test/cli/sanad_dev_runtime_fingerprint_test.dart`. |
| Managed Client reload or restart is requested by the CLI | The CLI validates the exact profile/PID/VM/Home/lease and publishes a component-control request; the owning launcher revalidates the VM port and sends `r` or `R` to its original Flutter process without creating a second attach process. The command returns after the key is flushed and prints plainly that it did not wait for the rebuild or hot reload to finish, pointing at `sanad-dev logs client --port <selected VM service port>` so the hint follows an explicit `--port` selection. Covered by `test/runtime/lifecycle/sanad_dev_runtime_component_control_test.dart`. |
| `restart client --home <absolute Home>` or `reload client --home …` invoked from a worktree other than the one that launched that Home | Selection stays scoped to the invoking worktree and no component action is requested. The error names the Home, the owning Agent port, and the source root from the Home launcher lease, and tells the operator to run the command from that worktree; it never reports the attached Client as missing without that owner. From the owning worktree, the same command with or without `--home` selects the same managed Client. Covered by `scripts/sanad_dev/test/discovery/sanad_dev_explicit_home_owner_hint_test.dart`. |
| One driver Client and one regular Client are managed in the same worktree | `sanad-dev ui` selects only the exact owned `lib/driver_main.dart` profile; the regular Client does not create ambiguity. |
| Managed Flutter Web Client uses direct `dds_aot.dart.snapshot` instead of native `development-service` | Exact DDS VM/bind arguments map to the matching Flutter runner, readiness completes without the five-minute timeout, and the lease records the Web PID/VM port. The latest managed-journal Web auth code may enable VM diagnostics but cannot establish ownership. |
| A Web Client starts without `SANAD_DEV_WEB_PORT` | The origin is derived identically in every environment from Home, client slot, and client `ENVIRONMENT` inside `52000-52999`; the Portal host never changes it. It arrives as one `--web-port` plus `--web-hostname=localhost` on direct and additional Web Clients, and native Clients receive neither argument. Covered by `scripts/sanad_dev/test/infrastructure/sanad_dev_web_origin_selection_test.dart` and `sanad_dev_web_origin_launch_test.dart`. |
| The chosen Web origin is already bound | The launch fails before spawn with the origin, the owning environment, and the `SANAD_DEV_WEB_PORT` override; it never moves to another port, because a different port is a different browser origin. A restart resumes the port recorded under `<Home>/dev/web-origin.json`, and no random port is ever chosen. |
| `SANAD_DEV_WEB_PORT` sets an explicit origin | A valid TCP port overrides the domain for direct and additional Web Clients and is recorded in the pinned command line; `70000`, `0`, `-1`, and non-numeric values fail before spawn. |
| A `SANAD_DEV_WEB_PORT` is set in the launcher's environment and a later command adds or restarts a Web Client from another terminal | The port travels to the owning launcher inside the component-control request (`web_port`), so the additional or restarted Client is served from the same origin instead of re-deriving one from the requesting terminal's environment. |
| A Web Client launches with a hosted `ENVIRONMENT` (`prod`, `dev`, `staging`) | The launch proceeds on the derived `localhost` origin and prints exactly one warning: the page cannot sign in to or call the hosted Portal because its CORS allowlist excludes `localhost`, and Web work with sign-in runs against the local Docker stack (`sanad-dev run client -d chrome --config config/local.json`) whose Portal registers the served origin. No refusal. |
| A Web Client launches against a loopback Portal | The Portal is probed with the browser's unauthenticated `OPTIONS /auth/client/transactions` preflight: acceptance adds no warning, an explicit rejection prints `SANAD_PORTAL_WEB_CLIENT_ORIGIN`, `SANAD_PORTAL_CORS_ORIGINS`, `BACKEND_CORS_ORIGINS`, and the `<origin>/oauth/callback` callback while the launch continues, and an unreachable Portal adds nothing. |
| `sanad-dev status` runs with a Web Client in the lease | The Client row carries `web_origin=http://localhost:<port>` read from that Client's own launch profile, so the browser origin is verifiable without trusting a recorded claim or the VM/debugging port. |
| Chrome Client starts with `--web-browser-flag=--user-data-dir=<Home>/dev/chrome-web/<slot\|primary>` | The profile flag is present exactly once on the Flutter runner, the directory exists owner-only (`0700`), native Clients get no such flag and no `dev/` write, an inherited flag is replaced, and a Home path containing a comma fails before spawn because flutter_tools splits browser flags on commas. Covered by `scripts/sanad_dev/test/infrastructure/sanad_dev_web_chrome_profile_test.dart`. |
| Web Client is stopped and restarted for the same Home and slot | The saved Chrome profile and the stable origin together resume the signed-in session: after one sign-in, a `stop` + `run client -d chrome` returns to the same Client instance identity with no new Portal sign-in. Signing in again means either the origin or the profile changed. |
| A stale Chrome still holds `<Home>/dev/chrome-web/<slot>` | The launch fails with Chrome's profile-in-use error instead of silently starting a second profile; quitting that Chrome or removing the directory restores the runtime. |
| Driver Clients run in two worktrees | Each caller filters through its own validated lease and source/workspace identity; neither latest process nor a global singleton can redirect the other caller. |
| `run all -d macos` from a stopped runtime | Agent and Client spawns begin without readiness ordering; both identities must verify before the lease reports running. |
| Windows run starts from a terminal whose inherited `Path` lacks a newly installed OS tool | Agent and Client launch environments contain one canonical `PATH` built from current Machine+User values; repeated environment composition reuses the cached read, and a failed read uses the inherited value. |
| POSIX run composes Agent/Client environments | The inherited PATH remains unchanged and no PowerShell resolver runs. |
| Client exits while Agent remains active | Launcher removes only that Client from the lease and continues supervising the Agent. |
| Agent exits or is paused while Clients remain active | Launcher keeps Clients and the lease alive; status reports `running (client only)` with `Runtime class: managed`, `Agent PID: - (stopped)`, and `Clients: 1` (covered by `test/runtime/ownership/sanad_dev_ownership_assessment_test.dart`), and a later `run agent` rejoins the same group. |
| Launcher PID is absent or its process-start/command identity changed | Runtime is orphaned; mutation fails closed. |
| Launcher flag or nonce differs on Agent/client | Runtime is orphaned or unverifiable; copied flags cannot establish ownership. |
| Component `run`/`stop` targets a managed group | A nonce-bound component request goes to the existing launcher; helper discovery does not signal child PIDs. Failure/timeout is nonzero and never prints success. |
| Resumable Agent shutdown reaches a safe checkpoint | The response is flushed, the source supervisor exits permanently, `requestStopAll()` is not called, and startup recovery retains non-terminal work. |
| Resumable Agent shutdown times out on an unsafe blocker | The drain is cancelled, the daemon remains running, and no Client or durable work is mutated. |
| Forced Agent-owning shutdown | Active and queued work receive bounded terminal cancellation before permanent exit and cannot resume on the next start. |
| `stop client -d macos` with one exact managed match, plus any unmanaged matches | Only the lease-owned Client exits; Agent work, sibling managed Clients, and unmanaged Clients remain active. |
| `stop client -d macos` with zero or multiple managed matches | Selection fails closed and lists diagnostic device/VM selectors without signaling a process. |
| `stop client --force` | CLI rejects the misleading combination as a usage error. |
| `doctor` | Reports class and ownership evidence without mutation. |
| `doctor --fix` with no launcher, Agent, or Client | Removes only the stale/invalid record and signals no process. |
| `doctor --fix` from a human terminal with a dead launcher and an exact Agent-only lease | Requests authenticated permanent Agent restart, waits for endpoint exit, rediscovers all surfaces, then removes the lease only when no matching Agent or Client remains. |
| Exact Agent-only recovery has tool-requester context, a recorded/discovered Client, identity mismatch, rejection, timeout, revived launcher, or live post-check | Preserves the lease, returns nonzero, and never uses an OS kill fallback. |
| `doctor --fix` with any other dead-launcher/live-endpoint combination | Preserves the lease, signals nothing, returns nonzero, and does not convert the live group into a manual runtime. |
| Doctor reports manual, orphaned, cross-owned, or unverifiable | Output gives one concrete takeover/doctor-fix/target-cleanup/owning-worktree/IDE-close next action; every mutating command still revalidates ownership. |
| Complete manual pair | `takeover` uses a safe Agent drain followed by permanent supervisor shutdown, relaunches it as one managed group, and attempts restoration on launch failure. |
| Incomplete/manual pair or Agent-origin takeover | Takeover refuses before client mutation. |
| Orphaned runtime whose lease is still evidence (proven launcher tree, or one dead proven launcher lease) | `takeover` prints the evidence block, drains the foreign daemon without `--force`, stops the proven launcher root, and relaunches under a new identity and nonce. |
| Orphaned runtime whose drain is refused | `takeover` without `--force` stops before signaling anything and names `--force`, leaving every process and the old lease untouched. |
| Orphaned runtime with `--force` and a refused drain | Kill tier A2 terminates only the proven parent tree of the foreign daemon, then relaunches; A3 (proven Agent chain, outermost first) is attempted only when A2 cannot be attempted. |
| Orphaned runtime with an unprovable daemon lineage and `--force` | Takeover refuses after A2/A3 with no signal sent, and the old lease is preserved. |
| Orphaned runtime served by a live foreign launcher, an Agent-only lease, or a dead unproven launcher | Takeover refuses with the named next action and signals nothing. |
| `doctor` on a reclaimable orphan | Names `takeover` as the next action only when the same read-only assessment succeeds. |
| `stop --force` on an orphaned Agent | Drains the daemon first and deletes the lease plus launcher shutdown only after a proven exit; a refused or unproven drain preserves the lease and signals nothing. |
| Target orphan attached to requester/source port | Cleanup refuses before signaling any PID. |
| Target client has a live Agent/launcher, IDE ownership, or incomplete nonce | Cleanup refuses. |
| Proven target-only stale clients | Only exact recorded target PIDs are signaled and their stale record is removed. |
| Linked worktree has no runtime while primary is active | Output is `No active sanad-dev runtime found` for the linked worktree; primary is not selected or affected. |
| Completed source handoff record is displayed | Status says `Last source switch: complete`, making its historical nature explicit. |
| Source switch changes source workspace | The client workspace hash and readable source markers change together; retained Home and endpoints remain valid. |
| Agent-origin target switch succeeds | The original tool result is `complete`; no follow-up status call is required. |
| Target startup fails and previous group is healthy | Original tool result is `rolled_back` and the same durable session resumes. |
| Target and restoration both fail | Original tool result is `recovery_failed`; continuity is not claimed. |
| Safe drain/preflight fails | Original tool result is `failed`; source processes remain intact. |
| Recovery repeats after terminal result persistence | The switch is not replayed and the original result is not duplicated. |
| Health discovery | HTTP contains hashes, abstract modes, and launcher correlation tokens only; never absolute source or Home paths. |

## Runtime tooling matrix

| Scenario | Expected result |
|---|---|
| Run `status` in a worktree whose prepared runtime CLI is stale | The wrapper prints `running the last prepared CLI` on stderr, runs that artifact, exits 0, and never rewrites the stamp; nothing is compiled, resolved, or restarted. The same tolerance applies to `stop` and `logs`. |
| Run `status` in a worktree with no prepared artifact at all | The wrapper prints `Project runtime is stale for <project directory>. Run: sanad-dev setup`, naming the folder it resolved, and exits nonzero; nothing is compiled, resolved, or restarted. Covered by `test/cli/sanad_dev_bootstrap_test.dart`. |
| Run `status` twice while another agent edits code in the same worktree | Output changes only with real runtime state; no file, lease, journal, Home entry, or process is created or modified. |
| `sanad-dev cli path agent` and then `sanad-dev cli path client` twice | Each printed artifact is under `<worktree>/.sanad-dev/bin/<12-char sha>/`; the first call may print `built in <duration>`, the second prints `reused`, and no build repeats. |
| Start two `sanad-dev cli path agent` calls at once | One builds under `<component>.build.lock`, the other waits and then reports `reused`; no caller ever sees a partially published executable. |
| Publish a fourth commit directory | The three most recent commit directories are kept and older ones are pruned; the directory just published is never removed. |
| Change one Dart file of a component after a cached build | Only that component rebuilds; the stamp changes and the artifact path stays inside the same commit directory. |
| Change only `docs/**` after a cached build | Both artifacts stay `reused`; the fingerprint ignores documentation. |
| Change `shared/**` that both packages depend on | Both the Agent and Client artifacts rebuild. |
| `sanad-dev cli agent -- --version` | Runs the cached binary with inherited stdio, prints `call <duration>` on stderr, reports the pubspec version, and returns the child exit status. |
| Client CLI build | Uses `dart build cli` and produces `client-bundle/bin/sanad_client` beside its dynamic libraries; `dart compile exe` is never attempted for the Client. |
| `reset --dry-run` in a linked worktree | Prints worktree, Test Home, ports, data plan, and `interactive-driver`; no process, Home, or fixture is touched. |
| `reset` from a worktree whose runtime is running | Stops only this worktree's Agent and Client, proves the ports are free, then starts a driver-enabled pair and prints one `reset:` line with ports, commit, state, Home, and fixture. |
| Any accepted `reset` | Restarts `all --driver` — Agent plus driver-enabled Client — in one step; no reset path restarts a single component, and a Home that cannot start ends nonzero instead of leaving a partial pair. |
| Inspect the Home's parent after a successful `reset` | No `.sanad-dev-reset-staging-*` directory remains. A leftover staging directory means a restore crashed or was rolled back, and its contents are the rollback material rather than the restored state. |
| `reset --keep-data` against a Home whose `state.db` is not a database | Ends within about 20 seconds with exit 1 and names the Agent child's own error line (for example `SqliteException(26): … file is not a database`); it does not sit on the three-minute Agent startup window, and `status` shows the same stored reason. |
| `reset` while the Home is `~/.sanad`, `~/.sanad-test*`, or another worktree's Test Home | Refuses with exit 64 before stopping anything and names the worktree-owned Home. |
| `reset --fixture clean` with a corrupt or missing fixture | Fails closed after the stop, prints the reason plus the `--keep-data` recovery command, and does not start a runtime. |
| `reset --save-fixture before --fixture missing` | Saves the fixture successfully, then reports the failed restore and returns nonzero. |
| `reset --fixture clean` on a Home holding provider keys | The restored Home contains the fixture's database and config, and `.env`, `.local_token`, credential JSON files, `dev/`, `logs/`, and `media/` are byte-identical to before. |
| Save a fixture whose Home contains `.env`, `.local_token`, or a `secrets`-like file inside `memories/` | None of them appear in the fixture directory or in `fixture.json`. |
| Save a fixture from a Home with `mcp_config.json` | The file is skipped unless `--include-mcp-config` is passed, and that flag prints a warning that the fixture inherits its contents. |
| Save a fixture from a Home with `logs/`, `request_dumps/`, `id_ed25519`, or a `.pem` file inside `memories/` | None of them are captured. |
| Inspect the fixture and restored Home modes | Captured directories are `0700` and files `0600`; a restore never widens the Home's permissions. |
| Restore a fixture whose manifest records `../escape`, an absolute path, or a symlinked parent | Refuses before writing anything and names the offending entry; no file outside the Home is read or written. |
| Restore a fixture that lacks a captured file present in the Home | The stale captured file is removed; excluded paths are untouched. |
| Restore over a Home whose `state.db` has a live WAL and SHM | The database family is swapped as one group, so the restored database never sits beside a stale WAL or SHM. |
| Interrupt a restore after the first group was swapped, then retry | The leftover staging directory is found, the previous state is rolled back, and the retry either completes or reports `The Home was rolled back to its previous state.` |
| Reset two worktree Homes that share the `homes/` parent while one holds a crashed restore | Each Home uses its own `.sanad-dev-reset-staging-<home label>-<home digest>` directory: the second restore neither moves the first Home's backup nor deletes it, and the first Home recovers its own staging on its next run. |
| Make the rollback itself fail (unwritable Home) during a restore | The error says the Home could not be rolled back, names the retained staging directory path and the Home, and leaves every displaced original inside it instead of deleting the backups. |
| Compare a Home captured on a case-insensitive disk (`State.DB`, `.ENV`, `LOGS/`) | The allowlist and denylist classify the spelling variants identically, and `State.DB` stays in the same swap group as `state.db-wal`. |
| Run `apply --dry-run` after a UI-only Client change | Prints `reload client` with the reason and example path; no component action is requested. |
| Run `apply --dry-run` after a Client `main.dart`, startup, or DI change | Prints `restart client`. |
| Run `apply --dry-run` after a Client pubspec, asset, plugin, or native change | Prints `stop + run`, because a hot restart cannot apply a compiled bundle change. |
| Run `apply --dry-run` after an `app_en.arb` or `l10n.yaml` change | Prints `stop + run` with a reason that the strings must be regenerated, not `reload client`. |
| Run `apply --dry-run` after an Agent change | Prints `restart agent`. |
| Run `apply --dry-run` after a `scripts/sanad_dev/**` change or with a driver-mode change | Prints `stop + run` and no lighter action. |
| Run `apply --dry-run` after docs, tests, or CI-only changes | Prints `none` and requests nothing. |
| Run `apply` twice after editing one TRACKED file | The first run applies the change and records the file's content hash; the second run reports no changed paths and requests no component action. |
| Run `apply` twice after a UI change while no Client is running | The Client action is reported as skipped, stays pending, and the next `apply` reports that path again instead of calling it applied. |
| Run `apply` twice with no edit in between | The second run reports that the worktree is up to date and requests no component action. |
| Edit an already-dirty file after a successful `apply` | The next `apply` reports the change instead of treating the worktree as already applied, because the recorded baseline covers content, not just the file list. |
| `git checkout -- <path>` an applied tracked edit, then `apply --dry-run` | Reports the reverted path and `restart agent`: the file equals the start commit, so Git reports nothing, but it differs from the applied baseline the running Agent still holds. |
| Delete an applied file, then `apply --dry-run` | Reports the deleted path and `restart agent`, including an applied untracked file that leaves no Git trace at all. |
| Re-edit an applied file to new content, then `apply --dry-run` | Reports the path again; only content that still matches the recorded fingerprint counts as applied. |
| Run `apply` while another build or test runs in the same worktree | Prints the refusal with every matching PID and redacted command line, returns nonzero, and requests no component action. A `--dart-define=SANAD_TOKEN=…` value never appears in that output. |
| Run `sanad-dev restart agent` or `restart client` during the same condition | Same refusal; `--force` performs the restart anyway. |
| Run `doctor` on a driver-enabled pair with both macOS grants | Reports the driver entry point, the driver-enabled Client count, port and Home ownership, and `Accessibility: granted` plus `Screen Recording: granted` after the next-action line; mutates nothing and opens no OS dialog. |
| Run `doctor` on a host without Accessibility or Screen Recording | Reports `unknown — check System Settings > Privacy & Security` for that grant, opens no dialog, and still prints the ownership next action. |
| Run `doctor` on Linux or Windows | Reports the driver entry point, ports, and Home, and states that grants are not applicable. |
| Run `refresh --at +2m` on macOS | Returns immediately, prints the task name, fire time, script, log, and verification commands; a detached `sh` child (never launchd) later refuses when the branch or `HEAD` moved, otherwise pulls, runs `setup`, and restarts both components, then deletes itself. |
| Run `refresh --at 2m`, `--at +0m`, or `--at +2d` | Usage error 64; nothing is scheduled. |
| Run `refresh --at +30s` | Usage error 64: below the one-minute scheduler resolution. |
| Run `refresh --at +10m` and then commit on the same branch before it fires | The scheduled script refuses to run, logs the branch/commit mismatch, and deletes itself without pulling or restarting. |
| Signal the waiting refresh script (`kill -TERM`, `kill -INT`, `kill -HUP`) | The script deletes itself and exits `143`/`130`/`129` immediately; it never resumes the pull or the restarts after the interrupted wait. |
| Force a scheduler failure (missing `systemd-run`, invalid `schtasks` time) | `refresh` prints the scheduler error and the removed script path, returns nonzero, and prints none of the `Scheduled …` success lines. |
| Run `refresh` on Windows with a Home path containing `%` or `&` | The `/TR` command line refuses the value instead of handing it to `cmd.exe`, and nothing is scheduled. |
| Run `refresh --at +1m` on Linux or Windows | Schedules `systemd-run --user --on-active` or a self-deleting `schtasks /SC ONCE` task; the script deletes its own task and file. |

## Bootstrap, journal, and terminal matrix

| Scenario | Expected result |
|---|---|
| Fresh POSIX or Windows user environment, `run` | Install ensures verified FVM, pinned Flutter, and the user shim; setup resolves Release Contract, standalone CLI, Agent, then Client and compiles the native runtime CLI through FVM; runtime begins only after every stage succeeds. |
| `install`, `setup`, and `run` stage boundaries | Install stops before packages; setup ensures install, resolves packages, prepares the source-fingerprinted native runtime CLI, and stops before runtime; run ensures every layer and enters the prepared CLI. Every work-performing child streams real stdout/stderr and receives a duration/result footer. |
| Explicit `status`, logs, or another non-run runtime command with missing prerequisites | No bootstrap mutation occurs. A missing FVM command reports `sanad-dev install`; when FVM exists but package state or the prepared runtime artifact is missing/stale, the wrapper reports `sanad-dev setup` and exits nonzero. |
| Prepared unchanged runtime command | The wrapper validates package configs plus the source fingerprint and executes the checkout-local native CLI without invoking FVM or dependency setup. |
| Runtime CLI source, pubspec, or lockfile changes after setup | A non-run command fails closed with `sanad-dev setup`; `run` and `switch` rebuild the artifact through FVM before runtime entry. |
| Runtime source returns to a fingerprint whose Windows executable is still active while the stamp names another build | Setup reuses the content-addressed artifact and repairs the stamp without trying to overwrite the locked executable. |
| Worktree `setup` finds a functional user shim owned by another checkout | Setup prepares the caller checkout and preserves the foreign shim; only explicit `install --force` changes shim ownership. |
| Windows warm `sanad-dev status` performance smoke | Repeated status avoids both `fvm spawn --version` and `fvm dart`; measured latency is recorded against the same-host pre-change baseline. |
| Windows secure-file operation | No PowerShell child is started. The in-process backend applies a protected DACL containing only the current process-token SID and publishes with write-through replacement; native failures map to typed fail-closed outcomes. |
| Windows file or directory begins with inherited or explicit foreign ACEs | Successful hardening leaves exactly one full-control current-user ACE and a protected DACL; no foreign or inherited ACE survives. |
| Requested runtime path contains `..`, a symlink, junction, reparse point, or unsafe entity | Lexical containment and segment validation reject it before publication; no outside file is created or outside ancestor hardened. |
| Windows secure atomic-write performance smoke | Measure FVM startup separately. The operation executes below two seconds on the same host, leaves no temporary artifact, and never relaxes ACL or replacement semantics to satisfy timing. |
| Windows bootstrap starts outside a Git checkout but beside its copied project scripts | The non-repository Git probe is handled without a raw PowerShell native-command error, and bootstrap continues from the script-owned project root. |
| Journal crash fixture exits nonzero on every host | A hermetic platform-native fixture avoids package-runner exit-code differences and captures stdout, stderr, and crash-like stack output after exit. |
| Windows bootstrap uses an isolated user root in CI | Its fake command surface includes deterministic file hashing, so redirected user paths cannot depend on ambient PowerShell module discovery. |
| Unchanged second setup | Ready FVM, Flutter, shim, and dependency stages remain silent when SDK, lockfile fingerprint, and package configs agree. |
| A wrapper from another checkout is invoked inside the target Git worktree | It redispatches to the target worktree wrapper before bootstrap or Dart execution; wrapper and Runtime CLI sources never split across checkouts. |
| Flutter pin or any package lockfile changes | The appropriate install/setup stage runs before runtime launch. |
| Existing shim belongs to another checkout | Explicit install/setup fail without replacement unless `--force`; run accepts the functional dispatcher without replacing it, preserving linked-worktree use. |
| No arguments or help | Static help is displayed, including `sanad-dev run` as the official source command, with no SDK, package, shim, or runtime mutation. |
| Default or overridden source profile | Default is Production with Cloud enabled; `--no-cloud` disables hosted routing; `--config config/dev.json` remains explicit. Tests use constants/fakes and perform no hosted request. |
| `run --background` from a temporary non-TTY shell or Windows tool shell subject to a kill-on-close Job Object | On POSIX, a detached launcher retains the complete managed process group after requester shell exit. On Windows, CIM `Win32_Process.Create` breaks out of the enclosing kill-on-close Job Object; launcher, lease, and components remain alive after shell termination. |
| Background requester observes a new managed/failed attempt | It returns zero only after proving the launcher process is alive and requested components are actively managed; diagnostic attempt `managed` alone never causes premature completion. Staged failure or bounded timeout returns nonzero with a status recovery hint. |
| Detached child publishes failure or crashes while exiting | A two-second post-exit publication grace lets the atomic attempt/locator win over PID polling, and the requester prints the exact stage, bounded reason, and exit status without declaring premature success. |
| Background mode starts Agent and Client | No terminal sidecar or stdout mirror is opened; both component streams remain available from launcher-owned journals. |
| `run --background --dry-run` | CLI rejects the contradictory request with usage exit status 64 and performs no runtime mutation. |
| Startup with a worktree-default, `user`, or explicit absolute Home | The versioned attempt preserves requested and resolved Home separately and advances through named startup stages without becoming ownership evidence. |
| Managed runtime was launched with an explicit absolute Home; later same-workspace commands omit `--home` | The validated startup locator contributes that resolved Home as a credential candidate, so status, bounded logs, restart/reload, UI, and stop discover the same group; mutation still requires the complete managed lease and live identity checks. |
| A later command supplies an explicit `--home` | Credential discovery is restricted to the resolved explicit Home; a locator or unrelated candidate cannot override the selector. |
| Active-Home locator is malformed, stale, unreadable, or belongs to another workspace hash | The candidate is ignored, no ownership is granted, and existing default discovery remains fail-closed. |
| A new `run` omits `--home` after an earlier custom-Home run | Launch resolution uses the normal checkout/worktree default and does not silently reuse the prior custom Home. |
| Spawn or readiness fails before managed | Owned process trees are cleaned; the attempt records `failed`, `cleanup`, exit status, and a bounded non-secret reason. A later same-worktree status resolves it through the validated locator even when the failed request used an explicit Home. |
| SIGINT, SIGTERM, or SIGHUP arrives after lease creation but before managed | One idempotent abort path terminates every spawned process tree, closes journals, removes the lease, records the interruption, and exits nonzero; no Agent, VM listener, supervisor, or Client remains. |
| SIGHUP arrives after managed | The controller performs its normal complete-group cleanup and removes the lease rather than orphaning children. |
| Startup-attempt locator is stale, malformed, or belongs to another workspace hash | Status reports invalid diagnostics; the record cannot select or mutate a runtime. |
| Fresh attempt remains `starting` while Agent/Client identity is appearing | Status projects `starting` plus the exact stage for at most six minutes and does not transiently claim manual/orphaned/unverifiable; mutation still requires a complete managed lease. |
| Starting attempt expires or becomes terminal | Status returns to current process/lease classification and never treats the diagnostic attempt as liveness. |
| Agent emits logger, print, stderr, or an uncaught stack before health | All bytes remain in bounded history after process exit and are available to follow readers. |
| Client emits Flutter build output, logger/debug output, print, stderr, or uncaught stack before VM readiness | One Client journal preserves the output in arrival order and its watcher can start before VM discovery. |
| History transitions to follow while output is written | Snapshot offsets prevent gaps and duplicate replay. |
| Caller candidate Agent port differs from a live Client gateway | Client logs derive Home/Agent journal identity from the selected Client launch profile and do not fall back to the VM logger. |
| Journal exceeds segment limit | Monotonic rotation retains at most four 2 MiB segments; stale journal cleanup and owner-only permissions apply. |
| Agent restart or source handoff | A generation marker separates output while the same Agent log surface continues. |
| Manual runtime logs | Existing HTTP/VM fallback works and explicitly disclaims unavailable process/build history. |
| Interactive `run all` | Current terminal mirrors Agent and accepts `r`/`R` for supervised restart plus `s`/`q` for resumable Agent-only stop; one independent terminal opens for each Client and routes Flutter `r`/`R`/`h`/`d`/`c`/`q` to the exact owned process. |
| Interactive `run client`, including adding Client to an Agent-only managed runtime | Client output remains in the invoking terminal; no second terminal opens, and the complete Flutter interactive command set is routed to the exact launcher-owned process. |
| Automatically opened Client journal terminal | The surface prints at most the latest 50 retained lines, follows new output through the complete five-minute cold-build decision, and returns to the shell only after the Client exits, detaches, fails, or is stopped; explicit `logs` history selection remains caller-controlled. |
| Agent-only or Client-only managed runtime uses `--home user` | Status, logs, stop, and the missing-component run resolve the active Home from Agent/Client launch identity and retain the same launcher lease. |
| Agent cold start exceeds 30 seconds while a Client remains active | Component start waits through the bounded three-minute startup window; the request succeeds and the Client reconnects without launcher exit. |
| Client cold desktop build exceeds 90 seconds but completes within five minutes | Launch, managed component start, source switch, rollback, and manual restoration continue waiting; the launcher does not terminate the Client or report `BUILD INTERRUPTED`. |
| A component requester deletes a completed POSIX control file immediately after atomic publication | The write remains successful because the published inode was already restricted to `0600`; the runtime supervisor remains active. |
| Add or close a second Client through an all-component request | A second Client terminal opens; closing that Client closes only its terminal and does not affect Agent or siblings. |
| macOS, Linux, and Windows terminal quoting | Adapter arguments preserve paths with spaces/quotes and never transfer child ownership. |
| Headless execution or terminal launch failure | Runtime success/ownership is unchanged and a bounded copyable log command is printed. |

The required CI matrix runs bootstrap, journal, profile, and quoting tests on
macOS, Linux, and Windows. It resolves package dependencies but does not launch a
cloud-connected runtime or send credentials/fixtures to Production. Live
Production cloud smoke remains manual and optional.

## Inventory matrix

`sanad-dev inventory` is the read-only projection used by the coordinator and
testers instead of rebuilding worktree, port, and orphan state by hand.

| Scenario | Expected result |
|---|---|
| Run `inventory` twice while another agent edits a worktree | Output changes only with real runtime state; no process is started or stopped and no file, lease, journal, or Home entry is created, modified, or deleted. |
| Inspect `~/.sanad/dev/runtimes` after any `inventory` run | Every record still exists; inventory reports orphaned records with the exact `rm -rf` command and never runs it. |
| Git not installed, or a directory that is not a Git repository | The command exits `1` with a clear message and prints no stack trace. |
| Primary checkout plus linked, detached, locked, and pruned worktrees | Every worktree is listed once with its branch (or `detached`), short HEAD, dirty count, `ahead`/`behind` of `origin/main`, derived worktree id, derived and recorded Home, and lock/prunable reason under `--all`. |
| A worktree directory was deleted but Git still lists it | The row reports `missing`, prints no dirty or tracking value, and no Git status child runs for it. |
| `~/.sanad` runtime on port 58085 plus a linked-worktree runtime | Only the `~/.sanad` row is marked `primary`; both are reported read-only with the same rows. |
| Live Agent with a live launcher lease | Class `managed`, Agent port, Agent PID with `live`, VM-service port, source commit, attached Client count and devices, lease owner and status. |
| Live Agent or Client with a stale launcher lease | Class `manual`, and the stale lease PID is named in `--all`. |
| No live Agent and no live Client | Class `stopped`, and the runtime row is omitted from the default table. |
| Lease records a Client PID that is dead while a Client with the same launcher id and nonce is alive | The Client is still attributed to its registered worktree id and is marked `lease-pid-drift`; it never disappears from the report or moves to another worktree. |
| Client without a lease | Attributed through the live Agent workspace hash or its source path, marked `unmanaged`. |
| Dev Home under `~/.sanad/dev/homes` with no matching worktree id | Reported as a `dev_home` orphan with `rm -rf <home>`; a Home whose lease is still live is never reported. |
| Runtime record for a deleted worktree | Reported as a `runtime_record` orphan with `rm -rf <record>`; a runtime that is still live for it is reported as a runtime row instead of being hidden. |
| Runtime record for another branch of an existing worktree | One runtime row for the worktree; the extra record is a stale record, never a second runtime. |
| Primary checkout after a branch switch or a detached HEAD | The worktree id and every runtime row stay `primary-<hash>`; no second record namespace appears, and no record is orphaned by the checkout. |
| Runtime record still named for a branch (`main-…`, `sanad-agent-…`) | Attributed to its worktree by workspace hash: `recorded_home` is populated, no `runtime_record` orphan is reported, and the directory is left unchanged because inventory is read-only. |
| Runtime record for a live worktree whose lease launcher is dead | Reported as `dead launcher pid <pid>` with the record path and a `sanad-dev doctor --fix` note; no process is signaled. |
| Stale `.local_gateway_endpoint.json` naming a dead PID | Reported as an `endpoint_record` orphan with `rm -f <home>/.local_gateway_endpoint.json`; a live one is never reported and its credential is never printed. |
| Worktree whose Home is an absolute `~/.sanad-test` / `~/.sanad-test-2` / `~/.sanad-test-3` path | A Test Home slot with the recorded Agent port and `running`/`stopped` state; a deleted worktree's Test Home record appears once as an orphan and never as a slot. |
| `inventory --no-size --no-remote` | Worktree disk columns read `skipped`, no pull-request lookup runs, and every worktree, Test Home, orphan, and removal verdict is still reported. |
| `inventory --json` twice on unchanged state | The document keys, `class`/`state`/`kind` values, and `summary` counters match the documented schema; only `generated_at` and live values change. |
| `inventory --json` output inspected for secrets | No token, credential header, `.env` value, or process argument vector appears; Client VM tokens are never part of the document. |
| `inventory` with no live runtime, no Clients, and no orphans | Only the worktree and runtime sections print; empty sections are hidden. |
| `inventory --all` | Every row is followed by its detail lines (full HEAD, path, tracking, Homes, lease identity, source commit, Client source, orphan target/detail/cleanup). |
| A hung or filtered Agent port | The probe ends at its deadline, the command completes, and `agent_probe_timed_out` is reported instead of blocking; runtime classes then reflect only observed evidence. |
| `inventory` on a machine with about ten worktrees and forty records | Completes well under two seconds using the prepared runtime CLI; Git and Home reads are bounded, and only loopback `/health` is contacted. The optional disk and `gh` passes are separately capped and never extend an individual probe deadline. |
| `inventory` run while no prepared runtime CLI exists | Fails with the standard `sanad-dev setup` recovery command and never bootstraps implicitly. |

### Worktree health columns

| Scenario | Expected result |
|---|---|
| Clean worktree fully merged into `origin/main`, no live runtime, no Test Home | `remove=safe` with `clean and merged into origin/main`. |
| Clean worktree in sync with its own pushed upstream while ahead of `origin/main` | `remove=safe` with `clean and pushed to <upstream>`. |
| Dirty worktree, unpushed commits, deleted upstream, locked worktree, detached HEAD, missing directory, live runtime, or Test Home | `remove=keep`, and the row names the first blocking reason in operator order. |
| `gh` reports a merged pull request for a branch with unpushed commits | `remove=safe` with `clean and merged via PR #N`, because the merge proves the work landed. |
| Worktree whose Home is an absolute `~/.sanad-test*` path | `remove=keep` with `Test Home`, even when the tree is clean and merged. |
| Primary checkout that is clean and merged | `remove=keep` with `primary checkout`; it is never a removal candidate. |
| Large worktree that exhausts the disk budget or the entry cap | `disk_scan=skipped` and no byte count; the report still completes inside its budget. |
| Worktree directory deleted while Git still lists it | `disk_scan=missing`; no size walk and no Git status child run for it. |
| Symlink inside a worktree pointing at a large tree elsewhere | The size walk never follows it; the reported size covers only real content inside the worktree. |
| Branch with no configured upstream | `upstream_state=none`, no ahead/behind, and the verdict falls back to `origin/main` evidence. |
| Branch whose configured upstream ref was deleted | `upstream_state=gone`; the verdict keeps the worktree unless `origin/main` already contains every commit. |
| `inventory` without `--pr` | `pull_request_lookup=not_requested`, no `gh` child is started, and no file is created anywhere. |
| `inventory --pr` with no `gh` on PATH | `pull_request_lookup=unavailable` with `gh is not installed`; every row is still reported and the command exits 0. |
| `inventory --pr` with an unauthenticated or offline `gh` | `pull_request_lookup=unavailable` with one bounded reason line; no credential, token, or process argument appears in the output. |
| `inventory --pr` with a `gh` child that never answers | The child is killed at its cap, the row reports `timeout`, and the command completes. |
| `inventory --pr` run twice with an unchanged branch head | The second run answers from `.sanad-dev/inventory/pr-cache.json` and starts no `gh` child, including for a cached "no pull request" answer. |
| A branch head moves after a cached answer | The cache entry is stale, so the next `--pr` run queries `gh` again. |
| Edit `.sanad-dev/inventory/pr-cache.json` to be corrupt or an unknown version | The cache is a miss, `gh` is consulted again, and the report still succeeds. |
| `inventory --json` on schema 2 | Every schema-1 key keeps its name and order, the new health and verdict keys are appended, `summary` adds `removal_safe`/`removal_keep`, and `schema` is `2`. |

## Agent supervision and restart identity matrix

The supervisor is a process owner, so each row proves it cannot become a second runtime
owner after its launcher is gone.

| Scenario | Expected result |
|---|---|
| A managed launch (`SANAD_DEV_LAUNCHER_ID` set) loses its lease file before a respawn | The supervisor prints one bounded reason naming the missing lease and exits without spawning; no child starts and no Home lock is taken. |
| A lease exists but names another launcher id, or another runtime nonce | The supervisor refuses to respawn and names the observed id/nonce; the lease is never rewritten. |
| The lease matches but its `launcher_pid` is no longer running | The supervisor refuses to respawn and names that pid. |
| The launcher dies hard and closes the supervisor's stdin pipe | EOF ends the supervisor cleanly (exit `0`) and kills the child; the supervisor does not survive as `ppid 1`. |
| A manual `fvm dart run … bin/sanad_agent.dart daemon` (no launcher identity) | Behaviour is unchanged: no lease check, no EOF shutdown, interactive keys and signals work as before. |
| A child fails every ~5.3 s | The supervisor counts consecutive failures, waits 0.5/1/2/5 s between respawns, and exits with one bounded reason after the fifth; it never restarts forever. |
| A child that ran for at least 60 s, or a clean `/restart` exit | The consecutive count resets, so a healthy runtime never accumulates its way to the breaker. |
| Inspect `<home>/logs/agent-supervisor.log` after a restart, a respawn, and a breaker exit | Exactly one line per transition (`start`, `respawn attempt=N`, `breakerExit`, `leaseMismatchExit`, `launcherExit`, `shutdown`), the file is rotated at 256 KiB with two segments kept, and stdout is unchanged. |

## Pre-restart operator checklist

Run this before **any** `sanad-dev restart agent` on a shared or primary runtime. It is the
condensed form of the incident study that produced the fixes above.

1. **Enumerate supervisors, not ports.**
   `ps -Ao pid,ppid,lstart,command | grep 'sanad_agent.dart daemon' | grep -v grep`
   Expect exactly one chain `fvm → dartvm (supervisor) → dartvm --child-process`, all
   started with the launcher. Any entry with `ppid 1` is an orphan.
2. **Stop on an orphan.** A restart releases the Home lock, and a crash-looping orphan
   retries faster than a cold start reaches it. Stop; do not restart.
3. **Prove the listener is ours.** One PID from
   `lsof -nP -iTCP:<port> -sTCP:LISTEN`, consistent with the Home's
   `.local_gateway_endpoint.json` (`pid`, `port`) and the lease's `launcher_pid` chain.
4. **Read the lease.** `<home>/dev/runtime-launcher-<port>.json`: `launcher_pid` alive,
   process identity equal to `launcher_process_identity`, `updated_at` recent.
5. **Do not detach HEAD or check out while a managed runtime is live.** The worktree id,
   and therefore the diagnostics namespace, changes mid-session.
6. **Run `setup` before a mutating command** when the wrapper reports a stale runtime;
   then re-run `status` and confirm the launcher id you are about to restart.
7. **After the restart, verify identity, not just health:**
   `/health` → `dev_launcher_id`/`dev_runtime_nonce` must equal the lease. `restart agent`
   now enforces exactly this and fails otherwise.
8. **Never delete a runtime record while any `sanad_agent` process is alive.** Records are
   evidence; `cleanup-orphans` now refuses a record whose recorded pid is running.

## Orphan cleanup matrix

`sanad-dev cleanup-orphans` is the only command that deletes dev-area orphans. It
is dry-run by default, lists every target with its action, and never signals a
process.

| Scenario | Expected result |
|---|---|
| `cleanup-orphans` with no flags | Prints the dry-run plan and deletes nothing; every listed target still exists afterwards. |
| `cleanup-orphans` with no orphans | Prints `No orphan targets found.` and exits 0. |
| `cleanup-orphans --confirm` with a deletable dev Home and runtime record | Deletes exactly those two targets, leaves every refused target untouched, and exits 0. |
| A second `--confirm` run after the first succeeded | Reports `Nothing to clean` and deletes nothing. |
| `cleanup-orphans --confirm` while the target already vanished | Reports `absent`, does not fail, and continues with the remaining targets. |
| A deletion fails (permission denied) | Reports `failed` with the error, reports the remaining targets as not attempted, stops, and returns nonzero. |
| Orphan target is the primary Home's own data (`~/.sanad/…` outside `dev/`) | Refused with `outside the sanad-dev dev area`; nothing is read or deleted. |
| Orphan target is a Test Home or anything inside one | Refused with `target is a Test Home`; the Home directory survives. |
| Orphan target is `<primary home>/dev` itself or a `homes`/`runtimes` group directory | Refused with the matching named reason. |
| Orphan target is a symbolic link, including one created after the dry run | Refused with `target is a symbolic link`; the link is never followed or deleted. |
| A dev-area parent directory is replaced by a link to another tree between the plan and the delete | The deletion re-checks containment, refuses with `refusing to delete outside the sanad-dev dev area`, and the outside target survives. |
| A live runtime or lease claims the same Home or worktree id | Refused with `live runtime (<agent port>)`; no pid is signalled. |
| A legacy-named record whose trailing hash is a live worktree's path hash | Refused with `live runtime (worktree primary-<hash>)`; the record and its pids survive. |
| A runtime or worktree appears between the dry run and `--confirm` | The confirmed run re-reads the projection first, so the new evidence is honoured and the target is refused. |
| `cleanup-orphans --json` | Prints the stable plan document (`schema`, `generated_at`, `confirm`, `dev_area`, `user_home`, `primary_home`, `summary`, `targets`) or, with `--confirm`, the same document plus `results`. |
| `cleanup-orphans --home <path>` | Usage error 64: the command targets the primary dev area and never a workspace-scoped Home. |
| `cleanup-orphans --json` inspected for secrets | No token, credential header, `.env` value, or process argument vector appears. |

## Hermetic test boundary

Ownership tests construct fake agents, clients, launch profiles, Homes, paths,
lease records, process identities, and endpoint numbers. Stop behavior receives
an injected launcher-request transport; target cleanup receives an injected
terminator. Tests assert fake calls and never invoke real process termination
or a user-owned endpoint. Inventory tests build their fake Git output, Home
trees, runtime records, and leases under `test/support/` and inject liveness,
probe, disk, and `gh` seams, so no test reads the developer's own Home, binds a
port, starts a runtime, or calls GitHub; one suite runs real
`git worktree list --porcelain` against a throwaway repository to keep the parser
honest. Orphan cleanup tests build a throwaway user home with real dev-area
entries and inject the projection and the delete seam, so a dry run, a confirmed
deletion, a refusal, and a failure are proven without touching the operator's own
records. SQLite-backed Agent tests persist a
deferred descriptor, resolve a terminal manifest once, and verify the completed
original tool result is reused.

Daemon-backed handoff tests must allocate a temporary Home and non-primary
ports. They cover one successful target start and one forced target failure
with verified rollback. Real source-switch, restart, stop, or standalone-clone
launches against the developer's active runtime remain prohibited.
