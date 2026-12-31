# Hooks

Use this reference when the user wants a command to run automatically when a
conversation starts, resumes, or compacts, before a compaction
(`PreCompact`), when context use reaches a chosen percentage
(`ContextThreshold`), around a tool call (`PreToolUse`, `PostToolUse`,
`PostToolUseFailure`), when a user message arrives (`UserPromptSubmit`),
when the Agent finishes (`Stop`/`SubagentStop`), when a permission,
question, or secret wait starts (`PermissionRequest`/`Notification`), or
when a conversation ends (`SessionEnd`), or when they ask to change, test,
or remove such a hook. Hooks are configured in JSON; there is no settings
screen for them.

## What the hook does

A `SessionStart` hook runs a shell command at one or more conditions:

- `startup` — first user turn of a new conversation.
- `resume` — first user turn of a conversation that already has earlier history.
- `compact` — after any completed compaction (automatic, overflow, or manual).

The command's stdout becomes one collapsed conversation entry labelled
`SessionStart hook output` with the condition beside it, and the Agent reads
that output as context. It is not a user message and does not change title,
unread state, notifications, or user-message count. Startup and resume run at
most once per conversation for the life of the Agent process; compact runs
after each completed compaction. Hooks do not run for sub-agent tasks.

Two more events use the same group shape:

- `PreCompact` runs before every compaction (automatic, overflow recovery, or
  manual). `matcher` is `manual`, `auto` (overflow counts as `auto`), both
  joined with `|`, or omitted/`""`/`"*"` for both. Its stdout becomes
  additional instructions for the model writing the summary, appended after
  the fixed summary rules. It never appears in the conversation and cannot
  block a compaction: failure, timeout, empty output, or Stop simply means
  no extra instructions (Stop still cancels the compaction like any Stop).
  It runs once per compaction, not again on a retry of the same one. Stdin
  carries `trigger` (`manual` or `auto`) instead of `source`.
- `ContextThreshold` runs when the measured context use reaches the matcher's
  whole percentage (1–99, written like `"70"`) of the model window, at the
  boundary before a model request that does not compact. Anything else as a
  matcher (`"70%"`, `"70.5"`, `"*"`, omitted, `0`, `100`) skips that group with
  a warning. Its stdout becomes one collapsed `ContextThreshold` hook entry
  for the next request, at most once per threshold until the next completed
  compaction (also after an Agent restart). Stdin carries `threshold` and
  rounded `used_percent`.
- `PreToolUse` runs before a tool and before its permission question. It can
  only refuse: exit code `2` (stderr is the reason) or a JSON
  `hookSpecificOutput.permissionDecision` of `"deny"` (with
  `permissionDecisionReason`) blocks the call with a normal failed tool
  result naming the hook and reason, and no permission question appears.
  `"allow"`/`"ask"` are ignored with a warning — a hook never grants a
  permission. Any other failure or timeout does not block. A JSON
  `additionalContext` is added to the tool's own result.
- `PostToolUse` runs after a tool succeeds; `PostToolUseFailure` after it
  fails on its own (never for a user/hook refusal or on Stop). Their stdout
  is added to that tool's own result under a neutral label, never as its
  own conversation entry; parallel calls each carry only their own note.
  Tool hooks also run for sub-agent tools. A background tool's Post hooks
  run at its real end only when that end is delivered through the same
  execution path; an end delivered only as a background result does not
  run them. Stdin for the tool events carries `tool_name` and `tool_input`,
  plus bounded `tool_response` for the Post events; secret-shaped values
  and the log-hidden `view_image` path are redacted before the command
  sees them. With no tool hook configured, a tool call reads no settings
  file and starts no process.

- `UserPromptSubmit` runs when a user message starts a turn or joins one
  as a steer (never a machine entry or a sub-agent's task). Its stdout
  becomes one collapsed `hook_output` entry read with that message, like
  `SessionStart`. It cannot refuse the message: exit `2` is one warning.
  Stdin carries `prompt`.
- `Stop` runs when the Agent finishes its answer normally (not after the
  user's Stop, an error, a provider limit, or while waiting for the user).
  Exit `2` (stderr is the reason) or JSON `{"decision":"block","reason":...}`
  keeps the Agent going in the same turn with the reason as a `hook_output`
  entry; plain successful text does nothing. At most 3 continuations per
  turn, then it ends with one warning, and the work-finished notification
  comes only at the real end. Stdin carries `stop_hook_active`.
  `SubagentStop` is the same event for a sub-agent, which goes on itself.
- `PermissionRequest` runs beside a tool permission question (matcher
  names tools like the tool events; stdin `tool_name`/`tool_input`).
  `Notification` runs beside any wait for the user (matcher `permission`,
  `question`, or `secret`; stdin `kind` and a generic `message` with no
  secret content). `SessionEnd` runs beside an archive or deletion
  (matcher `archive|delete`; stdin `reason`), never blocks the ending, and
  never runs on an Agent restart or shutdown. All three ignore output and
  never delay or answer anything.

## Find the settings file

Hooks live in Agent Home, not in the project folder:

- **General (all conversations):**
  `<Agent Home>/settings.json`
- **Workspace:**
  `<Agent Home>/workspaces/<workspace-id>/settings.json`

`<Agent Home>` is `${SANAD_HOME:-$HOME/.sanad}` for a local user install. For a
system-wide service or a custom Home, use the Home the running Agent actually
uses; ask the user when it is not clear.

Find a workspace id with the resolved `sanad` executable:

1. Get the current workspace root (`pwd` / the workspace path the user chose).
2. Run `sanad ws list --json` and match the entry whose `path` is the current
   workspace root.
3. Use that entry's `id` in `<Agent Home>/workspaces/<id>/settings.json`.

If the current folder is not registered, do not register it silently. Offer
either the general file or, with the user's consent, `sanad ws add .` followed
by the workspace file. Never use `<workspace>/.sanad/settings.json`: project
settings are never read for hooks, and migration drops any `hooks` found there.

## Format

Merge into the existing JSON; never replace the whole document with only a
hooks object. Keep every other top-level key and every existing hook you were
not asked to change.

```json
{
  "hooks": {
    "SessionStart": [
      {
        "matcher": "compact",
        "hooks": [
          {
            "type": "command",
            "command": "git status --short",
            "timeout": 30
          }
        ]
      }
    ]
  }
}
```

- For `SessionStart`, `matcher` is optional. Omit it, use `""`, or use `"*"`
  for all conditions. Otherwise use `startup`, `resume`, `compact`, or
  pipe-separated combinations such as `"startup|resume"`. Only known
  condition names match; an unknown token matches nothing. For `PreCompact`
  use `manual`/`auto` the same way; for `ContextThreshold` use one whole
  percentage string as described above. For the tool events and
  `PermissionRequest`, `matcher`
  names tools: Sanad names (`shell_execute`, `file_read`, …), Claude Code
  aliases of the same tools (`Bash`, `Read`, `Write`, `Edit`, `Glob`,
  `Grep`, `WebFetch`, `WebSearch`, `Task`), MCP full names, a trailing `*`
  prefix, or pipe-separated combinations; omitted/`""`/`"*"` matches every
  tool. For `Notification` the matcher is a kind (`permission`, `question`,
  `secret`) and for `SessionEnd` a reason (`archive`, `delete`), joined
  with `|` the same way. For `UserPromptSubmit`, `Stop`, and
  `SubagentStop` the matcher is ignored: every group runs.
- Each group needs `hooks`: a non-empty list of entries.
- Each entry accepts only `type` (`"command"`), `command` (non-empty string),
  and optional `timeout` (positive number of seconds, default `60`).
- General-file groups run first, then workspace-file groups, in file order.
  Commands run sequentially.
- Unknown events, unknown fields, non-command types, and malformed groups are
  skipped with a warning while other valid entries still run.

## Write the file with ordinary approval

The file tools have no separate Sanad Home deny, but the settings file is
usually outside the selected workspace, so `file_read`, `file_write`, and
`file_edit` pass through the ordinary `external_workspace_path` approval card:

1. Read the existing file with `file_read`; if it is missing, treat it as `{}`.
   Keep the original text so you can restore it if validation fails.
2. Parse the existing JSON carefully and merge only the needed
   `hooks.<Event>` addition. Preserve unrelated keys, other events, and
   existing hooks.
3. Write the merged JSON with `file_edit` when an exact insertion is safe, or
   `file_write` with the complete merged document.
4. Let the user approve the ordinary external-path card. Never bypass approval
   with a shell redirection, never lower permissions, and never copy a file to
   avoid the gate.
5. Validate the saved file with the platform's JSON parser (for example
   `python3 -m json.tool <path>` or `node -e "JSON.parse(require('fs').readFileSync(process.argv[1],'utf8'))" <path>`),
   using ordinary shell approval if prompted. If parsing fails, restore the
   original content and fix the JSON before reporting success.
6. Read the file back with `file_read` and confirm the new group and the
   preserved keys are present.

Do not put passwords, tokens, API keys, or other secrets in `settings.json` or
in the hook command; settings are plaintext. A hook can read the user's existing
environment, but Sanad's own provider credentials and user secrets are removed
from its environment.

## What the command can rely on

- Working directory: the workspace root, or the user's home folder when the
  conversation has no workspace.
- Standard input: one JSON object with `session_id`, `cwd`, and
  `hook_event_name`, plus `source` for `SessionStart`, `trigger` for
  `PreCompact`, `threshold`/`used_percent` for `ContextThreshold`,
  `tool_name`/`tool_input` (plus bounded `tool_response` after the tool)
  for the tool events and `PermissionRequest`, `prompt` for
  `UserPromptSubmit`, `stop_hook_active` for `Stop`/`SubagentStop`,
  `kind`/`message` for `Notification`, or `reason` for `SessionEnd`.
- Environment: the user's shell environment minus Sanad's own credentials; no
  Sanad user secrets. Stdin is closed after the JSON.
- Output: stdout after trimming. If it is a JSON object, only
  `hookSpecificOutput.additionalContext` (a string) is used; other fields are
  ignored (except `permissionDecision`/`permissionDecisionReason` for
  `PreToolUse`, and top-level `decision`/`reason` for `Stop`/`SubagentStop`).
  Otherwise stdout is plain text. Stderr is ignored, except as the
  `PreToolUse` and `Stop`/`SubagentStop` exit-`2` reason. Output of
  `PermissionRequest`, `Notification`, and `SessionEnd` is always ignored.
- Failures: a nonzero exit, timeout, cancellation, or start failure adds no
  output and logs one warning without the command's output. Exit `0` with empty
  stdout adds nothing.
- Limits: default timeout `60` seconds per command; combined output is capped at
  50,000 characters with a visible truncation note.
- No interactive prompts: commands cannot ask for approval and do not have a
  terminal. They run with the user's permissions, so inspect the command and
  confirm the user wants those side effects before saving it.

## One conversation only

When the user asks for a hook "in this conversation", use this recipe and never
a workspace file. There is no separate conversation level yet: hooks live only
in the general and workspace files.

1. Tell the user there is no conversation level and explain this check. Keep
   the hook in the general `<Agent Home>/settings.json`.
2. Find the conversation's session id with the resolved `sanad session list`,
   confirming the id with the user when it is not clear.
3. Merge into the general settings file, as described above, a SessionStart
   group whose matcher covers the requested condition (for example `compact`)
   and whose command wraps the real command with an id check on standard input:

   ```sh
   I=$(cat); case "$I" in *'"session_id":"<SESSION_ID>"'*) <command> ;; esac
   ```

   The wrapper receives compact JSON on standard input and checks the exact
   `session_id` field. For other conversations it prints nothing, so nothing is
   added.
4. Validate the JSON, read it back, and use the ordinary approval path.
5. Check the command before reporting success: run it once with this id on
   standard input (`{"session_id":"<id>"}`, no spaces around `:`) and once with
   another id. Check for the intended output on a match and none on a mismatch.
6. This recipe is for macOS and Linux, where hooks run with `sh -c`. On
   Windows, hooks run with `cmd.exe`, which does not accept this shell syntax;
   tell the user no Windows form is provided.
7. When the conversation is finished, remove the entry from the general
   settings file and keep every unrelated key and hook.

## Test and verify

1. Before saving, show the exact command, condition, timeout, and settings file
   to the user and get their agreement. If the command is safe and the user
   agrees, run it once in the workspace with `shell_execute` to check its exit
   code and stdout.
2. Save the settings, validate the JSON, and read it back.
3. Tell the user a settings change applies on the next matching condition with
   no Agent restart. To see it:
   - `startup`: start a new conversation.
   - `resume`: first user turn of a conversation with existing history on a
     fresh Agent process (reopening one after restart).
   - `compact`: a completed manual compact or automatic compaction in that
     conversation.
   - `PreCompact`: the next compaction's summary follows the guidance; there
     is no conversation row to look for. Never force a compaction just to
     test. Verify the command and matcher by hand instead, and say plainly
     that the summary effect needs a real compaction.
   - `ContextThreshold`: a real request whose measured context use reaches
     the percentage shows one `ContextThreshold` row; it does not fire again
     until after a completed compaction. Never force context growth just to
     test.
   - Tool events: there is no row to look for. A `PreToolUse` refusal shows
     as that tool's failed result naming the hook; `PostToolUse` /
     `PostToolUseFailure` text appears under its label inside that tool's
     own result. Check the built-in tests
     (`test/capabilities/hooks/tool_hooks_test.dart`) rather than forcing
     refusals in a live conversation.
4. If a row labelled `SessionStart hook output` with the expected condition
   appears in the conversation, expand it to confirm the text. If no row
   appears, check that the JSON parses, the matcher covers the condition, the
   command exits `0`, and it prints non-empty stdout within the timeout; a
   failed command intentionally shows nothing in the conversation and logs one
   warning.

Do not force compaction or restart the Agent just to test without asking first,
and do not trigger an automatic compaction on a live conversation.

## Remove or disable

Read the file, remove only the requested entry or group from its
`hooks.<Event>` list, keep every unrelated key, event, and hook untouched,
write it with the same approval path, validate JSON, and read it back. Remove
the event key only when you removed its last group; leave unrelated event keys
alone. The change takes effect on the next matching condition without restart.
