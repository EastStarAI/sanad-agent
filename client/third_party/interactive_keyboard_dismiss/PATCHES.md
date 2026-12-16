# Vendored `interactive_keyboard_dismiss` (local safety patches)

Provenance: pub.dev `interactive_keyboard_dismiss` 0.1.2
(`https://github.com/Manish1Pandey/interactive_keyboard_dismiss`), MIT licensed
as in `LICENSE`. This copy lives under `client/third_party/` so the Client can keep
the native iOS interactive keyboard behavior while fixing the refusal and
unknown-decision paths found in PR #571 review.

Local patches over 0.1.2:

- Refused or missing native `begin` (UIKit view/recognizer unavailable,
  `PlatformException`, `MissingPluginException`) no longer dismisses during the
  drag. The keyboard stays at rest; only release with the finger inside the
  keyboard area may close it, while reversed or cancelled drags restore.
- If native `begin` succeeds as `systemDriven` (iOS) but native `end` fails or
  returns no decision, the widget restores the keyboard instead of substituting
  the Dart release heuristic. Only an affirmative UIKit dismissal closes it.
- Native cancellation restores/aborts the interaction without dismissing.
- Pointer handlers ignore events after the widget is disposed, so a pointer
  release routed to an unmounted wrapper never uses a disposed controller.
- Diagnostics catch `PlatformException` as non-fatal.
- Swift host teardown explicitly disables/removes the relocated pan recognizer
  and its target from the previous `FlutterView`, clears pending decision work,
  and answers any pending `end` request as restore when the host changes or is
  detached.
- Swift decision state is cleared at interaction boundaries: `begin` clears
  `lastDecision`/`hideSeenDuringPan`; `cancel` and an empty-region
  `syncRecognizer` cancel `decisionWork`, reset `panActive`, and clear
  `hideSeenDuringPan`/`lastDecision` before resolving a pending `end` as
  restore, so an old UIKit dismissal cannot be reported as the current drag's
  decision.

Deferred follow-up (not part of this patch): native pan eligibility is still
the registered shell region rather than a timeline-only region, and a covering
route does not yet exclude the recognizer. See PR #571 for the exact deferred
scope.
