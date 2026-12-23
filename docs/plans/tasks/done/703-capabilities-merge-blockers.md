---
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 130
estimate_time: 4h
estimate_rationale: "M by six independent review blockers across one Client and three Agent owners plus tests; weight 5 by six red-to-green gates and two analyzers."
---

# Capabilities Merge Blockers (Card 74)

## Goal

The finished capabilities and connectors plan can land on `main` without losing a
credential, hiding a workspace, dropping a Client command, or honouring a stale
OAuth or connector decision.

## Locked decisions and scope

- The plan is accepted; this task repairs review findings only and does not
  reopen a product decision.
- Two reviews named the same credential blocker
  (`sanad_settings_store.dart` cleanup); the coordinator checked the other
  accepted findings in the code and they are in scope:
  1. Credential cleanup prunes credentials a pending workspace migration may
     still import.
  2. A new Client with an older Agent hides the custom connectors that
     `list_mcp_servers` still serves when `list_connector_catalog` is
     unsupported.
  3. Three CLI tests assert a listing contract `main` no longer prints.
  4. Connector enablement compares names case-sensitively while the effective
     server merge is case-insensitive.
  5. Discovered OAuth authorization/token endpoints are not scheme-checked,
     the Client opens any scheme, and an error callback is handled before its
     state is checked.
  6. A partial connector save drops `resourceIndicatorsSupported`.
- Least code: reuse the existing owners. No new store, table, command, or wire
  field.
- Out of scope: the Figma catalog entry and its registration name (owner
  decision), and the reviews' `Follow-ups` items that the coordinator did not
  accept into this task.
- Ceiling: 130 net production lines. Above it, stop and report before writing
  more.
- No runtime is started, no sign-in is opened, and no secret is read or printed.

## Gates

### G0 — Task record
- [x] This task file is written and committed.

### G1 — Credential cleanup keeps what a pending migration may import
- [x] Red test first, on an existing Home and an unopened workspace whose
      legacy connector document still references vault credentials.
- [x] Removing an unrelated connector does not delete those credentials.
- [x] When it cannot be known that no document still needs a credential, the
      credential is kept: a leftover is acceptable, a lost sign-in is not.
- [x] The fix is at the owner in `sanad_settings_store.dart`.

### G2 — New Client, older Agent
- [x] Red widget or controller test first: `list_connector_catalog` fails while
      `list_mcp_servers` succeeds.
- [x] Custom connectors stay visible and manageable; only the catalog part is
      unavailable, and the error view is not shown for a catalog-only failure.
- [x] New visible text goes through the localization files in English and
      Arabic.

### G3 — CLI listing tests follow main
- [x] The three failing cases in `agent/test/cli/mcp_list_command_test.dart`
      assert `main`'s command output.
- [x] The command itself is unchanged.

### G4 — Connector name identity
- [x] Red test first: a connector the global document disables stays disabled
      when a workspace names it with another letter case, for offering and for
      execution.
- [x] The name is normalized in one place in `tool_group_policy.dart`, the same
      way `readEffectiveMcpServers` merges names.

### G5 — OAuth endpoint trust and callback state
- [x] Red test first: a discovered authorization or token endpoint that is
      plaintext HTTP on a non-loopback host is rejected where
      `registrationEndpoint` is validated; loopback HTTP stays allowed.
- [x] Red test first: the Client opens an authorization address only when its
      scheme is `http` or `https`.
- [x] In the callback listener, the returned state is checked before an error
      callback is interpreted.

### G6 — Partial save keeps the RFC 8707 decision
- [x] Red test first: a partial save of a connector whose stored document says
      `resourceIndicatorsSupported: true` keeps it.
- [x] `workspace_mcp_coordinator.dart` preserves it like the other daemon-owned
      OAuth fields.

### G7 — Merge and verification
- [x] Latest local `main` merged into the branch.
- [x] The tests named here, the settings migration tests,
      `agent/test/guards`, and both analyzers rerun together through
      `sanad-dev test`, with durations recorded; no whole suite.
- [x] Owning docs updated only where they are now wrong.
- [x] This task file moved to `docs/plans/tasks/done/` and indexed in
      `docs/llms.txt`.

## Round 2 gates

The critic's remaining points are settled by decision card 74 and, for the
plain-http question, by decision card 258: plain http sign-in stays allowed, so
nobody loses what works today. The Figma entry stays untouched.

### G8 — Cleanup is old-entry-only, never a vault sweep
- [x] Capture the references of the entry stored before the mutation in the
      edited scope; after a successful write, subtract every reference the
      resulting Home connector documents still name and delete only what is
      left.
- [x] Delete the vault enumeration, the migration-marker veto, and the
      sweep-only code and tests; cleanup reads documents raw (no read-time
      migration) and fails closed when a document cannot be read.
- [x] Removing, replacing, or resetting a credential never deletes a reference
      another Home connector document still names, and never overwrites a
      shared old reference in place (refresh rotation keeps its in-place
      update).

### G9 — One OAuth trust rule in the Agent (decision card 258)
- [x] One condition in one place: an endpoint the user typed keeps http on any
      host, and a saved refresh token URL keeps working; a discovered address
      (issuer metadata, authorization, token, registration) is plain http only
      on loopback or on the host of a connector the user typed as http.
- [x] An https connector never falls back to an http address.
- [x] Redirects are refused, so none is followed to a host that fails the
      rule.
- [x] No migration of saved settings, and no new error text beyond one
      bounded message naming the address and that HTTPS is needed.

### G10 — The Client launches web addresses only
- [x] The manual add-server flow hands the platform browser only an http or
      https address, as the connectors tab already does.

### G11 — Deferred
- [x] The wrong-state callback keeps listening (follow-up), unchanged here.

### G12 — Verification and delivery
- [x] Latest local `main` merged; the changed test files of both packages,
      `agent/test/guards`, and both analyzers run with durations.
- [x] The two MCP documents updated.
- [x] No net production growth over `5b1c5c90`: 183 lines accepted by the coordinator (Round 2 measured +52 net: 250 added, 198 deleted).
- [x] Committed locally; Round 2 appended to the report.

## File size ratchet (round 3)

- [x] `client/lib/features/home/presentation/screens/home_screen.dart` 1019 → 991 lines: the
      Ctrl+F/Cmd+F search shortcut moved to `conversation_search_panel.dart` as
      `ConversationSearchShortcut` and `openConversationSearchShortcut`.
- [x] `client/lib/features/mcp/presentation/screens/connectors_tab_screen.dart` 1028 → 996 lines:
      the write-scope policy moved to `presentation/widgets/connector_write_scope.dart` as
      `ConnectorWriteScope`.
- [x] `client/lib/features/conversations/presentation/bloc/conversation_input_cubit.dart`
      1034 → 935 lines: the suspended-request answers moved to
      `bloc/conversation_input_suspended_answers.dart` as
      `ConversationInputSuspendedAnswers`.

## Acceptance criteria

- [x] Given a legacy workspace connector document that was never imported,
      when an unrelated connector is removed, then every `mcp-secret://`
      reference in that document still resolves.
- [x] Given an Agent that does not answer `list_connector_catalog`, when the
      Connectors tab loads, then custom connectors from `list_mcp_servers` are
      listed and their detail, enable, tool, and remove actions work.
- [x] Given `sanad mcp list` on an empty, populated, or malformed Home, then its
      tests assert the sentences and table `main` prints.
- [x] Given a global document that disables `GitHub`, when a workspace names
      `github`, then the connector is not offered and its tools do not execute.
- [x] Given discovery that advertises a plaintext non-loopback authorization or
      token endpoint, then the flow refuses before any request carries a
      credential.
- [x] Given an authorization address that is not `http`/`https`, then the
      Client does not hand it to the platform.
- [x] Given an error callback with a foreign state, then the flow does not
      treat it as this flow's refusal.
- [x] Given a connector saved with `resourceIndicatorsSupported: true`, when a
      tool toggle saves it partially, then the stored value is still true.
- [x] Both analyzers are clean and every named focused test passes.

## Definition of Done

- [x] Each gate is red first, then green, with the evidence recorded here.
- [x] `fvm dart analyze` in `agent/` and `fvm flutter analyze` in `client/` are
      clean.
- [x] Net production lines stay at or under the ceiling: 183 lines accepted by the coordinator (Round 2 is +52).
- [x] Committed locally; no push.
- [x] Task file moved to `done/` and `docs/llms.txt` updated.

## Live re-verification (2026-12-22)

`live-74` re-ran the connector scenarios on this merge branch and found two
Client/Agent gaps that this record now covers: a post-sign-in form save dropped
the stored OAuth client identity and endpoints, so the Agent could not refresh
and exposed no tools; and a refused OAuth start rendered only a transient toast.
Both were repaired on `merge/546-on-main` with red-first tests. A custom OAuth
server still has no catalog-style sign-out; 546g scoped revocation to catalog
entries, so that is reported rather than repaired.

## Critic decision, round 3 (2026-12-22)

The critic held card 74 for one narrow Agent repair round and kept the partial-save
fix and the Client refused-start panel/retry reset. Binding decision
(`critic-74-oauth-scope/DECISION.md`), ceiling +80 net production lines across
`61166d207`, `9161573e9` and this round:

- Ref-free drafts: one check after parsing, before Save/Test inherit or resolve
  anything (new names included), reusing `_secretRefsOf`; revocation submits the
  ref-free snapshot instead of its vault handles.
- Identity gate on inheritance: stored credentials and omitted OAuth fields are
  inherited only while resource address, token address, transport and sign-in kind
  match (command kept). A change keeps the draft's new settings and completion
  metadata, never the stored refs or omitted grant state. Tool selection and
  protocol inheritance stay independent; the HTTPS downgrade rejection and the
  post-write cleanup stay.
- Tests: ref-free ordinary drafts, omitted vs explicit-null token address,
  changed-address Save/probe, fresh completion metadata, rejected legacy/nested
  refs on existing and new names. Docs: the narrower rule in the MCP contract and
  the MCP configuration page.

Not in scope: STDIO argument edits retaining stored secret env, custom-server
sign-out discoverability, rename semantics, URL normalization.

## Round 6 gate - span-union redaction (critic-74-redactor/CRITIC.md)

Binding design: detect every rule on the original text, union intersecting spans
transitively, render each union once with the leftmost hit's safe label and legacy
mask. Neither a shared pattern set nor another pass order is acceptable.

- [x] Recognize both parents' shapes (main's 12-character GitHub rule with its
      boundary, the branch's longer source-host rule including GitLab, AWS, and
      the expanded assignment/flag rules); no hybrid threshold.
- [x] Table cases red first with exact input -> output: header vs GitHub/AWS
      prefix, flag vs assignment, JSON string boundary, isolated mask formats;
      every existing sample of both parents retained.
- [x] Linear-time check: long no-hit/near-miss and dense overlapping input,
      trailing context preserved, one pass and one buffer.
- [x] Redactor tests, the suites that pin a masked form (runner, request dump,
      provider, recovery, schedule, notification), analyzer; local commit.

## Round 7 gates (review r3 + live rows 3-5)

- [x] Redactor, both blockers of review-74-merge-r3: restart a rule inside its
      own hit (`pre x-api-key: x-api-key: sample post`, `token=token= sample`),
      and stop at a quote only when it closes a JSON string
      (`{"token":"--token=abcd,tail","ok":true}` stays valid JSON,
      `--token="sample"` is masked again). One table test holds the reviewer's,
      the critic's, and both parents' samples.
- [x] Live row 3: a saved sign-in belongs to the address it was given for;
      compare where the token is attached (file, CLI, and form at once), treat
      another address as not signed in, and drop any form-path check this makes
      unnecessary.
- [x] Live row 3 / Edit form: "Save changes" with a changed address must save,
      or say in one localized line what is missing.
- [x] Live row 4: a server whose sign-in metadata points to a bad host shows one
      short localized message (English and Arabic), never the raw error chain.
- [x] Focused tests, both analyzers, durations; merge main only if it moved;
      local commits, no push, no runtime.
- [x] Final critic, redactor: the quoted arm stops at a quote only when it opens
      the next JSON member (`(?!\s*,\s*"(?:[^"\\]|\\.)*"\s*:)[^"]*`); the bare arm
      is unchanged, and the accepted compact-spelling limit is recorded as a
      shortcut comment rather than pretending to be a general JSON lexer.
- [x] Final critic, OAuth resource: the parsed absolute HTTP(S) URI with a host
      and no fragment, serialized as `Uri.toString()`; no origin, slash, or query
      fallback.
- [x] Final critic, completion: the flow's resource is carried on the grant and
      compared with the parsed server address (`serverUrl`/`url` precedence); a
      mismatch or non-OAuth config is rejected before any save or vault write,
      and only the approved value is persisted as `oauth.resourceUrl` with the
      fresh token set - no inherited references or expiry.
- [x] Final critic, Save and Test: both draft spellings (`oauthResourceUrl` and
      `oauth.resourceUrl`) are stripped before parsing; same-identity saves and
      probes keep the stored binding with its references, a changed identity
      keeps neither, and a draft cannot inject the binding.
- [x] Final critic, use: one exact-URI predicate gates configured status, token
      attach, and refresh; `_sameOrigin` and the issuer/token heuristic are
      deleted. A missing, invalid, or mismatched binding is
      `authorization_required` with no attach, refresh, backfill, or purge, and
      refresh repeats the stored URI when indicators are enabled.
- [x] Final critic, evidence: five named red tests (redactor table, connector
      completion, save inheritance, attach predicate, refresh); focused suites
      and both analyzers green with durations; local commit only.

Closing evidence (2026-12-23): the redactor gates were met by the span-union
design and its table and linear-time tests (`agent/test/core/secrets_redactor_test.dart`),
accepted in the final review with the compact repeated-header limit as recorded.
The live rows passed on a Test Home: bad metadata address in English and Arabic,
address change with a fresh sign-in, agent restart, return to the first address,
and one tool switched off and on. After an approved sign-in the form saves by itself.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 106.6 | 43.0 | seat wait, rework round, unclassified | 3 attempts; route terminal-only; seat wait 7.1m; rework round 32.8m; unclassified 3.1m |
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 204.5 | 103.8 | provider limit or slowness, seat wait, resources or environment, rework round, unclassified | 9 attempts; route terminal-only; cause blocked; route terminal-only; cause retrying; route terminal-only; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 0.8m; seat wait 1m; resources or environment 0.3m; rework round 99.2m; unclassified 2.6m |
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 44.6 | 2.4 | provider limit or slowness, rework round, unclassified | 2 attempts; cause retrying; cause retrying; cause retrying; route terminal-only; cause retrying; cause retrying; route terminal-only; provider limit or slowness 1.3m; rework round 0.3m; unclassified 0.8m |
| reviewer r1 [review-74-merge] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 3.7 | 0.0 | - | route terminal-only |
| reviewer r2 [review-74-merge] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 2.0 | 9.6 | rework round | route terminal-only |
| reviewer r1 [review-74-oauth-fixes] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 13.1 | 0.0 | - | route terminal-only |
| reviewer r2 [review-74-oauth-fixes] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 2.1 | 32.5 | rework round, unclassified | route terminal-only; rework round 32.2m; unclassified 0.3m |
| reviewer r3 [review-74-oauth-fixes] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 3.6 | 34.3 | rework round | route changed from 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol to a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol; route terminal-only |
| reviewer r1 [review-74-merge-r3] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 0.5 | 3.3 | provider limit or slowness | route terminal-only |
| reviewer r2 [review-74-merge-r3] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 6.9 | 0.2 | rework round | route changed from a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol to 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol; route terminal-only |
| reviewer r3 [review-74-merge-r3] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 3.7 | 50.3 | rework round, unclassified | route terminal-only; rework round 49.8m; unclassified 0.5m |
| reviewer r4 [review-74-merge-r3] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 5.2 | 41.6 | provider limit or slowness, rework round, unclassified | cause retrying; cause retrying; cause retrying; cause retrying; route changed from 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol to a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol; route terminal-only; provider limit or slowness 1m; rework round 40.2m; unclassified 0.4m |
| reviewer r1 [review-74-edit-address] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 9.4 | 2.0 | provider limit or slowness, unclassified | cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 1m; unclassified 1m |

Estimate vs actual: time 240m vs 705.3m wall; lines 130 vs 54492; weight 5 vs -; review rounds 10
