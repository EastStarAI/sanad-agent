---
base_branch: main
merge_into: main
size: S
weight: 1
estimate_lines: 25
estimate_time: 20m
estimate_rationale: "S by one classifier predicate, one extended classification test and one doc clause; weight 1 because the phrase is known and no new surface or decision changes."
---

# Task 715 — A connection that ends during the handshake is a network failure (card 299)

## Goal

A provider call whose connection ends during the TLS handshake is classified
`networkError`, so the card-237 retry ladder runs instead of the turn parking as
`unknown`; a certificate failure, also a `HandshakeException`, stays
`tlsCertificate`.

## Locked decisions and scope

1. The live string `HandshakeException: Connection terminated during handshake`
   is the defect. `_isNetworkFailureBody` owns it with one narrow phrase
   (`terminated during handshake`), never a broad `handshake` match that could
   swallow a certificate alert.
2. A certificate failure stays permanent: `_isTlsFailureBody` keeps its
   precedence and matches the real `CERTIFICATE_VERIFY_FAILED` descriptions.
3. The other real connection errors are already covered, so no phrase is added
   for them: a `SocketException` covers failed host lookup, network unreachable
   and broken pipe (package:http keeps the cause in its `toString`), and
   `HttpException: Connection closed before full header was received` matches
   `connection closed`.
4. Out of scope: ladder policy and delays, the `tlsCertificate` decision, new
   failure reasons, provider adapters, Client UI.

## Gates

### G0 — Task file and discovery

- [x] Task file written with the locked decisions.
- [x] Classifier, its existing test, the ladder and its tests, and the owning
      protocol doc read.

### G1 — Red test

- [x] One test added to the existing classification test: a terminated
      handshake is `networkError`, while a certificate handshake stays
      `tlsCertificate`; observed red on the first expectation before the fix.

Evidence: the focused file failed on `handshake terminated by the peer →
networkError` before the fix (exit 1, run duration 4.1s).

### G2 — Fix

- [x] One phrase added to `_isNetworkFailureBody`; no other production change.

Evidence: the production diff is one added line
(`text.contains('terminated during handshake') ||`).

### G3 — Verification and delivery

- [x] Focused classification test green; the ladder's own tests run once and
      green.
- [x] `fvm dart analyze` clean; guards run; owning doc updated; one local
      commit, no push.

Evidence: classification test 78 passed (run duration 0.9s); the ladder group
13 passed (4.5s); guards 43 passed (14.8s, 52.3s queue wait); analyzer reported
no issues; `git diff --check` is clean.

## Acceptance criteria

- [x] Given `HandshakeException: Connection terminated during handshake`, when
      classified, then `networkError` (and therefore a ladder-eligible reason).
- [x] Given a certificate `HandshakeException`, when classified, then
      `tlsCertificate` and never a ladder retry.
- [x] Given the ladder's existing tests, when they run once after the change,
      then they pass unchanged.

## Definition of Done

- [x] Focused tests beside the existing owner pass and the analyzer is clean.
- [x] `docs/technical/provider_protocol.md` names the handshake termination and
      the certificate exception.
- [x] Net production lines ≤ 5 (1).
- [x] One local commit; no push.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 7.4 | 0.0 | - | route terminal-only |
| reviewer r1 [review-299-handshake] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 4.1 | 0.0 | - | route terminal-only |

Estimate vs actual: time 20m vs 11.7m wall; lines 25 vs 119; weight 1 vs -; review rounds 1
