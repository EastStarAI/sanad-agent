---
title: "Hooks"
description: "Run user-configured commands when a conversation starts, resumes, or compacts, before compaction, when context use reaches a chosen share, and around tool calls — and show their output in the conversation."
---

# Hooks

Hooks let you run a command automatically at several moments. Some events
add their output to the conversation as context for the Agent;
`PreCompact` instead feeds its output to the model that writes the compaction
summary; the three tool events run around individual tool calls; and
`PermissionRequest`, `Notification`, and `SessionEnd` only observe:

- **`SessionStart`** at three conditions:
  - **`startup`:** the first user turn of a new conversation.
  - **`resume`:** the first user turn of a conversation that already has earlier
    history.
  - **`compact`:** after any completed context compaction, whether automatic at
    the context threshold, overflow recovery, or a manual compact.
- **`PreCompact`:** before every compaction — automatic, overflow recovery, or
  manual. Its output becomes additional instructions for the model writing the
  summary. It never appears in the conversation, and it cannot block a
  compaction.
- **`ContextThreshold`:** when the measured context use of the conversation
  reaches a configured whole percentage of the model's context window, at the
  safe boundary before a model request that does not compact. Its output
  becomes one collapsed conversation entry, like `SessionStart`.
- **`PreToolUse`:** before a tool runs and before its permission question.
  It can only refuse the call, never grant it: exit code `2`, or a JSON
  `permissionDecision` of `deny`, blocks the tool with a normal failed tool
  result naming the hook and its reason, and no permission question is
  shown. Its `additionalContext` is added to the tool's own result.
- **`PostToolUse`:** after a tool succeeds. Its output is added to that
  tool's own result.
- **`PostToolUseFailure`:** after a tool fails on its own — not when you or
  a hook refused it, and not on Stop. Its output is added to that tool's
  own result.
- **`UserPromptSubmit`:** when your message starts a turn or joins one as a
  steer (app, phone, or CLI; never a machine entry or a sub-agent's task).
  Its output reaches the Agent with that message as one collapsed
  `hook_output` entry, like `SessionStart`. It cannot refuse the message:
  exit code `2` is one warning and no entry.
- **`Stop`:** when the Agent has finished its answer normally — not after
  your Stop, an error, a provider limit, or while it waits for you. Exit
  code `2` (stderr is the reason) or a JSON `decision` of `"block"` (with
  `reason`) keeps the Agent going in the same turn with the reason as a
  `hook_output` entry. At most 3 continuations per turn, then the turn ends
  with one warning. The "work finished" notification comes only at the
  real end.
- **`SubagentStop`:** the same for a sub-agent, which then goes on itself.
- **`PermissionRequest`:** when a tool permission question is about to be
  shown. It runs beside the conversation, never delays or answers the
  request, and its output is ignored.
- **`Notification`:** when the Agent waits for you — a permission,
  question, or secret request. It runs beside the conversation and its
  output is ignored; the message it receives carries no secret content.
- **`SessionEnd`:** when a conversation is deleted (archiving does not
  trigger it yet). It runs beside the ending, its output is ignored, and
  it never blocks the deletion. It does not run on an Agent restart or
  shutdown.

A hook is a command you configure yourself. Its output is not a user message.

## Where hooks live

Hooks are stored under the `hooks` key of two Agent Home settings files:

- **General:** `<Agent Home>/settings.json` applies to every conversation.
- **Workspace:** `<Agent Home>/workspaces/<workspace-id>/settings.json` applies
  to conversations in that workspace.

`<Agent Home>` is `${SANAD_HOME:-~/.sanad}`. The workspace id comes from the
registered workspace. Hooks in the general file run first, then hooks in the
workspace file, each in file order.

Hooks are never read from a project folder's `.sanad/settings.json`. A hook
found in a legacy project settings file during migration is discarded.

The `hooks.SessionStart`, `hooks.PreCompact`, `hooks.PreToolUse`,
`hooks.PostToolUse`, `hooks.PostToolUseFailure`, `hooks.UserPromptSubmit`,
`hooks.Stop`, `hooks.SubagentStop`, `hooks.PermissionRequest`,
`hooks.Notification`, and `hooks.SessionEnd` shapes are compatible
with Claude Code settings for the same command hooks. `ContextThreshold` is
Sanad's own event and uses the same group shape.

## Format

Add a `hooks` object with a `SessionStart` list of groups. Each group may have a
`matcher` and contains one or more command entries:

```json
{
  "hooks": {
    "SessionStart": [
      {
        "matcher": "compact",
        "hooks": [
          {
            "type": "command",
            "command": "git status --short && git log -1 --oneline",
            "timeout": 30
          }
        ]
      }
    ]
  }
}
```

- `matcher` for `SessionStart` selects the conditions: `startup`, `resume`,
  `compact`, or several joined with `|` (for example `startup|resume`).
  Omitting it, leaving it empty, or using `*` matches all three conditions.
- `matcher` for `PreCompact` selects the trigger: `manual` or `auto`, or both
  joined with `|` (for example `manual|auto`). Omitting it, leaving it empty,
  or using `*` matches both. An overflow-recovery compaction counts as `auto`.
- `matcher` for the tool events (`PreToolUse`, `PostToolUse`,
  `PostToolUseFailure`) names tools: Sanad's own tool names
  (`shell_execute`, `file_read`, …), several joined with `|`, or omitted /
  empty / `*` for every tool. The Claude Code names of the same tools
  (`Bash`, `Read`, `Write`, `Edit`, `Glob`, `Grep`, `WebFetch`, `WebSearch`,
  and `Task` for `delegate_task`) match too, so a copied Claude Code hook
  works. MCP tools match by their full name; a trailing `*` is a prefix
  (for example `mcp__server__*`).
- `matcher` for `PermissionRequest` names tools, exactly like the tool
  events above.
- `matcher` for `Notification` selects the wait: `permission`, `question`,
  or `secret`, several joined with `|`; omitted / empty / `*` matches every
  wait.
- `matcher` for `SessionEnd` selects the ending: `archive` or `delete`,
  joined with `|`; omitted / empty / `*` matches both.
- `matcher` is ignored for `UserPromptSubmit`, `Stop`, and `SubagentStop`:
  every group runs.
- `matcher` for `ContextThreshold` is one whole percentage from `1` to `99`,
  written as a plain string such as `"70"`. Anything else — an omitted
  matcher, `"*"`, `"70%"`, `"70.5"`, `"70|80"`, `0`, `100`, or a non-string —
  skips that group with one warning.
- `type` must be `command`.
- `command` is the shell command to run. It must be non-empty.
- `timeout` is optional and is a positive number of seconds. The default is
  `60`.

Only `SessionStart`, `PreCompact`, `ContextThreshold`, `PreToolUse`,
`PostToolUse`, `PostToolUseFailure`, `UserPromptSubmit`, `Stop`,
`SubagentStop`, `PermissionRequest`, `Notification`, `SessionEnd`, and
`command` entries are supported.
Unknown events, other hook types, unknown fields, and malformed entries are
skipped with a warning, while valid entries in the same file still run.

Example — refuse one tool before its permission question, and note every
successful file write in that tool's own result:

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "printf 'deploys are blocked here' >&2; exit 2",
            "timeout": 10
          }
        ]
      }
    ],
    "PostToolUse": [
      {
        "matcher": "file_write",
        "hooks": [
          { "type": "command", "command": "printf 'Written; run the formatter.'" }
        ]
      }
    ]
  }
}
```

Example — run guidance before every automatic compaction and whenever context
use reaches 70%:

```json
{
  "hooks": {
    "PreCompact": [
      {
        "matcher": "auto",
        "hooks": [
          { "type": "command", "command": "printf 'Keep every port number verbatim.'", "timeout": 30 }
        ]
      }
    ],
    "ContextThreshold": [
      {
        "matcher": "70",
        "hooks": [
          { "type": "command", "command": "printf 'Context is getting full; wrap up open threads.'", "timeout": 30 }
        ]
      }
    ]
  }
}
```

## What a hook receives and returns

The command runs in the conversation's workspace folder (or your user home
folder when the conversation has no workspace). Your shell environment is
available except Sanad's own provider credentials and secrets, which are
removed.

The command receives one JSON object on standard input:

`SessionStart`:

```json
{
  "session_id": "...",
  "cwd": "/path/to/workspace",
  "hook_event_name": "SessionStart",
  "source": "compact"
}
```

`PreCompact` carries `trigger` (`manual` or `auto`) instead of `source`:

```json
{
  "session_id": "...",
  "cwd": "/path/to/workspace",
  "hook_event_name": "PreCompact",
  "trigger": "auto"
}
```

The tool events carry `tool_name`, `tool_input` (the tool's arguments),
and — for `PostToolUse` and `PostToolUseFailure` — `tool_response` (the
tool's bounded result text):

```json
{
  "session_id": "...",
  "cwd": "/path/to/workspace",
  "hook_event_name": "PostToolUse",
  "tool_name": "shell_execute",
  "tool_input": { "command": "make test" },
  "tool_response": "..."
}
```

Values Sanad hides from the model or the log — secret-shaped strings, and
the local path behind `view_image` — are redacted before they reach the
command, and Sanad's own credentials stay out of its environment as with
every hook.

The turn-boundary events carry their own fields — `UserPromptSubmit`
carries `prompt` (your message text), and `Stop` / `SubagentStop` carry
`stop_hook_active` (true when this turn already continued because of a
hook):

```json
{
  "session_id": "...",
  "cwd": "/path/to/workspace",
  "hook_event_name": "UserPromptSubmit",
  "prompt": "..."
}
```

```json
{
  "session_id": "...",
  "cwd": "/path/to/workspace",
  "hook_event_name": "Stop",
  "stop_hook_active": false
}
```

`PermissionRequest` carries `tool_name` and sanitized `tool_input` like the
tool events. `Notification` carries `kind` (`permission`, `question`, or
`secret`) and a generic `message` with no secret content. `SessionEnd`
carries `reason` (`archive` or `delete`).

`ContextThreshold` carries the matched `threshold` and the measured
`used_percent` (both whole percentages):

```json
{
  "session_id": "...",
  "cwd": "/path/to/workspace",
  "hook_event_name": "ContextThreshold",
  "threshold": 70,
  "used_percent": 75
}
```

Output is read from standard output after trimming:

- Plain text is used as the hook output. For `PreCompact` it becomes
  additional instructions appended after the fixed summary rules; those rules
  stay in force, and the output is not a conversation entry.
- If standard output is a JSON object, only a string at
  `hookSpecificOutput.additionalContext` is used; other fields are ignored.
- Empty output adds nothing to the conversation.
- When several commands match, their outputs are joined in order as separate
  paragraphs.

`PreToolUse` output is read differently, because it can refuse a call:

- Exit code `2` refuses the tool. The model's failed tool result names the
  hook and carries the command's standard error as the reason.
- A JSON `hookSpecificOutput.permissionDecision` of `"deny"` refuses the
  tool with `permissionDecisionReason` as the reason.
- `"allow"` and `"ask"` are ignored with one warning: a hook never grants a
  permission, so the ordinary permission question still happens.
- Any other failure or a timeout does not block the tool.
- A JSON `hookSpecificOutput.additionalContext` is added to the tool's own
  result under the label `[PreToolUse hook output]`.

`Stop` and `SubagentStop` read their output differently, because they can
keep the Agent going: exit code `2` continues the turn with the command's
standard error as the reason, and a JSON `decision` of `"block"` continues
with its `reason`. Plain successful text does not continue the turn. At
most 3 continuations happen per turn; the next block ends the turn with one
warning. `UserPromptSubmit` reads output like `SessionStart` (plain text
or JSON `additionalContext` becomes the entry; exit code `2` is only a
warning). `PermissionRequest`, `Notification`, and `SessionEnd` ignore all
output.

Commands run one after another, with their own process tree. For the other
events, a command that exits nonzero, times out, is cancelled by Stop, or
fails to start adds nothing and contributes no output; the Agent logs one
warning that does not include the command's output. Standard error is
ignored, except as the `PreToolUse` and `Stop`/`SubagentStop` exit-`2`
reason above.

`PostToolUse` and `PostToolUseFailure` output is appended to that tool's own
result under `[PostToolUse hook output]` or `[PostToolUseFailure hook
output]`. It never becomes a conversation entry of its own, so parallel
tool calls stay parallel and each result carries only its own note. A tool
moved to the background runs its Post hooks when its real end is delivered
through the same execution path; an end delivered only as a background
result does not run them. Stop ends a running hook.

Hook output is bounded to 50,000 characters across the matching commands. Longer
output is cut with a visible truncation note stating how many characters were
omitted.

## Run a hook in one conversation only

Start a conversation from the command line with the hooks it should run
beside the general and workspace hooks:

```bash
sanad run --settings hooks.json \
  --execution-root "$PWD" "Summarize this repository"
```

`hooks.json` holds only a `hooks` object, in the same shape as the settings
files above:

```json
{
  "hooks": {
    "SessionStart": [
      {
        "matcher": "compact",
        "hooks": [
          {
            "type": "command",
            "command": "printf '%s\\n' 'Hook ran'",
            "timeout": 30
          }
        ]
      }
    ]
  }
}
```

The file is checked before the turn starts: malformed JSON, any top-level
key beside `hooks`, an unsupported event or entry, an empty `--settings`
value, or a file with no hook entries stops the command with an error
instead of running without the hook; a non-local gateway is likewise
refused before anything is sent. If that conversation is already busy
running a turn, the command stops with exit `2` and one plain sentence —
nothing is queued and no hooks are stored. On success the command prints
one line with the number of loaded
conversation hooks (suppressed by `--quiet`). The hooks are stored with
that conversation: continuing it later with `sanad run --session <id>`
runs them again, continuing with `--settings <other-file>` replaces them,
and `{"hooks": {}}` clears them. Deleting the conversation removes them,
and a forked conversation starts without them. They survive an Agent
restart, and the commands themselves are never shown to Clients.

This example is for macOS and Linux, where hooks run with `sh -c`. On Windows,
hooks run with `cmd.exe`, which does not accept this shell syntax.

## Viewing the result

When a `SessionStart`, `ContextThreshold`, `UserPromptSubmit`, `Stop`, or
`SubagentStop` hook produces output, the
conversation shows one collapsed row with the ordinary finished tool-row look:
the hook icon, the localized title `Hook: SessionStart` or
`Hook: ContextThreshold` (and likewise `Hook: UserPromptSubmit`,
`Hook: Stop`, `Hook: SubagentStop`), and its condition (`startup`, `resume`, or
`compact`) — or, for `ContextThreshold`, the threshold percentage — as muted
detail. `PreCompact` output never appears as a row. Expand the row to read the output as plain selectable
text in the shared tool expanded box. It is not a tool call, takes its own row
between tool groups, and does not replace or appear as a user message, does not
change the conversation title, unread state, notification state, or user-message
count, and remains readable in an older Client; a Client that does not know the
hook entry type safely shows nothing for it.

Startup and resume hooks run at most once per conversation for the lifetime of
the running Agent process. Compact hooks run after every completed compaction;
failed or cancelled compactions do not run them. `PreCompact` hooks run once
per compaction, before the summary is written; a retry of the same compaction
does not run them again, and a failed, timed-out, or stopped `PreCompact` hook
never blocks the compaction. `ContextThreshold` hooks run at most once per
threshold until the next completed compaction — including after an Agent
restart, which is derived from the stored conversation history. Tool hooks
run for sub-agent tools too; the other events do not run for sub-agent
tasks, except `SubagentStop`, which is the sub-agent's own end-of-answer
event. `Stop` continuations are capped at 3 per turn. With nothing
configured for an event, that event costs no settings read and starts no
process.

## Limits

- Only the `SessionStart`, `PreCompact`, `ContextThreshold`, `PreToolUse`,
  `PostToolUse`, `PostToolUseFailure`, `UserPromptSubmit`, `Stop`,
  `SubagentStop`, `PermissionRequest`, `Notification`, and `SessionEnd`
  events and command hooks are supported. A tool hook can refuse a call
  but never grant one. `PermissionRequest`, `Notification`, and
  `SessionEnd` hooks only observe: they cannot delay, answer, or block
  anything.
- `PreCompact` hooks cannot block or cancel a compaction in this phase; Stop
  during one cancels the compaction like any other Stop in that window.
- Project-folder settings are never a hook source.
- Hook commands cannot prompt you for approval: only write commands you trust
  into settings, because they run with your user account's permissions.
- A settings change takes effect the next time a matching condition runs; no
  Agent restart or Client setting is needed. There is no settings screen for
  hooks.

For the implementation ownership and wire contract, see
[Hooks Architecture](../technical/session_start_hooks.md).
