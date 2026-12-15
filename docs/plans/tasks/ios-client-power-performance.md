---
title: "Client power and performance: iOS heat and battery drain"
status: in-progress
---

## Goal

Find and remove the work that keeps the Client rendering or allocating while the
user is not doing anything new, without losing live streaming, glass surfaces, or
the blinking caret. The reported symptom is an iPhone that warms up and drains
the battery after a while of use, possibly shared by Android.

## Evidence Record

Measured on a source run of `main` (commit `eae9b3f`) with the managed runtime
pair and an iPhone 18 Pro Max simulator build (`com.eaststarai.sanad`,
VM service port `51895`), reading windowed timeline counters between
`clearVMTimeline` and `getVMTimeline`, plus `getMemoryUsage` and host `ps`.

- Static screen, composer not animating: **0 frames/s**, 0 `saveLayer`, CPU
  `~1-2.5%`, heap delta `+4KB / 12s`.
- Idle (non-streaming) conversation, composer not animating: **0 frames/s**,
  CPU `~2.5%`, heap delta `+4KB / 12s`.
- Composer focused (iOS animated cursor): **100-135 frames/s**, CPU `25-35%`.
- Control: while the same session streamed, one tap that stopped the cursor
  animation dropped the same screen to **0 frames/s** and CPU `2.2%`.
- Active streaming conversation, no cursor animation: **~76 frames/s**,
  `~305 saveLayer/s`, `~61` build phases/s, CPU `28-37%`.
- Soak on a streamed background session: heap `+5.8MB/min`; RSS reached
  `~760MB` after browsing several conversations in a debug build.

Measurement caveats, which must not be quoted as release numbers: the build is
debug (JIT), profile mode is unsupported on the iOS simulator, and the XCTest
automation keeps an accessibility client attached so the semantics tree is
rebuilt each frame.

## Findings

1. **iOS-only: the caret is a continuous animation.** Flutter resolves
   `TextField.cursorOpacityAnimates` to `true` only on `TargetPlatform.iOS`
   (`material/text_field.dart`), and `EditableText` then loops
   `_iosBlinkCursorSimulation` through `animateWith(...).whenComplete(...)`
   instead of the 500 ms `Timer.periodic` blink. Every focused Client input
   therefore schedules frames at display refresh for as long as it keeps focus.
   Upstream is open and unfixed: flutter/flutter#59327, and the PR that only
   exposes the toggle (flutter/flutter#122474) is unmerged.
2. **All platforms: each stream delta rebuilds and repaints the timeline.**
   The streaming tile sits behind `BackdropFilter` glass, so a delta costs a
   full build phase plus roughly four `saveLayer` operations per frame.
3. **All platforms, desktop and web most of all: a repeating activity animation
   in the conversation list.** `_BusyDot` runs
   `AnimationController.repeat(reverse: true)` whenever continuous activity
   animation is allowed. On mobile the drawer is usually closed, but on desktop
   and web the sidebar is visible most of the time, so the cost there is higher
   than on iPhone.
4. **Memory:** no unbounded growth was proven in the sampled windows, but a
   streamed session in the background keeps accumulating.

## Decisions

- The carets keep blinking on every platform. On iOS they switch from the
  smooth fade to the same hard on/off blink Android and desktop already use, so
  no platform loses a visible cursor.
- Reduce Motion (`MediaQuery.disableAnimations`) always wins over any of these
  preferences.
- Streaming updates may be coalesced to roughly ten UI updates per second
  instead of one per delta. The product owner accepted this rate; text still
  appears continuously.
- Glass surfaces stay. Their cost is reduced by grouping, not by removing.
- One shared policy owns each decision instead of repeating literals at call
  sites.
- The activity indicator keeps moving on every platform; it does not become the
  static Windows dot. A single process-wide pulse advances a counter about three
  times a second and every visible indicator repaints on it, so the cost is a
  few frames per second no matter how many conversations run. The pulse starts
  with the first visible indicator and stops with the last, honours the platform
  Reduce Motion setting, and pauses while the application is not in the
  foreground.
- Windows keeps its existing static ring for now; it can adopt the same shared
  pulse later so all platforms match.

## Scope

- Add a single owning policy for caret animation and activity pulse frequency.
- Apply it to every Client text field, not only the composer.
- Replace the always-repeating activity dot with a low-frequency update that
  costs no idle frames, and stop it entirely when its surface is not visible.
- Group the glass blur layers so the engine performs one backdrop capture.
- Coalesce stream-driven UI updates inside the existing store boundary.

## Non-goals

- No visual redesign, no removal of glass, no change to streaming semantics,
  ordering, persistence, or reconnect behavior.
- No release-mode performance claim from a simulator measurement; that requires
  a physical iPhone profile run.

## Verification

- Widget tests: every Client text field resolves the policy value, and the
  activity indicator has no active ticker while it is off screen.
- Focused conversation, composer, and sidebar tests stay green.
- Before/after windowed counters on the same simulator build, then a profile run
  on a physical iPhone when one is attached.
- `fvm flutter analyze` in `client/` and the focused suites for each changed
  area.

## Implementation notes (caret + activity motion)

- `ActivityAnimationPolicy.allowCaretOpacityAnimation` is `false`, so every
  Client text field requests a platform blink timer instead of the iOS fade
  simulation, and `cursorOpacityAnimates` is set explicitly on all 37 text
  fields rather than inherited from the platform default.
- The conversation activity dot no longer owns a repeating
  `AnimationController`. `SharedClock.activity` (320 ms) drives one shared
  listenable, so a running conversation costs the same frames whether one or
  ten conversations are streaming.
- `AppProgressIndicator` renders a capped ring (40 steps per revolution) by
  default and keeps the platform spinner only when `continuous: true` is
  passed. That opt-out is reserved for short, blocking waits the user is
  staring at: send acceptance and stopping a reply.

## Measurement caveat

The VM timeline buffer saturates (roughly 450 `IOSExternalViewEmbedder`
frame events), so counting frame events over a window reports the buffer
capacity, not the real rate. Earlier "frames per second" figures taken from
`PipelineItem` over-counted by about 2.5x and are not comparable. A defensible
before/after must come from an in-app frame counter or a physical-device
profile run, and until then CPU time per state is the honest comparable metric.

## Measured improvement (same simulator, same method)

`ext.sanad_client.frame_stats` counts `FrameTiming` batches inside the app, so
these numbers are real frame rates on the same iPhone simulator build, debug
profile, one 10-second window each.

- Active streaming conversation, composer unfocused: 60.2 fps baseline,
  30.9 fps patched (49% fewer frames; build 0.64 -> 1.74 ms, raster 2.73 ->
  3.34 ms per frame).
- Same conversation with the composer focused: 59.5 fps baseline, 31.4 fps
  patched. The iOS caret no longer adds frames on top of the activity pulse.
- New conversation with a focused composer, nothing streaming: 60.2 fps
  baseline, 2.0 fps patched. This is the caret case, and it is a 97% cut in
  frames and in per-second UI work (156 ms/s -> 7.6 ms/s).

The remaining 31 fps is the activity ring on its 33 ms clock, by design.

## Next levers, in expected value order

1. Repaint instead of rebuild for the pulse and the capped ring: pass the clock
   as a `CustomPainter.repaint` listenable inside a `RepaintBoundary` and drop
   the `ValueListenableBuilder`, so a tick costs no build or layout pass. Build
   time rose from 0.64 to 1.74 ms per frame; this removes that cost.
2. Group the glass surfaces so one backdrop capture serves the app bar, sidebar,
   composer, and activity bar instead of the current ~8 `saveLayer` calls per
   frame.
3. Lower the ring cadence to about 15 steps per second; a progress ring reads
   the same while halving the frames it forces.
4. Gate off-screen surfaces with `TickerMode`, and move
   `voice_stream_panel` off its own repeating controller onto `SharedClock`.

## Measured improvement after lever 1 and 2

Same simulator, same one-window method, after painting the ring from a
`CustomPainter` repaint listenable (no rebuild) and grouping every glass
surface behind one `BackdropGroup`.

- Active conversation: 31.0 fps, build 0.95 ms, raster 2.83 ms per frame.
  UI work per second fell from 202.9 ms at baseline to 157.0 ms and now to
  117.2 ms, a 42% cut against baseline.
- Focused composer on an active conversation: 31.8 fps, 124.0 ms/s against
  192.8 ms/s baseline, a 36% cut.
- Focused composer with nothing streaming: 2.0 fps, 7.9 ms/s against 157.7
  ms/s baseline, a 95% cut.

Per-frame build for the ring dropped from 1.74 ms to 0.95 ms, and raster per
second fell 46% because the glass layers now share one backdrop capture.
Frame count on an active conversation is unchanged at 31 because that is the
ring's clock; lowering the ring cadence is the next lever.

## Measured improvement after lever 3 and 4

The ring clock now ticks at fifteen steps per second instead of thirty, the
shared clock is released whenever `TickerMode` says the surface is obscured or
Reduce Motion asks for a static ring, and the voice waveform runs on the shared
clock instead of a repeating animation controller.

- Active conversation: 15.9 fps, 72.3 ms of UI work per second against 202.9 ms
  at baseline, a 64% cut.
- Focused composer on an active conversation: 17.4 fps, 76.9 ms/s against
  192.8 ms/s, a 60% cut.
- Focused composer with nothing streaming: 2.0 fps, 8.1 ms/s against 157.7
  ms/s, a 95% cut.

No window produced a janky frame: the worst observed frame in the active
conversation was 9.8 ms against the 16.67 ms budget, so the reductions come
from doing less work, not from dropping frames that interaction needed.

## Perceptual trade-offs to watch

- The caret now hard-blinks at the platform rate instead of fading on iOS.
- The activity ring steps about fifteen times per second. At fourteen pixels it
  still reads as rotation, but a close look can tell it is stepped.
- Grouped glass shares one backdrop capture, so a glass surface stacked over
  another glass surface no longer blurs the one beneath it. The composer and
  activity bar stack is the place to check visually.

## Physical iPhone profile run

Same method on a physical iPhone (iOS 27.2.1, 120 Hz ProMotion), profile mode,
ten-second windows, `main` built with the frame-stats hook for the baseline.

- Composer focused on a new task, nothing streaming: 119.6 fps baseline against
  2.0 fps patched, a 98.3% cut. This is the decisive number: the iOS caret fade
  alone held a real phone at the full 120 frames per second.
- Static home: 0 fps on both builds.
- Patched build on an active conversation: 17.7 fps, which is the activity ring
  on its fifteen-step clock plus incoming text, with zero janky frames.

The baseline active-conversation figure is not measured separately because the
focused-composer result already shows the unpatched build holds the display at
its refresh rate whenever any indicator is alive.

## Reverted: activity pulse and ring smoothness

Review on a physical iPhone judged the low-cadence activity pulse and the
stepped ring as visible stutter, especially the sidebar pulse. Smoothness wins
over battery here, so both are back on their original animation controllers and
the shared clock is gone.

Measured on the same physical iPhone in profile mode after the revert:

- Sidebar visible: 120.8 fps, build 0.32 ms, raster 1.75 ms, zero jank.
- Composer focused on the home screen: 119.6 fps, build 0.31 ms, raster 1.72 ms.
- Screen with no indicator and no focus: 2.0 fps, which is the caret blink timer.

What survived: the caret no longer runs the iOS opacity fade, and the grouped
glass backdrop keeps raster at 1.72 ms per frame against 2.18 ms on the
unpatched build, a 21% cheaper frame at the same frame rate.

What was given up: a phone with any indicator on screen renders at the display
refresh rate again. That is the trade-off accepted in this review.

## Final approach: stepped activity animation on a shared clock

The capped smooth ring and its companion pulse were rejected on device review as
visible stutter. The shipped design instead makes the animation itself discrete
so it reads as motion at a low cadence:

- **Conversation activity and running-tool indicators** are three dots (20 px
  for the standalone status indicator, 14 px inline beside 14 px row icons)
  that pulse in sequence as a wave: 18 steps per wave, 1.125 s, linear up/down.
  Only brightness changes; no halo or size change.
- **Sidebar busy dot** breathes linearly from fully transparent to fully opaque
  over 32 steps (2 s), the same duration as the original opacity pulse, with a
  per-conversation phase offset so two running rows never flash together.
- Both run on `ActivityPulseClock` at sixteen steps per second (62.5 ms), one
  shared timer, repainting only through `CustomPainter` repaint listenables or
  an eight-pixel builder. No animation controller is created.
- The clock pauses while the application is not focused (`AppLifecycleState`
  other than `resumed`, which on desktop means the window lost focus) and
  resumes from the same step. Hidden routes release their hold through
  `TickerMode`, and Reduce Motion keeps the indicators static.
- The Windows-only static-ring exception is removed from
  `ActivityAnimationPolicy`; every platform behaves the same way.

Physical iPhone measurements above were taken at the earlier eight-step cadence;
the final sixteen-step build needs a fresh ten-second window run before merge.
