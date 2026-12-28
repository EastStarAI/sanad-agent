---
title: "Workspace File Content Reading"
description: "The bounded, caller-authorized workspace file reader: trust inputs, static confinement, admitted jobs, limits, paging and revision, redaction and refusal rules, and the written limits."
---

# Workspace File Content Reading

## Purpose

`WorkspaceFileContentReader`
(`agent/lib/interfaces/runtime/workspace_file_content_reader.dart`) returns one
workspace file as bounded text for a Client-addressable command. It is the only
content path for that command: it never goes through the model's `file_read`
tool, its permission mode, its approval flow or its external-root grant. The
gateway command that carries it is owned by task 727.

The Files tree names entries relative to the same canonical workspace root
(a registered symbolic link is resolved), so a file opened from the tree, from
a conversation tool row, or requested by this reader carries one
workspace-relative name, and a `..` name is never produced or accepted.

## Caller authority

A read is authorized from the transport identity only - the stamped
`CommandAuthority`, the envelope's device id and the session named by the
envelope:

1. the authority must be `owner`; an unverified transport is refused; a missing
   `request_id` is refused so the reply stays correlated; a managed or remote
   (cloud) caller must also pass the cloud admission the other workspace
   commands use (device, correlated request id), then the same checks below;
   the signed-in owner's phone Client can already run a turn on the session,
   so this opens no new authority;
2. the envelope's device id must be present and belong to the daemon's accepted
   device ids (the device is not bound to the connection, so any admitted id of
   this daemon passes), otherwise the read is refused as absent or wrong-device;
3. the caller session must exist and be bound to a registered workspace id -
   the same id the request names. An execution-root identity (`exec_root:<path>`)
   is refused as ambiguous because it is a path identity, not a registered
   workspace;
4. the workspace id must resolve through the daemon's trusted-workspace lookup
   to a root that canonicalizes. Explicit registration by the owner in the
   Client or CLI is the trust decision; there is no second trust flag.

An unknown id, missing folder or unreadable root is `workspace_unavailable`.
The legacy migration registers the workspace path of the owner's own earlier
sessions (`migrated_session`). The Agent already works in those folders for the
owner, so these records count as registered and `WorkspacePolicyStore.resolveBinding`
is the lookup 727 uses. There is no
fallback to the workspace record's path, model policy or turn state, and no
approval or session mutation.

## Static confinement

The wire path is workspace-relative. Before any bytes:

- the path is refused when it is empty, contains NUL, is absolute or rooted
  (POSIX, UNC or Windows drive), carries a drive prefix, or contains a `..`
  segment;
- every component below the canonical root is checked with
  `followLinks: false`: a link is refused, intermediate components must be
  directories, the last must be a regular file (a FIFO, socket or device is
  `not_a_regular_file`);
- the walked path is canonicalized before open and must stay inside the
  canonical workspace root;
- the canonical target is refused as `protected_path` if it is within the
  workspace's `.sanad` or a canonical protected root (default: Sanad state
  home). Sanad creates managed workspaces under the identity Home's `workspaces`
  directory. When identity and state share a Home, only files strictly inside an
  authorized workspace strictly below that canonical directory are exempt from
  the state-home refusal. The managed directory itself, other state directories,
  `.sanad` metadata under the managed directory, and other protected roots are
  not exempt. The refusal checks fold case; the exception uses exact canonical
  paths so a case-variant sibling on a case-sensitive volume cannot qualify;
- one best-effort recheck after the read compares the resolved path and the
  size, modification and change time of the file; a visible difference is
  refused.

## Admitted jobs

One admitted job owns one file handle from open through the `finally` close, and
at most `maxConcurrentReads` jobs run at once. A read that arrives when all slots
are busy is refused `busy`; there is no waiter queue.

The deadline covers the whole job - lookups, stat, open, read, recheck and close
- measured from the call. A job that outlives it replies `timeout`, but its slot
stays held until the job actually settles and closes its handle. A late error is
drained and a late result is never delivered.

The read is bounded by the admitted size: at most 10 MiB is ever requested, a
short read or a detected size change is `file_changed`, and a filesystem failure
becomes a typed `io_error` without content, path or metadata. Reader refusals
expose a code only; the transport owns any user-facing wording.

## Limits

| Limit | Value | Owner |
|---|---|---|
| Actual read ceiling | 10 MiB (a larger file is refused `too_large`, never partially trusted) | `WorkspaceFileContentPolicy.maxReadBytes` |
| Page lines | 2000 | `WorkspaceFileContentPolicy.maxLines` |
| Characters per line | 2000, then clipped with a marker | `WorkspaceFileContentPolicy.maxLineChars` |
| Page output | 50000 characters | `WorkspaceFileContentPolicy.maxOutputChars` |
| Deadline | 10 s per read (constructor default) | `WorkspaceFileContentReader.deadline` |
| Concurrency | 4 reads (constructor default) | `WorkspaceFileContentReader.maxConcurrentReads` |
| Wire reply text | 128 KiB of JSON-encoded UTF-8, trailing lines trimmed | `WorkspaceCommandHandler.maxWireContentBytes` |

## Paging and revision

Offsets are zero-based logical lines. `next_offset` is present only when more
lines exist and always advances; a page cut by a cap reports `truncated` while
`clipped_lines` counts long lines shortened by the per-line cap, so the two are
never confused. Lines are produced lazily and the page stops at its first
lookahead line, so a page never materialises the whole file's line list. The
model tool and this reader share the same line rules:
`extractLines` keeps the model's exact output including the total line count,
while `extractPage` skips that count.

`revision` is the path plus size and the full Dart `FileStat` precision of the
modification and change times of the file the
page was read from; a request that carries `expected_revision` is refused
`stale_revision` when the file moved on.

## Redaction and refusals

The shared env redactor processes the whole file once per page, before slicing,
so multiline state crosses page boundaries. The admitted input stays capped at
10 MiB.

- A project environment file (`.env`, `.envrc`, `*.env`, `.env.*`, exact
  templates exempt) is redacted with the shared `ProjectEnvRedactor` before
  paging; names and comments stay visible, and a multiline quoted value is
  redacted on every line it spans, across pages.
- Known credential files are refused by name, suffix or fixed OS location
  (`.ssh`, `.gnupg`, `.aws/credentials`, `.docker/config.json`, `.kube/config`,
  key stores, `id_*`, `*.pem`, `*.key`, ...), and so is any admitted text
  carrying a `-----BEGIN ... PRIVATE KEY-----` marker anywhere in it. These are
  known-secret rules, not an assurance that arbitrary text contains no secret,
  and they belong to this viewer only: the model's `file_read` is unchanged.
- Text must be strict UTF-8. Malformed UTF-8, a NUL anywhere, or a
  control-heavy leading sample makes the file binary: it is reported as a state
  with empty content and nothing is paged.
- Refusals are typed codes with no content and no file metadata. Content is
  never logged, persisted or published to history.

## Remaining risk

The reader serves the owner on his own Agent, locally or from his signed-in
cloud Client. Its protection is static
confinement - workspace-relative path, no symlink or reparse component, special
files and protected Agent roots refused, canonical containment - plus one
best-effort change check before a page is returned. There is no
operating-system-bound open (`O_NOFOLLOW`/`openat` is not exposed by Dart on
macOS, Linux or Windows, and this feature adds no FFI and no package) and no
snapshot guarantee. Hard links, and swaps made by a program with the owner's
own rights, are a written limit rather than a defended boundary:

- A program running as the owner can swap a path between the last check and the
  read; the best-effort path/stat recheck sees only visible changes, so a swap
  that happens and is reverted inside the window is undetected.
- A hard link inside the workspace to content outside it is served: its path is
  inside the workspace even though the data is shared.
- An in-place overwrite that keeps size and timestamps can slip past the
  revision and growth checks; a page is never claimed to be a snapshot.

Revisit if less-trusted local writers become in scope, or if Dart exposes a
no-follow open.

## Verification

`agent/test/interfaces/runtime/workspace_file_content_reader_test.dart` covers
caller refusals, a registered-untrusted workspace refused before any file I/O,
table-driven traversal/rooted/drive-relative paths, out-of-workspace symlink
files and ancestors, special files, protected state through a canonical alias,
managed reads (first page, later page, refresh) through a symlinked Home ancestor,
and refusals for split state, other protected roots, metadata, credentials,
and registration at or above the managed directory,
the over-cap refusal before open, the exact admitted read, short reads, growth
during a read, a post-open failure, a slow open that keeps its slot until it
closes, bounded jobs, paging, revision refusal, caps, binary states, multiline
`.env` redaction across pages, a private-key marker beyond the leading sample
and malformed or late-binary input. The model tool's own path stays covered by
`agent/test/capabilities/file_read_handler_test.dart`.

## Client direct read (card 493, task 829)

The desktop Client reads a workspace file straight from the disk when the
selected Agent passes `isSameMachineAgent`
(`client/lib/features/devices/domain/same_machine_agent.dart`) and the workspace
root the Agent reported (tree `rootPath`, else session `workspace_path`) exists
as a directory on the same machine (`WorkspaceFileContentSource` in
`client/lib/features/right_panel/domain/workspace_file_source.dart`). Phone,
web, a remote Agent, a missing root and every direct failure keep this Agent
reader as the only path, and the tree always comes from the Agent.

The direct reader
(`client/lib/features/right_panel/domain/local_workspace_file_reader_io.dart`,
behind the `dart.library.io` conditional import in
`local_workspace_file_reader.dart`) mirrors this reader's ceilings and page
bounds so the viewer behaves the same, refuses `..`/absolute/drive/UNC names,
symlink components, `.sanad` and the Sanad home, compares resolved real paths
with folded case on macOS/Windows/Linux, and opens the file, admits the statted
size, reads and rechecks path and stat so the check and the read concern the
same file. The same written limits apply: no no-follow open, hard links inside
the workspace, and owner-rights swaps. Credential/key/`.env` rules live in the
Agent source only; the Client cannot change or import them, so it mirrors them
in `client/lib/features/right_panel/domain/workspace_file_sensitivity.dart` as a
classification that only forces the Agent path, and
`client/test/guards/workspace_secret_rule_parity_guard_test.dart` parses the
Agent's own source files and fails when the two rules differ.
