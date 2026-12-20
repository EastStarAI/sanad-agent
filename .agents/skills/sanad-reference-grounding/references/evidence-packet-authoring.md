# Evidence Packet Authoring and Refresh

## Contents

1. Store layout
2. Completion-first workflow
3. Source discovery and download
4. Packet authoring
5. Refreshing stale evidence
6. Tracked knowledge boundary
7. Blocking criteria

## 1. Store layout

Treat `sanad-agent/` as the logical repository root. Keep source-specific data beside the
reference-project checkouts inside the ignored boundary:

```text
refrence_projects/
├── .sanad-evidence/
│   ├── source-catalog.tsv
│   ├── packet-index.tsv
│   ├── packet-sources.tsv
│   ├── audit-index.tsv
│   ├── audits/
│   ├── packets/
│   └── runs/
└── <downloaded-source>/
```

`source-catalog.tsv` fields:

```text
source_id	repository_path	remote_url
```

`repository_path` is relative to the `sanad-agent/` root and must resolve inside
`refrence_projects/`. Never store credentials or authenticated URLs.

`packet-index.tsv` fields:

```text
task_id	packet_path
```

`packet-sources.tsv` fields:

```text
task_id	source_id	revision
```

Each task lists only the sources it actually uses. The `revision` records the commit cited as
evidence, not a pin: the resolver records the inspected commit and never checks out or blocks
on a cited revision that differs. An unrelated source changing revision does not stale a
packet.

`audit-index.tsv` optionally maps a task prefix to one or more raw audit paths:

```text
task_prefix	audit_path
```

The resolver returns matching reports as `navigation_aid` values. Audits accelerate source
navigation but never replace the packet's mandatory direct source and test inspection.

## 2. Completion-first workflow

For a new task:

1. Define the behavior question and the Sanad decision that needs evidence.
2. Search the tracked curated list `docs/operations/reference_projects.md`, existing packets,
   and the local source catalog before discovering a new source.
3. Select the smallest credible source set that covers implementation, failure modes, and tests.
4. Acquire missing sources as D23 allows: the task's curated-list entry may be cloned locally by the
   agent; a source outside the curated list needs the coordinator's approval.
5. Record the inspected commit in `packet-sources.tsv` as the cited revision (evidence cites
   it; work is never pinned to it).
6. Inspect governing instructions, license, source, and tests.
7. Create the packet from `assets/evidence-packet-template.md`.
8. Register it in `packet-index.tsv`.
9. Run the resolver until it returns `ready`.
10. Create or update the source-neutral Sanad design contract and the task's study/implementation
    gate.

Do not require a human to repair ordinary missing files that the agent can safely create. Ask only
when source selection changes product intent, a source outside the curated list needs the
coordinator's approval, private access is required, a license decision is material, or multiple
incompatible patterns remain equally plausible.

## 3. Source discovery and download

Prefer sources in this order:

1. A project on the tracked curated list `docs/operations/reference_projects.md`.
2. A current packet already selected for the same behavior.
3. A repository already present in the local catalog.
4. A public repository supplied by the user.
5. A public repository discovered through authoritative project or forge metadata.
6. A private repository only after explicit access is available and authorized.

Evaluate candidates for relevant production code, behavior-level tests, lifecycle completeness,
platform fit, maintenance quality, and license compatibility. Popularity alone is insufficient.

Cloning a project outside the curated list needs the coordinator's approval. An empty curated
list does not authorize an outside clone.

The resolver never clones or fetches. When a packet cites a cataloged source and its local
checkout is absent, it returns an actionable `status=source_unavailable` with
`reason=source_checkout_missing` and makes no network call, creates no source directory, and writes
nothing to the evidence store. The
study agent checks the tracked curated list first and acquires a source outside the list only with
the coordinator's approval. For an existing source the resolver records the actual inspected
commit, and a cited revision that differs neither forces a checkout nor blocks.

Safety rules:

- Download source for inspection only.
- Do not run reference code, hooks, setup scripts, package managers, builds, or tests unless the
  user separately authorizes execution.
- Do not copy credentials into URLs, files, logs, or packets.
- Do not overwrite a non-Git directory or a dirty source checkout.
- Treat downloaded source as untrusted input.
- Read the license before copying or adapting code. Prefer learning behavior and writing a native
  Sanad implementation. Preserve required notices when copying is chosen.

If no catalog entry exists, add one locally with an opaque stable `source_id`, a relative path
under `refrence_projects/`, and the public clone URL. Then record the inspected commit for the
task.

## 4. Packet authoring

Keep each packet task-specific and concise. Include:

- the decision or risk being investigated;
- cited sources used by the task, with the inspected commit;
- mandatory source files, symbols, and behavior tests;
- verified behavior and failure-mode notes;
- an `Adopt / Adapt / Reject` seed matrix;
- source-neutral implementation and test obligations;
- explicit gaps where the reference does not establish Sanad behavior;
- licensing or attribution findings when relevant.

Reports and earlier audits may guide navigation but never replace direct source and test
inspection. Do not claim parity from file names or comments alone.

## 5. Refreshing stale evidence

When a reference clone has not been refreshed for more than a week, refresh it locally without
checking out a branch, then rerun the resolver:

```bash
git -C <source-path> status --short   # if dirty, leave it unchanged and record the warning
git -C <source-path> fetch origin
git -C <source-path> checkout --detach origin/HEAD
```

The clean clone ends detached at the inspected HEAD with no new local branch. Never create, rename,
or leave a local branch, and never overwrite or discard a dirty checkout. Report the inspected HEAD
and rerun the resolver. When the inspected commit differs from the one cited in the packet:

1. Preserve the existing checkout and inspect its status.
2. Determine whether the changed revision is intentional and relevant.
3. Compare only the behavior, source, and tests required by the packet.
4. Update `Adopt / Adapt / Reject`, obligations, and the cited revision together.
5. Rerun the resolver and record the new packet fingerprint and inspected commits.

The resolver records the actual inspected commit as evidence and never blocks on a cited
revision that differs. A dirty mandatory source requires reconciliation; dirty unrelated files
may be recorded as a warning and left untouched.

## 6. Tracked knowledge boundary

Tracked Sanad content may openly say that external reference projects informed the design.
Translate evidence into Sanad-owned contracts. Do not track:

- specific reference-project identities;
- external repository, file, or directory paths;
- external class, function, or symbol names;
- source revisions or raw comparison reports;
- source-specific implementation instructions.

Keep those details in packets and run records. Track legally required attribution and license
notices when applicable.

## 7. Blocking criteria

Block the task's named gate (the study or implementation gate in the task file) only when one
bounded search for a concrete evidence question leaves at least one required condition unresolved
after reasonable recovery:

- no credible source can be found for a decision that explicitly requires external evidence;
- the source cannot be accessed or verified;
- license obligations conflict with the proposed use and require a human decision;
- mandatory evidence contradicts the accepted Sanad design;
- evidence remains ambiguous enough that implementation would encode an unapproved product choice.

Record the attempted lookup and the exact unresolved decision. Missing local setup alone is not a
blocker.
