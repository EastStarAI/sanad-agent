---
title: "1175: Notification policy (seen, asks, one entry per item)"
description: "Implement docs/product/notification_policy.md on Agent and Client with compatibility for older peers (Cards 686, 740, 732)."
status: done
current_gate: "G4"
base_branch: main
merge_into: main
size: L
weight: 8
estimate_lines: 1200
estimate_time: 240m
estimate_rationale: "Wire-additive Client/Agent reports, dispatcher timing, Client visibility owner and native push identity across four gates."
---

# 1175 — Notification policy

## Gates

### G1 — Agent policy
- [x] One shared constants owner for section 9 values (presence proof 1 min, escalation 90 s, title wait 3 s, pre-alert visibility wait 1 s) — `notification_policy_constants.dart`.
- [x] Dispatcher selects last-used device first, holds the 90 s escalation, delivers immediately to all when the first device is detached or unknown, and accepts per-item seen / no-longer-seen reports behind an additive capability — `notification_dispatcher.dart`, `notification_policy.dart`, `notification_policy_v1`.
- [x] Result items end by seen; asks hold the timer when seen, and leaving or seen-device disconnect restarts the normal path; ask ends by answer, cancel or expire.
- [x] Result title waits at most 3 s then uses the available title, reads a fresh title at the 90 s step, and result body is the first readable sentence (secrets redacted before sentence splitting, bounded, fallback fixed copy); no new user-visible text — `notification_reply_excerpt.dart`, `notification_copy.dart`, `work_notification_producer.dart`.
- [x] Red-first and table-driven Agent tests cover section 6; focused tests pass — `notification_policy_cases_test.dart` (33 tests), `notification_policy_section6_test.dart` (9 rows), visibility probe tests, notification suites pass; analyzer clean.

### G2 — Client owner
- [x] One Client owner evaluates seeing an item from window/lifecycle, end-of-list (`conversation_tail_follow.dart` `isAtBottom`) or visible ask card, and last interaction (1 min proof), continuously with an injected clock — `notification_seen_owner.dart`.
- [x] Client reports only seen/no-longer-seen changes and last-used device, never raw activity; local display and mobile foreground use the same answer — `notification_policy_reporter.dart`, `notification_display_policy.dart`, `mobile_foreground_policy.dart`.
- [x] Remove `_pendingResultSessions` and report-on-leaving workaround; fix restore-without-action, `_agentForSession` across two Agents, and the stale native comment.
- [x] Red-first table-driven Client tests cover section 6; focused tests pass — `notification_seen_owner_test.dart`, notification suites (all passing), guard suites pass; analyzer clean.

### G3 — One entry per item
- [x] Push identity of results uses the relay collapse key on iOS as Android does since `edc5da91c`; relay and gateway unchanged.
- [x] Withdrawal removes socket and push copies of results on both phones; `removeMatchingDeliveredAsks` removes result copies by explicit identity and keeps terminal whole-session sweeps asks-only.
- [x] Red-first tests cover both phones; focused tests pass — display matrix and mobile push tests pass, all notification suites (412) pass, guard suites pass; analyzer clean.

### G4 — Compatibility and docs
- [x] Additive capability-gated fields/commands; an older Client or Agent known to be older keeps section 10 behavior without showing an error.
- [x] Protocol §7, `mobile_push_delivery.md`, feature `AGENTS.md`, `settings_hub.md` and policy links/Status updated; both analyzers, focused tests and both guard suites pass.

### Round 2 review fixes
- [x] Hover counts as desktop interaction; explicit open/send always report device used; passive interaction reports again after another device's last-used handoff (`notification_interaction_reporter.dart`, `notification_seen_owner.dart`, `notification_dispatcher.dart`).
- [x] Legacy `conversation_opened` and user-message admission apply only to known older peers (`socket_conversation_client.dart`, `session_query_handler.dart`, `gateway_manager.dart`).
- [x] Silent pre-alert visibility question to connected policy-capable Clients (1 s alongside title wait), first seen stops the alert, Client displays nothing (`notification_dispatcher.dart`, `notification_service.dart`, `notification_visibility_query.dart`).
- [x] Only an ask's temporary seen withdrawal keeps identity reusable (a result's seen withdrawal retires it); seen set resumes only when last seeing device leaves/disconnects; timeline end starts unknown and unsent seen reports retry once when ready (`notification_seen_owner.dart`, `notification_policy_reporter.dart`).
- [x] Unknown/unreported origin fans out immediately while known older origin keeps origin-first; secrets redact before sentence split and underscore identifiers survive emphasis stripping (`notification_dispatcher.dart`, `notification_reply_excerpt.dart`).

## Acceptance Criteria

- [x] Each policy table row in section 6 has one table-driven test per side.
- [x] No non-generated `lib/` file exceeds 1000 lines; no new user-visible strings beyond body/title rules.
- [x] Older review points are fixed: restore without action is not seen by itself, `_agentForSession` resolves the owning Agent across two Agents, stale comment removed.
- [x] One local commit per gate, no push, no attribution lines; `REPORT.md` written and tree clean.

## Definition of Done

- [x] G1–G4 implemented and committed locally; analyzers, focused tests, guards and plan checks green.
- [x] Policy text unchanged except Status and links, the requested round-2 visibility constant/reason and restart known-limit line, and the round-3 older-peer/cold-cache clarification; docs match the shipped behavior.
