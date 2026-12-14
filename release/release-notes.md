# Sanad 1.0.28

Sanad 1.0.28 keeps a signed-in Client signed in when its connection is
re-established, shows a restored workspace what changed while the app was
closed, and gives the mobile composer a real camera and photo-library entry
point. A Stable release now also publishes itself to Google Play and the App
Store from the artifacts it already built.

## Sanad Client

- A Client that returns to the foreground after its access token expired in the
  background stays signed in. The reconnect path reused the handshake it already
  owned, so a second, overlapping handshake presented the stale credential after
  the refresh rotated it; the resulting client-initiated logout revoked a healthy
  refresh family. The resumed connection now completes on the rotated credential
  instead of ending the session.
- A workspace section restored from the persisted cache revalidates its first
  page when it is expanded. The restored rows were marked ready and the expand
  path fetched only a section that had never loaded, so a conversation created
  while the app was closed stayed invisible for the whole session.
- The conversation delete dialog closes before the delete round-trip instead of
  staying on screen until the request completes.
- Tapping outside the composer drops its focus.
- The mobile composer offers **Camera**, **Photo Library**, and **Files**. The
  attach button used to open a generic picker with no arguments: the iOS Files
  browser or Android's document browser, neither of which has a view onto the
  photo library.
- The schedule list keeps a compact back control on narrow screens.
- A clarification question answered through the Sanad CLI renders as its question
  with its answer instead of raw JSON, and the CLI records the same
  `{question, answer}` payload the Client writes, so a multi-question answer keeps
  each answer with the question it belongs to.
- On phones and narrow windows the conversation app bar follows the interface
  direction instead of always laying itself out left to right, so an Arabic UI
  mirrors the menu control and the title alignment. The macOS window chrome stays
  physical while the compact header takes its small inset from the mirrored side,
  and floating drawer menus use the same directional inset.
- The session title carries a device context line: the operating system icon in
  the accent colour while connected and muted grey while offline, the device
  name, and the workspace name.
- The Workspaces header uses a distinct outlined create-folder action, so it no
  longer reads as the plain plus on a conversation header.
- Navigation tracing no longer prints into the live console unless the build opts
  in with `--dart-define=SANAD_NAV_TRACE=true`.

## Dictation

- A native dictation runtime reports ready only when it actually loads: the
  availability check now asks the loader and requires the full library set for
  the running ABI instead of accepting a single present shim file, so the first
  press cannot fail on a directory that only looked complete.
- A preparation that fails is surfaced with the stage that failed and a retry
  that can act, instead of a runtime that reports ready and does nothing.

## Providers

- **Test** in Provider Settings sends a request the provider accepts: the one-shot
  check carries an opaque session-affinity ID and omits optional wire output
  limits that adapters do not support, so a provider whose ordinary chats work is
  no longer reported broken by its own test. A failed discovery is reported once,
  with the sanitized HTTP target when it is known; credential and transport
  classification are unchanged.

## Install and updates

- The generated Linux systemd unit exports an explicit `PATH` that includes
  `<Sanad Home>/bin`. The daemon and every process it spawns now resolve `sanad`
  — `sanad run`, `sanad models`, a skill, a delegated task, and capability
  discovery — without depending on a login shell having exported that directory.

## Release and stores

- A Stable release publishes itself to Google Play and the App Store from the
  artifacts it already built. The release workflow's store job dispatches at the
  released tag, so the store lanes run the tagged contract, store copy, signing
  scripts, and fastlane configuration rather than the next release's: the Play
  lane uploads the release's own signed App Bundle to the `production` track, and
  the App Store lane uploads that run's signed IPA to App Store Connect and
  submits the version for review with fastlane, which releases it automatically
  once Apple approves. Neither store can block or skip the other, and a slow
  store review never delays the release run or the Production Web deploy.
- Each store is switched independently, and a lane whose switch is off skips
  itself instead of failing the release.
- The Play lane proves the bundle's identity with the same shared script the build
  path uses, so one release never produces a second build; a completed Play
  release supersedes the previous one, and an upload is never repeated for a build
  number App Store Connect already holds.
- Store copy comes from `release/store-whats-new.en.txt` and
  `release/store-whats-new.ar.txt`, whose first line must name the built version.
  The App Store lane writes What's New only for the locales the live listing
  already publishes.
- The scheduled Production surface verifier runs only on the canonical
  repository, and the browser skill is portable and profile-driven instead of
  tied to one machine.

This Stable release was built from tagged public source by the protected Sanad
release workflow. Verify downloads against `SHA256SUMS`, `release-manifest.json`,
and GitHub build provenance before installation.

> [!WARNING]
> **Unsigned Windows build:** Sanad Agent and Sanad Client `1.0.28` artifacts for Windows x64 intentionally do not carry Authenticode signatures. Windows Defender or SmartScreen may show an unknown-publisher warning. Download only from this official `EastStarAI/sanad-agent` release, verify the manifest, file size, SHA-256, and GitHub provenance, and do not disable platform protection. Windows release gates run on Windows 11; Windows 10 has not been validated. The Client update package remains signed separately with WinSparkle DSA; that update signature is not Authenticode and does not establish a Windows publisher.

macOS and Android artifacts use their documented platform signatures. Linux and Windows artifacts are bound to the release through checksums, the immutable manifest, SBOM, and GitHub attestations.

> [!NOTE]
> **iOS:** The App Store publishes `Sanad Remote` `1.0.27` for iPhone and iPad. The iOS artifact for `1.0.28` is built and signed for `NanoSoft LY LLC`, uploaded to App Store Connect for TestFlight, and submitted for App Store review in parallel with this release, so it becomes part of the public downloads only after Apple approves it. Build number `28` corresponds to marketing version `1.0.28`.
