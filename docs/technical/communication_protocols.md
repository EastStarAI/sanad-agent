---
title: "بروتوكولات الاتصال ونظام نقل الأحداث"
description: "توثيق بروتوكول Socket.IO ونقل الأحداث والمهام وطلبات التعليق (Suspension) مع العميل."
---

# بروتوكولات الاتصال ونظام نقل الأحداث | Communication Protocols & Event Flow Spec

This document details the communication layers, event schemas, connection models, and interactive flows (queuing, steering, and suspensions) within the Sanad Agent platform.

---

## 1. System Communication Architecture & Routing Paths

Sanad supports two separate routes for client-to-agent communication to balance performance, privacy, and remote accessibility:

1. **Direct Local Route (اتصال محلي مباشر):** Bypasses the cloud gateway entirely. The UI client connects directly to the configured local daemon URL, which defaults to `localhost:58085` and may be assigned per Git worktree during development. This ensures offline functionality, extreme low latency, and absolute privacy.
2. **Cloud Relayed Route (اتصال سحابي عبر البوابة):** Relays traffic through the public Sanad Gateway backend via Socket.IO. This enables control of remote headless servers or home devices from mobile/web interfaces.

```text
  ┌────────────────────────────────────────────────────────────────────────┐
  │                               Sanad Client                              │
  │                             (Flutter UI App)                           │
  └───────────────────┬──────────────────────────────────┬─────────────────┘
                      │                                  │
                      │ 1. Direct Local Route            │ 2. Cloud Relayed Route
                      │ (Local WebSockets / Port 58085)  │ (Socket.IO / Port 8000/8001)
                      ▼                                  ▼
  ┌────────────────────────┐                    ┌────────────────────────┐
  │       Sanad Agent       │                    │      Sanad Gateway      │
  │     (Local Daemon)     │                    │    (FastAPI Backend)   │
  └────────────────────────┘                    └───────────┬────────────┘
                                                            │
                                                            │ Relay Socket.IO Stream
                                                            ▼
                                                ┌────────────────────────┐
                                                │       Sanad Agent       │
                                                │    (Remote Daemon)     │
                                                └────────────────────────┘
```

### 1.1 Cross-transport delivery presence

A desktop Client keeps its authenticated Cloud Socket connected while using a
same-device Local route. It publishes its complete authoritative set of account
`device_id` interests through replace-set `delivery_presence_interest`; adding
or selecting one device must not remove other inventory devices. Its authenticated
Local `client.hello` carries the same Client-owned instance id but no Cloud
assertion. Local membership remains in Agent memory and is never published to
Gateway or Redis.

The Agent attempts Local dispatch for every event, even with zero Local sockets.
Gateway returns `cloud_delivery_interest` with a bounded current Cloud-recipient
instance set, monotonic revision, and lease. The Agent derives
`cloud_instances - local_instances`; a fresh empty difference suppresses Cloud
serialization of uncorrelated egress (a request-correlated reply to a command
received on the Cloud socket is always emitted, because its requester is a Cloud
connection that may not be in the interest set yet after a reconnect), while missing, malformed, stale, unsupported, disconnected, or
expired state enables Cloud egress. A Cloud copy carries bounded event-local ids
actually delivered locally. Gateway rereads its current Cloud connections and
sends to every interested connection except those ids; it stores no Local state.
The Client applies the first copy of a canonical `event_id` across Local and
Cloud only as transition-race protection.

---

## 2. Socket.IO Event Schema

All events are formatted in JSON and routed via FastAPI's Socket.IO manager.

### 2.1. Client ↔ Backend (Gateway)

#### A. Device Discovery
- **Event: `get_devices` (Client → Backend)**
  - Sent by the client to discover available devices.
  - Payload: `null`
- **Event: `devices_response` (Backend → Client)**
  - Emitted by the backend containing the current device list.
  - **Important:** Never use the legacy `agents_response` event name.
  - **Security:** Ordinary device list responses must not include device pairing tokens.

#### A.1. Device Pairing Token Lifecycle
- **Event: `create_device` (Client → Backend)**
  - Creates a remote/headless device record and returns the plaintext pairing token once in `device_created`.
  - The backend stores only a hash of the token.
  - The token is initial pairing authority, not the durable daemon credential.
- **Event: `rotate_device_token` (Client → Backend)**
  - Replaces the current device credential with a new initial pairing token and returns it once in `device_token_rotated`.
  - The previous token is invalid after rotation.
- **Event: `delete_device` (Client → Backend)**
  - Deactivates the device and revokes its current credential.

#### B. Command Execution
- **Event: `device_command` (Client → Backend)**
  - Transmits commands (e.g. `think`, `stop`, `clear_history`) to the target daemon.
  - Payload Schema:
    ```json
    {
      "device_id": "uuid",
      "command": "think",
      "payload": {
        "message": "User query text here",
        "session_id": "uuid",
        "delivery_intent": "auto"
      }
    }
    ```
  - **Note:** Supported commands include `think`, `stop`, `clear_history`, `register_tools`, `workspace.get_policy`, `workspace.set_permission_mode`, `session.runtime_retry`, `session.runtime_continue_with_provider`, `tool_permission_response`, `session.pending_steer_cancel`, `session.pending_steer_send_now`, `session.queued_message_delete`, `session.stop_recovery_claim`, `session.stop_recovery_ack`, `device.update.check`, `device.update.apply`, `device.runtime.restart`, `device.cli.execute`, `device.cli.cancel`, `secrets.list`, `secret.set`, `secret.delete`, `schedule.list`, `schedule.preview`, `schedule.create`, `schedule.update`, `schedule.pause`, `schedule.resume`, `schedule.run_now`, `schedule.delete`, and `schedule.runs`. The local and cloud routes also support `read_aloud.speak`, `read_aloud.cancel`, `read_aloud.state`, `read_aloud.options`, `read_aloud.voices`, `read_aloud.select`, `read_aloud.sample` and `read_aloud.package`, with their read-aloud events. Conversation actions sent by Sanad Client never use a direct `protocol_event`; local and cloud routes use this same explicit-device command envelope.
  - Every routed command has a canonical `request_id`. The gateway records a
    short-lived private route from that identifier to the originating app
    socket before dispatching the command. It does not broadcast a generic
    `device_command_echo` to the user's other interfaces.
  - The hosted Gateway relays a command only when the authenticated app User
    matches the live daemon connection for that `device_id`. Relayed payloads
    are not stored as hosted settings. Task 82 remote update, restart,
    workspace, and MCP commands follow
    [Remote Device Control Threat Model](remote_device_control_threat_model.md).
  - Before emitting `execute_command`, the Gateway strips command-origin aliases
    from the envelope and nested payload and writes one `origin_client` v1 object
    from the authenticated connection registry. The object contains only public
    session/instance references and allowlisted kind/platform/display metadata.
    Older authenticated connections receive the neutral display
    `Authenticated Client`. The Agent parses this object only for bounded
    lifecycle logging; it never changes authorization, execution, delivery, or
    response routing, and malformed metadata cannot stop command processing.

#### B.1. Workspace Policy Commands (Plan 25, Plan 83)
Policy is stored by the Agent, keyed by workspace id, and never read from
workspace files. Authority comes from the receiving transport, not the
payload: see [Execution Trust and Permission Authority](execution_trust_and_permission_authority.md).

- **Command: `workspace.get_policy`**
  - Reads the policy of a registered workspace. `workspace_id` is preferred; a
    `workspace_path` resolves to its registered workspace, or to its
    `exec_root:` key when the path is not registered.
  - Payload Schema:
    ```json
    {
      "workspace_id": "workspace-id",
      "workspace_path": "/absolute/path/to/workspace"
    }
    ```
  - Response Schema:
    ```json
    {
      "workspaceId": "workspace-id",
      "permissionMode": "default" | "full_access",
      "executionMode": "direct" | "protected",
      "hostDiscoveryPolicy": "owner_only" | "disabled",
      "revision": 0,
      "canWiden": true
    }
    ```

- **Command: `workspace.set_permission_mode`**
  - Changes one or more policy axes of a daemon-registered workspace (or an
    `exec_root:` key). The daemon resolves the root from `workspace_id`; a
    legacy `workspace_path` is ignored. `think` and `steer` never change this
    policy.
  - Widening any axis requires owner authority, which every authenticated
    client transport has (loopback, Cloud Gateway, in-process CLI); an
    unverified transport may only narrow. An optional `expected_revision`
    makes the change compare-and-swap.
  - Payload Schema:
    ```json
    {
      "workspace_id": "workspace-id",
      "permission_mode": "default" | "full_access",
      "execution_mode": "direct" | "protected",
      "host_discovery_policy": "owner_only" | "disabled",
      "expected_revision": 3
    }
    ```
  - Response Schema: the `workspace.get_policy` response shape. Success also
    broadcasts `workspace.policy_changed` with `{workspace_id, policy}` to every
    Sanad client on every platform (local and cloud) through
    `GatewayManager.publishFamilyEvent`, not only to the requester; the
    composer chip and the Workspace Settings card follow it.
  - Error codes: `invalid_request`, `permission_denied`, `stale_revision`
    (with `current_revision`), `workspace_not_found`, `workspace_unavailable`,
    `policy_update_failed`.

- **Tool result `errorCode` (Plan 83, additive):** live `tool_result` events and `get_session_history` `tool_result` rows carry the typed outcome as `errorCode` when one exists (for example `permission_denied` for a denied call that never ran). Older clients ignore it.

#### B.2. Remote CLI Relay Commands (Plan 102)
- **Command: `device.cli.execute`**
  - Relays structured CLI command execution (`argv`, `stdin`, `timeout_seconds`) to the target Agent's existing `SanadCommandRunner`.
  - Streams `device.cli.stdout`, `device.cli.stderr`, and structured `device.cli.event` lifecycle envelopes before emitting a single terminal `device.cli.result`.
  - Complete schema, error codes, and boundaries: see [Remote CLI Relay Protocol](remote_cli_relay_protocol.md).

- **Command: `device.cli.cancel`**
  - Aborts an in-flight CLI execution identified by `target_request_id` without stopping unrelated sessions.
  - Complete specification: see [Remote CLI Relay Protocol](remote_cli_relay_protocol.md).

#### B.3. User Secret Management Commands (Task 140)
Device-owner commands for listing, adding/replacing, and deleting user credentials used by Agent tools (Settings → Privacy & Security). Values travel strictly inbound into the OS vault and are never returned, echoed, logged, or exposed to the model. Complete specification: see [User Secret Management Protocol](secret_management_protocol.md).

- **Command: `secrets.list`**
  - Reads non-secret metadata for stored user secrets.
  - Response Event: `secrets.list_result` (`{"secrets": [{"name", "description", "source", "created_at", "updated_at"}], "truncated": false}`).

- **Command: `secret.set`**
  - Adds a new secret or replaces an existing value (write-only rotation).
  - Request Payload: `{"name": "VAR_NAME", "value": "val", "description": "optional"}`.
  - Response Event: `secret.saved` (`{"name", "description", "source", "created_at", "updated_at"}`).
  - Emits family broadcast `secrets.changed` (`{"name": "VAR_NAME", "change": "set"}`).

- **Command: `secret.delete`**
  - Permanently deletes a secret from vault and metadata.
  - Request Payload: `{"name": "VAR_NAME", "confirm": true}`.
  - Response Event: `secret.deleted` (`{"name": "VAR_NAME", "status": "deleted"|"not_found"}`).
  - Emits family broadcast `secrets.changed` (`{"name": "VAR_NAME", "change": "deleted"}`) on successful deletion.

#### B.4. Schedule Control Commands (Task 139)
Device-owner commands for listing, previewing, creating, editing, pausing, resuming, running, deleting,
and reading the run history of recurring schedules (Schedules screen and schedule detail). Every command
requires transport-derived device-owner authority, and a Client-created schedule is always
`owner_kind='user'`. Complete specification: see [Schedule Control Protocol](schedule_control_protocol.md).

- **Command: `schedule.list`**
  - Reads every schedule on the device, ordered by next instant.
  - Response Event: `schedule.list_result` (`{"schedules": [...], "truncated": false}`), where each row is
    the structured projection (id, name, task, kind, recurrence fields, zone, `next_run_at`, `enabled`,
    `owner_kind`, `owner_session_id`, `owner_session_title`, `conversation_mode`, route columns,
    `last_run_at`, `last_status`, `consecutive_failures`, `created_at`, `updated_at`). The Agent's English
    recurrence sentence never reaches the wire.

- **Command: `schedule.preview`**
  - Answers the next instant of a candidate definition; mutates nothing.
  - Response Event: `schedule.preview_result` (`{"valid": true, "next_run_at": "...", "zone": "+03:00"}` or
    `{"valid": false, "error_code": "invalid_schedule"}`).

- **Command: `schedule.create`**
  - Creates a device-owned schedule that needs no conversation; its conversation is created by the first
    run or Run now.
  - Request Payload: task, name, recurrence fields, `conversation_mode`, `workspace_id`,
    `provider_instance_id`, `model`.
  - Response Event: `schedule.created` (`{"schedule": {...}}`).
  - Emits family broadcast `schedule.changed` (`{"schedule_id": "...", "change": "created"}`).

- **Command: `schedule.update`**
  - Merges a partial edit (task, name, conversation mode, route columns, recurrence).
  - Response Event: `schedule.updated` (`{"schedule": {...}}`).
  - Emits family broadcast `schedule.changed` with `change: "updated"`.

- **Command: `schedule.pause` / `schedule.resume`**
  - Pause keeps the stored instant and cancels the timer; resume recomputes the next future instant.
  - Response Event: `schedule.updated` for both.
  - Emit family broadcast `schedule.changed` with `change: "paused"` / `"resumed"`.

- **Command: `schedule.run_now`**
  - Dispatches immediately, including on a paused schedule, without resuming it or shifting the next run.
  - Response Event: `schedule.run_accepted` (`{"run_id": "...", "session_id": "...", "accepted_at": "..."}`).
  - Emits family broadcast `schedule.changed` with `change: "run_now"`.

- **Command: `schedule.delete`**
  - Deletes the schedule and its run rows only; conversations and messages stay readable.
  - Request Payload: `{"id": "...", "confirm": true}`.
  - Response Event: `schedule.deleted` (`{"id": "...", "deleted": true}`).
  - Emits family broadcast `schedule.changed` with `change: "deleted"`.

- **Command: `schedule.runs`**
  - Reads one bounded, newest-first page of a schedule's run history.
  - Request Payload: `{"schedule_id": "...", "limit": 50, "cursor": "..."}`; a cursor minted for another
    schedule is rejected.
  - Response Event: `schedule.runs_result` (`{"schedule_id": "...", "runs": [...], "has_more": false}`),
    where each run is exactly id, `run_at`, status, trigger, `duration_ms`, error, `session_id`,
    `message_id`, `has_position`, and `anchor_event_id`. `anchor_event_id` is the canonical history event
    id of the run's user message (`history:<session_id>:<message_row_id>:user_message:0`) and is the value
    Open conversation passes to `session_history`; it is `null` when the run has no position or its
    message row is no longer active, and `message_id` is never a substitute for it.

- **Event: `schedule.run_failed`** (Agent → Sanad client family, live and model-invisible)
  - Published to the run's conversation when a run reaches `failed`, carrying `schedule_id`,
    `schedule_name`, `run_id`, `session_id`, `consecutive_failures`, and `suggest_pause`. It carries no
    error text: the bounded, redacted failure text stays in the run row and is read through
    `schedule.runs`. It is never written to model history and nothing disables the schedule.


#### B.5. Session Deletion
- **Command: `delete_session`** (Client or CLI → Agent)
  - Deletes the session row and its attachment files, then emits two events.
  - Response Event (requester only, `delivery.scope = origin`): `session_deleted` with
    `request_id` and `session_id`, so the requester can correlate its own command.
  - Family broadcast (`delivery.scope = platform_family`, `sanad_client`): `session_deleted` with
    `session_id` only. A deletion is not a per-requester detail: a session removed by the `sanad` CLI or by
    another device must disappear from every connected Client without a restart or a manual refresh.
  - The announcement carries no request identity, so it cannot release another client's in-flight send,
    and applying both copies is idempotent for the requesting Client.


#### B.6. Workspace File Read Command (Task 727)
- **Command: `read_workspace_file`** (Client → Agent)
  - Reads one bounded page of a file inside a registered, trusted workspace on behalf of the
    authenticated transport. The caller is the stamped `CommandAuthority`, the envelope's
    `device_id` (accepted only when it is one of the daemon's admitted device ids) and the
    envelope's `session_id`; the model's permission mode is never consulted, and the command
    creates no session, turn or approval. `request_id` is required so the reply stays correlated.
    A signed-in owner's cloud Client may read too: the cloud admission the other workspace commands
    use must pass (device, correlated request id), the session must exist on this Agent and be bound
    to the registered workspace the request names, and the reader's confinement applies unchanged.
  - Request Payload:
    ```json
    {
      "request_id": "uuid",
      "session_id": "uuid",
      "workspace_id": "workspace-id",
      "path": "relative/path.txt",
      "offset": 0,
      "limit": 2000,
      "expected_revision": "opaque"
    }
    ```
    `path` is workspace-relative; `offset` is a zero-based line offset and `limit` an optional line
    count; `expected_revision` is optional and refuses a page from a changed file.
  - Response Event: `workspace_file_content`
    ```json
    {
      "request_id": "uuid",
      "content": "text",
      "size": 12,
      "modified_at": "2026-01-02T03:04:05.000Z",
      "binary": false,
      "redacted": false,
      "truncated": true,
      "next_offset": 1,
      "revision": "opaque"
    }
    ```
    `binary` is a result with empty content. `truncated` means more lines exist and `next_offset`
    continues the read. The JSON-encoded reply text is capped at 128 KiB of UTF-8, trimming trailing
    whole lines, so an escaped or multibyte page stays inside one frame.
  - Refusals are `error` events carrying `request_id`, one typed `code` and a generic message, with no
    content or file metadata: `caller_not_authorized`, `wrong_device`, `wrong_session`,
    `ambiguous_caller`, `workspace_unavailable`, `invalid_path`, `outside_workspace`,
    `symlink_refused`, `not_a_regular_file`, `protected_path`, `credential_file`, `not_found`,
    `too_large`, `stale_revision`, `file_changed`, `io_error`, `busy`, `timeout`.
  - Negotiation is additive: the Agent advertises `workspace_file_read_v1` in its capabilities. An
    older Agent omits it and silently ignores the unknown command, so the Client resolves one
    unsupported state without sending anything; it never starts a model turn or reads a file
    locally. An Agent that accepts the command but has no reader replies `workspace_unavailable`.
  - Caller model, confinement, paging, redaction and the written limits:
    [Workspace File Content Reading](workspace_file_content_reading.md).


#### B.7. Read Aloud Commands (Tasks 1348, 1385)
Read Aloud works on the local route and over the hosted relay, which forwards these commands and
events untouched. The Agent sends sound only to the requesting Client. Nothing is stored in the
conversation and no text is logged. Agent-side ownership: see [Read-Aloud](read_aloud.md).
`capabilities.read_aloud` is a boolean and is true when the chosen voice can work: the installed local
voice helper, or the chosen cloud connection with a key and a bound model and voice (task 1374).

The Gateway capability projection drops `read_aloud`, so a hosted Client (the phone) asks the Agent
`read_aloud.state` over the generic device command; the local route keeps reading the capability.

Task 1384 adds the voice-list and choice commands below. They travel on the same
explicit-device command envelope (`device_command` / `execute_command`) as every other device command
and are routed by the Agent on both the local and the cloud connection, with no Gateway change. A Client
shows the read-aloud button when `capabilities.read_aloud` is present as a boolean; only the value
true reads at once (see [Read Aloud](read_aloud.md)). Every refusal of these commands is
an `error` event with the request's `request_id`, a typed `code` and a message; one typed code is used
for an unknown field type or a missing required field (`invalid_request`).

- **Command: `read_aloud.speak`** (Client → Agent)
  - Speaks one sentence: `{"request_id": "uuid", "text": "...", "voice": "male"|"female"}`. `text` has
    at most 2000 characters (UTF-16 code units). A stored local choice speaks with its recorded
    `male` or `female` voice; with no stored voice the request's `voice` (or default) stays.
  - Several sentences may be sent at once. The Agent speaks one at a time, in the order it received
    them. The queue is shared by all Clients of the device and holds up to 16 requests total, including
    the active request, with at most four per Client. An excess request gets `read_aloud.error` (`failed`).
  - A second `speak` with the id of a request that has not ended is ignored.
- **Command: `read_aloud.cancel`** (Client → Agent)
  - `{"request_id": "uuid"}` ends the sender's own request, waiting or speaking, at once. An unknown or
    finished id gets no answer.
- **Command: `read_aloud.state`** (Client → Agent) and **Event: `read_aloud.state_result`**
  (Agent → asking Client)
  - `{"request_id": "uuid"}` asks whether the Agent can read aloud now with its chosen voice. The
    answer is `{"request_id", "available": true|false}` and goes only to the sender. An older Agent
    ignores the command, so the Client shows no button and no error.
- **Order (Task 1385):** `speak` and `cancel` also carry `reading_id` (one per start and resume) and
  `seq` (an increasing number per command in that reading). The Agent keeps per Client the highest
  accepted number of its last four readings, plus up to 32 cancelled request ids for 30 s. A command
  whose number is not newer than the highest accepted one is dropped, so a late `speak` never starts
  and a stale `cancel` cannot end a newer request. A `speak` of a cancelled id, or with an older
  number in that reading, is answered `read_aloud.done {cancelled: true}` and never queued. A Client
  without `reading_id`/`seq` keeps the older behaviour.
- **Event: `read_aloud.audio`** (Agent → requesting Client)
  - `{"request_id", "seq", "sample_rate", "pcm"}`. `seq` starts at 0 and grows by 1 inside one request;
    `pcm` is base64 of 16-bit little-endian mono sound, at most 64 KiB of base64 per event.
- **Exactly one end for each request:**
  - `read_aloud.done` — `{"request_id", "cancelled": true|false}`.
  - `read_aloud.error` — `{"request_id", "code"}` with `not_installed` (the local helper is not installed),
    `unsupported_language` (the voice found nothing it can read, or its voice lists no such language, as Deepgram's voices list no Arabic), `reading_active` (a sample asked while a reading of the same Client is live), `missing_key` (the chosen cloud voice has
    no stored connection or key), `limit` (the cloud voice reached its limit: HTTP 429 or a quota refusal),
    `terms_required` (the cloud provider refused the voice until the account accepts that model's terms),
    or `failed` (everything else, including a text that is empty or too long and an unknown voice). A
    failure never switches to another voice. Sound may have been sent before an error. A Client that does
    not know a code shows its general failure text.
- Every event has `delivery.scope = origin`, so another Client never receives it. Disconnecting
  cancels that connection’s requests without sending a terminal event to the closed socket; a hosted
  Client that is named as departed in the interest set is cancelled and answered. The hosted Client
  keeps at most one sentence in flight (the next is asked shortly before the present sound ends), so
  a silent disconnect wastes at most one sentence; the local route keeps asking the next sentence
  when the present one starts sounding.
- An older Agent ignores the commands and sends no answer.

**Voice list and choice (Task 1384):**

- **Command: `read_aloud.options`**
  - `{"request_id"}`. Answers `read_aloud.options_result` — `local_models`: one row (`id:
    "eghelper"`, `name`, `installed`, `download_bytes`, `default_voice`, `voices`: `[{id, name, gender?}]`) — and
    `providers`: every usable stored connection whose template has a cloud voice binding (key
    present, sign-in not known invalid), as `{provider_id, name, models: [{id, name, voice_count}], voice_count, default_model, default_voice}`.
    The default fields are additive; older Agents may omit them.
    Each model's `voice_count` is that model's own fixed-catalog count read locally, or `null`
    when the provider's voices are listed from the account (unknown without asking the account);
    the provider's `voice_count` stays the distinct-id union across its models for older Clients.
    Disk and provider-runtime reads
    only; no network.
- **Command: `read_aloud.voices`**
  - `{"request_id", "provider_id", "model"}`; `provider_id` is `"local"` or a connection UUID.
    Answers `read_aloud.voices_result` `{request_id, voices: [{id, name, gender?, languages?}]}`;
    `gender` is present only when the source states it, and `languages` (every provider-stated
    token) only when the source states any. A fixed catalog answers locally; an account provider
    performs its binding's bounded voice-list GET. Refusals: `invalid_request`, `provider_not_found`,
    `unsupported_provider`, `unknown_model`, `missing_key`, `sign_in_invalid`, `provider_changed`,
    `failed`. Discard a pending account result if the connection is removed or its key changes.
- **Command: `read_aloud.select`**
  - `{"request_id", "provider_id", "model", "voice"}`. Validates the connection, binding, local
    usability rule (key present, sign-in not known invalid), model and voice before writing (an
    account provider's voice must be in its account list); an unusable connection refuses without
    replacing the stored choice. Writes the stored choice (writes
    run one after another; each caller gets the answer of its own write) and answers
    `read_aloud.select_result` `{request_id, provider_id, provider_name?, model, model_name?, voice,
    voice_name?, ready, reason?}`. `ready` is false with `reason` one of `invalid_choice`,
    `not_installed`, `provider_missing`, `unsupported_provider`, `unknown_model`, `unknown_voice`,
    `missing_key`, `sign_in_invalid`; a stored choice that later becomes unusable stays stored with
    its reason. Refusals: `invalid_request`, `provider_not_found`, `unsupported_provider`,
    `missing_key`, `sign_in_invalid`, `unknown_model`, `unknown_voice`, `failed`.
- **Command: `read_aloud.sample`**
  - `{"request_id", "reading_id", "seq", "provider_id", "model", "voice", "language"}` with
    `language` one of `ar`, `en`. Speaks the one fixed sample sentence of the given voice through the
    session owner (ordinary `read_aloud.audio` / `done` / `error` ending) and never changes the stored
    choice; the reading number rules and `read_aloud.cancel` apply as for a reading. Voice and
    provider are proven before any synthesis, with the refusal codes of `read_aloud.select` plus
    `unsupported_language`. While a reading of the same Client is live the sample is refused
    `reading_active` without audio. Cloud cache hits are free and an overlapping press for the
    same sample cannot make a second paid request: it returns `sample_not_cached` if the first
    press leaves no complete entry. Full rules: `docs/technical/read_aloud.md` (task 1398).
- **Command: `read_aloud.package`**
  - `{"request_id", "action"}` with `action` one of `install`, `cancel`, `delete` for the one
    device package (`eghelper`). Progress is `read_aloud.package_progress` `{package_id,
    received_bytes, total_bytes, phase, bytes_per_second}`; endings are one
    `read_aloud.package_status` `{package_id, hosted, installed, installing, download_bytes,
    installed_bytes, install?}` or one `error` with a closed code (`invalid_request`,
    `unsupported_platform`, `not_hosted`, `busy`, `storage_full`, `checksum_mismatch`,
    `download_failed`, `extract_failed`, `failed`) and a fixed message — never both. Progress
    and endings include `request_id` for origin delivery. While an
    install runs, `read_aloud.options` carries its snapshot as `local_models[0].install`. The
    download is daemon-scoped: a client that leaves is detached and hears nothing more, and
    only `cancel` stops it. Full rules: `docs/technical/read_aloud.md` (task 1397).



#### C. Reverse Tool Result
- **Event: `tool_result` (Client → Backend)**
  - Dispatches execution output of client-side tools back to the backend.
  - Payload Schema:
    ```json
    {
      "run_id": "uuid",
      "result": "Output payload string"
    }
    ```

#### D. Account Lifecycle & Deletion
- **Transport & Authentication:**
  - Carried strictly over authenticated client Socket.IO connections.
  - Carries NO bearer tokens or user identifiers in event payloads; user identity and session family are derived by the Gateway from the authenticated socket connection.
  - Correlated request-response pattern using `request_id`.
- **Event: `get_account_lifecycle` (Client → Backend)**
  - Requests account lifecycle snapshot of active client sessions and connected agent devices.
  - Payload Schema:
    ```json
    {
      "version": 1,
      "limit": 100,
      "request_id": "string"
    }
    ```
  - Response Event: `account_lifecycle_response` (Backend → Client) with items and presence status.
- **Event: `revoke_account_principal` (Client → Backend)**
  - Revokes a specific client session or agent device principal.
  - Response Event: `account_lifecycle_revoke_result` (Backend → Client).
- **Event: `delete_account` (Client → Backend)**
  - Initiates permanent transactional deletion of the authenticated account, cloud sessions, credentials, credits, devices, and associated cloud metadata.
  - Payload Schema:
    ```json
    {
      "version": 1,
      "confirmation": "DELETE_ACCOUNT",
      "request_id": "string"
    }
    ```
  - Response Event: `account_lifecycle_delete_result` (Backend → Client) emitted to caller after database commit and before distributed eviction:
    ```json
    {
      "version": 1,
      "request_id": "string",
      "status": "ok",
      "result": "core_deleted",
      "cleanup_status": "pending",
      "idempotent": false
    }
    ```
  - `core_deleted` confirms the database commit, not completion of distributed cleanup. `completed` is emitted only when cleanup is complete. A timeout or transport loss before a trustworthy result is an unknown outcome; the Client must not report success or automatically resubmit deletion. A later authenticated `auth_revoked` terminal event may still sign the Client out.
  - Distributed Eviction & Disconnection:
    - Publishes to Redis `auth:account_deleted`, `auth:family_revoked`, and `auth:device_revoked` channels.
    - Connected app sockets for the deleted account receive `auth_revoked` (`{"version": 1, "reason": "account_deleted"}`) before disconnection.
    - Connected agent/device daemon sockets are disconnected directly.
    - Purges Redis presence, capability, and tool keys with durable state tracking and service lifecycle recovery.
  - Local Data & Sign in with Apple Notice:
    - Agent-owned local conversations and workspace files on user machines remain completely preserved.
    - Sign in with Apple manual revocation guidance (Apple TN3194): Apple account refresh tokens are not stored or retained on Sanad servers. Users who signed in via Apple may manage or revoke Sanad access in Apple ID settings (Settings > Apple ID > Sign in with Apple > Sanad > Stop using Apple ID) or at https://appleid.apple.com.


---

### 2.2. Backend ↔ Daemon (Bridge Events)

#### A. Registration
- **Event: `register_device` (Daemon → Backend)**
  - Registers the running local agent with the Gateway.
  - Payload keeps the device-runtime `capabilities` object separate from the
    `transport_capabilities` negotiation list; `delivery_presence_v1` belongs
    only to the latter and must not replace the runtime capability object.
  - Payload contains the system's unique `hardware_id` (obtained from `auth.json`).
  - First pairing sends `pairing_token` plus an agent-generated and
    pre-persisted `proposed_device_token`. The Gateway atomically binds
    `hardware_id`, replaces the pairing-token hash, and rejects later replay.
  - A normal reconnect sends only `device_token`. If the first
    `register_success` was lost, retrying the original pair is idempotent
    because the Gateway can authenticate the already-installed proposed token.
- **Events: `register_success` / `register_failed` (Backend → Daemon)**
  - Confirms the connection and maps the connection session to a canonical `device_id`.
  - `register_success` never returns a plaintext device credential. The daemon
    promotes its pre-persisted proposed token and removes the initial pairing
    token only after this event.

#### B. Device Capabilities
- **Event: `get_capabilities` (Client → Backend)**
  - Queries target device specs.
- **Event: `capabilities` (Backend → Client)**
  - Returns device capabilities (e.g. supported plugins, tools, file browsing).
  - `stream_sequence_v1` advertises that assistant deltas carry `stream_seq` and that the daemon answers `session.stream_state`. It is additive: a consumer that never reads it keeps arrival order, and an older Agent simply omits the key.
  - `background_tools_v1` (`{"version": 1, "tools": ["shell_execute", "system_ask_user", "system_secrets", "system_request_secret"], "task_source": 1}`) advertises the tools that accept `tool_background_request` and `tool_cancel_request` (§4.7) and, in the additive `task_source` member, the Client's background task source (the two task reads, the `sessions_list` counts and the live counts signal, Task 927). `system_request_secret` is the legacy Plan 84 name kept so an older Client keeps the form's background controls. An older Agent omits it; a Client that sees no list shows no background control, and one that sees no `task_source` keeps its history-only view.
  - `read_aloud` (`true`) advertises that the Agent answers `read_aloud.speak`, `read_aloud.cancel` and `read_aloud.state` ([Read Aloud](read_aloud.md)). An older Agent omits it and the Client shows no read-aloud button. The Gateway projection drops it, so a hosted Client asks `read_aloud.state` instead (§B.7).
  - `agent_version` is the running Agent release version (for example `1.0.28`), additive inside the nested `capabilities` object and independent of the `bridge_version` protocol sentinel. Older Agents omit it; Clients treat absence as unknown and never substitute the Client version.
  - Must remain safe on first run with zero configured providers or zero legacy data. This event is not allowed to depend on default-provider resolution or live LLM adapter creation.
  - Provider model catalogs are not part of `capabilities`; they are queried through provider-runtime commands such as `model.snapshot` and `model.refresh`.
  - **Note:** Capabilities are tied to `device_id` (not `device_type`) in Redis and envelopes.

#### C. Event Stream Forwarding
- **Event: `device_event` (Daemon → Backend → Client)**
  - Streams thought outputs, status updates, or tool execution requests.
  - On the Local Gateway, a session-bound event keeps the explicit `device_id` captured when that session was bound. Unrelated capability, model, or settings commands sharing the WebSocket cannot overwrite the session event identity. Socket identity is fallback-only; before the first command it is initialized to the Agent `hardware_id`.
  - Payload Schema:
    ```json
    {
      "device_id": "uuid",
      "type": "event",
      "event": "thought_stream",
      "payload": {
        "session_id": "uuid",
        "content": "Continuing to search...",
        "run_id": "run-1",
        "model_step_id": "model_step_1",
        "stream_seq": 7
      }
    }
    ```
  - **Stream ordinals (Task 175, additive).** `thought_stream` and
    `reasoning_stream` payloads carry `stream_seq`: an integer that starts at `1`
    for each stream key, increases by exactly `1`, and never wraps. The stream
    key is the stream kind (`thought_stream` or `reasoning_stream`) plus
    `model_step_id`, falling back to `run_id` when a producer has no step
    identity; one run owns the counters, so a new run starts every key at `1`
    again. The Agent allocates the value once at the stream source, before the
    in-flight projection and before fan-out, so the local and cloud copies of one
    delta carry the identical number. Terminal events and history rows never
    carry it, and a producer that omits it stays valid: a consumer that sees no
    ordinal keeps arrival order for that stream.
  - **Restart boundary (Task 175).** Ordinal continuity is claimed only for one
    live run and one model step. A suspended-resume continuation begins a fresh
    model step before it streams, so its keys start at `1` under a new step
    identity instead of reusing the checkpoint's key; no durable sequence state
    exists, so a daemon restart never promises the same key continues its
    numbering.
  - **Client ingestion (Task 175).** A consumer that reads `stream_seq` orders
    each stream key, drops a duplicate or stale ordinal, and holds a delta that
    arrives ahead of its predecessor in a bounded window (500 ms, 32 deltas,
    64 KiB, at most 8 concurrent keys per session). When the window cannot
    close, it asks `session.stream_state` at most once per 2 s per session with
    one request in flight, adopts the returned snapshot as whole text, and
    continues from its watermark. A delta without an ordinal keeps plain
    arrival order for the life of that stream, and an `absent` answer keeps the
    last good text instead of reloading history. `stream_sequence_v1` only
    enables that repair request; the ordinal on the delta decides ordering. A
    repair answer that returns after a session switch, a turn terminal, or a
    disposal is discarded: it can never inject text into another conversation.
  - Supported sub-event names (`payload.event` or `event` type):
    - `user_message`: Acknowledges incoming message.
    - `step_start`: Begins processing a turn.
    - `thought_stream`: Streaming thought/answer text delta; `thought`: a completed non-terminal step carrying its full text (not a delta to append after its stream).
    - `tool_use`: Details of the tool being called.
    - `execute_tool`: Requests local agent command line / browser execution.
    - `tool_result`: The output of a tool run.
    - `background_result`: The machine-origin second entry of a finished background task (see the Background Tools wire contract).
    - `hook_output`: The machine-origin entry of a configured SessionStart hook's delivered output (see the `hook_output` event contract below and [SessionStart Hook Architecture](session_start_hooks.md)).
    - `final_answer`: The final response text.
    - `session_title`: Updates the session's chat title.
    - `workspace.policy_changed`: Emitted when a workspace permission policy changes (payload: `{ "workspace_id": "id", "permissionMode": "default" | "full_access" }`).
    - `error`: Signals a daemon processing failure.

The gateway accepts `device_event` only from a connection authenticated as a
daemon. An app connection cannot inject events into this path. Delivery follows
an explicit policy:

- Explicit cross-interface state events use the user room regardless of request
  correlation so every interface refreshes its shared inventory.
- Other events matching a registered `request_id` return only to the requesting
  app socket. This includes a Gateway or Agent `error` event that repeats the
  request id, so the Client completes the pending request with it. Sanad
  Client treats such a correlated `error` event, and a reply whose payload
  holds an `error` object, as a failed request (`ConversationCommands` reply
  helpers through `data/transport/command_response_errors.dart`), never as an
  empty result.
- Live conversation events (`user_message`, thought/tool streams,
  `final_answer`, suspension, stop, and error events) broadcast to every app
  interface owned by the user. Each event retains `device_id` and `session_id`,
  allowing clients to update background session state without rendering it in
  the currently selected conversation.
- Only explicitly allowlisted cross-interface state events, such as session
  inventory changes and workspace policy changes, broadcast to
  `user_app_{user_id}`.
- A correlated event with an expired or missing origin is dropped rather than
  broadcast, preventing a private response from leaking to another interface.
- Platform-family delivery is ordered per session: every event of one session is
  handed to each platform in the order the runtime emitted it, while two
  sessions are delivered independently. Session-less inventory and capability
  events share one device-wide order. Inside each delivery the local copy is
  still awaited before the cloud copy, so ordering never trades away the
  local-first rule (Task 175).

Private snapshot responses still use `request_id` and return only to their
requesting socket. Receiving live events for another session must update that
session's processing and notification state, while the client presentation
continues rendering messages only for its selected session.

### Authoritative Session Execution State (Plan 31)

The daemon publishes `session.execution_state_changed` only after the durable
work-item mutation and execution-snapshot recomputation have committed. The
payload is the complete authoritative snapshot:

```json
{
  "session_id": "session-id",
  "state": "queued|running|waiting|blocked|resuming|stopping|idle",
  "work_item_id": "nullable-work-item-id",
  "request_id": "nullable-request-id",
  "revision": 4,
  "updated_at": "2026-07-15T12:00:00.000Z",
  "turn_started_at": "2026-07-15T11:58:35.000Z",
  "elapsed_ms": 85000
}
```

`turn_started_at` is the stable accepted-work timestamp for the representative
work item and survives queued, running, waiting, blocked, resuming, and stopping
transitions. `elapsed_ms` is an observation computed when the payload is
serialized. It lets a client anchor a local display ticker without comparing
the client clock to the daemon clock. Reopening or reconnecting receives a fresh
observation through the existing session query snapshot.

`session.runtime_notice` and `session.runtime_notice_cleared` include
`execution_revision`, copied from the authoritative snapshot after the owning
work transition commits. A client rejects a notice older than its accepted
snapshot and rejects a clear older than the notice it would remove. During
history hydration, an older daemon notice without this field is bound to the
`execution_snapshot.revision` returned in the same envelope.

A `session.runtime_notice` carries a transient `wait_kind` when the deadline has
a specific meaning. `wait_kind: "usage_reset"` marks a validated provider
usage-window reset: `resume_at` is then the absolute reset instant, and the
Client renders that absolute local time instead of a seconds countdown
(`waiting` = retry scheduled for that instant, `blocked` = the limit resets at
that instant with no automatic continuation promised). The field is absent for
ordinary throttle waits, and `resume_at` is omitted when no deadline was proven,
so a rejected reset never renders a fabricated time.

A `session.runtime_notice` also carries the additive `provider_message` (card
248): the card body without the English retry sentence appended to `message`.
`message` stays unchanged for the CLI, an old Client and saved rows; a Client
that writes the retry sentence itself from `reason` and the counters renders
`provider_message` and, when the field is absent, renders `message` as-is with
no second retry sentence. The field is built and redacted by the same notice
body owner as `message`.

Actual changes to `(state, work_item_id, request_id, turn_started_at)` advance
the per-session revision once. An idempotent recomputation neither advances the
revision nor publishes another event. A later query may return a greater
`elapsed_ms` for the same revision; clients treat that value as a refreshed
observation, not conflicting execution authority. Delivery uses `platform_family=sanad_client`; the
runtime mints one `event_id` before GatewayManager fan-out, and local and cloud
copies retain that same identity and payload.

A tail or anchored `session_history` contains `execution_snapshot`; an `older`
page intentionally omits all runtime-only projections. The same runtime-state
reply also carries `background_tasks`, using the same summary shape and parser
as a `sessions_list` row (`running`, `awaiting`, optional
`awaiting_tool_call_ids`). A current Agent always includes both counts on that
reply, including `{running: 0, awaiting: 0}` when no task remains live, so an
open conversation outside the first list page settles without a third request.
An older Agent omits the field and the Client leaves its retained summary
unchanged. The Client applies the reply summary only in its connection epoch
and only when no newer summary was applied since the request started. The Agent
reads only live task statuses and tool-call IDs through the session/status index;
older and newer cursor pages do not run that lookup.
Every row in a paginated `sessions_list` contains its own `execution_snapshot`. A session with no
persisted snapshot row is represented explicitly as `idle/revision=0`, with
null work/request identities and the Unix epoch as its stable virtual timestamp.
Missing terminal, in-flight, or runtime-notice events must not be interpreted as
evidence of idle state.

On daemon restart, execution snapshots are recomputed from restored durable
work. `running`, `waiting`, `blocked`, and safely normalized `resuming` work
remain non-idle; a process-local `stopping` projection is discarded and
derived again from the durable work rows owned by the new process.

### Session history page contract

`get_session_history` accepts `session_id`, optional `limit` (`1..200`, default
`100`), and exactly one optional mode selector:

- `cursor`: an opaque older-page cursor returned as `next_cursor`;
- `anchor_event_id`: a stable `history:<session>:<row>:<kind>:<ordinal>` event
  identity used to restore an idle reading position. An anchor page begins at
  the owning persistence row and reads newer rows in chronological order, so
  even the oldest saved anchor restores following context instead of a
  single-row timeline. `has_more`/`next_cursor` still describe rows older than
  that anchor.

The `session_history` response contains `page_kind` (`tail | older | anchor | newer`),
chronological `messages`, older-direction `has_more`/optional `next_cursor`,
newer-direction `has_newer`/optional `next_newer_cursor`, and
`history_revision`. An anchor response may expose both directions. Both cursors
are opaque, session-bound, fingerprinted keyset cursors; a newer cursor carries
its direction internally and cannot be reinterpreted as an older cursor. The daemon bounds each page to 1 MiB of persisted message
JSON while retaining at least one oversized record so the cursor always
advances. One persistence row is projected atomically, so reasoning, thought,
tool-use, and final-answer fan-out never splits across pages.

Errors are request-correlated under `payload.error`: `invalid_request`,
`invalid_limit`, `invalid_cursor`, `stale_cursor`, or `anchor_not_found`. Cursors
bind session id, row boundary, history revision, and a redacted boundary
fingerprint. A cross-session, deleted, or rewritten boundary fails closed.
Local and cloud transports dispatch this same handler and envelope.

### Session status projection (`get_session_status`)

`get_session_status` (`payload: { session_id }`) is the bounded polling query
owned by `SessionStatusHandler`; its request-correlated response is
`session_status`. For a known session the payload contains the canonical session
identity/route/timestamps (`title`, `created_at`, `updated_at`, route fields),
`execution_snapshot`, `in_flight`, optional `runtime_notice`,
`pending_permission_request`, whole-session `summary`/`message_count`,
`failed_turns` (active display-only failed-turn row count), optional
`latest_failed_turn` (the same bounded descriptor projected into history), and
the latest visible `compaction` (`compaction_id`, `status`, `trigger`) when one is
rendered. It never reads a history page, projects history rows, or returns
`messages`; an unknown session omits `title`/`created_at`, and a missing
`session_id` returns `error` with code `invalid_request`.

`summary` mirrors the `_summarizeMessages` counts over the whole active session
history: `message_count`, `user_messages` (including embedded steered rows),
`final_answers`, `tool_calls`, `tool_results`, `reasoning_rows`, and
`thought_rows`. `message_count` also includes the visible synthetic history rows
(compaction lifecycle, fork marker, and automatic-failover notices) using the
same inclusion rules as history, while manual route transitions remain excluded.
Counts come from a narrow streaming SQL classification scan that retains only
the fields and lookahead needed for classification, never bulk-decodes or
retains active message rows. Latest compaction selection and visible compaction
count match full-history lifecycle placement, using narrow active-row anchor
lookups (with a streaming fingerprint fallback only for relocated anchors),
including anchor relocation and multiple operations.

The CLI default `session show` and `session retry` pre-check query
`get_session_status`; `--include-messages` remains the explicit
`get_session_history` path. When an older daemon rejects the status command as
unknown/unsupported or leaves a live socket unanswered until the bounded status
probe timeout, the client falls back once per process to `get_session_history`.
Real transport failures are not masked by that fallback. One CLI probe shares a
single budget from process entry (`min(connectTimeout + requestTimeout, 19s)`):
status detection consumes only what remains after reserving the legacy history
request allowance, and while the outer budget is live an unknown daemon always
gets a small positive status window so a responsive current daemon stays on the
status path after slow startup. Fallback to history happens only on the existing
unsupported/no-response signals using the remaining budget; if the outer budget
is already spent the CLI returns a timeout instead of forcing history. A silent
old daemon therefore cannot consume the history read's allowance or the
supervisor's 20s probe cap.

Local gateway probe logging is quiet: an anonymous ephemeral socket logs socket
accept, `register_success`, disconnect, the read-only probe commands
(`get_session_status`, `get_session_history`, `session.stream_state`,
`get_sessions`), and `session_status`/`session_history` responses at FINE, so an
anonymous status probe emits zero INFO lifecycle, command, or response records.
A socket identified by a valid `client.hello` keeps one concise INFO connect and
one INFO disconnect line using its privacy-safe Client tag. Mutating commands
remain INFO, including `tool_permission_response`.

### In-flight stream projection (Task 175, additive)

`session_history` also returns `in_flight` when a turn is still streaming: one
whole-text projection of the single running assistant stream, never a delta and
never a history row. It carries the stream identity (`type`, `status`,
`run_id`, `turn_id`, `model_step_id`), the accumulated `content`, and two
ordering facts:

- `snapshot: true` marks the text as authoritative and complete through the
  sequence it reports, so a consumer replaces its text instead of appending it;
- `stream_seq` is the sequence of the last delta already contained in
  `content`, using the same counter a live delta carries. A consumer that adopts
  the projection from sequence `N` drops any later delta of that stream key at
  or below `N`.

A projection written by a producer that does not stamp sequences omits
`stream_seq`; the snapshot flag still applies. Neither field is persisted: the
projection is in-memory, no history row and no durable column carries stream
sequence metadata, and a daemon restart simply starts with no projection.

### `session.stream_state` (Task 175)

A narrow repair query for one running stream. The request accepts exactly
`session_id` (and the usual `request_id` correlation) and the response event is
`session.stream_state_result`:

```json
{ "state": "streaming", "stream": { "snapshot": true, "stream_seq": 4, "content": "…" } }
{ "state": "absent", "reason": "idle" | "unknown_session" }
{ "error": { "code": "invalid_request", "message": "session_id is required" } }
```

It answers from the in-memory in-flight projection alone — no pagination, no
row projection, no cursor, no timeline rebuild — so a consumer repairs one
stream instead of reloading a conversation. A missing or blank `session_id`
fails typed; a session this daemon does not own answers `absent` rather than
leaking another session's state. Both transports dispatch this same handler and
envelope, and the capability block advertises it as `stream_sequence_v1`.

### Live context usage projection

Eligible `tool_use` and `final_answer` events may carry `context_usage`. The
projection represents one completed LLM invocation and uses canonical optional
fields: `input_tokens`, `output_tokens`, `total_tokens`, `cached_tokens`,
`reasoning_tokens`, `context_window_tokens`, `model_id`,
`provider_instance_id`, `run_id`, `model_step_id`, and `observed_at`. Token
values are copied from the latest provider response after key normalization;
missing values are not inferred and values from multiple invocations are never
combined.

The daemon persists the latest projection per session and on the corresponding
assistant message. `session_history` returns it at payload level and on the
latest eligible reconstructed event. For legacy history without a projection,
the daemon derives one from the last assistant message carrying provider usage,
without accumulating earlier messages. `sessions_list` rows include the latest
projection when one is persisted. The client displays `cached_tokens` as
`Cached input` when present and never displays cache-write usage.

### `get_sessions` Pagination Contract (Plan 32a)

- `get_sessions` accepts optional `workspace_id`, `unscoped_only`, `limit`, and `cursor`.
- `workspace_id` and `unscoped_only=true` are mutually exclusive; invalid combinations must return a structured query error instead of silently falling back.
- `unscoped_only=true` selects sessions that no registered workspace owns: `workspace_id IS NULL` **plus** every `exec_root:<root>` session. An execution root is not a registered workspace, so the alternative is a session that no list returns; the root itself stays visible to clients through the session payload's `execution_root`/`workspace_path` and the permission picker's tooltip. A `workspace_id=exec_root:<root>` query still selects that root's sessions on its own.
- `limit` is server-owned: missing uses the daemon default, invalid/non-positive values are rejected, and oversized values are capped centrally.
- Ordering is authoritative: `last_user_message_at DESC`, then `session_id DESC`.
- After session creation, only canonical user acceptance updates `last_user_message_at`. Fork creation initializes the child at its commit time so it appears first; assistant/tool/system events must not reorder the session list.
- Session/workspace/provider/model updates must preserve the stored `last_user_message_at`; only a newly accepted canonical user message may advance it.
- The cursor is opaque to clients and encodes the normalized ordering pair (`last_user_message_at`, `session_id`).
- `sessions_list` responses that carry a `request_id` are request-scoped snapshots. Clients must not treat filtered/paginated responses as the shared default sidebar stream automatically.
- During reconnect, stale cached sessions may stay visible temporarily, but the first authoritative daemon response must replace the visible snapshot rather than merge cached rows into it.
- Until Plan 32b converts the legacy sidebar consumer to explicit pagination, the compatibility path for `getSessions()` without a query may internally walk all daemon pages so older sessions remain reachable. New consumers must not depend on implicit get-all behavior.
- A `sessions_list` payload returns:
  - `sessions`
  - `has_more`
  - `next_cursor`
  - `execution_snapshot` inside every session row
  - per-session workspace metadata (`workspace_id`, `workspace_name`, `workspace_path`) when available
- `get_session_history` always returns `execution_snapshot`, while still omitting `runtime_notice`, `metadata`, and `request_id` keys when absent. A durable notice is the same recovery state as the live `session.runtime_notice` broadcast: every non-`cleared` persisted row (a `waiting` scheduled wait, a `blocked` park, a `resuming` transition, or a `fatal` rejection) is surfaced from persisted recovery state with the recovery actions widened, and only a `cleared` row is omitted. The compaction `warning` is surfaced exactly as stored. A turn re-attached after a daemon restart therefore reads the wait its dead transport had already received instead of seeing no recovery state (2026-11-09).
- A live in-memory pending elicitation is projected in the pending-permission request shape for `get_session_history` (text and JSON) and `sessions_list` (pending indicator and live session union) even when no durable awaiting-permission checkpoint exists yet; the live request takes precedence over a stale durable checkpoint and clears when answered, declined, cancelled, or stopped.
- Canonical `tool_use` events place their body only in `input`, and canonical `tool_result` events place their body only in `output`. This applies to live events and reconstructed history on both transports. The client mapper consumes those structured fields; duplicating either body in `content` unnecessarily inflates payloads.
- Reconstructed history `tool_use` rows carry `status: running|done` from the active checkpoint; a call missing from `currently_executing_tools` is `done` even before any `tool_result` row exists. Clients must honor it and keep `running` as the absent-status fallback; a completed `tool_result` enriches an already-done `tool_use` without lowering terminal status.
- A `file_read`, `file_write`, or `file_edit` `tool_use` may carry the additive `workspace_relative_path` field on live events and reconstructed history. The Agent resolves the tool `path` against the workspace's canonical root, so a workspace registered through a symlinked alias and the same file named by its canonical absolute path share one identity. The Agent stores that identity with the tool result, bound to the workspace id that was active when the tool ran; reopening history replays it without consulting today's links, so a moved, deleted, or re-pointed workspace cannot change an old row. A row without that provenance keeps the legacy resolution. Clients prefer a non-empty, non-absolute value without `..` path segments and otherwise keep their previous text fallback; an older Client ignores the unknown key, and an older Agent sends no field. A path outside the workspace carries no field, so the existing reader boundary still refuses it. Only the Agent owns this resolution.
- Route fields (`route_revision`, `route_updated_at`) and `provider_instance_id`/`model_provider` are **conditionally emitted** per session row (and in `get_session_history`): they appear together only when the session has a resolved `providerId`. A legacy session with no `provider_id` (e.g. created before routing existed) is returned without any route keys, so legacy clients never receive a partial route snapshot that would force the client to raise a `FormatException`.

---

## 3. Dual Connection Model & Scope Resolution

The Flutter client (`sanad-agent/client`) coexists with both connection paths to support hybrid execution:
1. **Cloud Gateway:** Connects to the public FastAPI Socket.IO gateway to manage remote or paired instances.
2. **Local Daemon:** Connects via a local WebSocket to `127.0.0.1:58085` to manage direct, local workspace tasks.

```mermaid
stateDiagram-v2
    [*] --> Disconnected
    Disconnected --> Connecting
    Connecting --> Authenticating
    Authenticating --> Connected_Cloud : Cloud Socket Ready
    Authenticating --> Connected_Local : Local Daemon Ready
    
    state Connected_Cloud {
        [*] --> CloudActive
        CloudActive --> LocalTakeover : Local Daemon available on same hardware
    }
    
    state Connected_Local {
        [*] --> LocalActive
        LocalActive --> CloudFallback : Local Daemon disconnects
    }
    
    LocalTakeover --> LocalActive
    CloudFallback --> CloudActive
```

### 3.1. Connection Triggers & Modes of Operation

#### A. Agent-Side Cloud Connection Trigger
- The `sanad-agent` daemon will **never** attempt to dial the central `sanad-gateway` unless two conditions are met:
  1. `ENABLE_GATEWAY=true` is set in the daemon's `.env` configuration file.
  2. A valid local authentication token (`token` in `auth.json`) is present.
- If either condition is missing, the daemon operates exclusively in **Local-Only (Offline) Mode** on the host port, completely ignoring cloud relay and avoiding infinite reconnection loop issues.

#### B. Desktop Local Authentication Exchange
- When the native Flutter client and Sanad Agent daemon run under the same Sanad Home:
  - Both derive authentication from the owner-only `auth.json` shared-document contract.
  - After login, refresh, pairing, or logout, the writer sends only `{"type":"authentication_exchange"}` through the authenticated Local Gateway.
  - The receiver reloads the file and updates memory plus cloud connection state. The event carries no credentials and cannot assert authentication state.
  - Web and mobile remain cloud-only and never participate in this exchange.

#### C. Headless Remote pairing
- For remote servers running in headless mode:
  - The user creates the device in Sanad Client and runs its generated
    one-command installer.
  - The installer saves the initial pairing token and starts the service.
  - The daemon generates the durable credential locally, and the Gateway
    consumes the initial token while binding the daemon hardware identity.
  - The client observes the authoritative Online event and can then relay
    `device_command` payloads to the remote agent.

### 3.2. Device Connection Coordinator (`DeviceConnectionCoordinator`)
- Evaluates the active socket states and matches the user's `hardware_id`.
- Resolves the active `ConnectionScope` (`cloud` | `local`) for each target device.
- **Local Reachability Rule:** If the target device's `hardware_id` matches the local machine's fingerprint, the coordinator treats it as a local candidate. It upgrades the connection to the local daemon and bypasses cloud routing when the local socket is active.
- **Supported same-device configuration:** when the Agent and the Client run on the same device, their connection is always local. The supported configurations are **local only**, and **local + cloud**, where the cloud route is additionally available. A same-device Agent and Client that communicate only through the cloud relay, with the Agent's local gateway turned off, is **not a supported configuration**: it is not a default and not a user option. Client behavior in that shape — for example Settings omitting the same-hardware device row, or a turn that does not dispatch — follows from the configuration and is not a defect; it must not be changed, because a change there risks the two supported cases.
- **Identity namespace boundary:** the desktop local inventory/cache row uses Agent `hardware_id`; a merged row retains Backend `device_id` as `cloud_device_id`, and `client_instance_id` remains independent. The coordinator uses same-hardware evidence plus live socket state. Commands target hardware identity locally and durable account device identity in Cloud; there is no third synthetic runtime identity.
- **Client display reference:** Agent lifecycle logs and Client Sessions & Devices derive the same eight-character Crockford Base32 reference from a SHA-256 digest over a namespaced authenticated `client_instance_id`; a separately namespaced `client_session_id` is the legacy fallback. This reference is display-only, never authorizes or routes work, and never exposes a raw identifier fragment. Local identity comes from authenticated `client.hello`; Cloud identity comes only from Gateway-authored `origin_client`. Origin replies retain the correlated reference while multi-recipient delivery is labeled `clients`.
- **Transition continuity:** Swapping connection scopes does not destroy the active conversation session cache. UI-side chat histories persist in-memory to prevent screen blanks during reconnects or local takeovers.
- **Restart reconciliation:** When a conversation is already bound to the local daemon, a bounded grace period keeps that binding and its cached sessions visible while the daemon restarts. The first session snapshot after reconnect is merged with the retained snapshot, then the client requests history for the active session to recover final answers, queue state, and runtime notices emitted while disconnected. A missing session in this transitional snapshot is not deletion proof; explicit `session_deleted` or an explicit manual refresh owns removal.
- **History/live reconciliation:** Reconnect and post-replay hydration treat the returned history range as authoritative without discarding retained events that are provably outside that range. Matching is kind-aware and prefers durable domain identity: user/steer rows use `message_id`, then `request_id`, then `turn_id`; assistant rows use `message_id`, then `run_id`, then `turn_id`; tools use `tool_call_id` plus phase-compatible folding; lifecycle notices use request/turn/run identity. `event_id` remains transport identity and is only a fallback for same-kind rows. Legacy user rows with no canonical identity may use same-session text plus a bounded timestamp match. Hydration merges complementary live/history fields into one canonical event, preserves richer live streaming state until terminal history arrives, and runs through one shared reducer for initial load, pagination, cache restore, and replay fallback.
- **Provider readiness during reconnect:** transport failure or timeout is an indeterminate readiness result and cannot open provider onboarding. Only a successful readiness response from the selected connected device may assert that provider setup is required.

### 3.3. Client Device Inventory Modes

The Flutter client builds its visible device list from platform-specific inventory sources:

- **Desktop clients:** merge a local inventory source with the cloud inventory when the user is authenticated. The local source represents the current machine as `This device` and exists independently from Sanad Gateway login state.
- **Web and mobile clients:** use the cloud inventory only. They must not create a local placeholder, attempt localhost daemon discovery, or expose local-only runtime controls.
- **Hybrid desktop clients:** when a cloud device has the same `hardware_id` as the current machine, the UI keeps the hardware-keyed local row and applies the Cloud display name and metadata while retaining the Backend id separately as `cloud_device_id`.
- **Canonical ordering:** desktop pins its hardware-keyed local or same-hardware merged row first, then orders every other device by `created_at` ascending. Web/mobile have no local row and are fully oldest-to-newest. The Client reapplies this ordering after initial fetch, `device_created`, updates/status changes, and local/cloud merging; equal timestamps use device id as a stable tie-breaker, while records without a creation timestamp follow timestamped records.

After hardware-id initialization, the Client idempotently rekeys legacy local active selection, route preferences, conversation context, session drafts, and viewport anchors into `hardware_id`; existing hardware-keyed destination state wins collisions and rebound destinations carry the hardware id. This compatibility step never touches Agent/Backend databases, credentials, or conversation history.

Logout clears only the cloud inventory. It must not remove the desktop local source while the local daemon remains reachable.

### 3.3.1. Device Inventory Rename

Device names are account-owned inventory metadata. The client sends `update_device` with the durable backend `device_id`, a trimmed non-empty `name` of at most 255 characters, and a UUID-backed `request_id`. The backend returns `device_updated` and echoes both `request_id` and `device_id` for success and error responses. A successful response includes the authoritative serialized device and is broadcast to the user's app room so every connected client refreshes its inventory projection.

The desktop row's `hardware_id` is never Backend mutation authority. When the visible local entry is merged with its Cloud record, the Client sends the entry's `cloud_device_id`. A local-only entry has no durable rename target.

### 3.4. Cloud App Connection Identity

The gateway treats `(user_id, hardware_id)` as one logical app connection.
When a client reconnects and authenticates a replacement Socket.IO session,
the gateway disconnects an older app socket with the same identity before the
new socket joins `user_app_{user_id}`. This prevents stale cloud connections
from multiplying daemon events. Different hardware identities may remain
connected concurrently, but command responses remain isolated to their origin;
only explicitly shared state uses the user room.

---

## 4. Message Queuing & Steering Flow

To manage state conflicts without trusting a stale client projection, Sanad
implements daemon-authoritative delivery classification, a FIFO queue, and a
durable pending-steer lifecycle. The client sends intent; the daemon decides the
actual classification from the live execution owner at admission time.

### 4.1. Delivery intent and authoritative classification

- `delivery_intent = auto` is the default and the fallback for older clients that omit the
  field. Enter and the send button use this intent. If the session owns a
  steerable `running` or `resuming` `ActiveRun`, the daemon classifies the
  request as `pending_steer`. If that run has already ended, it starts a normal
  turn. A waiting, blocked, queued, or stopping session is never treated as a
  steerable runner.
- `delivery_intent = queue` is an explicit FIFO preference sent by Control+Enter or
  Command+Enter. It queues behind older non-terminal work, but starts a normal
  turn when no older work remains at admission time.
- `steer_only = true` is an opt-in on the `steer` command for a caller that must
  never turn an instruction into a turn. When no live owner exists (`canSteer`
  false: no owned, non-stopping run, durable work outside `running`/`resuming`,
  an active recovery notice outside `resuming`, or a controlled-restart drain)
  the daemon answers with one correlated `error` event whose `code` is
  `no_active_turn`: the text is neither queued nor admitted, and an unknown
  session id is never created. Clients that omit the field — Sanad Client and the
  interactive REPL `/steer` — keep the admit-or-queue classification unchanged.
  Only `sanad session steer` opts in.
- An explicit `steer`, `session.steer`, or `think` with `mode: steer` that
  includes non-empty `attachment_ids` or an invalid attachment list is refused
  before translation at both gateway ingresses with one correlated `error`
  (`code: steer_attachments_unsupported`, `is_fatal: false`). Nothing is
  admitted, queued, started, or widened into a turn. Only an ordinary admitted
  `think` whose `attachment_ids` the daemon classifies as an auto-intent steer
  may carry files; those files travel on the delivered root user row.
- The daemon returns a classification confirmation correlated by the original
  raw `request_id`. The client does not infer `think`, `queued`, or
  `pending_steer` from local processing flags and does not insert an optimistic
  timeline or queue entry.
- A raw request id is the one wire identity across admission, queue mutation,
  steer lifecycle, history, and recovery. A client display id such as
  `user_<request_id>` must never be sent back as protocol identity.

### 4.2. FIFO queue mutations

- A queued user echo carries `metadata.queued = true` and the original raw
  `request_id`; the dedicated queued-messages panel renders that authoritative
  projection.
- Normal FIFO promotion emits the same request without the queued marker. A
  user-requested promotion to steer atomically removes the still-queued work
  item and admits the same identity to the current `ActiveRun.agentRunner`. If
  the run ended first, the daemon promotes it to a normal turn instead. If Stop
  owns the session, the item remains queued for Stop recovery.
- Delete is daemon-authoritative. The request stays visible with action-local
  progress until the daemon confirms removal. A row that has become running,
  steering, completed, or already removed returns an explicit idempotent
  outcome and is never deleted optimistically.
- Queue changes and the authoritative execution snapshot are committed
  together. Repeated promote/delete commands for one request cannot execute or
  inject the text twice. Queue-to-steer sends the original `message`, stable
  `target_request_id`, and a distinct `command_request_id`; the terminal
  `session.queued_message_steer_result` reports `promoted` or a typed rejection
  so the client always ends action-local progress.

### 4.3. Pending-steer lifecycle

The daemon persists a pending steer before confirmation and publishes
`session.pending_steer_changed` with `session_id`, raw `request_id`, `run_id`,
`generation`, `state`, `revision`, `text`, additive ordered `attachment_ids`
and public `attachments` descriptors when staged rows are readable, and
`received_at`. A delivered event also carries durable
`message_id`, `turn_id`, `history_revision`, and the causal
`anchor_message_id` and/or `anchor_tool_call_id`. Revisions increase only for
real transitions and clients ignore older or duplicate revisions.

Pending-steer admission persists the ordered admitted attachment ids in
`session_pending_steers.attachment_ids`; a same-request retry that changes that
ordered list is rejected with one correlated `error` (`code: request_conflict`)
and buffers only the durable ids. Queued promotion copies the ids from the
durable work-item payload. Delivery validates the persisted root row against the
durable reserved list and claims those staged `user_attachments` rows into the
delivered first-class root user row in the same transaction; a mismatch rolls
back the whole commit, keeps the steer pending, and lets the active turn finish.
A text-only steer keeps its unchanged semantics. Active pending-steer snapshots
and lifecycle rows project additive ordered `attachments` descriptors at read
time from the exact session/admission staged rows (`UserAttachmentPolicy`
public shape only, never paths or bytes), so a pending bubble renders the same
ordered image/file grid as its delivered root row. The authenticated media
route resolves still-staged rows by exact session and media identity with the
same private/no-store, `nosniff`, and digest verification rules.

The lifecycle is monotonic:

```text
pending -> delivering -> delivered
pending -> cancelled
pending -> recovered
```

- `pending` appears as one user bubble in the timeline with a
  `Delete pending message` action. It is not yet model history. When the
  daemon advertises `pending_steer_send_now_v1`, the waiting label is the
  pressable localized `sendNow` action (English `Send now`, disabled while that
  target is in flight); without the capability the non-interactive `Pending`
  label remains and no command is sent.
- Delivery first reserves `pending -> delivering` against the owning run and
  generation. History persistence, durable steer identity and anchor capture,
  history-revision bump, and `delivering -> delivered` commit in one database
  transaction before publication. The committed root row's metadata persists
  the transaction `history_revision`.
- After commit, a normal `delivery_mode: user_row` delivery publishes the
  canonical user-row event in addition to the delivered
  `session.pending_steer_changed` update. The row carries the durable
  `request_id`, `message_id`, `turn_id`, `input_kind: root_turn`,
  `replay_eligible: true`, and `history_revision` (top-level and metadata),
  with `isComplete: true`; the next model boundary does not echo a duplicate
  user row.
- While pending or delivering, the temporary bubble follows the latest live
  activity. `delivered` removes the badge and delete action, deduplicates by raw
  request id, and repositions the same bubble immediately after its causal
  anchor; a `user_row` delivery keeps the existing transient row and its
  attachment grid, updating delivered metadata, until the canonical user row
  arrives as its own event and replaces it by raw request id, with no blank frame
  and never synthesizing over the durable row. A legacy delivered event without
  an anchor preserves existing order until authoritative history hydration.
- `session.pending_steer_cancel` carries the session and steer request ids plus
  its own command request id and, from current Clients, an additive optional
  `recovery_owner_token`. The bubble remains visible with disabled progress
  until one authoritative result arrives: `cancelled`,
  `delivery_in_progress`, `already_delivered`, `already_cancelled`,
  `stale_owner`, or `not_found`.
- Cancellation and delivery reservation are one race with one winner. A
  cancelled steer never enters model context; a delivering or delivered steer
  never reports false deletion success. Only a winning `cancelled` outcome with
  a non-empty `recovery_owner_token` persists, in the same transaction, a
  durable Stop draft-recovery outcome with `recovery_reason = pending_delete`,
  `stop_request_id` equal to the cancel command request id, and one
  `pending_steer` item carrying the deleted text and additive staged
  `attachments` metadata; after commit the daemon
  publishes `session.pending_steer_changed`, `session.pending_steer_cancel_result`,
  and `session.stop_draft_recovery`. Non-cancelled outcomes and token-less legacy
  cancels persist no outcome and publish no recovery event. `pending_delete`
  never clears queued messages.
- Before sending a pending-steer cancel, the initiating Client persists a random
  recovery owner marker and flushes it, sends the token, and clears the marker
  only when the command is rejected or disconnected. The owning Client treats
  `pending_delete` like `user_stop`: only its persisted or matching
  `recovery_owner_token` may apply or acknowledge the outcome, acknowledgement
  is token-based, and an unacknowledged outcome is redelivered on the next
  history load until acknowledged. Draft application uses the device-scoped
  recovery subscription: it prepends the deleted text once to the target
  session's persisted draft (deduping by request id across restart), works while
  another conversation or no conversation is selected, updates only the target
  persisted draft, and never mutates the currently selected composer. Recovery
  additionally publishes the outcome's staged `attachments` once to the target
  session's composer scope through the existing attachment admission; a file
  that cannot be read stays named there and is never sent.

- `session.queued_message_delete` uses the same recovery path: current Clients
  send the additive optional `recovery_owner_token` after flushing a persisted
  owner marker, and only a still-queued ordinary message deleted with a
  non-empty token persists, in the same transaction that cancels it, a
  `pending_delete` outcome whose single `queued` item carries the deleted text
  and additive staged `attachments` metadata; after commit the daemon publishes
  `session.queued_message_delete_result` and then `session.stop_draft_recovery`,
  so the owning Client restores the text and files to that session's draft
  exactly once and acknowledges by token. A message that already began running
  answers `already_processed` and restores nothing, an already-removed message
  answers `already_removed`, already-promoted batch work captures nothing, and
  a token-less delete from an older Client deletes as before with no outcome,
  while an older daemon ignores the unknown token field and deletes as before.
  A current Client merges an owned recovery with the shown session's current
  editor text (including edits still inside its debounced draft save) before
  acknowledging, and its draft saves preserve the recovery owner markers, so
  typed text and recovered text/files land together exactly once.

#### Atomic send-now promotion (Plan 566)

`session.pending_steer_send_now` is a session-scoped, intent-only command with
the closed payload `{request_id, session_id, message_id}`. It carries no text,
attachments, stop/steer flags, draft recovery, or resend fields. The daemon
advertises `pending_steer_send_now_v1` in its capabilities; a Client without
that capability renders the non-interactive pending label and never emulates
the action with stop/steer/send commands.

The command targets one pending steer and promotes **all** currently pending
steers of that session in `received_at ASC, request_id ASC` order. It is
serialized per session on the same operation chain as pending-steer cancel and
full `requestStop`, so neither can interleave while send-now is interrupting,
promoting, or finalizing, and performs one atomic transition:

1. Reject receipt/idempotency/no-op cases before mutating anything: an exact
   retry of a stored `(session_id, request_id)` receipt returns the stored
   outcome; reusing the receipt's `request_id` for another target returns
   `error` / `request_conflict`; `delivering`/`delivered` returns
   `already_delivered`; `cancelled`/`recovered` returns `already_cancelled`;
   unknown or other-session targets return `not_found` / error code
   `pending_steer_not_found`; unknown sessions return `session_not_found`;
   blank or missing identities return `invalid_request`; a runtime without
   persistence support returns `pending_steer_unsupported`; commit failures
   roll back and return `storage_unavailable` with the same `request_id`
   retryable. No-op and error outcomes mutate nothing and store no receipt.
2. Interrupt only the active turn when one exists. When a recovered
   waiting/blocked session has no live `ActiveRun`, clear its suspended
   recovery state (`_suspendedEvents`, `RuntimeRecoveryService` notice, persisted
   runtime notice, and suspended checkpoints) so durable waiting/blocked work is
   cancelled by promotion and the promoted turns can drain. Ordinary FIFO
   queued work is left intact, the composer draft is untouched, and no
   stop-draft recovery outcome is produced.
3. Terminalize every executing tool call as `cancelled` with reason
   `user_stop` and commit its paired tool result.
4. In one SQLite transaction, commit those tool terminals, cancel active work
   items, promote every pending steer to its own `role: user`,
   `input_kind: root_turn`, `replay_eligible: true` root message (reusing its
   admitted `message_id`, or allocating one, and its own raw `request_id`) with
   one shared fresh batch `turn_id`. Each promoted row with `attachment_ids`
   claims its ordered staged `user_attachments` rows and stamps them
   `status = 'attached'` with that row's `message_id`; a mismatch rolls back the
   entire promotion and leaves pending and staged rows intact. The first
   receipt-order row is the anchor that owns the single matching queued work
   item, placed ahead of older queued work using the current session route
   snapshot text-only, and the anchor's work-item `eventMetadata.payload`
   carries the ordered `attachment_ids`. Sibling rows remain durable history in
   the shared batch turn and never dispatch separately. Recompute the execution
   snapshot and store the `(session_id, request_id)` receipt.
5. After commit, publish authoritative events in order: cancelled tool
   terminal(s), the reused `stopped` acknowledgement when an active turn or
   durable suspended recovery work was interrupted, `session.pending_steer_changed`
   delivered updates (carrying `delivery_mode: user_row` and
   `send_now_request_id`), the promoted canonical user rows in receipt order,
   `session.pending_steer_send_now_result`, the execution snapshot, then one
   anchor-owned promoted batch turn dispatch through normal queue drain.

Promotion persists every root atomically in receipt order as one batch turn
sharing the anchor's `turn_id`. Batch roots are marked `root_precommitted`;
future roots are excluded from model-facing history until their batch
dispatches, when the runner partitions the current batch roots behind the
already-dispatched history in receipt order, clears the current batch's
markers, and saves that chronological history. The single provider prompt for
the batch therefore ends with every batch root in receipt order, producing one
model call and one assistant answer. The marker is owned by the batch's single
promoted queue item: Stop, queued-message delete, rollback/recovery cleanup, or
any cancellation of that non-terminal work item cancels it and clears the
batch's `root_precommitted` markers in place on the visible root rows once no
member request id retains non-terminal work (preserving row order and bumping
history revision), and later normal turns also reconcile orphaned markers
against durable non-terminal work, so promoted roots remain visible ordinary
history and enter future provider requests. Legacy promoted roots without a
batch turn id keep singleton dispatch behavior. When the promotion
transaction does not commit after an interruption (including the
`storage_unavailable` rollback and an `already_delivered` race), a separate
finalization transaction commits the prepared cancelled tool terminals, cancels
the captured active work items, and recomputes the execution snapshot, retrying
the minimal cancellation and snapshot in a fresh transaction after an
unexpected cleanup failure so guards cannot stick; the daemon publishes
committed cancelled terminals, the reused `stopped` acknowledgement when work
was interrupted, the finalization snapshot, and the result, then releases
busy/send-now/active-run guards and drains queued work so normal sends and
same-`request_id` retries proceed.

Pre-existing pending rows with null `message_id` are not backfilled: Clients
cannot render `Send now` for them and a direct blank/unknown target returns
`not_found` with no mutation. When another pending target promotes, each such
sibling row receives a fresh UUID inside the promotion transaction and is
delivered as an ordinary root row in the shared batch turn, with the delivered
lifecycle event carrying the allocated `message_id`.

`session.pending_steer_send_now_result` carries `request_id`, `session_id`,
`target_message_id`, `outcome`
(`promoted | already_delivered | already_cancelled | not_found | error`),
optional `interrupted_turn_id`, `stopped_tool_call_ids`, `promoted[]` entries
(`message_id`, `turn_id`, `request_id`, `role`, `input_kind`,
`replay_eligible`; all entries of one batch share its fresh `turn_id`), and an
`error` object with `code` and message. Error
messages and logs never include pending steer text or secrets. Receipts are
written only for `promoted` outcomes and are retained with the session until
the session is deleted. A second concurrent intent for the same target
serializes after the first and returns `already_delivered`.

### 4.4. Separate steer rows and legacy reconstruction

New normal steers are non-interrupting and, at a valid post-tool boundary,
append each drained steer as its own `role: user`, `input_kind: root_turn`,
`replay_eligible: true` message after the complete tool batch and before the
next model request. Tool results are never mutated and contain only genuine
tool output. A late steer after the final tool boundary appends its own user
row and supersedes the pre-steer terminal assistant projection without
releasing the session owner. Promoted send-now rows follow the same
first-class root-row shape, so both are editable/retryable through latest-root
`session.turn_replay`. A send-now batch gives all promoted rows one shared
`turn_id`: removing a replayed root after acceptance matches the exact root row
identity (`request_id`/`message_id`; a null session id is still eligible) and
never widens the superseded tail by that shared `turn_id`; earlier retained
rows sharing the turn stay visible and exempt from turn/run tombstones. An
absent or ambiguous boundary adds only a message tombstone and requests
authoritative tail hydration.

An auto-intent `think` classified as a steer may carry ordered admitted files;
it keeps its `attachment_ids` on the pending record and delivers them on the
same first-class root user row, whose history projection carries `attachments`
through the ordinary user-row branch. Explicit `steer` commands never carry
files and are refused at ingress as described in section 4.1.

Legacy embedded steer markers in tool results and `steer_messages` metadata
remain read-only compatible for old history. Their `input_kind: steer`
classification is legacy-only and those rows remain non-replayable; no history
rewrite or backfill occurs.

Reconnect/history hydration returns durable pending steers with their latest
revision and ordered public attachment descriptors alongside delivered history.
Equal-revision hydration refreshes and reconciles the local pending projection
(the latest payload wins), while an older revision cannot override a newer
state. A stale run or generation cannot deliver, cancel, or resurrect a steer
owned by a newer run. An older Client safely ignores additive fields and result
events; every Client reconciles promoted rows from the authoritative pending
lifecycle and canonical user-row events without duplicating attachments.

### 4.5. Stop draft recovery

Stop establishes a barrier before awaiting stream cancellation. It captures
pending steers and queued work that existed before that barrier, orders pending
steers by receipt time followed by queued work in FIFO order, cancels those
inputs, and publishes a durable recovery outcome correlated to the Stop request
id. Inputs admitted after the barrier are outside that outcome.
Already-promoted batch roots are durable history, not draft items: Stop still
cancels their non-terminal promoted work item and releases the batch's
`root_precommitted` markers, but excludes those roots from recovered items so
they stay visible history rather than returning to the composer.

Every recovery item may carry an additive `attachments` array describing the
still-staged files of its admission (`attachment_id`, `media_id`, `sha256`,
`safe_name`, `mime_type`, `kind`, `byte_size`) ordered by `created_at` then
`attachment_id`; text-only items omit the field. Stop, `pending_delete`, and
`daemon_restart` outcomes include those descriptors for pending and queued
inputs, and recovered pending rows keep their `attachment_ids` across
`recovered`. The `media_id` and `sha256` are the staged row's public media
identity and digest, emitted only while the Agent's `AttachmentStore` still
finds the stored payload (a payload removed at a restart leaves the named
descriptor without media identity, so no doomed media read is sent); the owning
client reads the same bytes back through the existing attachment media route
and re-admits them with the next message; no new Client/Agent request is
introduced. Recovery never claims staged rows and never resends input; the
owning client checks attachment policy and content duplicates from the
descriptor before reading any bytes, restores the recovered files beside the
recovered text (append only, content-deduplicated, original order), keeps a
file that is not taken or whose bytes can no longer be read named in its own
composer scope as unavailable (visible when the user returns to that
conversation) instead of dropping it, cancels an in-flight read when the draft
is discarded or the conversation deleted, and explains on Send and Enter that
an unavailable file must be removed before sending. Older clients safely ignore
the additive field.

The originating client prepends the recovered text to the existing draft once,
without auto-send or extra blank lines, persists the session draft first, and
then acknowledges the outcome. Until that acknowledgement, reconnect may fetch
the same durable outcome. The Stop request id makes replay idempotent across
local/cloud duplicate delivery. Other clients may observe authoritative queue
and pending-state changes, but must not copy the recovered text into their own
local drafts merely because they observed Stop.

The same `session.stop_draft_recovery` payload atomically retires captured UI
projections. Every item with `source = pending_steer` removes the matching
`user_<request_id>` bubble for that session before draft recovery is offered to
the owning client. This projection cleanup is transport-replay safe and blocks
late non-terminal lifecycle copies from resurrecting the recovered bubble;
composer mutation remains independently ownership-gated.

Before sending Stop, the initiating client persists a random
`recovery_owner_token` beside that session draft and includes it in the Stop
payload. The daemon stores it as the private owner but omits it—and omits
`claimed_by`—from every `user_stop` recovery payload. After the draft flush,
`session.stop_recovery_ack` must carry the same `recovery_owner_token`; the
public `stop_request_id` alone cannot acknowledge or clear the outcome. Local
dispatch is not daemon acknowledgement: the owner token stays persisted until a
fresh authoritative history snapshot reports no outstanding outcome (proving the
daemon committed every ack). Because history exposes only the newest
unacknowledged outcome, any non-empty snapshot is inconclusive for other
retained tokens and never clears them; applied tokens are cleared only when a
fresh authoritative snapshot reports no outstanding outcome. Every redelivery
while the token is retained re-sends the idempotent acknowledgement after
flushing the draft; an already-applied outcome never prepends again, a failed
draft flush never acknowledges, and an unsuccessful acknowledgement keeps the
token for later redelivery retries.

Stop-recovery outcomes also carry `recovery_reason = pending_delete` for a
successful pending-steer Delete with a client-supplied `recovery_owner_token`.
The outcome is keyed by the cancel command request id, contains exactly the
deleted pending-steer item, and follows the same owner-token, acknowledgement,
and history-redelivery rules as `user_stop` except that it never clears queued
messages. The owning Client's persisted marker matches the token, so applying
it updates only the target session's persisted draft once (including across
restart and request-id dedupe), even while another conversation or no
conversation is selected, without touching the current composer; non-owning
Clients ignore it.

A daemon restart has no surviving initiating socket, so recovered pending input
uses an explicit first-writer claim instead of exposing text to every client:

1. Startup reconciliation converts an unproven `pending` or `delivering` steer
   to a durable recovery outcome with `recovery_reason = daemon_restart` and
   `claim_required = true`. Its advertised payload contains `item_count` but an
   empty `items` array.
2. A client first persists a generated claim id in the matching session draft,
   then sends `session.stop_recovery_claim` with `session_id`,
   `stop_request_id`, and that id as `command_request_id`.
3. The daemon atomically assigns `claimed_by` only when the outcome is still
   unacknowledged and unclaimed. Only the winner receives
   `session.stop_draft_recovery` with the recovered `items`,
   `claim_required = false`, and `claimed_by` equal to its claim id. A repeated
   claim by the same id is idempotent; another id receives no text.
4. The winning client accepts the payload only when `claimed_by` matches its
   in-memory or persisted draft claim. It flushes the prepended draft and then
   sends `session.stop_recovery_ack` with that claim id as `claimant_id`.
   Acknowledgement timestamps the outcome and clears its stored `items` only
   when the claimant matches the durable winner.

`get_session_history` hydrates the latest unacknowledged outcome. Before a
restart claim succeeds it therefore exposes only the claim-required marker;
even after a claim, history never returns the protected text or claimant id.
Only the direct response to the winning connection contains them. An
unacknowledged `pending_delete` or `user_stop` outcome returned by history
carries its item text and never the owner token; only the Client whose
persisted marker matches the request id and token applies and acknowledges it.

An outside stop — CLI stop, `session.turn_replay` Retry/Edit, or
`session.runtime_stop` — has no initiating Client owner token. It captures the
same pre-barrier pending steers and queued work keyed by its stop command
request id as a `daemon_restart` outcome with `claim_required = true`, and the
claim flow above applies unchanged: an open Client claims it at once, a closed
Client claims it after the next history hydration, and a stop with nothing to
return writes no outcome or event. Mixed queued messages and pending steers
are returned in receipt order. A Retry/Edit replay still replaces its targeted
turn as before; recovered items return to the composer draft and never join
the replacement. A Client Stop carrying `recovery_owner_token` remains
`user_stop`.

### 4.6. Refused and blocked sends

A turn can reach a terminal state without ever accepting the message it was
sent. Two authoritative shapes carry that outcome:

- a `final_answer` whose payload carries `error_code` (for example
  `turn_failed`, emitted when a fresh turn fails before dispatch, or
  `turn_not_admitted`, emitted when the command failed before any turn owned
  it), and
- a `session.runtime_notice` in `blocked` status, which waits for a Retry,
  Change Provider or Stop intervention.

Both keep the identity of the request they answer. The daemon sets
`GatewayResponse.requestId` from the refused turn's `turnRequest.requestId`, the
`final_answer` canonical payload publishes it as `request_id` next to
`error_code`, and the protocol envelope repeats `request_id` at the top. A
`blocked` notice carries the same value through `RuntimeNotice.requestId` and
its durable mirror. An ordinary completed answer publishes no `request_id`: its
turn is identified by message identity instead.

Neither shape publishes the canonical `user_message` that accepts a send, and
neither writes durable history for the refused turn. The originating client
therefore:

1. releases the acceptance wait of the draft whose `pendingRequestId` matches
   that request — keeping its text, workspace and route for an immediate retry
   instead of clearing the composer;
2. keeps the typed refusal visible as its own answer for the session and
   re-appends it after any authoritative history replacement, until an accepted
   `user_message` for the same session supersedes it; and
3. never treats the refusal as a completion: the answer text stays an error,
   not assistant content.

The two error codes state admission, and a consumer retries only on that
statement: `turn_not_admitted` means nothing was queued, started, or persisted
for the request, so sending it again cannot duplicate work;
`turn_failed` means the turn was admitted and may already have run tools or
provider calls, so it is never retried automatically. A persisted work item
counts as admission in every state, including `queued` (recovery may still run
it), and an unidentifiable request or unreadable admission state is never
reported as not admitted. The codes travel in the same
`final_answer.error_code` field and the same canonical event; there is no
second failure shape.

A successful turn is unaffected: its canonical acceptance already removes the
draft, so the release is a no-op.

A terminal provider failure is neither a refusal nor a closed turn: it parks
the request with a `session.runtime_notice` in `blocked`, `waiting`, or `fatal`
status, keeping the owned work item `blocked`/`waiting` and the suspended run
resumable. A parked notice always advertises `retry` (an automatic retry in
progress is not manually retryable), alongside the class's existing `uiActions`
such as `change_provider`, provider settings, `stop`, or
`continue_with_provider` where the class allows them. Retry resumes the parked
request; a new message replaces it instead: the parked request is cancelled
exactly once, its notice and checkpoints are cleared, and the new turn starts
carrying the failed user message and the new message in role order. No
`failed_turn` row is written for a provider failure, and a daemon restart
preserves the parked owner and notice.

Deterministic local failures (image capability, history projection,
thinking-wire rejection, storage full) are distinct: they close the turn as
`cancelled` without writing a blocked notice and publish one display-only
assistant `failed_turn` event or history row. The additive row carries
`metadata.display_kind = failed_turn`, the committed `message_id`/`turn_id`, and
top-level `request_id`, `replies_to_message_id`, `provider_instance_id`,
`provider_display_name`, `model`, `reason`, `retryable`, `title`, `message`,
optional sanitized `provider_message`, `actions` (snake_case, preserving each
class's existing relative action order with `stop`/`continue_with_provider`
omitted and `retry` always included; `change_provider` is added, removed, or
reordered only as the class's existing `uiActions` allow), and UTC `created_at`.
Event order is
notice cleared → authoritative idle execution snapshot → canonical `failed_turn`
→ FIFO drain. The turn registers no suspended run, emits no `final_answer`, and
writes no interrupted-tool replay. A new message is admitted immediately before
and after restart; manual Retry remains available on the failed-turn card and
replays the latest root through `session.turn_replay` as a new turn. The
failed-card request carries `require_latest_root`; the daemon revalidates that
the target remains the latest active replay-eligible root on initial,
post-idle, and revision-retry admission and returns `not_latest_turn` without
Stop or mutation when a newer root committed, while ordinary earlier-message
replay omits the flag unchanged. Change model/provider follows each class's
existing `uiActions` behavior and updates the session route first and then
replays with the selected `provider_instance_id`/`model_id` (cancelling changes
nothing). If the closure transaction cannot persist, SQLite rolls back
completely and no `failed_turn` row or event is produced; the runtime emits an
assistant error response with `error_code: failed_turn_pending_close`,
`pending_close: true`, and `storage_full: true` when the failure is a full
disk, retains the pending close, and retries the owner-checked close before
admitting or queuing the next send (rejecting that send with the same error
while storage remains unavailable rather than queueing behind a dead turn). The
untouched durable owner remains available to normal restart recovery.

### 4.6.1. When a refusal names no request

The release is decision-theoretic, not heuristic, on the identity it has:

- **Identified refusal.** A `request_id` that differs from the draft's pending
  request never releases it. Only the request the daemon refused ends its own
  acceptance wait.
- **Identified blocked notice.** A `blocked` notice releases only on a matching
  `request_id`. An accepted turn can block while a newer send is already
  waiting, so an unattributed notice proves nothing about the newer wait and is
  ignored for release purposes.
- **Unidentified typed refusal.** An older agent reports no `request_id` for a
  refused `final_answer`. The composer admits one acceptance wait per session
  (`isAwaitingMessageAcceptance` blocks a second send), so that wait can only
  belong to the refused send; it is released in session scope. The scope never
  reaches the per-device New Conversation draft, whose request the refusal does
  not name a session for.

---

### 4.7. Background tool commands and state

A tool call that can take time may outlive its turn: the Agent keeps running it in
the background, the model continues in the same turn, and the result arrives
later as a second entry. This subsection is the wire contract; the runtime
behaviour is owned by `agent/lib/engine/runtime/AGENTS.md`.

- **Additive only.** `protocolVersion` stays `v1`. The two commands below are new
  command names, and the state rides in one new key inside the existing open tool
  payload. An older Agent ignores an unknown command (no exception, no state
  change), and an older Client ignores the key and renders the tool event exactly
  as before.
- **Capability `background_tools_v1` (Agent → Client, inside `capabilities`):**
  `{"version": 1, "tools": ["shell_execute", "system_ask_user", "system_secrets", "system_request_secret"], "task_source": 1}`.
  `system_request_secret` is the legacy Plan 84 name for the request form.
  `tools` lists the tools that accept the two commands. `task_source` (Task 927,
  additive) announces the Client's background task source below. An older Agent
  omits the key or the member; a Client that sees no
  list shows no background control and sends no request.
- **Additive field `background_move` (Agent → Client, inside a `tool_use` payload and a still-running `session_history` `tool_use` row):**
  `false` means this foreground call may not be moved to the background (`background_tasks` group off globally or for its workspace, or a foreground-only turn); absent means allowed for older Agents. An older Client ignores the key; a current Client hides only the Send-to-background control, keeping Stop, the background mark, the panel and its entry.
- **Command: `tool_background_request` (Client → Agent)**
  - Payload: `{"request_id": "uuid", "session_id": "uuid", "tool_call_id": "call-id"}`.
  - Moves one still-running call to the background now instead of waiting for
    the Agent's own move time.
  - No dedicated result event: the authoritative answer is the existing tool
    event of that call, which then carries the `background` block. An unknown,
    terminal, or non-movable call id changes nothing.
- **Command: `tool_cancel_request` (Client → Agent)**
  - Payload: the same as above.
  - Cancels exactly one live call, foreground or background, without stopping
    the turn or any other tool.
  - No dedicated result event: the call's existing tool event reports the
    terminal `cancelled` status. An unknown or terminal call id changes nothing.
- **Event block: `background` (Agent → Client, inside a `tool_result` payload):**
  ```json
  {"state": "running", "task_id": "uuid", "moved_at": "...", "deadline_at": "..."}
  ```
  - `state` is the durable task status: `running`, `awaiting_user`, `done`,
    `error`, `cancelled`, `timedOut`, `interrupted`, `delivered`.
  - `task_id` is the globally unique task id; the first entry the model reads
    names the same id.
  - `moved_at` and `deadline_at` are optional ISO-8601 instants.
  - The event type and its terminal `status` keep their existing meaning: the
    block is metadata and no new status value is introduced.
  - The same block rides on the first `tool_result` row of `session_history`,
    projected from the durable `background_tool_tasks` row of that call (never
    copied into message metadata), so a reload, a reconnect and a second device
    see the task's state, id, move and deadline. A finished task keeps its tool
    name from that row instead of a bare task id.
  - Live, a moved call whose `tool_call_id` has a pending suspended request is
    read as `awaiting_user` even while the block still says `running`: the
    Client already holds the card, so no new Agent event is needed.
  - A terminal `state` (anything but `running` or `awaiting_user`) means the
    call is no longer controllable: the first row keeps its place and text but
    loses its stop control, live exactly as after a reload.
- **Event: `background_result` (Agent → Client, one per finished background
  task):** the second appearance, published once the machine entry's history row
  is committed. It travels on the same canonical event channel as a
  conversation's other events, never through a plugin hook.
  ```json
  {"content": "...", "status": "done", "timestamp": "...",
   "message_id": "background:<taskId>", "history_status": "active",
   "replay_eligible": false, "origin_kind": "background_result",
   "background_task_id": "uuid", "background_task_status": "done",
   "metadata": {"message_id": "background:<taskId>", "origin_kind": "background_result", "...": "..."}}
  ```
  - `message_id` and `background_task_status` are the same identity and the
    same durable status token the `get_session_history` row carries, so a live
    arrival, a reload, a reconnect, and a second device fold into exactly one
    entry (`background_task_status` uses the enum spelling, for example
    `timedOut`).
  - It is a machine-origin entry, never a `user_message`: a reader that does
    not know the event type ignores it, so an older Client shows no user bubble
    and does not break.
  - A running turn takes it after its safe point; an idle conversation is woken
    by the same event.
- **Event: `hook_output` (Agent → Client, one per configured hook output
  entry):** published after the hook entry's machine-origin history row is
  committed. It travels on the same canonical event channel as a conversation's
  other events and is not a `user_message`.
  ```json
  {"content": "...", "timestamp": "...", "message_id": "hook:<uuid>",
   "history_status": "active", "replay_eligible": false,
   "origin_kind": "hook", "hook_event": "SessionStart",
   "hook_source": "startup|resume|compact",
   "metadata": {"message_id": "hook:<uuid>", "origin_kind": "hook",
                "hook_event": "SessionStart", "hook_source": "...",
                "received_at": "..."}}
  ```
  - `message_id`, `origin_kind`, `hook_event`, `hook_source`, and
    `received_at` match the durable row and its `hook_output` history
    projection, so a live arrival, a reload, a reconnect, and a second device
    fold into exactly one entry. `hook_source` is the SessionStart condition
    (`startup`, `resume`, or `compact`).
  - It is a machine-origin entry, carrying `origin_kind: hook` in its history
    metadata, never a `user_message`: a reader that does not know the event
    type ignores it, so an older Client shows no user bubble and does not
    break.
  - Hook output adds no conversation control and never changes title, unread
    state, notification state, or user-message count. Its content is bounded
    to 50,000 characters with a visible truncation note; failed or empty hook
    runs publish no event.
- **Command: `get_background_tasks` (Client → Agent, Task 927)**
  - Payload: `{"request_id": "uuid", "session_id": "uuid", "limit": 10, "cursor": "opaque"}`.
    `limit` is optional (`1..50`, default `10`); `cursor` is the opaque
    `next_cursor` of the previous page and is bound to that session.
  - Reply: `background_tasks_list`
    ```json
    {"request_id": "uuid", "session_id": "uuid",
     "live": [{"task_id": "t1", "tool_call_id": "call-1", "tool_name": "shell_execute",
               "arguments": {"command": "npm run dev"}, "state": "running",
               "started_at": "...", "moved_at": "..."}],
     "finished": [{"task_id": "t0", "tool_call_id": "call-0", "tool_name": "shell_execute",
                   "arguments": {"command": "npm test"}, "state": "done",
                   "started_at": "...", "moved_at": "...", "finished_at": "...",
                   "runtime_ms": 12000}],
     "has_more": false}
    ```
  - `live` lists every task still running or awaiting the user, oldest first,
    from the durable `background_tool_tasks` rows plus the live registry. It is
    the same on every page and never reads the loaded history window, so a task
    that moved more than 100 messages ago is still listed.
  - `finished` is one page of the session's finished command tasks, newest
    finish first; `has_more` with `next_cursor` walks it with no gap and no
    repeat. The query includes only `shell_execute` before applying the page
    limit, so other tools do not consume slots. Questions and secret requests
    are listed only in `live` while they wait.
  - One item carries `task_id`, `tool_call_id`, `tool_name`, `arguments` (the
    display projection the ordinary row uses, names only for a secret request),
    `state`, `started_at`, optional `moved_at`/`finished_at`/`runtime_ms` and no
    output. `state` is the durable status name (`running`, `awaiting_user`) for
    a live task and the delivered outcome (`done`, `error`, `cancelled`,
    `timedOut`, `interrupted`) for a finished one. A finished task's
    `finished_at` is its finish transition and `started_at` is that minus
    `runtime_ms` when the delivered entry carries the runtime, else the record's
    move time. While the entry is still owed (delivery waits for an active
    turn), the item already carries the state, arguments and runtime that entry
    will hold.
  - Errors under `payload.error`: `invalid_request` (no `session_id`),
    `invalid_limit`, `invalid_cursor` (malformed or another session's cursor).
- **Command: `get_background_task_output` (Client → Agent, Task 927)**
  - Payload: `{"request_id": "uuid", "session_id": "uuid", "task_id": "uuid"}`.
  - Reply: `background_task_output`
    ```json
    {"request_id": "uuid", "session_id": "uuid", "task_id": "t1",
     "state": "running", "output": "...", "truncated": true}
    ```
  - A running task answers its latest partial output from the live registry,
    bounded to the last 8000 characters (`truncated: true` when cut). A finished
    task answers its delivered result from the stored second entry: the pinned
    `Output:` section, and for a card answer the entry text itself (a finished
    question or secret request still answers by its task id, though the list
    does not show it). A finished shell result carried as one JSON result
    envelope keeps the whole envelope and applies the same 8000-character tail
    bound to its `output` field (`truncated: true` when cut), so the Client can
    still parse it; plain delivered text keeps the ordinary whole-text bound.
    While that
    entry is still owed, the reply is the delivery owner's settled result
    projected exactly as the entry will be, under the same bound. Another
    session's task or an unknown id answers `error` with code `task_not_found`;
    a missing `session_id` or `task_id` answers `invalid_request`.
  - A secret request never answers a value: its `arguments` are field names only
    and its delivered answer names the stored fields, never what the user typed.
- **Live counts signal (Agent → Client, Task 927):** every committed change to a
  session's `background_tool_tasks` rows (a task moves, waits, resumes, ends, is
  cancelled or is removed) publishes, only when the summary changed, one
  `session.background_tasks_changed` event on the same family channel as the conversation's
  other events:
  ```json
  {"session_id": "uuid", "background_tasks": {"running": 1, "awaiting": 1,
   "awaiting_tool_call_ids": ["call-1"]}}
  ```
  It always carries both counts, so the last task ending publishes
  `{"running": 0, "awaiting": 0}` and the Client clears the count; a deadline,
  fingerprint or `delivered` rewrite changes no summary and publishes nothing.
  `awaiting_tool_call_ids` is additive and present only when an awaiting task
  has a non-empty `tool_call_id`; it carries the Agent's task identity so the
  Client can match a held waiting card whose history row is outside the loaded
  window. The publisher records a summary for deduplication only after the
  family event hand-over succeeds; a failed hand-over propagates and the next
  session change republishes it, with no timer.
  An older Client ignores the event rather than treating it as conversation activity.
- **`sessions_list` rows (Task 927):** each session row carries the same
  `background_tasks` summary (including `awaiting_tool_call_ids`), read in one
  query for the whole page, and omits the field when both counts are zero, so a
  session with no background task answers exactly as before.

## 5. Runtime-Owned Suspension Flow (Permissions & Ask User)

When the agent requires confirmation or additional information, it suspends execution and requests user feedback.

```mermaid
sequenceDiagram
    participant Daemon as Sanad Agent (Daemon)
    participant Gateway as Sanad Gateway
    participant Local as Local Sanad Client
    participant Cloud as Cloud Sanad Client

    Daemon->>Gateway: device_event tool_permission_request<br/>delivery=platform_family:sanad_client
    Gateway->>Local: identical event_id + request_id
    Gateway->>Cloud: identical event_id + request_id
    Note over Local,Cloud: Suspend only the matching session composer<br/>Render the same inline prompt

    alt First valid response wins
        Cloud->>Gateway: device_command tool_permission_response<br/>device_id + session_id + request_id
        Gateway->>Daemon: route generic device_command
        Note over Daemon: Atomically claim request before resume
        Daemon->>Gateway: tool_permission_resolved outcome=resolved
        Gateway->>Local: clear/disable prompt
        Gateway->>Cloud: clear/disable prompt
    else Late or concurrent losing response
        Local->>Gateway: device_command tool_permission_response
        Gateway->>Daemon: route generic device_command
        Daemon->>Gateway: tool_permission_resolved outcome=already_resolved
        Gateway->>Local: clear/disable prompt
        Gateway->>Cloud: clear/disable prompt
    end
```

### 5.1. Suspension Lifecycle
1. **Trigger:** The daemon emits one canonical `tool_permission_request` for either a permission decision or `system_ask_user`; all eligible copies preserve the same `event_id`, `request_id`, `session_id`, and payload. The payload names the suspended `tool_call_id` (also for a secret request), so a Client can join the pending card to that call's background task without another request.
2. **Delivery policy:** A run whose captured origin belongs to `sanad_client` uses `DeliveryPolicy.platformFamily(sanad_client)`. An external platform family remains `origin` scoped.
3. **UI interception:** Each Sanad Client updates the matching session attention store. Only the active matching session blocks its composer and renders the inline controls; background sessions update their sidebar state without replacing the open card.
4. **Response transport:** Permission decisions, denial comments, and ask-user answers use `device_command(command=tool_permission_response)` with explicit `device_id`, raw `request_id`, and `session_id`. The client does not clear the request optimistically. An ask-user `answer` stays one free-form string on this envelope; its producer/consumer contract is specified in [Clarification Answer Payload](clarification_answer_payload.md).
5. **First-writer-wins:** The daemon removes an in-memory waiter before completing it. Live and restart-restored checkpoints use one conditional SQLite claim from `awaiting_permission` to `decision_ready` that stores the sanitized `resolved_decision` in the same write, so only one response can consume the wait and a crash immediately after the claim resumes that stored decision once. A secret request's sanitized claim starts as `not_saved` and is updated to `stored` only after its vault write succeeds; a crash or vault failure in between resumes a `not_confirmed`/`failed` result that tells the model the secret could not be confirmed as saved and can be asked again, never a value. A later allowed permission marks `executing_tool` before its side effect; no current writer produces `approved` or `denied`, and startup retires legacy rows in those statuses before recovery reads them. Saving a real tool result and deleting its answered checkpoint commit in one SQLite transaction, and startup removes any checkpoint whose result is already in history before resuming anything.
6. **Authoritative clear:** After a successful claim the daemon emits `tool_permission_resolved` with `outcome=resolved`; a late response emits the same event with `outcome=already_resolved`. Sanad Client clears/disables the matching request only from this event, complete `pending_permission_request_ids` reconciliation, or a later terminal lifecycle event (`stopped`, `final_answer`, `error`). A `stopped` event that keeps the cards of background-owned calls carries their ids as `kept_request_ids`: the Client clears every other pending card of the session and keeps exactly the named ones, while an absent field keeps the previous clear-all behavior. A normal `final_answer` without a `request_id` clears the session's pending requests even on older Agents; its message `id` does not identify a permission request. A `tool_result` carries no permission `request_id` and never clears pending requests for the session. Before any `tool_permission_resolved` event is observed from the connected Agent (an older or unknown peer), a `tool_result` while pending requests exist triggers one coalesced `get_session_history` (`reconcileTail`) refresh rather than clearing cards locally. If another `tool_result` arrives while that refresh is in flight and the reply does not clear the session's pending requests (and no `tool_permission_resolved` arrived), the Client runs exactly one bounded follow-up retry after that reply; the common burst whose first reply settles the request stays a single request. Once `tool_permission_resolved` is observed, subsequent `tool_result` events issue no refresh on that connection. The Client forgets this observation and any pending retry intent on socket disconnect or Agent re-announcement so a reconnect to an older peer enables the fallback again.
7. **Hydration:** History exposes only unresolved checkpoints. A resolved checkpoint cannot be revived by reconnect or stale history. Tail `session_history` responses include the additive `pending_permission_request_ids` list merging live bridge waiters and durable `awaiting_permission` checkpoints (deduplicated). Clients reconcile every suspended request kind (permission, clarification, secret, and elicitation) against `pending_permission_request_ids` when present as a complete valid list of non-empty strings, while preserving live arrivals and honoring live clears (targeted resolutions and terminal `stopped`/`final_answer`/`error` clears) that occurred after the read started so an older `session_history` or `sessions_list` reply can neither drop a live request nor revive a cleared card; a legacy singleton `pending_permission_request` (without `pending_permission_request_ids`) is never treated as exhaustive and never evicts other cards. Older Clients ignore the additive field. Tail history and session status also carry `pending_permission_requests`, the complete list of waiting payloads (live bridge waiters first, then durable checkpoints, deduplicated by request id): a Client that knows it renders every card from that list, while the singleton stays for older Clients and remains the fallback when an older Agent sends no list. An older Agent that exposes neither `tool_permission_resolved` nor `pending_permission_request_ids` cannot identify which specific request closed while another request stays open, so the Client keeps the card until the Agent reports `pending_permission_request: null` or a clearing terminal event.
8. **Restart classification:** An unresolved checkpoint covering every executing tool call restores the session as `waiting`, without an `Execution interrupted` notice or a synthetic cancelled tool result.
9. **Durable resume:** A restart-restored response claims the work item as `resuming`; terminal delivery occurs only after the original run/generation owner commits the item as `completed`.
10. **Notice reconciliation:** Startup removes runtime notices that have no active non-terminal work owner. A restoration exception never attaches recovery notices to completed or cancelled historical sessions.
11. **Execution-start evidence:** When an allowed tool call really begins running after its own permission gate (or never asked), the Agent emits one additive streaming event `tool_execution_started` carrying `session_id`, `tool`, `tool_call_id`, and optional `run_id`/`turn_id`/`model_step_id`; an older Client ignores the unknown type. Tail history carries the same `execution_started: true` field on that call's running `tool_use` row from the active checkpoint progress, so reopening a running turn keeps the evidence. The Client folds the event into the call's running row (same `tool_<tool_call_id>` identity) and never paints its own row; a running call without the evidence keeps today's in-group row. No Gateway change is required.
12. **Display error apart from model text (additive):** live `tool_result` events and `get_session_history` `tool_result` rows carry `displayError` when the Agent result has a user-facing failure message distinct from the result text (for example `generate_image` provider refusals keep the model-directed follow-up sentence in `output` and put the display message in `displayError`). It is optional and additive: an older Client falls back to the result text unchanged, and no Client strips text from a result. No Gateway change is required.

## 6. Phase 27 — Unified Cross-Transport Event Delivery

### 6.1. Canonical Envelope
Every `device_event` carries a canonical delivery contract alongside the existing `device_id`/`hardware_id`/`session_id`:

```json
{
  "type": "device_event",
  "event_id": "evt_01J...",
  "event": "final_answer",
  "delivery": {
    "scope": "platform_family",
    "platform_family": "sanad_client",
    "request_id": null,
    "target_hardware_id": null
  },
  "origin": {
    "platform_family": "sanad_client",
    "transport": "local",
    "platform_instance_id": "local-daemon",
    "route_id": "opaque-origin-route"
  },
  "device_id": "canonical-device-id",
  "hardware_id": "daemon-hardware-id",
  "session_id": "session-id",
  "run_id": "run-id",
  "payload": {}
}
```

#### Wire instant encoding

Every canonical wire instant — `timestamp`, `created_at`, `updated_at`,
`last_user_message_at`, `route_updated_at`, `started_at`, `terminal_at`, and
`received_at` — is an absolute UTC instant encoded as ISO-8601 with a `Z`
suffix. The Agent encodes and normalizes these values through `WireInstant`
(`agent/lib/interfaces/wire_instant.dart`); a local `DateTime.toIso8601String()`
must never cross the wire because Dart omits both the zone and the offset on
local values, so a Client would read the digits as its own local time. The
Client reads a zone-less legacy string as UTC (appending `Z` before parsing)
rather than local time and preserves explicit `Z` or numeric offsets; display
formatting still converts the parsed instant to the user's local zone. No data
migration is required: durable session timestamps are already UTC-normalized,
and the Client boundary accepts any historical zone-less string.

### 6.2. Delivery Scopes
- **`origin`** — returns to the originating platform instance/conversation only. Used for query/snapshot results, save confirmations, and pre-run errors. Requires `request_id` for cloud resolution; fail-closed when the route is missing.
- **`platform_family`** — fans out to every platform instance of the declared family. Only `sanad_client` is supported for multicast; it covers `LocalDaemonServerPlatform` (transport `local`) and `ServerSanadGatewayPlatform` (transport `cloud`). Telegram/WhatsApp/CLI are NOT included.
- **`hardware`** — targets the single platform instance owning `target_hardware_id` within the family. No fallback to family broadcast. Used for platform-tool execution on a qualified device.
- **`device`** — app→daemon direction when a canonical device target is required; daemon routing stays by `device_id`.

### 6.3. Platform Families & Isolation
`platform_family` is a typed, extensible value object, NOT a closed enum. Well-known families:
| Platform | `platform_family` | `transport` | Default reply policy |
|---|---|---|---|
| Local Sanad Client | `sanad_client` | `local` | by `delivery` |
| Cloud Sanad Client | `sanad_client` | `cloud` | by `delivery` |
| Telegram | `telegram` | `telegram_api` | `origin` |
| WhatsApp | `whatsapp` | `whatsapp_api` | `origin` |
| CLI/TUI | `cli` | `cli` | `origin` |

External families (`telegram`/`whatsapp`/`cli`) use `origin` delivery and never enter `sanad_client` synchronization, including for runtime suspension prompts. A `tool_permission_request` fans out only when the captured run origin belongs to `sanad_client`; local, cloud, web, and mobile Sanad Client transports are one logical platform family.

### 6.4. Event Identity & Deduplication
- `event_id` is minted once at event creation as a UUID-backed identifier and preserved across all local/cloud copies. It is NOT regenerated per transport, NOT derived from content/timestamp alone, and NOT reused. Most producers use UUID-backed ids; durable lifecycle producers may use a deterministic opaque transition id when history must reconstruct the exact live identity. Compaction uses `context_compaction:<compaction_id>:<status>` while retaining one logical `compaction_id` for tile folding.
- The Flutter client applies transition-race deduplication by canonical `event_id` via one shared `EventDeduplicator` injected into both transports by `DeviceConnectionCoordinator`. The first Local or Cloud copy is applied and every later copy of that logical event is dropped regardless of transport.
- Incoming `device_event` debug logging happens after this check, so a dropped transport copy is not reported as a second applied event.
- In debug Client builds, incoming `thought_stream` and `reasoning_stream` deltas log one INFO line per stream kind per model step, independent of interleaving between the two kinds, `tool_use`/`tool_result` events in between, or other sessions streaming concurrently; a new model step or reconnect logs each kind again. `dictation_event` progress logs one INFO line per run, and a non-stream event ends that run. Streamed lines carry only the bounded `field_count` and a typed `code` when present — never content, payload text, `session_id`, `model_step_id`, `stream_seq`, or `delta_length`.
- Client perceived-latency diagnostics (`ConversationLatency` logger) are opt-in and off by default: enable with `--dart-define=SANAD_LATENCY_TRACE=true`, read once into a cached flag. When disabled, every recording entry point short-circuits before the event-kind lookup, clock read, map mutation, frame scheduling, or log emission. When enabled they emit one INFO line per send/completion stage: `send.dispatch` (tap to `think` dispatch; the monotonic stamp is captured at the accepted submit gesture, before dictation waits, transcript export, slash lookup, or attachment admission, and is carried as per-invocation diagnostic context to that submission's dispatch — no text-length matching or process-wide pending slot is used), `send.echo` (dispatch to authoritative `user_message` arrival), `completion.idle` (last streamed thought/content chunk to idle snapshot arrival), and `completion.paint` (idle arrival to the first post-frame reflecting the matching authoritative idle revision with the activity bar absent; scheduled when that idle revision is applied to the view, and consumed only when the rendered session, composer owner, idle revision, and bar absence still match — an unrelated eligibility change or stale revision never consumes it). Each line carries only bounded correlation tokens (raw request/session ids are hashed into fixed 8-hex tokens, never emitted or retained unbounded), revisions, states, counts, and monotonic millisecond durations; every field is sanitized to a single printable ASCII line capped at 240 characters, and message content, attachment payloads, user paths, and credentials never appear. Completion markers are attributed to the completing execution's own identity from the accepted execution snapshot (request and work-item/turn correlation tokens), never to the latest dispatch; when that identity is unknown the line records `unattributed`. Streaming chunks only attach to the accepted active execution/run for the session and are retired on idle or run ownership change, so late deltas cannot leak into the next turn; chunks update bounded per-session state without logging, duplicate echoes/paints stay silent, and the idle arrival timestamp is captured before apply/publication work so `last_chunk_to_idle_ms` and `idle_to_paint_ms` share it. It also logs one bounded `execution.apply` disposition line for every non-idempotent `SessionExecutionRegistry.apply` result (`applied`, `refreshedObservation`, `rejectedStaleRevision`, `rejectedConflictingRevision`) with its session id, revision, state, disposition, and `source` (`live` for wire events, `reconciliation` for history-tail/session-list authoritative reconciliation); identical idempotent replays stay silent. Initial hydration/seed/restore and reconciliation over virtual idle stay quiet while still seeding the accepted running baseline, so a following live idle correlates completion to that baseline. Reconciliation applies (including stale/conflicting outcomes) are observed centrally with their source, and a reconciled newer idle applies visibly with `source=reconciliation` on its completion and paint markers using the prior accepted running execution's identity.
- The dedupe cache is bounded (LRU + age), in-memory only, independent of the durable conversation log, and cleared on full logout — NOT on a same-device transport switch.
- Events without `event_id` are still processed (backward compat) but producers are expected to stamp it.

### 6.5. Routing Responsibilities
| Layer | Responsibility |
|---|---|
| Runtime / Protocol producer | Creates the event, assigns `delivery.scope` + `event_id` |
| `GatewayManager` | Selects the destination family/transport by `delivery`, without a switch over event names or platform-id strings |
| Local platform | Resolves the scope to concrete sockets (origin socket, all sanad_client sockets, or hardware-matched sockets) and stamps each outgoing copy with the recipient socket's registered `device_id` |
| Cloud platform | Forwards the canonical envelope to Sanad Gateway; rewrites `device_id`/`hardware_id` from registration state |
| Backend | Validates the `delivery` envelope, rejects non-`sanad_client` families, and routes by scope (origin → request registry, platform_family → user room, hardware → matched app connections) WITHOUT inspecting the event `name` |
| Flutter client | Deduplicates globally by canonical `event_id` across Local/Cloud, routes by `device_id`/`session_id`, updates background session state without switching the open conversation |

### 6.6. Failure Handling
- **Cloud down:** local keeps receiving runtime events; cloud does not accumulate unbounded copies. On cloud return, history and durable state are re-hydrated; no live stream is replayed as new.
- **Local down:** cloud keeps working via `ServerSanadGatewayPlatform`; the client switches transport without changing device identity or conversation store.
- **Missing `event_id`/`delivery`:** the envelope is rejected (fail-closed); there is no legacy fallback path.
- **Origin route missing:** the private reply is dropped safely, never broadcast.
- **Hardware target offline:** the request fails back to the owner; no fallback to family broadcast and no multi-device execution.

### 6.7. Conversation segment lifecycle

Canonical conversation events carry ownership and presentation identities independently:

| Event | Ownership | Presentation identity |
|---|---|---|
| `thought`, assistant chunk, `final_answer` | `run_id` | `model_step_id` |
| `tool_use`, `tool_result` | `run_id` | `tool_call_id` |
| every canonical envelope | unchanged | opaque string `event_id` |

A model step begins before each LLM invocation. Deltas merge only within that step; a later invocation after a tool, a steer, or a flushed machine-entry continuation creates a new step. Tool use/result merge only when their `tool_call_id` matches. A final answer replaces only the running projection for its own `model_step_id` and preserves earlier completed thoughts. In a parallel tool group, a finished non-media call publishes its live completion event after its own checkpoint write without waiting for slower siblings, while durable history rows still land in original call order when the batch commits.

`tool_use` also carries the `model_step_id` that produced the call and closes that thought projection as completed. An active-run `stopped` event carries `run_id + model_step_id`, plus `kept_request_ids` when it keeps the cards of background-owned calls; the client removes only that unfinished projection. Recovery-only Stop may omit `model_step_id` and must preserve every stored thought because it has no active model projection to cancel.

A user's Stop also keeps the part of the answer already shown: the Agent stores it as one assistant message marked `stopped: true` and names that row in the same `stopped` payload as `stopped_reply` (its `content` plus the row's `message_id`, `turn_id`, `run_id`, `model_step_id`, and `timestamp`). The Client renders those fields as a stopped `final_answer` row, and `get_session_history` projects the same stored row as `final_answer` carrying `metadata: {stopped: true}`. An older Client ignores the additive field and shows the text as an ordinary reply, and an older Agent sends no field so the row keeps its previous shape.

A terminal `tool_result` is published only after its durable owner transaction
commits. In addition to `completed`, `failed`, and explicit user `cancelled`, a
shell may end as `timed_out` or `interrupted`. Live delivery and
`get_session_history` both expose the same
`tool_call_id`, `run_id`, `model_step_id`, `generation`, `revision`, `status`,
`reason`, `started_at`, `terminal_at`, and optional `cleanup_outcome`. Repeated
Stop or a late success/timeout cannot advance the revision or replace that
terminal. Timeout and interruption retain bounded stdout/stderr in the tool
output; only an explicit Stop uses `reason=cancelled_by_user`. The event
envelope keeps the session and opaque event identities; the payload does not
duplicate tool output in `content`.

The terminal result's error classification is also invariant across surfaces.
If a structured tool payload declares `isError=true` or `is_error=true`, the
live `tool_result`, durable checkpoint record, and history message metadata all
declare the result as an error even when the bounded output begins with partial
stdout rather than an `Error` prefix. A timeout therefore delivers its captured
output and timeout reason while remaining machine-classified as failed.

When startup terminalizes a crashed shell, the recovery checkpoint keeps that
tool call as a pending history-reconciliation member even though process
execution is already terminal. Before the next provider invocation, canonical
history restores the original assistant `tool_use` followed by exactly one
matching `tool_result` with the same `tool_call_id`. A later provider-issued
call is a separate tool use and must not replace the recovered pair in history
or presentation. Recovery does not constrain the model's next decision: if the
model requests the same command again, that request is recorded and presented
as a new pair with its own `tool_call_id` and terminal result.

For an active tool Stop, delivery order is the durable cancelled `tool_result`,
then `stopped`, then the final `session.execution_state_changed` snapshot for
`idle` or preserved newer queued work. Durable work cancellation commits before
`stopped`; only snapshot publication is deferred to preserve wire order.

`get_session_history` delivers an assistant row as `final_answer` exactly when
`TerminalAssistantClassifier` marks it terminal with session scope (see
`docs/technical/reasoning_thoughts_separation.md` §Terminal classification in
history), independent of `limit`, cursor direction, or anchor. Session-search
`final_answer` anchors use the same SQL predicate, so a search hit always opens
on the same event kind that history renders.

`get_session_history` emits these same identities and ordering. Legacy rows without a model-step identity use deterministic message/segment order. Canonical history is consumed directly and is never converted through a legacy model that requires numeric IDs; route-transition UUIDs therefore remain valid.

Compaction history is causally anchored after the durable retained-tail end row
and before the first later canonical message. Its real lifecycle timestamps are
display metadata, not the merge key, because ordinary history rows may carry
synthetic timestamps. A terminal `completed`, `failed` or `cancelled`
transition is immutable for its logical `compaction_id`. A completed transition may be
republished with the same deterministic `event_id` exactly once when
`provider_confirmed_request_tokens_after` first becomes available; repeated
identical confirmations are daemon no-ops that emit nothing and write nothing.
Status, causal position, ranges, estimate fields, and summary do not change.
Payloads expose `before_measurement_kind` and keep the confirmed after-value
distinct from `estimated_request_tokens_after`.

A cancelled compaction is projected in the legacy wire form: type
`context_compaction.failed`, `status: failed`, and an additive
`operation_status: cancelled`, with `event_id`
`context_compaction:<compaction_id>:cancelled` in both live delivery and history.
The additive field is what distinguishes it from a failure; the durable row
keeps `cancelled` and carries no failure reason, summary or metrics. A Client
that predates the field sees a terminal failed tile, which is why the legacy
status is never `cancelled` on the wire.

### 6.8. CLI compaction admission and settlement

`session.compact` keeps its legacy reply shape and tokens: `no_op`,
`session_busy`, `compaction_in_progress`, and the preparation failures
(`unavailable`, `invalid_request`, or `failed` with `failure_reason`,
`failure_stage` and `failure_cause`) are final. A new Agent marks only an early
accepted admission with the additive `phase: admitted` plus the
`compaction_id`; the summary work continues after the reply, and a terminal is
guaranteed for that id.

Both CLI callers (`sanad session compact` and the REPL `/compact`) subscribe to
the event stream before sending and treat a marked reply as an admission, not an
outcome. They settle on the first `context_compaction.completed` or
`context_compaction.failed` frame of the same session and `compaction_id`,
reading the additive `operation_status: cancelled` as a distinct `cancelled`
result that is never success. A terminal that arrives before the
acknowledgement is retained by id, and one deadline bounds the whole call.
A disconnect ends the wait with the outcome unknown. Neither a disconnect nor
an expired deadline resends. A reply without the marker is final legacy
output even when it carries a `compaction_id`: `accepted` with an id and
`completed` both exit 0.

---

## 7. Agent-Owned Notification Dispatch (Plan 174)

A Sanad user must learn that a session needs them while they are away from it.
Every decision about that notification stays in the Agent: whether the event
notifies, its kind, its urgency, its copy, its redaction, its target, its
escalation window, and its cancellation. The hosted relay resolves a named
target to tokens and delivers; it reads no content.

This section is the wire contract between the Agent and the relay, and between
the Agent and every Sanad Client. It is additive to the canonical envelope in
section 6: no existing `device_event` field changes meaning.

### 7.1 Instruction events

Two canonical event names carry notifications. Both use the existing canonical
envelope (`event_id`, `event`, `delivery`, `origin`, `session_id`, `payload`) and
the `platform_family: sanad_client` delivery scope, so a running Client on
either transport receives them through the path it already uses.

| Event | Meaning |
|---|---|
| `notification.dispatch` | One step of the delivery policy: raise (or re-address) the notification. |
| `notification.withdraw` | The ask is over: remove the notification wherever it is shown. |

Dedupe is **not** on the envelope `event_id`. A notification is escalated by a
second dispatch, so each step is its own canonical event; the notification
identity is `payload.notification.event_id`, which is the canonical `event_id`
of the `tool_permission_request` that raised an ask, or a deterministic id for
a finished-work notification, and is therefore stable across local, cloud, and
push copies. A Client shows one notification per `notification.event_id` on
that device: a later step carrying the same identity (a replay after a restart,
or the 90-second escalation reaching another device) is a duplicate and
does not raise another banner or sound. Asks keep their Allow/Deny actions.

There is no standalone opened command. Explicit foreground navigation still
carries one optional `conversation_opened: true` field on the
`get_session_history` request that is sent anyway, and travels that request's
existing authorised path; pagination, background refresh, and reconnect reads
never carry it. A policy-capable Client also reports per-item seen state and
its last-used device over the additive commands in §7.14. The legacy marker
remains only for a known older Agent (a Client with a cold capability cache
treats an unlearned Agent as modern and omits it) and a known older Client:
the Agent cancels that conversation's result timers and withdraws its result
notifications on the marker, an older Agent ignores the §7.14 commands, and an
older Client sends no reports; an open conversation never withdraws or cancels
an ask. A policy-capable Client does not send a focus/restore history read
solely because it holds a pending result. Sending a real user message in a
conversation from any Sanad Client cancels that conversation's finished-work
notifications on the Agent side with no field at all, including a modern or
unknown Client (§7.5); a schedule, sub-agent, machine-made message, or automatic
resume from another family never does, and asks are untouched.

### 7.2 Payload

```json
{
  "event": "notification.dispatch",
  "event_id": "evt_instruction_01J...",
  "delivery": { "scope": "platform_family", "platform_family": "sanad_client" },
  "session_id": "session-id",
  "payload": {
    "protocol": "sanad.notification",
    "version": 1,
    "session_id": "session-id",
    "notification": {
      "instruction": "dispatch",
      "step": "origin",
      "event_id": "evt_ask_01J...",
      "request_id": "request-id",
      "kind": "permission_request",
      "urgency": "high",
      "target": { "scope": "client_instance", "client_instance_id": "uuid-v4" },
      "locale": "ar",
      "title": "Fix the login redirect",
      "body": "Approval requested: shell_execute: git push origin main",
      "actions": [
        { "id": "allow_once", "label": "Allow once" },
        { "id": "allow_session", "label": "Allow for this session" },
        { "id": "deny", "label": "Deny" },
        { "id": "open", "label": "Open" }
      ],
      "deep_link": { "session_id": "session-id", "request_id": "request-id" },
      "collapse_key": "session-id:permission_request",
      "created_at": "2026-11-13T10:00:00.000Z",
      "expires_at": "2026-11-13T10:30:00.000Z",
      "platform_hints": {
        "android_channel_id": "sanad_permission_request_high",
        "ios_category": "SANAD_PERMISSION_REQUEST",
        "thread_id": "session-id"
      }
    }
  }
}
```

The instruction's own identity is the canonical envelope `event_id`. The payload
does not repeat it: one identity field is enough, and a second one invites a
receiver to dedupe on the wrong value. `notification.event_id` is the ask, and
it is the only key a Client shows or replaces a notification by.

A withdrawal carries no copy:

```json
{
  "payload": {
    "protocol": "sanad.notification",
    "version": 1,
    "session_id": "session-id",
    "notification": {
      "instruction": "withdraw",
      "event_id": "evt_ask_01J...",
      "request_id": "request-id",
      "kind": "permission_request",
      "target": { "scope": "account" },
      "collapse_key": "session-id:permission_request",
      "reason": "resolved",
      "created_at": "2026-11-13T10:00:10.000Z",
      "expires_at": "2026-11-13T10:30:10.000Z"
    }
  }
}
```

`reason` is `resolved`, `already_resolved`, `session_terminal`, or `disposed`.

### 7.3 Kinds and urgency

Kinds are Agent-owned; `urgency` is an attribute of a kind, not a second
taxonomy. The taxonomy has exactly six kinds in Settings order:

| Kind | Meaning | Product default |
|---|---|---|
| `permission_request` | The run is blocked on an execution decision. | On, `high` |
| `user_question` | The run is blocked on an answer or a requested secret/form. | On, `high` |
| `completed` | A turn reached its final reply, no queued, running, or pending work continues, and no question, permission, or secret request of the conversation is open. | On, `high` |
| `failed` | The run ended in a terminal error or exhausted provider limit. | On, `high` |
| `scheduled_result` | A scheduled run ended normally. | On, `high` |
| `background_task_done` | One background task settled while other work continues. | **Off**, `high` when enabled |

Every enabled kind defaults to `high`: banner and sound. A user lowers an
individual kind; the product default does not. `background_task_done` is the
exception at the enable level: it is off by default on both the Agent and the
Client, so an unregistered or older Client that never declares it receives
none, and a user must opt in explicitly.

No kind is Client-owned. The retired `blocked` and `provider_quota` tokens fold
into `failed`; the retired Client-only `connection_lost` and `auth_required`
kinds are removed from the taxonomy, Settings, and copy.

**What never notifies.** A turn stopped by the user (Stop), a `sanad run` CLI
turn, and a sub-agent delegated inside a turn never notify. A scheduled turn
notifies only through its own run decision (below), never as ordinary
`completed`. `completed` is emitted only when no queued
work, active turn, running background task, pending background delivery, or open
question, permission, or secret request of the same conversation (including one
moved to the background and waiting for the user) remains; the open request's
own ask notification is enough, the next turn after the answer notifies as
usual, and a failed turn still notifies. A `background_task_done` is emitted only while work continues and is
not emitted when the user stopped the task. A command started in the
background or moved there still counts as running background work for
`completed` even though it holds no queue, so while a never-ending command (a
development server) runs, replies of that conversation raise no "work
finished" notification. A conversation muted by its
per-conversation switch (§7.13) produces no instruction and no timer. A visible
conversation suppresses the banner locally on the device showing it, but never
affects another device or the escalation.

The exclusions travel with the work, not with the surface that happens to
finish it. One attribution value — who started the work (user, `sanad run`
CLI, or scheduled) and whether it may notify — is resolved when the turn
starts and carried by the run's cancellation scope into every background
task the turn moves, its durable `background_tool_tasks` record, the
settlement announcement, and the wake turn a settled task starts. A CLI or
scheduled origin therefore stays excluded at settlement and at the wake
reply, including after a restart restores the task. `background_task_done`
addresses only devices that explicitly opted into the kind at every step —
the origin step, the escalation step, and an origin-less dispatch alike; an
unregistered, older, or defaulted device is never addressed for it. A
scheduled run that the user stops produces no notification and no failure
accounting; a run that leaves a background task notifies exactly once, from
its final outcome when that task settles. Re-delivery after a daemon restart
never announces again: replayed settlements and wakes carry the silenced
attribution, while the durable cancel reason still marks a user stop.

A scheduled run's end is decided, not observed. The attribution carries the
exact schedule run id stamped at dispatch, and the run's result is the
outcome of the LAST turn carrying that id — the run's own turn or the wake
turn of its background task. That turn answered: `scheduled_result`, even
when a background command failed before it (the reply itself reports it).
That turn ended by an error, or its work could not start: `failed`. There is
no task-state-to-kind mapping: a task's status never decides the kind, it
only answers whether work of the run is still open — an undelivered task of
the exact run defers the decision to the next carrying turn. Scoping by run
id keeps two runs in one conversation independent. A dispatch that throws
before any turn exists (including a workspace that is gone before work can
start) terminalizes the run as `failed` through the same finish path. When a
task's result is read inside another turn instead of its own wake — or
inside a queued turn, or after the user stopped the task — no turn carries
the run id again, so the run closes silently as succeeded and never stays
running. After a restart between a task's end and its wake, the run is still
open while a stored task or pending wake carries its id, startup recovery
never closes such a run as interrupted, and the wake decides exactly once; a
run with nothing open cut by the restart keeps the interrupted behaviour,
and a run already terminal before the restart never announces again.

### 7.4 Locale registration and copy

The Agent renders notification copy. A Client registers its interface locale at
connection time and the Agent keeps a template table covering the notification
kinds and action labels only.

- The authenticated local `client.hello` carries an optional `locale` (BCP-47;
  `ar`, `ar-SA`, and `ar_SA` all resolve to Arabic) and an optional
  `notification_capable` boolean. `metadata.locale` is read as the same value
  when a transport nests display metadata.
- An absent, unsupported, or unregistered locale falls back to `en`, the
  authored source locale.
- `title` is the session title, carried verbatim and never translated. When the
  session has no title the kind's authored fallback title is used. For a new
  conversation whose title is still generating, the first dispatch waits at
  most 3 seconds for it, then dispatches with the title available; the
  90-second escalation always reads the title again.
- `body` and every action label are the Agent's localized copy for the ask. For
  a finished-work result, the body is the first readable sentence of the final
  reply as plain text, carrying the same redaction and length bound; when no
  readable sentence exists (for example a code-only reply) the kind's authored
  fixed body is used.
- One instruction carries one locale: the origin step uses the origin instance's
  locale, and each named step (escalation or explicit opt-in) uses the locale of the
  device it names.
- The facts are held in a bounded in-memory registry. A closing socket releases only
  its own connection claim and keeps the remembered facts (locale, preferences,
  platform family), because a reconnecting Client, a second window, and the later
  90-second step all name the same instance; a later hello replaces them. Platform
  family comes from the local `client.hello` display metadata (`platform_family` or
  `client_kind`) or from the authenticated origin of a policy report, and is
  remembered for every device the Agent has met.

**Cloud route limitation.** A cloud Client cannot register either fact today.
The cloud envelope carries a Gateway-authored `origin_client` block with no
locale and no capability field, and the Agent registers display facts only from
the authenticated local `client.hello`. A cloud-originated ask therefore renders
in `en` and is treated as able to notify (`canNotify` defaults to true), so the
origin-first step still applies when that instance is in the fresh recipient
set. This is a known gap, not a declaration by the Client: `174e` must carry the
facts through `origin_client` before a cloud Client's locale or
`notification_capable: false` has any effect.

Client localization keys that carry the same sentences are named
`notification<Kind><Title|Body>` and `notificationAction<Label>`. The six kinds
author `notificationPermissionRequestTitle/Body`,
`notificationUserQuestionTitle/Body`, `notificationCompletedTitle/Body`,
`notificationFailedTitle/Body`, `notificationScheduledResultTitle/Body`, and
`notificationBackgroundTaskDoneTitle/Body`; the actions author
`notificationActionAllowOnce`, `notificationActionAllowSession`,
`notificationActionDeny`, `notificationActionAnswer`, and
`notificationActionOpen`. The Agent copy parity test asserts that the two key
sets and their placeholders agree; retired kinds have no copy keys.

### 7.5 Delivery policy

This section implements `docs/product/notification_policy.md`; §7.14 owns the
Client reports it reads, and §9 of that policy owns the timing constants.

1. **First device.** The first device is the instance on which the user last
   used Sanad, resolved from `notification.device_used` (§7.14). If that
   instance is known and provably attached, send one `notification.dispatch`
   with `step: "origin"` and
   `target: { scope: "client_instance", client_instance_id: "<last-used>" }`,
   then arm exactly one escalation timer keyed by `session_id + request_id`.
   Asks and finished-work notifications share this delivery path. If that
   first device detaches after its first step was sent, nothing is published
   then and the timer stays armed: a lost connection neither alerts anyone
   early nor alerts the first device again.
2. **Immediate fan-out.** If the last-used device is unknown, detached, or not
   known yet, send one dispatch with `step: "immediate"` and
   `target: { scope: "account" }` and arm no timer. A policy-capable Client that
   has not reported any used device yet, and an unregistered cloud Client whose
   profile is not known yet, have none known, so every device is notified at
   once. Only an origin whose registered profile is known to lack
   `notification_policy_v1` keeps origin-first delivery.
3. **Escalation.** After 90 seconds the timer sends the step once, chosen by the
   first device's platform (from its hello metadata or authenticated origin facts).
   A desktop first device gets one dispatch with `step: "escalation"` and
   `target: { scope: "account" }`: a desktop gets no system push and a running
   Client drops an event id it already showed, so it is not rung twice, and this
   is the only step that reaches a phone the registry never met. A phone or web
   first device gets one dispatch per other known device with
   `step: "escalation"` and
   `target: { scope: "client_instance", client_instance_id: "<device>" }`, each
   in that device's remembered locale; the already alerted first device is never
   named again. An attached target's declaration filters its kinds and caps its
   urgency. A detached target gets the Agent's urgency without a remembered mute
   veto and applies its stored choices where the platform allows. Default-off
   kinds still require a known explicit opt-in. An unknown first platform is treated as a phone when another device is
   known, and otherwise uses the account-wide step. The title is read again, and
   a second escalation for the same identity never happens. Device facts live in
   the Agent's in-memory profile registry, survive a device's last disconnect, and
   are replaced by a later hello; an Agent restart forgets them.
4. **Seen reports.** A `seen: true` report (§7.14) marks one item seen on the
   reporting device. A finished-work result ends immediately: the Agent removes
   it from pending, cancels its timers, and sends `notification.withdraw` once
   with reason `seen`. An ask cancels its timers and sends `notification.withdraw`
   once with reason `seen`, but stays tracked and held while the user keeps
   seeing it. The Agent tracks the set of devices that reported seen for the
   ask; a `seen: false` report removes only that device, and the normal path
   (first device at once, others after 90 seconds) starts only when the last
   seeing device reports false or disconnects. Only an ask's temporary `seen`
   withdrawal keeps its identity tracked on the Client, so the resumed
   dispatch can be shown again and leaving still reports `seen: false`; a
   finished-work result's `seen` withdrawal retires its Client identity so a
   late copy cannot ring. An answer, cancel, or expiry still withdraws a held
   ask normally. Reports are per item: seeing one item never ends another.
4a. **Silent visibility check.** Before the first alert, and together with
   the title wait, the Agent sends one canonical `notification.visibility_check`
   event to every connected policy-capable Client instance for the item. Each
   Client answers with `notification.visibility_answer` (`seen` true/false)
   without displaying anything; the first `seen: true` from an awaited,
   authenticated instance stops the alert and leaves an ask tracked as seen.
   The Client registers that query-confirmed ask in its seen owner as already
   reported, so leaving still reports `seen: false`; other answers are ignored.
   Otherwise the wait ends when all asked Clients answered or after at most 1
   second (`visibilityWait`), whichever comes first. An older Client ignores
   the unknown event, and no gateway or relay transformation is required.
5. **Cancellation.** For an ask, resolution, or a request ending by cancel,
   timeout, or conversation deletion, cancels the timer and sends
   `notification.withdraw` once. A terminal session state (`idle` or `stopping`)
   withdraws only asks whose request is no longer open: a question, permission,
   or secret moved to the background keeps its durable `awaiting_permission`
   checkpoint, so turn end, Stop of the turn, or a new turn neither cancels its
   timer nor withdraws its notification, and the 90-second escalation still
   arrives once. Its own answer, cancel, timeout, or conversation deletion
   withdraws it, including after an Agent restart where the request is restored
   from its checkpoint; that withdrawal uses the request's real kind
   (`user_question` for a question or secret, `permission_request` for a
   permission). A database error while looking up whether a request is still
   open logs one line and keeps that ask instead of breaking the snapshot
   listener. Nothing is dispatched after a resolution, even if a late creation
   arrives for the same ask.

   A finished-work notification (every kind other than the two asks) ends when
   it is seen on any device, and is never withdrawn by a terminal turn state.
   Compatibility triggers remain: the legacy `conversation_opened` marker
   (§7.1), admission of a real user message in that conversation from any
   Sanad Client, a disabled conversation switch, conversation
   deletion, or daemon disposal cancel its timers and withdraw it
   account-wide. Each
   applies to `completed`, `failed`, `scheduled_result`, and
   `background_task_done`, never to an ask. Conversations started by a
   schedule or a sub-agent, a machine-made message (a background result, hook
   output), an automatic resume, and merely backgrounding the app, losing
   focus, locking the screen, or closing it never count as seen. If the
   conversation stays open with no seen report, the escalation still goes out.

**Older peers (policy §10).** For an origin Client that does not advertise
`notification_policy_v1`, or when no policy report has ever arrived, the Agent
resolves the origin from the delivery envelope as before: the cloud route's
Gateway-authored `origin_client` block, or the authenticated local
`client.hello` instance id. An origin known to be an older Client goes to that
originating instance first when provably attached and able to notify; every
modern or unknown origin follows the last-used/immediate rules above. An older
Agent ignores the §7.14 commands, and a Client that has learned its Agent is
older sends the `conversation_opened` result cancellation on explicit
navigation. Neither side shows an error for an unknown capability, field, or
command.

"Provably attached" means the instance holds local membership in the Agent, or
it appears in a **fresh** `cloud_delivery_interest` recipient set. A stale,
absent, or malformed cloud signal proves nothing and escalates immediately,
because a missed notification is worse than an early fan-out. The Agent knows
nothing else about an offline target: it names an instance identity, and the
token inventory stays in the hosted service.

The Client evaluates its own local display with the same seen owner that feeds
§7.14: it suppresses a banner only when the conversation is in front, the item
is on screen (end of the reply or its visible card), and on desktop or web the
user interacted within the last minute. A merely open window is not proof and
never suppresses another device's escalation; notification decisions stay on
the Agent.

**Cloud egress.** The Agent's cloud adapter gates ordinary family events on the
live `cloud_delivery_interest` set: when no recipient is cloud-only, the event is
not serialized or sent. A notification instruction is exempt and is always
eligible for cloud egress. The account-scoped step exists exactly for the device
the interest set cannot see — a phone that is offline, or the only device holding
the push token — so suppressing the instruction there would strand the user with
a run waiting on them. `notification.dispatch` and `notification.withdraw` both
bypass the gate; every other event keeps it.

### 7.6 Target semantics and relay obligations

| `target.scope` | Meaning | Relay obligation |
|---|---|---|
| `client_instance` | Exactly one Client instance, named by `client_instance_id`. | Deliver to that instance only; if it has no live connection, deliver nothing. |
| `account` | Every push-capable device of the authenticated account. | Deliver to each registered token of that account. |

- The relay resolves `target` and tokens. It does not parse, classify, store,
  reroute on, or rewrite any other field.
- The relay performs no redaction and no "hide details" transformation; the
  payload it receives is already redacted.
- An instruction whose `protocol` or `version` the relay does not know is
  dropped, never guessed.
- A withdrawal is account-scoped because the Agent names targets, not tokens:
  it cannot know which devices the relay reached. A device that never saw the
  notification identity drops the withdrawal.
- A withdrawal reaches a phone as a **silent** provider message, never as a
  second alert: APNs uses `apns-push-type: background`, `apns-priority: 5`, and
  an `aps` object with `content-available` only (no alert or sound); FCM uses a
  data-only message (no `notification` block). It carries only matching
  identity (`session_id`, `kind`, and the ask's `event_id`), never copy. The
  relay keeps no record of what it dispatched, so it forwards a withdrawal even
  when it cannot know that a dispatch left for that phone; receivers that never
  showed the identity drop it.

### 7.7 Redaction, bounds, and expiry

Every text field (`title`, `body`, every action label) crosses the Agent's
existing secret-redaction path (`agent/lib/core/secrets_redactor.dart`, the
single owner) and is then bounded: 120 characters for the title, 280 for the
body, 32 for an action label. Whitespace is collapsed first.

The redactor covers, by shape:

| Shape | Example |
|---|---|
| Provider key prefix | `sk-…`, `nvapi-…`, `pk-…` |
| AWS access key id | `AKIA…`, `ASIA…` (`AKIAIOSFODNN7EXAMPLE`) |
| Source-host token | `ghp_…`, `gho_…`, `ghs_…`, `github_pat_…`, `glpat-…` |
| Authorization header / bearer token | `Authorization: Bearer <token>`, `x-api-key: <value>` |
| Named assignment, including a CLI flag | `token=…`, `--password=hunt4` |
| Named flag with the value in the next word | `--token abc123` |
| JSON credential field | `"api_key":"…"` |

Matches are found on the original text and merged: every hit a region
contains is unioned with the others it intersects, transitively, and the union
renders once with the leftmost hit's label and mask. A value two rules
recognize therefore leaves one mask, never a suffix or a reinserted nested
label (`Authorization: Bearer …` becomes `Authorization: ***`), and a rule
that matches inside its own hit (`x-api-key: x-api-key: value`) widens the same
union instead of leaving the inner value visible.

The name/value shapes recognize `api_key`/`apikey`, `secret`, `client_secret`,
`token`, `access_token`, `refresh_token`, `auth_token`, `password`/`passwd`, and
`private_key`, with `_`, `-`, or no separator between words. `authorization` and
`x-api-key` are recognized as header fields, and a JSON key with any of those
names is redacted structurally. A value floor of four characters keeps a short
flag password such as `--password=hunt4` inside the guarantee.
**Precise limitation.** A credential that has no recognizable prefix, no
credential-shaped name, and no assignment cannot be detected without redacting
ordinary prose, and is not detected:

- a bare positional argument, such as `tool -p hunt4` or `tool hunt4`;
- a value split across lines (`--token` on one line, the value on the next);
- a PEM block's body (`-----BEGIN … PRIVATE KEY-----` and the base64 after it) —
the header line is ordinary text and the body is indistinguishable from data.

This is a bounded limitation, not an absolute guarantee: the composer composes
the ask (a tool name, a command line, a question, a form reason) and never a
free-form secret, so the shapes above cover what a suspension can carry. Copy
that is not credential-shaped is deliberately not mangled, because an unreadable
notification is a failed notification.

The payload carries the redacted ask itself and nothing else. It never carries a
conversation transcript, tool output, a tool schema, a workspace path, a policy
key, a credential, or a submitted secret value. A permission request may carry
the command text the user must judge; a requested secret carries only the
reason for the form, never a field name or value.

`collapse_key` is `session_id + ":" + kind`, so a conversation groups on the
notification surface. `expires_at` is 30 minutes after composition: a device
that receives an instruction later than that must not wake the user for an ask
that is already over.

`platform_hints` are the Agent's decision, not the receiver's:
`android_channel_id` is per kind and urgency (`sanad_<kind>_<urgency>`, so
muting one kind cannot mute the rest), `ios_category` is per kind
(`SANAD_<KIND>`), and `thread_id` is the session.

### 7.8 Local-only limitation

Cross-device notification is a hosted capability. An Agent running without a
cloud relay path can still dispatch and can still escalate, but every step
reaches only the Clients attached to that machine. The limitation is documented
rather than worked around: the Agent does not queue, retry, or invent a
transport for a device it cannot reach.

### 7.9 Client obligations

- Dedupe on `notification.event_id`, not on the envelope `event_id`, and replace
  in place when a later step arrives for the same identity.
- Ignore a `client_instance` instruction that does not name this instance; it
  belongs to another device of the same account.
- Ignore an instruction whose `protocol` or `version` is unknown.
- Drop a `notification.withdraw` whose identity is not currently shown, and never
  re-raise a notification after it.
- A `stopped` event that carries non-empty `kept_request_ids` does not end those
  asks on the Client: keep the named pending asks and their notifications (do
  not record the session as terminal), and withdraw only a non-kept ask by its
  request id. A `stopped` event without the field, or with an empty list, keeps
  the previous whole-session clear.
- Match a withdrawal by identity: the `event_id` (falling back to `request_id`
  when either side carries no event id), with `session_id`, `kind`, and
  `device_id` as applicable. A newer item of the same session and kind has a
  different identity and must survive. A withdrawal that arrives first or twice
  is harmless. On Android the tray tag is `session_id:kind@request_id`, shared by
  a pushed copy and a locally presented copy, including tagged finished-work
  results; a withdrawal naming no request id cancels nothing rather than the
  shared prefix. On iOS the relay's `collapse_key` (`session_id:kind`) is the
  identifier shared by the pushed copy and the local native copy, for asks and
  tagged results alike. A withdrawal naming a result removes both socket and
  push copies on both phones; Android delivered-entry removal falls back to the
  request id when the tray entry carries no event id, while a terminal
  whole-session sweep still removes asks only.
- Evaluate seeing continuously in the Client's one seen owner: the conversation
  is in front (open, foreground, not behind a lock screen), the item itself is
  on screen (end of the reply, or visible ask card), and on desktop and web the
  user interacted with Sanad within the last minute; on a phone the first two
  conditions are enough. Report only item-level `seen: true` / `seen: false`
  changes and the last-used device over §7.14, gated by the Agent's
  `notification_policy_v1` capability; never send pointer, scroll, key, or raw
  activity. Local display and the mobile foreground policy use the same answer,
  so a merely visible conversation neither counts as seen nor suppresses a
  result by itself.
- A finished-work result ends when it is seen on any device; an ask ends when
  answered, cancelled, or expired. A seen ask stays silent while the user keeps
  seeing it and resumes the normal path when the user leaves or the reporting
  device disconnects (§7.5). Opening a conversation from the list or a tap still
  marks explicit navigation's history request with `conversation_opened` (§7.1)
  for an older Agent, and an older Client's marker still cancels results;
  opening on any device never withdraws or cancels an ask. A focus/restore with
  no history read sends no pending-result probe; pagination, background refresh,
  and reconnect reads never carry the marker.
- Raise the OS notification locally on desktop. Desktop never uses a push
  provider: both the local and the cloud route deliver the event to a running
  Client, which raises the notification itself.
- A web Client treats a push as a wake-up only. With a visible tab, the worker
  forwards the envelope and the page decides; with none, the worker renders the
  redacted copy from the payload alone. Either way the canonical `event_id`
  collapses the socket copy and the push copy into one notification.

### 7.10 Per-device notification preferences

A notification preference belongs to **the device**, not the account, because a
phone and a desktop tolerate a different number of interruptions. A device's
choice is stored on that device and is never shared with, or written by, another
device of the same account.

**Storage owner per platform.** The Client stores the choice in its own
preferences file and nothing else holds it: `NSUserDefaults` on macOS and iOS,
the application's registry-backed file on Windows, a file under the user's local
share directory on Linux, `SharedPreferences` on Android, and `localStorage` on
the web. Keys are `notifications_enabled` (global switch),
`notifications_kinds_disabled` (kind tokens turned off),
`notifications_kinds_enabled` (default-off kinds explicitly turned on), and
`notifications_kinds_urgency` (`kind:urgency` entries the user lowered). Only
deliberate changes are stored, so a kind the Agent adds later starts at its
product default instead of arriving silent: normal kinds start enabled, while
`background_task_done` starts off and needs an explicit opt-in. Legacy stored
`blocked` and `provider_quota` off choices migrate to `failed`; stored
`connection_lost` and `auth_required` choices are ignored because those kinds
are retired.

**Declaration on the wire.** A Client declares its choices in its own
authenticated registration envelope — the local `client.hello`, and the client
identity the hosted service must relay for a cloud connection (`174e`; today's
hosted service ignores these `app_authenticate` fields):

```json
"notifications": {
  "enabled": true,
  "kinds": {
    "completed": "off",
    "failed": "normal",
    "background_task_done": "on"
  }
}
```

- `kinds` carries only a deliberate choice: `off` for a muted kind, `on` to
  enable a default-off kind, and the lower urgency token (`low` or `normal`) for
  a kind the user quietened. `high` is the product default and is therefore
  absent by construction. An untouched `background_task_done` is absent, which
  means off; an explicit off for it is also absent.
- A kind appears **once**, and `off` wins. A Client stores its off choice and its
  ceiling separately so that unmuting restores the ceiling, so both can be true
  for one kind at the same time; the declaration states only the off token then.
  The order the two choices were made in cannot change the result, and the Agent
  reads the same rule: a muted kind has no ceiling, so `ceilingFor` answers the
  product default instead of a stale urgency.
- An absent key is not a reset. A well-formed but empty declaration is: it
  restores the product default for that instance.
- An unknown kind token is ignored rather than guessed; `blocked` and
  `provider_quota` fold into `failed`, and retired Client-owned kinds are
  ignored. An unreadable urgency token or mute value is ignored as well.
- The Agent holds the declaration per Client instance id in memory. Nothing is
  persisted: a reconnecting Client re-declares, and an unregistered device is
  treated as the product default, where `background_task_done` is off.

**Applying it.** `NotificationDispatcher` applies the target device's
declaration at the step that names that device, except that a named 90-second
step applies its mute and urgency only if the target is attached (explicit
opt-in eligibility still applies to default-off kinds):

- a `client_instance` step for a kind that device muted is not published at all,
  so no payload is spent on a device that asked not to be interrupted; the
  escalation timer is still armed and its step still reaches the other eligible
  devices, so one device's choice does not affect another;
- the payload's `urgency` and its `platform_hints.android_channel_id` are
  composed with the lower of the Agent decision and the device ceiling, so a
  quietened kind selects the quieter channel instead of the default one.

**Relay obligation: none.** Once `174e` carries `notifications` as one opaque
field of the client identity, the relay does not read a choice, resolve one, or
filter a delivery by one. Until then a connected Client can re-declare choices
and locale only on its local socket: a second `app_authenticate` is not an
update (it replaces the hosted connection registration and its interests).

**OS revocation.** The in-app switch is never rewritten by the Agent or by a
permission read. When the operating system refuses or revokes permission while
the switch is on, Settings reports the contradiction and offers the system
notification pane as the only fix path (macOS never shows a second prompt), and
`NotificationDisplayPolicy` refuses to raise anything until the permission is
actually granted.

**Test notification.** Settings offers one explicit test action. It composes an
ordinary envelope and runs the real parser, collapse identity, display policy,
and platform adapter, so its result reflects the global switch, the kind, the
urgency ceiling, and the OS permission. It is the only event the Client
fabricates, and its copy names it as a test. It is not deduplicated against the
transports, ignores the post-connect quiet window, and ignores window presence,
because a user-pressed probe is not an arrival. A platform that refuses the
presentation call is reported as a failure, never as a notification that was
shown.

**Account-scoped steps stay unfiltered at the Agent.** An `account`-scoped step
names no device, so applying a per-device preference to it would require a
fan-out list the relay has to interpret. Every recipient therefore applies its
own stored declaration before display: the desktop and mobile Clients through
`NotificationDisplayPolicy`, and a browser tab through the display policy its
Client publishes to the worker. This is the same gate for every route, so one
device's choice can neither silence nor interrupt another's. The Agent filters
addressable steps subject to the attachment and opt-in rules above; `174e` owns
the relay side of any future addressable fan-out.

### 7.11 Mobile registration and provider payload

Mobile Clients are a delivery target the Agent never addresses directly: the
Agent names a Client instance or the whole account, and the relay resolves that to
device tokens. The Client owns the token lifecycle and announces it on the
authenticated Cloud Socket, so no second credential exists for push.

#### Registration events

| Event | Direction | Payload |
|---|---|---|
| `push.register_token` | Client → Gateway | `{"version":1,"provider":"apns"\|"fcm","token":"<opaque>","capabilities":["notification_dispatch_v1"]}` |
| `push.revoke_token` | Client → Gateway | `{"version":1,"provider":"apns"\|"fcm","token":"<opaque>"}` |

- The account is derived from the authenticated socket; no user identity travels
  in either payload.
- Registration is idempotent and repeated on every return to a ready
  authenticated socket, because the relay may have dropped the binding while the
  device was away.
- The token is a bearer capability: the Client holds it in memory for the account
  session and never writes it to a log, workspace state, or an Agent payload. The
  one persisted form is the pending-withdrawal record that makes a revocation
  survive the socket teardown which precedes it: it holds the token until the
  relay accepts `push.revoke_token` on a ready authenticated socket, is capped at
  eight entries, and is emptied on acceptance or on account deletion.
- A Client announces a token only while an account session exists. Logout, a
  terminal `auth_revoked`, and account deletion all withdraw it; a withdrawal the
  socket cannot carry is sent as soon as an authenticated socket exists, and
  before the token could be announced again.
- An event whose `version` the Gateway does not know is dropped, never guessed.

#### Provider payload

The relay delivers to the platform provider the fields the provider needs, taken
unchanged from the redacted instruction:

- the display copy (`title`, `body`), the Android channel (`sanad_<kind>_high`),
  the iOS category (`SANAD_<KIND>`), the thread identity (the session), and the
  copy of `deep_link.session_id` at the top level, because a native foreground
  hook reads it before any client code runs;
- `sanad_envelope`, the canonical `device_event` for the notification as one JSON
  string, so a running Client parses the arrival with the same parser the socket
  path uses.

The envelope is not rewritten by the relay and carries no field the relay is
expected to interpret. It contains no transcript, command output, workspace path,
policy key, credential, or submitted secret value.

#### Mobile client obligations

- Dedupe against the socket copy on `payload.notification.event_id`; one ask
  produces one visible notification per device whatever route it took.
- Present nothing when the notification's session is the one on screen, and a
  heads-up notification otherwise.
- Render from the payload alone when the process was terminated, and route an
  action only after the replayed ask state has arrived; a payload alone never
  authorizes a decision.
- Resolve every action through `tool_permission_response`, exactly as an in-app
  answer does.
- Keep one entry per item per device: the relay's copy and the Client's local
  copy share the Android tag (`session_id:kind@request_id`) and, for asks and
  tagged results on iOS, the relay's `collapse_key` identifier. A result
  withdrawal removes the matching local and push copies on either phone;
  `background_task_done` stays untagged.

### 7.12 Web subscription registration (Client to relay)

A browser subscription is an account credential, so its registration is a
separate authenticated contract from the instruction above. The Client publishes
the endpoint it was given; the relay resolves targets to endpoints. See
[web_push_delivery.md](web_push_delivery.md) §6 for the lifecycle and failure
handling.

| Request | Body | Meaning |
|---|---|---|
| `POST {backend}/api/notifications/web-push/subscriptions` | `platform`, `client_instance_id`, `endpoint`, `keys{p256dh,auth}`, `created_at` | Register or refresh one browser endpoint for the signed-in account. |
| `DELETE {backend}/api/notifications/web-push/subscriptions` | `endpoint` | Remove an endpoint the account no longer owns. |

Both carry `Authorization: Bearer <access token>`. The endpoint is a capability
and is never logged. The relay must preserve the instruction envelope's
`event_id` when it delivers a push, because the Client deduplicates on it. This
contract is the public Client's half of Plan 174e; a deployment that does not
serve it answers `404`/`405`, which the Client reports as unavailable delivery
without discarding the browser permission.

### 7.13 Per-conversation notification switch

The switches in §7.10 belong to a device. This one belongs to a conversation,
so it follows the conversation to every device of the account.

**Storage.** One boolean in the conversation's session metadata under
`notifications_enabled`. Absent means on. There is no schema migration and no
new request or event: `update_session_preferences` writes it and
`session_updated` projects it, because the metadata map is part of that
projection.

```json
// update_session_preferences (Client -> Agent)
"notifications_enabled": false
```

- The field is optional; a request without it leaves the stored value alone.
  A value that is not a boolean is ignored as if absent.
- A request carrying only this field still answers with a normal
  `session_updated`; its `metadata.notifications_enabled` is the stored value.
- An update that also changes the provider or model answers
  `session_preferences_updated` instead, because the route transition is its
  own durable event. That event keeps the route's event id, carries the route
  fields, and when the same update changes anything else it also carries the
  same conversation projection `session_updated` uses (metadata, workspace,
  permission mode), so a switch sent with the model is projected too. A
  route-only update keeps its route payload unchanged.
- An Agent that predates the switch does not advertise
  `session_notifications_v1`, so the Client hides the switch instead of
  offering a control that cannot persist. A null reply to a preferences
  request remains an error the Client surfaces; it never assumes the value was
  stored.

**Effect.** The Agent reads the switch once, in `NotificationDispatcher`:

- off suppresses every notification instruction for that conversation on every
  route (local, cloud, push) and arms no escalation timer;
- off also withdraws every notification already shown for the conversation
  through the existing withdrawal instruction, with reason
  `notifications_disabled`; the Client withdraws by session and event id, so the
  reason is informational. Live result notifications are withdrawn from the
  Agent's own pending set. Ask withdrawals are derived from the ask's suspended
  checkpoint when this process no longer remembers it (after a restart), so a
  notification shown before the restart is still withdrawn on every device that
  got it, and an ordinary checkpoint stays awaiting an answer. An MCP elicitation's request
  lives only in memory, so it keeps just its withdrawal identity in a
  `notification_pending` checkpoint: recovery never lists that status, so the
  interrupted call is not answerable. The identity is stored before the
  notification is dispatched, so a failed store leaves the ask usable in the
  app without sending an untracked notification. It is deleted when the ask
  ends, and one bounded pass at Agent start deletes any leftover without
  sending a withdrawal (the owner decided the old notification is removed by
  hand). Deleting a conversation removes its session and its pending
  checkpoints in one transaction, so a failed delete leaves both;
- turning it back on never resends a withdrawn ask;
- the ask card, the attention mark, and in-app conversation state are not
  affected: the switch only silences notifications. Per-device preferences
  (§7.10) still apply above it.

**Seeding and inheritance.**

- A conversation created by `sanad run` starts off. A `sanad run --session`
  that continues an existing conversation never changes its stored value; a
  preallocated id that names no session yet counts as new.
- The interactive CLI/TUI starts on.
- A fork inherits the parent's value at fork time; later changes to either
  conversation do not propagate.

**Client surface.** The Agent advertises `session_notifications_v1` in its
capabilities, and the Client shows the switch in the Conversation details tab
only when the connected Agent advertises it. The row renders the stored value
(absent means on; only an explicit boolean `false` turns it off), moves at once
when toggled, sends only `notifications_enabled`, and restores the exact
previous value when the request is refused, surfacing the error. A
`session_updated` from another device moves the same switch because the key is
Agent-owned metadata. On the phone sheet the whole row is the touch target.

### 7.14 Client notification policy reports

These are the additive, capability-gated reports that implement
`docs/product/notification_policy.md` (§7.5 reads them). The Agent advertises
`notification_policy_v1` in its capabilities; a Client advertises the same token
in its authenticated registration (local `client.hello` and the hosted socket
registration only; never the portal `/auth/client/transactions` capability list,
which is closed). A Client sends no report unless the Agent advertised
the capability, and a Client never reports pointer, scroll, key, or other raw
activity — only item-level seen changes and which device was last used.

There is no response and no general retry queue: reports are fire-and-forget
routing facts on the authenticated transport. A disconnected transport sends
nothing, and a malformed or unknown-item report is ignored without an error.
The one exception is a `seen: true` report that could not be sent because the
socket or capability cache was not ready: the Client keeps it pending and
sends it once when the transport and capability are ready if the item is still
seen; a `seen: false` report cancels that pending send. The Client rechecks
that the item is still seen immediately before sending after every awaited
transport or capability check; a dropped stale report clears its local
reported mark so returning to the item reports again.

The Agent also publishes `notification.last_used` (canonical family event with
`client_instance_id`) when a Client reports device used, so other connected
Clients can reset their coarse last-used throttle for the next passive
interaction without sending raw activity.

| Command (Client → Agent) | Payload | Meaning |
|---|---|---|
| `notification.device_used` | `{}` or `{"announce_only":true}` | The authenticated Client instance is the device on which the user last used Sanad (sent a message, opened a conversation, or interacted again after being away). An explicit open or send reports it to the selected Agent that owns the action, not the previous viewport's Agent. A capable Client also sends `announce_only: true` once per connection when a transport becomes ready, so a restarted Agent learns a connected watcher without treating the connection as use. A real-use report records the first device for later steps, refreshes the policy capability profile, and publishes `notification.last_used`; an `announce_only` report marks the capability profile only, changing neither the last-used device nor publishing `notification.last_used`. |
| `notification.item_seen` | `{"session_id":"…","request_id":"…","kind":"completed","event_id":"…","seen":true}` | One notification item became seen (`true`) or is no longer seen (`false`) on the authenticated Client instance. `request_id` identifies the item; `kind` and `event_id` are the item's additive identity fields. |
| `notification.visibility_answer` | `{"query_id":"…","session_id":"…","request_id":"…","kind":"completed","event_id":"…","seen":true}` | The authenticated Client's silent answer to one `notification.visibility_check` (§7.5): whether this item is visible on screen right now. It changes no other state and displays nothing. |

- The reporting Client instance is taken from the authenticated transport, not
  trusted from the payload; an invalid or unknown instance is ignored.
- A visibility answer is valid only from an authenticated instance with a
  valid instance id still in the awaited set for that live item and `query_id`;
  invalid, duplicate, late, or unknown-query answers are ignored and do not
  refresh the policy profile.
- `notification.item_seen` reports only a change of state, never repeated raw
  presence. `seen: true` ends a finished-work result immediately and holds an
  ask until `seen: false`, answer, cancel, expiry, or the reporting device's
  disconnect (§7.5).
- Compatibility: an older Agent does not advertise `notification_policy_v1`, so
  the Client sends none of these reports and keeps displaying and opening with
  the earlier behavior; an older Agent that receives an unknown report command
  ignores it without an error. An older Client sends no reports, and a Client
  with a cold capability cache treats an unlearned Agent as modern and omits
  the legacy `conversation_opened` marker until it has learned the Agent is
  older; the Agent keeps origin-first delivery and legacy marker behavior only
  for a profile known to be older (§7.1, §7.5, policy §10).
