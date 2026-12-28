# Sanad 1.0.30

Sanad 1.0.30 adds a right-side panel for conversation details, workspace files
and background tasks, lets long commands, questions and secret requests
continue in the background and return their result to the conversation, makes
context compaction a stoppable operation, and adds hooks that run a command
when a conversation starts, resumes or compacts. The Agent also gets one tool
that saves, lists and deletes stored secrets, and tool details show as readable
fields instead of JSON. It also brings a connector directory with sign-in,
desktop notifications with a switch per conversation, a clearer failure card,
and fixes across the phone apps.

## Sanad Client

- **Right-side panel.** Open the panel from a conversation to find three tabs:
  Conversation details (title, state, workspace, device, model, context use),
  Files, and Background tasks. Drag the handle to resize the panel, and the
  last open tab is kept while you move between conversations. On phones and
  narrow windows the panel opens as a sheet with two stops. Its button is
  hidden on the new-conversation page and on the Schedules and Capabilities
  pages, and a conversation reopens its panel exactly as you left it, closed if
  you closed its last tab.
- **Files tab.** Shows the workspace file tree beside the open file on wide
  panels and as one column on phones. Search the tree, open a file from the
  tree or from a file row in the conversation, copy its path, collapse all
  open files, show or hide the tree, resize the tree column and refresh.
  Reopening a file brings its existing tab forward instead of opening a second
  one, and a file in a workspace Sanad created for a remote device can now be
  opened over the connection.
- **Files from your computer.** When the desktop Client and its Agent run on
  the same machine, supported workspace files can open directly from disk,
  including image previews up to 5 MB. Credential and key files and `.env`
  files still go through the Agent.
- **Tool details.** A tool without its own view names the real service and
  tool with its main input, and its opened body lists the inputs as readable
  name/value fields and the result as fields or text instead of raw JSON. Show
  original JSON swaps the body to the raw input and output and back. A running
  tool shows its input as fields, and a long result is bounded in the fields
  view while the raw view stays complete.
- **Background tools.** A shell command, a question, or a secret request that
  is still waiting after the default one-minute wait continues in the background,
  and the model can also start one in the background directly. The turn keeps
  going, and the result comes back into the conversation as a tool row of its
  own, even after an Agent restart. A finished shell result shows as terminal
  text, a long one and one that is itself JSON included, and its row reads
  Finished in the background. A waiting question's row stays collapsed while
  its card is visible, and a task the model stops itself reports that the
  assistant stopped it.
- **Waiting list and background indicator.** An indicator beside the timer
  shows what waits for you and what runs in the background, even while the
  Agent is idle, and a stopped conversation with work still running shows the
  working pulse in the sidebar. One click opens Background tasks, whose list
  comes from the Agent and has three sections: Waiting for you, Running (N) and
  Finished. Every waiting row opens its card, an opened running row shows the
  command and its output as it updates, and the Finished section lists the 10
  newest finished commands with Load more. Skip all and Stop all ask for
  confirmation when more than one item is listed. A finished task leaves the
  waiting and running lists, stays in the conversation, and appears under
  Finished.
- **One card family.** Permission, question and secret requests share one card
  above the composer. The permission card offers Decline, Allow always (Allow
  in this conversation or Allow in this workspace) and Allow once; an answer
  belongs to the exact call that asked, and a card disappears once it is
  answered.
- **Desktop notifications.** Enable notifications from Settings → Notifications
  to see an operating-system notification when a permission request or a
  question waits for you, a turn finishes or fails, a background task
  completes, or a provider quota runs low, on macOS, Windows and Linux. That
  page holds the global switch, one urgency setting per kind and a test
  notification. Each conversation also has its own switch in Conversation
  details, and delegated runs start with notifications off. Opening a
  notification leads to its conversation.
- **Compaction and Stop.** A compaction now appears as work with Stop
  available; stopping it keeps the previous context and records the compaction
  as cancelled. A message sent while a compaction runs waits in the queue with
  Send now, which cancels the compaction and delivers the message right away.
- **Sending and resuming.** A new message cancels a pending automatic-retry
  countdown, Send now works even when no turn is running, and a resumed run
  whose workspace folder has gone stops with a clear message. An image shows
  upload progress and the sending state as soon as you press Enter.
- **Failure cards.** The card leads with the provider's own message, adds one
  localized hint, shows the attempt number beside the countdown and masks
  credentials. When a model is unavailable the request is retried once and the
  card offers Change provider first; Steer is hidden when no running turn can
  accept it. Permission titles and labels follow the interface language,
  including Arabic.
- **Colours.** The default primary colour is Blue, and the Dark style has a
  deeper background.
- **Phones.** Android stays in portrait, the keyboard closes before composer
  overlays open, the side panel is a two-stop sheet, and files open from the
  conversation and fit the phone screen.

## Agent and tools

- **Context compaction.** A manual or automatic compaction has its own
  identity, a running state, a Stop path and a terminal result that survives a
  restart, and a forked conversation keeps its compaction row in place. A
  confirmed token count stays valid after a new message, so automatic
  compaction no longer starts too early.
- **SessionStart hooks.** A command you configure runs when a new conversation
  starts (startup), when a conversation with earlier history resumes (resume),
  or after a completed compaction (compact). Output appears in the conversation
  as one collapsed row titled Hook: SessionStart that expands to plain text,
  and the Agent reads it as context; empty output and failed, timed-out or
  stopped commands add nothing. Hooks live in the Agent Home settings file,
  general or per workspace, never in the project folder; there is no settings
  screen, so add one to the file or ask Sanad to set it up. Hooks run without
  an approval card, so only add commands you trust. Startup and resume run at
  most once per conversation in one Agent process, and a failed or stopped
  compaction runs no compact hook.
- **Malformed tool calls.** When a model writes tool arguments that are not a
  JSON object, the tool does not run, no permission is asked, and the model
  receives the error as that tool's result and can try again in the same turn.
- **Resumed turns keep their workspace.** A turn resumed after a restart sees
  the same folder its tools run in. A database holding old compaction rows
  that point to a deleted conversation no longer stops the Agent at start.
- **Provider retries and messages.** Error classification reads the provider
  response, leads with its message, and masks credentials before display and
  storage. An automatic retry waits for the provider's stated usage-limit reset
  time when it gives one and stops at a bounded attempt count, and an
  unavailable model is retried once, also across a restart.
- **Secrets.** The Agent uses one owner-only tool to list stored secret names,
  ask you for a value in the secure form, save a value kept in a file, and
  delete names. Listing never asks. A save asks you to approve the secret name
  and the exact file path, and whether it replaces an existing secret; it reads
  the file only after that approval, then tries to delete the file when it lies
  in the system temporary folder. A delete asks you to approve the exact names.
  Allow once covers that one request, Allow always covers later requests with
  the same names and path, and Full access does not ask. Results carry names
  and outcomes, never values.
- **Approvals.** A one-time approval belongs to the exact call that asked
  rather than the whole session, the approval wait is not counted in the
  tool's timeout, and a pending permission card survives a restart.
- **Connectors.** Tool discovery of several servers runs together and reuses
  its result so a turn starts sooner, and turning a connector off in one
  workspace closes its session only when no workspace uses it any more.

## Capabilities and connectors

- **One capabilities page** holds Skills, Connectors and Tools in three tabs.
  The Connectors tab lists a reviewed directory of services, many of which
  need no account. Sign in with supported services; some require your own
  OAuth client ID and secret. A saved sign-in belongs to
  the exact address it was given for, and revoking the authorization
  disconnects the service and drops its tools without deleting the connector.
  Tools can be switched on or off per server. The Tools tab also has a
  Background tasks switch: switching it off withdraws the background task tool
  and the background options from capable tools, while tasks already running
  keep running and stay stoppable from the panel. The Connectors tab shows a
  thin loading strip at the top instead of filling the page while it loads.

## Command line

- On startup, `sanad` can wait up to 15 seconds for a busy Agent when the
  default Home has a live runtime record.
- `sanad run` uses the route selected for the Home when no model flag is given.
- `sanad providers usage <instance-id>` shows the account usage limits of one
  provider instance, and `sanad session show` prints how much of the context
  window a session uses.
- `sanad session list` accepts `--paged`, `--limit`, `--cursor` and `--session
  <id>`, and `sanad session compact` waits for the compaction to settle and
  reports when it completed.

This Stable release was built from tagged public source by the protected Sanad
release workflow. Verify downloads against `SHA256SUMS`, `release-manifest.json`,
and GitHub build provenance before installation.

> [!WARNING]
> **Unsigned Windows build:** Sanad Agent and Sanad Client `1.0.30` artifacts for Windows x64 intentionally do not carry Authenticode signatures. Windows Defender or SmartScreen may show an unknown-publisher warning. Download only from this official `EastStarAI/sanad-agent` release, verify the manifest, file size, SHA-256, and GitHub provenance, and do not disable platform protection. Windows release gates run on Windows 11; Windows 10 has not been validated. The Client update package remains signed separately with WinSparkle DSA; that update signature is not Authenticode and does not establish a Windows publisher.

macOS and Android artifacts use their documented platform signatures. Linux and Windows artifacts are bound to the release through checksums, the immutable manifest, SBOM, and GitHub attestations.

> [!NOTE]
> **iOS:** Sanad Remote `1.0.30` for iPhone and iPad is distributed through the App Store, not as a GitHub download. Availability depends on App Store submission and Apple’s approval. Build number `30` corresponds to this version.
