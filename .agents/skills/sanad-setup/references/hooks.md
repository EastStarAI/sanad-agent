# SessionStart hooks

Use this reference when the user wants a command to run automatically when a
conversation starts, resumes, or compacts, or when they ask to change, test, or
remove such a hook. Hooks are configured in JSON; there is no settings screen
for them.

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

- `matcher` is optional. Omit it, use `""`, or use `"*"` for all conditions.
  Otherwise use `startup`, `resume`, `compact`, or pipe-separated combinations
  such as `"startup|resume"`. Only known condition names match; an unknown
  token matches nothing.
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
   `hooks.SessionStart` addition. Preserve unrelated keys, other events, and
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
- Standard input: one JSON object with `session_id`, `cwd`, `hook_event_name`
  (`"SessionStart"`), and `source` (`"startup"`, `"resume"`, or `"compact"`).
- Environment: the user's shell environment minus Sanad's own credentials; no
  Sanad user secrets. Stdin is closed after the JSON.
- Output: stdout after trimming. If it is a JSON object, only
  `hookSpecificOutput.additionalContext` (a string) is used; other fields are
  ignored. Otherwise stdout is plain text. Stderr is ignored.
- Failures: a nonzero exit, timeout, cancellation, or start failure adds no
  output and logs one warning without the command's output. Exit `0` with empty
  stdout adds nothing.
- Limits: default timeout `60` seconds per command; combined output is capped at
  50,000 characters with a visible truncation note.
- No interactive prompts: commands cannot ask for approval and do not have a
  terminal. They run with the user's permissions, so inspect the command and
  confirm the user wants those side effects before saving it.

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
4. If a row labelled `SessionStart hook output` with the expected condition
   appears in the conversation, expand it to confirm the text. If no row
   appears, check that the JSON parses, the matcher covers the condition, the
   command exits `0`, and it prints non-empty stdout within the timeout; a
   failed command intentionally shows nothing in the conversation and logs one
   warning.

Do not force compaction or restart the Agent just to test without asking first,
and do not trigger an automatic compaction on a live conversation.

## Remove or disable

Read the file, remove only the requested entry or group from
`hooks.SessionStart`, keep every unrelated key, event, and hook untouched, write
it with the same approval path, validate JSON, and read it back. Remove
`SessionStart` only when you removed its last group; leave unrelated event keys
alone. The change takes effect on the next matching condition without restart.
