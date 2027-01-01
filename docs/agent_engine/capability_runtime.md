---
title: "Capability Runtime Architecture"
description: "Architecture of tool specifications, runtime catalog assembly, permissions, MCP, workspace/web services, skills, and platform tools."
---

# Capability Runtime Architecture

## Layers

The capability domain separates LLM-facing schemas from rich runtime metadata,
execution services, approval policy, and external catalogs:

- tool schemas describe model-visible names and JSON parameters;
- local tool specifications add source, target, availability, workspace,
  approval, and replay-safety metadata;
- the tools registry provides execution lookup and searchable catalog access;
- the per-turn runtime catalog merges built-in, workspace, MCP, skill, web, and
  explicitly supplied platform capabilities;
- permission policy gates sensitive execution and persists suspended approval;
- focused workspace/web handlers execute host operations;
- the MCP manager owns merged configuration, owner-protected credentials, real inspection, OAuth discovery/PKCE/callback lifecycle, and persistent server sessions; clients receive only redacted snapshots, opaque flow IDs, authorization URLs, and typed states.

## Per-Turn Assembly

Workspace instructions, workspace-bound tools, merged MCP state, and platform
contracts are rebuilt for each turn so mutable runtime configuration remains
current. Runtime context loads the nearest workspace contracts first, sanitizes
instruction content, omits tool inventory prose, and applies head-plus-tail
truncation under prompt budget. When no valid workspace is attached, the context
directs requests for project files, terminal commands, and file tools that are
not offered to the workspace control in the upper-left corner.
Date/time belongs to the engine's volatile prompt tier rather than workspace
context.

## Tools

Built-in tools implement one execution boundary with optional `ToolContext`.
Replay safety is explicit metadata and defaults to unsafe. Read-only searches
may opt into restart replay; file mutation, shell execution, scheduling,
delegation, and permissioned platform actions remain unsafe unless their exact
contract proves otherwise.

**Tool families.** The registered catalog covers workspace file operations,
shell execution, web search and fetch, image inspection (`view_image`) and
user-facing picture showing (`show_image`, same scope and authorization, no
model vision, pixels never sent to the model), the
off-by-default trial image generation tool (`generate_image`), long-term memory,
interactive user questions, schedule management, and the three owner-only
user-secret tools described below. `generate_image` enters the catalog only
when `IMAGE_GENERATION_TRIAL` is true and a signed-in Codex instance resolves a
binding; its defaults are `low`/`square`, it asks once through
`PermissionManager` in default mode (`full_access` runs without asking), returns
text then one image block stored through `ToolResultMediaStore`, and is never
restart-replay-safe. See
[Image Generation Runtime](../technical/image_generation_runtime.md). Platform tools
(`system_screenshot`, `system_mouse`, `system_keyboard`) register only when the
device enables computer use, `host_capability_discovery` is offered only to a
local-owner turn without a Direct host shell, and `delegate_task` is present in
the tree but not registered while it remains paused.

Workspace file operations are implemented by focused read/write/edit/search
handlers. `file_edit` supports single find-and-replace (`old_string`/`new_string`)
and atomic multi-chunk replacements (`edits`). Multi-chunk edits validate all chunks,
verify uniqueness unless `replace_all` is set, and reject overlapping ranges before
modifying the file on disk; non-overlapping matches are applied in reverse order
(bottom-to-top) to preserve preceding text offsets and line positions. The result
payload reports `numEdits` plus `editStartLines` (per-chunk start lines aligned with
the `---`-separated hunks in `patch`) so presentation layers can position each chunk
without guessing. Paths are
canonicalized before host access. Targets inside the selected workspace execute
directly; targets outside it execute directly only in `full_access` mode, while
`default` mode suspends the turn for user approval. Remembered grants are scoped
by tool plus canonical target. Approval cards expose only the action and canonical
path, while durable checkpoints retain the original arguments required to resume
safely. External results use absolute paths and internal results remain
workspace-relative. Recursive glob/grep discovery omits common generated, cache,
build, and dependency trees such as virtual environments, `site-packages`, `.next`,
`dist`, and `target`. A candidate that passes binary sniffing but cannot be decoded
as UTF-8 is skipped without failing the whole search. Shell execution follows
host-native command semantics, enforces workspace/path and permission policy,
applies a bounded timeout, bounds stdout and stderr while streaming, and terminates
the command process tree where supported. Child processes are not trusted to emit
valid UTF-8: malformed byte sequences are replaced during bounded decoding rather
than escaping the tool future and terminating the Agent daemon.

Workspace `full_access`, durable grants, execution mode and host discovery are
read from the Agent's private policy store, never from workspace files. A shell
command runs on the backend selected by that policy at each execution: Direct
Developer runs on the host with the inherited developer environment minus Sanad
credentials, and Protected fails closed because no isolated backend ships yet.
`file_read` and `search_grep` redact project `.env` values. The typed
`host_capability_discovery` tool is offered only to local-owner turns that lack
a Direct host shell. See
[Execution Trust and Permission Authority](../technical/execution_trust_and_permission_authority.md).

User secrets are one owner-only tool `system_secrets`, offered only on a turn
with stamped `owner` authority and taking `action`: `list | request | save |
delete`. `request` suspends the call on a Client form that collects values
outside the conversation (sharing the durable checkpoint path of
`system_ask_user` through `InteractiveUserInput`, and keeping the Plan 84
`system_request_secret` tool name in its checkpoint and request payload so
existing Clients and saved checkpoints keep working), `list` returns names
only, `save` stores a value from a file (`value_file` only; an inline value is
refused) after an approval card; an absolute path such as one in the system
temporary folder works with or without a workspace, the file holds only the
value, and after a successful store the tool deletes it only when the resolved
path lies inside the system temporary folder (the result reports whether it did),
and `delete` removes names after an explicit approval.
The model receives names and an outcome, never a value, and uses a stored name
only through `shell_execute` `secrets`.

## Deferred Tool Discovery

The per-turn tool payload is bounded by deferring the tools a turn does not need
up front. Deferral is decided by tool source: `mcp_server` (connector) and
`plugin` tools are deferred, and every other tool — workspace file operations,
shell, web, image, secrets, schedules, memory, skills, platform tools, and the
discovery bridges themselves — stays in the payload. A turn therefore transmits
the core set plus three bridges, however many connectors are configured.

The three cooperating bridges are model-visible tools:

- `tool_search` finds deferred tools by keyword, or by a full namespaced name
  such as `mcp__github__create_issue`. It returns names, owner, category, and a
  short purpose, never schemas.
- `tool_describe` returns one tool's JSON schema and purpose, which is what the
  model needs to build a valid call.
- `tool_call` executes one deferred tool with an arguments object shaped by that
  schema and returns the tool's real typed result.

Search without describe is inert, and describe without call cannot run
anything, so the three exist together and no subset is sufficient.

Retrieval ranks candidates and admits a result only when the query's most
selective (rarest) token matches. A query about something no connector provides
has no matching token and admits nothing; a query that mixes one rare word with
common ones returns the rare word's tools instead of every tool the common words
touch. Results are capped at eight by default and twenty-five at most, and the
catalog is name sorted, so identical input always produces byte-identical output.

The model is told what exists before it searches. `tool_search`'s description
carries a listing of the deferred tools — name sorted, bounded at forty entries
and 1,200 characters with one `+N more` marker — so a deferred tool is never
undiscoverable while the payload stays bounded. The listing is projected from
the registry's current deferred set whenever the bridge spec is read, so it names
exactly what that turn withheld regardless of when its bridge registered.

A connector that is removed or disabled stops naming its tools on the next turn.
The registry never unregisters a live tool, so `McpRuntimeManager.listToolSpecs`
— the same per-turn answer the turn registers connector tools from — is recorded
as that turn's connector offering, and the deferred listing, the search index,
`tool_describe`, `tool_call`, and call resolution all stop serving a connector
tool outside it. A call to a withdrawn or disabled connector tool fails closed
with a typed `permission_denied` refusal naming the tool and connector, never
`not_found` — whether the turn registered it before narrowing or withheld it
before registration — and refusing opens no connector connection. Ordinary
unknown names still answer `not_found`, and a plugin tool is never withdrawn
because no runtime manager owns it.

The payload array has one order, and the projection owns it rather than
registration: `payloadTools` returns names ascending with the three bridges
closing the array, and the deferred listing in `tool_search` is derived from the
current deferred set rather than a registration snapshot. The same tool set
therefore transmits the same bytes after a restart, after a shuffled assembly
order, and after a connector joins the session. That is what keeps a provider's
cached request prefix valid across those events.

A model that emits a deferred tool's own name is routed through `tool_call`
instead of failing lookup: the executor resolves every call through the registry
and rewrites a deferrable target into the bridge arguments. The bridge then runs
the target's own `executeResult` with the caller's `ToolContext` unchanged
(tool-call identity, cancellation, image support) and catches nothing, so schema
checks, `PermissionManager` approval, suspension for a prompt, and typed results
are the direct-call path rather than a parallel copy of it. A refusal or a
connector that vanished between turns fails the same way it does on a direct
call. Unknown, unavailable, non-deferrable, and reserved targets fail closed with
a typed error before the target is touched.

`tool_search`, `tool_describe`, and `tool_call` are reserved names. Registration
refuses any connector, plugin, or skill tool that claims one, and refuses a
bridge that declares a different name than it registers, because a tool that
answered to `tool_call` would receive the arguments of every deferred call. The
two lookups are parallel safe; `tool_call` is not, because the wrapped tool's own
concurrency is unknown. A bridge call is restart-replay safe only when the
wrapped tool is, which the executor takes from the model-emitted target name.

## Tool Groups

A device and each of its workspaces can switch a whole tool family off. The Agent
declares ten agent-owned groups (`files`, `shell`, `web_search`, `computer_use`,
`planning_memory`, `skills`, `interaction_secrets`, `host_platform`, `discovery`,
`other`) and derives membership from the live tool specification, never from a
Client-side list. The same versioned `tool_groups` block is stored twice: the
global baseline in the Agent Home's settings, and one workspace's narrowing in
its settings document. Effective state is the baseline narrowed by the
workspace, so a workspace can only take capability away.

`LocalRuntimeCatalog` returns only allowed tools, and `ToolsRegistry` plus
`ToolExecutionCoordinator` refuse a blocked name, so a group that is off reaches
neither the model-facing payload nor execution. Skill loading and connector
execution are enforced at their own owners as well. Connectors keep their own
per-server `enabled` and `disabledTools` state; the tool documents only add a
narrowing and never rewrite connector configuration. That narrowing is
two-level: a connector can be switched off whole, and one of its tools can be
switched off inside it, in either scope. `McpRuntimeManager.executeTool` is the
executor boundary for both, refusing a narrowed connector tool before it opens
or reuses a connection and naming the tool and connector in the denial.
[Workspace Tool Control](../technical/tool_groups.md) owns the design,
protocol, and surface rules.

The policy and the deferred path compose in one direction. A tool whose group is
switched off is withheld from the payload *and* absent from the deferred set, so
the deferred path can narrow what the model sees but never resurrect what was
disabled: `tool_search` does not list it, `tool_describe` and `tool_call` refuse
it with the same named permission denial the executor reports, and a call by its
own name is refused by policy instead of being wrapped for the bridge. A
disabled connector tool follows the same rule even when the turn withheld it
before registration: `tool_search` withholds it, `tool_describe`, `tool_call`,
and the direct-call rejection refuse it with named `permission_denied`, never
`not_found`, and the refusal makes zero connector calls. Switching a group or
connector tool off therefore stays effective whether the model reaches the tool
directly or through discovery.

## Tool Output Budgets

The engine tool-execution boundary applies a provider-neutral output guard after
every built-in, workspace, MCP, platform, or future registered tool returns and
before emitting completion events, writing checkpoints, or appending model
history. One result is limited to 50,000 characters and the aggregate results
from one tool-call batch are limited to 100,000 characters. Truncation preserves
head and tail content and includes original and omitted character counts.

Producer-side limits remain necessary where post-return truncation would be too
late to protect daemon memory. Shell streams retain bounded head/tail windows;
file reads enforce 2,000-line and 50,000-character pages with continuation
metadata; grep clamps result/context counts, individual lines, and accumulated
content. Model-visible schema maximums are advisory, while the corresponding
runtime clamps are authoritative.

Oversized raw results are not persisted as workspace-readable artifacts. Sanad's
workspace reader intentionally cannot access daemon-private temporary storage,
and silently writing result files into a user workspace would violate the
non-mutating behavior expected from read-only tools.

## Permissions

Permission policy combines workspace rules with once, session, and workspace
user decisions. Before a sensitive call waits for approval, the manager writes a
durable suspended checkpoint containing enough identity and tool context for
restart. A resumed decision is reapplied before execution; a once decision uses
a one-shot bypass to avoid immediately prompting again. Concurrent authorization
checks are serialized FIFO per session so the client and durable session state
never have more than one unresolved interactive permission request for that
session. Each queued check re-evaluates current policy when it reaches the front,
while checks from different sessions remain independent. Daemon-backed E2E
verification drives a parallel external-file-read batch through the authenticated
local socket and requires each permission response before the next request is
emitted.

## MCP and Skills

MCP settings merge user and workspace scopes. Enabled stdio, SSE, and
streamable-HTTP servers use persistent managed sessions with per-connector
configuration fingerprints for tool-spec caching and reconnect/retry after
connection loss. The turn catalog and the workspace MCP coordinator share one
runtime manager: removing or revoking one connector invalidates only its cached
offering, and a stale pooled connection is reconnected once before that
connector is omitted, so every other connected connector stays in the deferred
catalog for new sessions without a daemon restart. The daemon remains the
source of truth for snapshots and mutations exposed to clients.

MCP configuration management is local-only while the remote-management
security review remains open. The cloud adapter rejects remote list, inspect,
save, delete, and whole-config replacement requests before shared bridge
dispatch. This admission boundary does not alter per-turn catalog assembly:
servers configured by the local user remain available for tool discovery and
execution in both local and cloud-origin turns.

Skills are discovered and loaded by the runtime skill registry. Product skills
share the repository's `.agents/skills/` source with development skills; a
selective manifest chooses which complete packages are converted into
compressed Dart data and compiled into the single Agent executable. On first
run, or after the compiled bundle revision changes, the daemon reconciles those
packages into `<SANAD_HOME>/skills/`. An unchanged start reads only the small
managed-state revision and does not walk or hash skill directories. The bundle
currently carries `skill-creator`, `find-skills`, `agent-browser`,
`sanad-orchestrator`, `sanad-planner`, `sanad-delegate`, `delegate-task-supervisor`,
and `sanad-setup`. A manifest skill may declare an `exclude` list (for example the
supervisor's `test` and `evals` folders) so its own test fixtures stay out of the
compiled bundle.

The lifecycle manager records the origin hash it installed. It updates or
removes only content that still matches that origin, preserves collisions and
user-modified packages as user-owned, and respects a user's deletion. Package
replacement uses a staged directory and recoverable backup, while recursive
delete requires a canonical strict child of Sanad Home. Reconciliation failure
does not advance the bundle revision and does not prevent daemon startup.
Source, standalone, worktree, and test runs use the same manager and differ only
by their active `SANAD_HOME`.

The state file (`skills/.sanad-managed.json`, `schema_version: 1`) also records
`bundle_generation`, a monotone integer the generator raises from the present
generated file: changed content becomes that file's number plus one and
unchanged content keeps it, so it is never typed by hand. The revision is a
digest and has no order, and the app version cannot separate two builds of one
version, so the
generation is the only value that tells a build whether the state was written
by a newer one. A build whose generation is lower changes nothing in the skills
folder, keeps the state file as written, and prints one line saying so. Equal
numbers with different revisions still reconcile when each build starts; the
number cannot tell those builds apart. A missing, non-integer, or non-positive
field reads as generation `0` without dropping the recorded skill ownership.
A matching revision restores the generation without scanning skill folders;
a different revision reconciles normally. An already-released binary without
the guard can still overwrite bundled content and drop this field when it
rewrites state. An interrupted run clears the revision, but the generation
still fences out older builds that have the guard.

To deliberately downgrade, stop both builds, back up the state file, and edit
`<SANAD_HOME>/skills/.sanad-managed.json` to remove only the
`bundle_generation` property (leave valid JSON). Start the intended older
build first. Keep the `skills` entries and folders intact: the normal
reconciliation can then downgrade unmodified managed skills while preserving
user edits and deletions.

A successful `skill_load` result contains one source-path header followed by
the original skill Markdown; model-visible results omit duplicated input,
frontmatter, provenance, and shadowing diagnostics. The user-scope registry
reads `<SANAD_HOME>/skills` before compatibility roots. Workspace roots retain
higher precedence. The client does not inspect skill files to determine runtime
availability.

### Third-party skill installs

`sanad skills` is the CLI surface for user-installed skills; it is not the
product bundle lifecycle. `add` fetches a public GitHub repository as a
`.tar.gz` over HTTPS (no `git` binary and no credentials) or reads a local
directory, then discovers either a root `SKILL.md` or `skills/<name>/SKILL.md`.
When `--sub-path` is given with a pinned commit (`--ref` as a 40-character
commit SHA), `add` fetches only that subtree from that commit instead (directory
listings through the GitHub contents API and file bytes through
raw.githubusercontent.com), so the whole repository archive is not downloaded;
installs without `--sub-path` and non-commit refs keep the archive path. Scoped
fetches apply the same safe-path validation, entry count, and extracted-byte
bounds as archive installs.

The installer writes `<SANAD_HOME>/skills/<name>`. Passing the shared
`--workspace <path|name>` option instead targets `<workspace>/.sanad/skills/<name>`,
which is one of the workspace roots the registry already scans. The value may be
a directory or the name of a registered workspace. The archive reader
rejects absolute paths, `..` segments, links, and payloads beyond its size caps
before anything is written; installation is staged and renamed, and an existing
skill is never replaced without `--force`. A `SKILL.md` whose declared `name`
contradicts its directory is rejected.

Provenance is recorded per skills root in `.sanad-skills.json`, deliberately
separate from the product-owned `.sanad-managed.json`. `remove` and `update`
operate only on entries in that file, so bundled packages and hand-copied skills
are never deleted or overwritten by this command.

The daemon is not involved in the install itself. Because the skill registry
scans these roots per request, an installed skill becomes available on the next
turn without a restart, and bundled reconciliation leaves user-installed
packages untouched.

Installation, updates, and removal enforce strict destructive path and content
safety boundaries. `remove` validates package names, rejects symbolic links,
and verifies through link resolution that targets are strict descendants of the
active skills root. `update` inspects the on-disk directory digest against the
recorded provenance digest, preserving local modifications and skipping updates
unless `--force` is supplied. Staged content is scanned before activation for
credential paths, piping remote content to shells, encoded execution, exfiltration,
destructive filesystem operations, permissive chmod, instruction overrides, and
secret-harvesting phrasing; flagged packages are refused unless explicitly permitted
via `--allow-flagged`, and the screening verdict (`clean` or `flagged`) is recorded
in provenance. Publishers may declare authorized remote hosts in `SKILL.md` frontmatter
under `metadata.allowed_remote_exec`. For host-scoped rules (`remote-exec`, `encoded-exec`,
`exfiltration`), findings are suppressed when all URL hosts on the matched line are covered
by that file's declaration (exact domain and subdomain match, e.g. `example.com` covers
`cdn.example.com`). Lookalike suffixes, userinfo tricks, IP literals, bare localhost,
relative paths, and undeclared hosts remain blocked. Rules that are not host-scoped
(credential paths, destructive filesystem commands, chmod 777, instruction overrides,
secret harvesting) are never suppressed. Packages passing solely through declared host
allowances record the distinct verdict `allowed` and their declared host list in provenance.

### External least-effort skill manifest

`agent/external_skills.json` is the tracked source of external skills that roles
load from Home instead of bundling. Each entry records `id`, `source`
(`owner/repo`), `tag`, `commit`, `sub_path`, `license`, `license_file` (one
repository-root legal file or a list of them), `recipe`
(the link to this section), and the `roles` list that loads the skill.

Install one entry on a machine with the existing installer:

1. Read the values from the entry and confirm the tag resolves to the recorded
   commit: `git ls-remote https://github.com/<owner>/<repo> 'refs/tags/<tag>^{}'`
   (or the tag ref itself for a lightweight tag) equals `commit`.
2. Run `sanad skills add <source> --skill <id> --ref <commit> --sub-path <sub_path>`
   and pass one `--license-file <path>` for every path declared by the entry's
   `license_file` (a single string or a list), with no `--force` and no
   `--allow-flagged`. With a pinned commit and `--sub-path`, the installer
   fetches only that subtree (see "Third-party skill installs" above) instead
   of the whole repository archive. Pass `--home <dir>` when the entry must
   stay in project-local untracked storage instead of the user's Sanad Home
   (Graphify uses `<sanad root>/refrence_projects/.tools/graphify-home`).
3. The installer fetches every declared `--license-file` from the same pinned
   commit and keeps it beside the installed skill directory as
   `<SANAD_HOME>/skills/<id>.<file>` (for example `ponytail.LICENSE`,
   `graphify.NOTICE`), never inside it, so the installed skill digest stays
   unchanged for `update`. No manual copy is needed.

The installed provenance in `.sanad-skills.json` records the source, the commit
as `ref`, the sub-path, the declared `license_files`, and the scanner verdict.
The upstream skill is never edited or copied into the repository.

The local test queue keeps the integration branch's code graph current with
that same pinned tool: after a green landing advances its target checkout, it
persists the green result first and refreshes `graphify-out/` in the checkout
the successful fast-forward advanced (code only, one rebuild at a time, bounded
and best-effort, verifying the checkout identity and artifact tree under the
lock and the exact-commit `built_at_commit` stamp after) so task worktrees cut
from the head reuse an exact-commit graph. The queue never installs the tool; a
missing prerequisite is a warning.
[docs/qa_maintenance/local_test_queue_qa.md](../qa_maintenance/local_test_queue_qa.md)
owns the verification matrix.

### Repository skill roles manifest

`agent/skill_roles.json` is the tracked record of which roles load each repository
skill (D35). It uses the same manifest-entry shape as `agent/external_skills.json`:
`schema_version: 1` and a `skills` list with one entry per `.agents/skills/<id>`
folder, each recording `id`, `source` (`.agents/skills/<id>`), and the `roles`
list agreed with the owner. A repository skill folder always has exactly one
entry; a skill no role loads is removed rather than kept unrecorded.
`agent/bundled_skills.json` remains product-only and carries no `roles` field,
because bundled skills are end-user product features. The coordinator's roles
table lists every skill of each role, each brief carries that role's load-first
block taken from the table, and the supervisor refuses a brief without it while
checking the table against these records (D59).

## Platform Tools

Platform-provided tools are explicit, turn-scoped contracts. Their specifications
retain platform source and execution target metadata. Invocation and result
travel through canonical platform call/result protocol and are never executed
as local daemon implementations.
