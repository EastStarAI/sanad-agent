---
title: "Workspace File Content Reading"
description: "The bounded, caller-authorized workspace file reader: trust inputs, root-bound open, limits, paging and revision, redaction and refusal rules, and the remaining swap risk."
---

# Workspace File Content Reading

## Purpose

`WorkspaceFileContentReader`
(`agent/lib/interfaces/runtime/workspace_file_content_reader.dart`) returns one
workspace file as bounded text for a Client-addressable command. It is the only
content path for that command: it never goes through the model's `file_read`
tool, its permission mode, its approval flow or its external-root grant. The
gateway command that carries it is owned by task 727.

## Caller authority

A read is authorized from the transport identity only - the stamped
`CommandAuthority`, the device bound to the connection and the session named by
the envelope:

1. the authority must be `owner`; an unverified transport is refused;
2. the caller device must be present and belong to the daemon's accepted device
   ids, otherwise the read is refused as absent or wrong-device;
3. the caller session must exist and be bound to a registered workspace id -
   the same id the request names. An execution-root identity (`exec_root:<path>`)
   is refused as ambiguous because it is a path identity, not a registered
   workspace;
4. the workspace record must exist, its folder must be available, and its root
   canonicalizes.

A missing workspace record, a missing folder or an unreadable root is
`workspace_unavailable`. No model or turn state is consulted, no approval is
raised and no session state is written.

## Root-bound open

The wire path is workspace-relative. Before any bytes or metadata:

- the path is refused when it is empty, contains NUL, is absolute or contains a
  `..` segment;
- every component below the canonical root is checked with
  `followLinks: false`: a link is refused, intermediate components must be
  directories, the last must be a regular file (a FIFO, socket or device is
  `not_a_regular_file`);
- a path whose first segment is `.sanad`, or that resolves under one of the
  protected roots (default: the Sanad state home), is `protected_path`;
- the resolved path must equal the walked path and stay inside the root,
  immediately before the open and again immediately after it;
- size, modification time and change time must be identical before and after
  the open, and again after the read; a difference is `file_changed`.

## Limits

| Limit | Value | Owner |
|---|---|---|
| Actual read ceiling | 10 MiB (a larger file is refused `too_large`, never partially trusted) | `WorkspaceFileContentPolicy.maxReadBytes` |
| Page lines | 2000 | `WorkspaceFileContentPolicy.maxLines` |
| Characters per line | 2000, then clipped with a marker | `WorkspaceFileContentPolicy.maxLineChars` |
| Page output | 50000 characters | `WorkspaceFileContentPolicy.maxOutputChars` |
| Deadline | 10 s per read (constructor default) | `WorkspaceFileContentReader.deadline` |
| Concurrency | 4 reads (constructor default) | `WorkspaceFileContentReader.maxConcurrentReads` |

The read loop reads fixed 64 KiB chunks and checks the deadline between them. A
chunk still in flight at the deadline is handed to its lease: the file handle is
closed and the concurrency permit released only when that I/O settles, so a
timeout never accumulates abandoned reads. Waiting for a permit also counts
against the deadline.

## Paging and revision

Offsets are zero-based logical lines. `next_offset` is present only when more
lines exist and always advances; a page cut by a cap reports `truncated` while
`clipped_lines` counts long lines shortened by the per-line cap, so the two are
never confused. `revision` is the path plus size, modification and change time
of the file the page was read from; a request that carries `expected_revision`
is refused `stale_revision` when the file moved on.

## Redaction and refusals

- A project environment file (`.env`, `.envrc`, `*.env`, `.env.*`, exact
  templates exempt) is redacted with the shared `ProjectEnvRedactor` before
  paging; names and comments stay visible.
- Known credential files are refused by name, suffix or fixed OS location
  (`.ssh`, `.gnupg`, `.aws/credentials`, `.docker/config.json`, `.kube/config`,
  key stores, `id_*`, `*.pem`, `*.key`, ...), and any text carrying a
  `-----BEGIN ... PRIVATE KEY-----` block in its leading bytes is refused too:
  a filename rule alone is not a guarantee.
- A binary file is reported as a state with empty content; nothing is paged.
- Refusals are typed codes with no content and no file metadata. Content is
  never logged, persisted or published to history.

## Remaining risk

The reader serves the owner on his own Agent. Its protection is static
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
caller refusals, symlink swaps, traversal, special files, protected state, file
growth, paging, revision refusal, caps, binary, `.env` redaction, credential
refusal, deadline with no abandoned read and bounded concurrency. The model
tool's own path stays covered by
`agent/test/capabilities/file_read_handler_test.dart`.
