---
title: "Hooks"
description: "Run user-configured commands when a conversation starts, resumes, or compacts, before compaction, and when context use reaches a chosen share — and show their output in the conversation."
---

# Hooks

Hooks let you run a command automatically at several moments. Two of the
events add their output to the conversation as context for the Agent;
`PreCompact` instead feeds its output to the model that writes the compaction
summary:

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

The `hooks.SessionStart` and `hooks.PreCompact` shapes are compatible with
Claude Code settings for `SessionStart` and `PreCompact` command hooks.
`ContextThreshold` is Sanad's own event and uses the same group shape.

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
- `matcher` for `ContextThreshold` is one whole percentage from `1` to `99`,
  written as a plain string such as `"70"`. Anything else — an omitted
  matcher, `"*"`, `"70%"`, `"70.5"`, `"70|80"`, `0`, `100`, or a non-string —
  skips that group with one warning.
- `type` must be `command`.
- `command` is the shell command to run. It must be non-empty.
- `timeout` is optional and is a positive number of seconds. The default is
  `60`.

Only `SessionStart`, `PreCompact`, `ContextThreshold`, and `command` entries
are supported. Unknown events, other hook types, unknown fields, and malformed
entries are skipped with a warning, while valid entries in the same file still
run.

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

Commands run one after another, with their own process tree. A command that
exits nonzero, times out, is cancelled by Stop, or fails to start adds nothing
and contributes no output; the Agent logs one warning that does not include the
command's output. Standard error is ignored.

Hook output is bounded to 50,000 characters across the matching commands. Longer
output is cut with a visible truncation note stating how many characters were
omitted.

## Run a hook in one conversation only

There is no separate conversation level yet: hooks live only in the general and
workspace files. To serve one conversation, put the hook in the general
`<Agent Home>/settings.json` and make its command check the `session_id` in the
JSON it receives on standard input. The configured hook is invoked in every
conversation that matches `compact`, but the command inside the check runs only
for the chosen id.

Find the full conversation id with `sanad session list`. Merge the hook group
below into `hooks.SessionStart` without replacing existing settings or hooks:

```json
{
  "hooks": {
    "SessionStart": [
      {
        "matcher": "compact",
        "hooks": [
          {
            "type": "command",
            "command": "I=$(cat); case \"$I\" in *'\"session_id\":\"11111111-1111-1111-1111-111111111111\"'*) printf '%s\\n' 'Hook ran' ;; esac",
            "timeout": 30
          }
        ]
      }
    ]
  }
}
```

To check the example, pipe `{"session_id":"11111111-1111-1111-1111-111111111111"}`
into the shell command (use the decoded `command` value, not the JSON escapes).
It prints `Hook ran`. Change the id in the input and run it again; it prints
nothing. Use compact JSON (no spaces around `:`), as Sanad does. Once verified,
replace the example id and `printf` with your id and command.

When the conversation is finished, remove the entry from
`<Agent Home>/settings.json` and keep the rest of the file.

This example is for macOS and Linux, where hooks run with `sh -c`. On Windows,
hooks run with `cmd.exe`, which does not accept this shell syntax.

## Viewing the result

When a `SessionStart` or `ContextThreshold` hook produces output, the
conversation shows one collapsed row with the ordinary finished tool-row look:
the hook icon, the localized title `Hook: SessionStart` or
`Hook: ContextThreshold`, and its condition (`startup`, `resume`, or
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
restart, which is derived from the stored conversation history. Hooks do not
run for sub-agent tasks.

## Limits

- Only the `SessionStart`, `PreCompact`, and `ContextThreshold` events and
  command hooks are supported.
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
