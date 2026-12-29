---
title: "SessionStart Hooks"
description: "Run user-configured commands when a conversation starts, resumes, or compacts, and show their output in the conversation."
---

# SessionStart Hooks

SessionStart hooks let you run a command automatically at three moments and add
its output to the conversation as context for the Agent:

- **`startup`:** the first user turn of a new conversation.
- **`resume`:** the first user turn of a conversation that already has earlier
  history.
- **`compact`:** after any completed context compaction, whether automatic at
  the context threshold, overflow recovery, or a manual compact.

A hook is a command you configure yourself. Its output is not a user message;
it appears in the conversation as one collapsed entry and is read by the Agent
as hook context.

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

The `hooks.SessionStart` shape is compatible with Claude Code settings for
`SessionStart` command hooks.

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

- `matcher` selects the conditions: `startup`, `resume`, `compact`, or several
  joined with `|` (for example `startup|resume`). Omitting it, leaving it empty,
  or using `*` matches all three conditions.
- `type` must be `command`.
- `command` is the shell command to run. It must be non-empty.
- `timeout` is optional and is a positive number of seconds. The default is
  `60`.

Only `SessionStart` and `command` entries are supported. Unknown events, other
hook types, unknown fields, and malformed entries are skipped with a warning,
while valid entries in the same file still run.

## What a hook receives and returns

The command runs in the conversation's workspace folder (or your user home
folder when the conversation has no workspace). Your shell environment is
available except Sanad's own provider credentials and secrets, which are
removed.

The command receives one JSON object on standard input:

```json
{
  "session_id": "...",
  "cwd": "/path/to/workspace",
  "hook_event_name": "SessionStart",
  "source": "compact"
}
```

Output is read from standard output after trimming:

- Plain text is used as the hook output.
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

When a hook produces output, the conversation shows one collapsed row with the
ordinary finished tool-row look: the hook icon, the localized title
`Hook: SessionStart`, and its condition (`startup`, `resume`, or `compact`) as
muted detail. Expand the row to read the output as plain selectable
text in the shared tool expanded box. It is not a tool call, takes its own row
between tool groups, and does not replace or appear as a user message, does not
change the conversation title, unread state, notification state, or user-message
count, and remains readable in an older Client; a Client that does not know the
hook entry type safely shows nothing for it.

Startup and resume hooks run at most once per conversation for the lifetime of
the running Agent process. Compact hooks run after every completed compaction;
failed or cancelled compactions do not run them. Hooks do not run for sub-agent
tasks.

## Limits

- Only the three `SessionStart` conditions and command hooks are supported.
- Project-folder settings are never a hook source.
- Hook commands cannot prompt you for approval: only write commands you trust
  into settings, because they run with your user account's permissions.
- A settings change takes effect the next time a matching condition runs; no
  Agent restart or Client setting is needed. There is no settings screen for
  hooks.

For the implementation ownership and wire contract, see
[SessionStart Hook Architecture](../technical/session_start_hooks.md).
