# Vendored `interactive_keyboard_dismiss` (local safety patches)

Provenance: pub.dev `interactive_keyboard_dismiss` 0.1.2
(`https://github.com/Manish1Pandey/interactive_keyboard_dismiss`), MIT licensed
as in `LICENSE`. Upstream archive SHA-256:
`6cf416e70cd02fa19a2124c5c3c6c9d312eee2f3f2ec1f86dbb4b18a61926c81`. This copy
lives under `client/third_party/` so the Client can keep the native iOS
interactive keyboard behavior while fixing the refusal and unknown-decision
paths found in PR #571 review.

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

## Vendored upstream tests

The upstream archive shipped `test/interactive_keyboard_dismiss_test.dart` (23
widget tests), `test/keyboard_channel_test.dart` (8 tests), and
`test/release_decision_test.dart` (9 tests); upstream README/CHANGELOG/example
remain omitted. This copy carries focused tests adapted from four upstream
widget cases in `test/interactive_keyboard_dismiss_widget_test.dart`:

- `keyboard and layout follow the finger (iOS, non-live insets)` -> live
  offset/MediaQuery rewrite during an interactive drag.
- `pointer cancel always restores` -> pointer-cancel restore in a started
  session.
- `iOS system-driven restore springs the layout back` -> started
  system-driven session restored when UIKit reports no dismissal.
- `Android live insets: layout follows viewInsets, not offset` -> Android
  live-insets branch following engine viewInsets rather than Dart offset.

The other 19 upstream widget tests (old refusal/cancel-drag fallback semantics,
threshold/fling variants, `unfocusOnDismiss`, `requireScrollGesture`,
`adjustMediaQuery: false`, safe-area padding, system-driven dismissal, region
registration/disposal, inset fallback, pass-through, and enabling toggles) plus
the upstream channel/release-decision unit tests are omitted. Local coverage
for the patched refusal/unknown-end/cancel/channel behavior lives in
`client/test/widget/interactive_keyboard_dismiss_fallback_test.dart` and
`client/test/unit/interactive_keyboard_dismiss_channel_test.dart`.
