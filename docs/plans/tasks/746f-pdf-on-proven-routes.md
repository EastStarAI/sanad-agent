---
title: "746f: PDF on routes proven with the agreed accounts"
status: "Not planned"
parent_plan: docs/plans/746-models-and-providers.md
depends_on: "746e (resolver and the shared canSendPdf predicate; phase 6, low priority)"
base_branch: plan/746-models-and-providers
merge_into: plan/746-models-and-providers
size: M
weight: 5
estimate_time: 4h
estimate_lines: 440
estimate_rationale: "M by one attachment path on the proven routes plus destination checks and the resend measurement; weight 5 by the data-leaving boundary, under 8 because only the agreed accounts' routes are adapted."
---

# 746f — PDF on routes proven with the agreed accounts

> **Not planned: links by decision.** The owner decided (card 822) that a
> picture goes with its pixels and its link, and every other file only as a
> link. A PDF never leaves as a file, so nothing below will be built and the
> unused `canSendPdf` predicate was removed. The text stays as a record.

## Goal

A PDF attachment is sent as a file part only where 746e's predicate says the
model, the adapted wire and the destination all prove support, starting with the
routes the agreed accounts can prove — OpenCode Go and the OpenAI API. Every
other route keeps today's `file://` link with tool guidance and uploads nothing.

## Locked decisions and scope

- Today no PDF leaves: only PNG/JPEG/WebP/GIF parts are admissible and
  everything else is disclosed as a link
  (`agent/lib/engine/adapters/user_attachment_wire_discloser.dart`,
  `attachment_store.dart` sniffs `%PDF-`).
- Routes in scope: only those provable with the agreed accounts (OpenCode Go's
  declared models on their routed wires, OpenAI API Chat Completions / Responses
  shapes); standalone Anthropic and every other route stay deferred.
- The destination is named before any upload, including on a route change or a
  recovery; a changed destination refuses the upload. Link-only acceptance
  proves **no raw upload**, not that a tool reads a scanned code via the link.
- Pre-upload checks use proven byte bounds and clear provider errors; no
  encrypted-PDF parsing unless route evidence requires it.
- Count how many times one PDF is re-sent across history and compaction before
  release and record the measurement.

## Invariants

- No PDF part on custom, local, Codex OAuth, standalone Anthropic, or a route
  the build does not adapt.
- A file over the proven bound is refused with a reason; it is never truncated
  or silently turned into a link.
- The link path keeps working with tools and stays byte-identical on unproven
  routes.
- Errors are sanitized; file content and internal paths never enter logs.

## Gates

### G0 — Evidence and announced routes

- [ ] Record pinned route evidence (part shape, byte bound, destination check)
      for OpenCode Go and OpenAI API only; announce nothing else.

### G1 — Send path

- [ ] The attachment partition admits a PDF only when 746e's predicate returns
      known-true for the resolved model, wire and destination.
- [ ] The adapted adapters send the file part; all others keep the exact
      disclosure line.
- [ ] Failed pre-upload checks and provider refusals surface sanitized causes
      and upload nothing; a bounded payload gate rejects an oversized request
      before send.

### G2 — Destination and recovery

- [ ] Destination is resolved and shown before upload; a change of provider or
      route between resolution and send refuses; recovery never re-uploads a PDF
      to a destination other than the authorized one.

### G3 — Cost measurement

- [ ] Count PDF inclusions across two turns with a synthetic long history and
      compaction; record the count in the task evidence and the plan's open
      point; no caching design is invented here.

### G4 — Evidence and close

- [ ] Live with the agreed accounts: the artificial scanned PDF carrying a code
      is answered on each announced route, with the captured request part as
      proof.
- [ ] Link-only acceptance shows no raw upload on an unproven model or wire.
- [ ] Tests: predicate parity with the badge; unproven route keeps the exact
      disclosure text; renamed non-PDF still sniffs correctly; refusal cases send
      nothing; changed destination refuses; oversized payload refused before
      send.
- [ ] `multimodal_tool_results_and_view_image.md` and `provider_protocol.md` updated.
- [ ] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Success test scenario

1. Attach an artificial scanned PDF carrying a code on an announced route: it is
   answered and the captured request shows the file part.
2. Attach the same PDF to an unproven model: the request carries the existing
   link line, no upload is observed, and the link path behaves as today.
3. Attach a PDF over the proven bound: a visible refusal appears and no request
   leaves.
4. Change the provider after resolution: the upload is refused and nothing is
   sent.

## Definition of Done

- `fvm dart analyze` clean in `agent/`; focused tests green through
  `sanad-dev test`; size-ratchet guards green.
- Graphify refreshed when the pinned tool is current.
- Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
