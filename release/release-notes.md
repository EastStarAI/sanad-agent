# Sanad 1.0.29

Sanad 1.0.29 lets you edit and retry any earlier message, delivers pending
steers together as one new turn, searches larger connector catalogs without
bloating every request, and fixes the mobile experience around saving images,
keyboard dismissal, and battery use. Windows updates now refresh the native
dictation runtime, and every Agent timestamp travels as explicit UTC.

## Sanad Client

- **Edit and Retry** now works on every active user message, including messages
  before a compaction. Rewinding to an earlier message supersedes everything
  after it, and compaction entries at or after the target leave the active
  conversation.
- A normal steer becomes its own user row instead of being embedded in tool
  output. **Send now** delivers every pending steer in one new turn — separate
  user rows in the order received, one model call, one answer — and Stop returns
  unexecuted steers to the composer. Deleting a pending steer returns its text
  to the conversation draft.
- A steer that carries images or files keeps them: it is delivered on its own
  user row with its attachments, and a pending steer shows its image thumbnails
  and file chips from the moment it is queued until the delivered row replaces
  it. Text and attachments align by the message's own direction, so Arabic text
  beside an image stays right-aligned; an explicit file-only steer request is
  refused with a clear error instead of dropping its files.
- A queued message offers **Copy** beside Steer and Delete, and the action row
  wraps on narrow widths instead of overflowing.
- A pending steer that was delivered while its conversation was not open no
  longer lingers as a stale row: authoritative history hydration replaces the
  local pending set.
- A history refresh that replaces the timeline with a shorter list no longer
  leaves the open message anchor outside the list and crashes the view.
- Loaded history survives resume and reconnect: a tail reconcile merges only
  when the displayed-history generation proves the retained window is current,
  and a rewritten history replaces it. Resuming also revalidates the
  no-workspace section and refreshes the open conversation alongside the
  session list.
- On phones, the image lightbox saves to the photo library, the iOS keyboard
  dismisses interactively with a drag and a deliberate tap outside the composer
  dismisses it, and an open conversation no longer keeps the display at full
  refresh rate: continuous caret fading stopped and activity indicators share
  one low-cadence clock.
- The Arabic interface is fully covered by localization, long inline code wraps
  in paragraph flow without overlapping the next line, and right-to-left inline
  code keeps its bidi order.
- Streaming replies accumulate in a buffer and materialize lazily, and startup
  and reconnect resync triggers are coalesced, so long answers and resuming a
  connection do less repeated work.
- A model-generated conversation title starts when the turn is admitted instead
  of waiting for the turn to finish, and collapsed multiline user messages keep
  their compact width and start alignment.
- Device Overview shows the version the Agent reports, and applying an update
  waits for the reconnected Agent to report the expected version; an older Agent
  that reports no version completes after the capability refresh window.
- On mobile, a rotated sign-in credential pair is persisted before the next
  refresh, and a single 401 from the refresh endpoint re-reads the store once
  and retries exactly once instead of ending the session.
- Windows and Linux keep one Client instance per executable path, so launching
  the app again focuses the existing window.

## Agent and tools

- Conversation **Search** uses a write-time search projection with bounded
  resumable backfill, so search answers inside the Client deadline while
  ordinary turns never wait for indexing.
- Connector and plugin tools are deferred out of the per-turn payload and made
  reachable through executable `tool_search`, `tool_describe`, and `tool_call`
  bridges, cutting the tool payload of a connector turn by roughly a third and
  keeping large catalogs discoverable.
- Workspace-scoped settings and connector documents moved under
  `<Sanad Home>/workspaces/<workspace-id>/` and are imported once from the old
  project-folder location, leaving the user's project folder clean.
- Stop-class tool results share one envelope carrying `duration_ms` and a
  terminal reason, and tool tiles unwrap it to plain output. In parallel tool
  batches each settled tool publishes its completion without waiting for slower
  siblings.
- Every wire timestamp — session, message, route, and terminal metadata — is
  encoded as UTC ISO-8601 with a `Z` suffix, and Clients still parse legacy
  zone-less timestamps correctly.
- Conversation media is retained for as long as its message exists, and the
  hosted media relay serves stored tool-result images as well as attachments.
- `sanad session show` and `sanad session retry` read a lightweight bounded
  session status instead of the full history, and supervisor follow polling
  backs off from 30 to 60 to 120 seconds while idle.
- `sanad mcp list` reads the selected Home's MCP document and prints its path;
  unknown `sanad mcp` verbs fail with exit code 64 instead of reporting success.

## Dictation

- Windows updates refresh the native dictation runtime alongside the Agent, and
  a failed runtime refresh keeps dictation unavailable with its recorded reason
  instead of letting the previous release's libraries report ready.

## Release and stores

- The Google Play lane now reads either `apksigner` certificate digest shape and
  sets the repository explicitly when dispatching store publication, so a
  released bundle is proved and published instead of being refused.
- Apple artifacts build on a pinned Xcode 27 SDK, and the release refuses an
  older SDK before packaging.

This Stable release was built from tagged public source by the protected Sanad
release workflow. Verify downloads against `SHA256SUMS`, `release-manifest.json`,
and GitHub build provenance before installation.

> [!WARNING]
> **Unsigned Windows build:** Sanad Agent and Sanad Client `1.0.29` artifacts for Windows x64 intentionally do not carry Authenticode signatures. Windows Defender or SmartScreen may show an unknown-publisher warning. Download only from this official `EastStarAI/sanad-agent` release, verify the manifest, file size, SHA-256, and GitHub provenance, and do not disable platform protection. Windows release gates run on Windows 11; Windows 10 has not been validated. The Client update package remains signed separately with WinSparkle DSA; that update signature is not Authenticode and does not establish a Windows publisher.

macOS and Android artifacts use their documented platform signatures. Linux and Windows artifacts are bound to the release through checksums, the immutable manifest, SBOM, and GitHub attestations.

> [!NOTE]
> **iOS:** The App Store publishes `Sanad Remote` `1.0.28` for iPhone and iPad. The iOS artifact for `1.0.29` is built and signed for `NanoSoft LY LLC`, uploaded to App Store Connect for TestFlight, and submitted for App Store review in parallel with this release, so it becomes part of the public downloads only after Apple approves it. Build number `29` corresponds to marketing version `1.0.29`.
