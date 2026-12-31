---
title: "746e: Model input kinds resolver and supported-here badge"
parent_plan: docs/plans/746-models-and-providers.md
depends_on: "746a (phase 6 with 746f, low priority)"
base_branch: plan/746-models-and-providers
merge_into: plan/746-models-and-providers
size: M
weight: 5
estimate_time: 4h
estimate_lines: 420
estimate_rationale: "M by one resolver owner that also exports the send predicate and a visible badge; weight 5 because a wrong kind changes how a file is sent, under 8 because image handling already resolves through the same owner."
---

# 746e — Model input kinds resolver and supported-here badge

> Card 822: a PDF never leaves as a file and 746f is not planned. Every mention
> below of a send predicate or a 746f send path is superseded; the kinds and
> their badge remain.

## Goal

One resolver owns what a model accepts — images, PDF, audio, video — from
explicit override, curated declaration, endpoint metadata and models.dev /
account catalog, preserving today's image precedence; a **supported here** PDF
badge uses the same model, wire and destination predicate 746f sends with.

## Locked decisions and scope

- The resolver lives here, not in 746a, and is the only owner of input-kind
  answers (`agent/lib/core/provider_runtime/route_capability_resolver.dart` is
  the present image owner to preserve).
- A kind is known-true, known-false or unknown; only known-true may authorize
  sending that kind.
- The exported predicate for PDF is the same check the send path uses: model
  declaration **and** adapted wire **and** destination; the badge and the send
  cannot disagree.
- The Client model list shows known kinds as neutral badges (en/ar); an unknown
  model shows none; no wire payload changes here.
- Never from a model name, suffix or family.

## Invariants

- Image input and image generation never imply each other.
- An unknown kind is never rendered as supported.
- Provider instance UUID, template and endpoint never select intrinsic model
  facts.
- Existing image-support answers match the pre-change fixtures exactly.

## Gates

### G0 — Discovery

- [x] Read the current resolver, `models_dev_service.dart`
      (`supportsImageInputSync`, the chat filter) and the Client model-list
      widget; record how the OpenCode Go catalog carries `modalities.input`.
      Record: the resolver resolved image only, in tiers override → cached
      endpoint metadata → `ModelsDevService.supportsImageInputSync` (with
      `evidenceSource` naming the tier); `supportsImageInputSync` reads the
      hydrated models.dev cache (exact model key, then grounded aliases,
      cross-vendor consensus); the chat filter is
      `ProviderAbility.mayOfferForChat` in the model-snapshot projection; the
      Client model list is
      `client/lib/features/conversations/presentation/widgets/conversation_input/model_picker_dialog.dart`.
      The OpenCode Go catalog fixture (`opencode-go.models.<id>` in
      `agent/test/engine/adapters/projection_fixtures.dart`) carries
      `modalities: {input: [...], output: [...]}` per model entry, e.g.
      `['text','image','pdf']`; an entry without `modalities` establishes
      nothing. The same `modalities.input` shape is read from cached endpoint
      `model_metadata`.

### G1 — Resolver and predicate

- [x] `ModelInputKinds` for one route and model returns image, pdf, audio and
      video each as known-true, known-false or unknown, from explicit override,
      curated declaration, endpoint metadata, then models.dev / account catalog
      `modalities.input`.
- [x] (Superseded, predicate removed.) One exported
      `canSendPdf(model, wire, destination)` predicate powers the
      badge and the 746f send path; nothing else may decide it. No route is
      adapted today, so it answers false for every wire; 746f turns a route on
      after its adapter sends the PDF file part, by checking model PDF support
      and the proven `(wire, destination)` pair in this predicate.

### G2 — Badges

- [ ] The model list and selection views show known kinds as neutral en/ar
      badges; unknown shows none; badges change no selection or default.

### G3 — Evidence and close

- [x] Tests: a catalog fixture with `pdf` modalities yields pdf for exactly
      those models; models.dev yields its kinds; an unknown model is unknown; a
      name containing "vision", "pdf" or "image" grants nothing; image
      fixtures unchanged; badge and send predicate agree.
- [ ] en and ar screenshots of the model list badges attached for owner review.
- [x] `docs/technical/multimodal_tool_results_and_view_image.md` and the
      provider protocol doc updated.
- [ ] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

Note: the Client model-list projection carries no input-kind field yet; it is
left to the badge part (G2), which owns the Client field and its rendering.

## Success test scenario

1. With the OpenCode Go catalog fixture loaded, models declaring PDF show the
   PDF badge; others do not; the badge predicate and the send predicate agree.
2. A model in models.dev with image input shows image; a model absent from
   every source shows no badge.
3. Renaming a fixture model to include "vision" adds no badge.

## Definition of Done

- `fvm dart analyze` clean in `agent/`, `fvm flutter analyze` clean in
  `client/`; focused tests green through `sanad-dev test`; size-ratchet guards
  green.
- No request payload changed by this task.
- Graphify refreshed when the pinned tool is current.
- Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
