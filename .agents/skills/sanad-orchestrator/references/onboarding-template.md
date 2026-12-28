# Machine-local onboarding document

The onboarding document is the one machine-local file that turns this skill's tracker intents into the concrete operations and fields of the tracker in use on this machine. It lives outside the repository, beside the coordinator's checklist, holds no secret value, and is created with the owner the first time a machine runs in `tracker` mode.

`sanad-orchestrator` (`references/setup-modes-machines.md`) says when to read it; this file says what it contains and who supplies each value.

## What it contains

Record one section per row. The right column names where the value comes from; never guess a value.

| Section | What it records | Where the value comes from |
|---|---|---|
| Tracker and board | The tracker in use and the board or project this coordinator works on. | The owner names them; the installed tracker CLI shows what exists. |
| Intent to command | For each intent this skill uses (read card, create card, set status, set rank, link, comment, attach, assign, update description, query by assignee with an optional tag filter): the concrete operation, its arguments, and the field names it reads or writes. | The tracker CLI's own help and README, with the owner confirming names and field types. |
| Account | The dedicated tracker account and local profile of this coordinator or planner, so the watcher recognises my own changes and the cards assigned to me; several agents can work on one machine. | The owner creates it; record only its name, never a credential. |
| Credential location | The file that holds the account's credential, its owner-only permissions, and how a prompt is answered. | The owner's installation; record the path, never the value. |
| Inbox | The reader name and the file holding the inbox read key. | The owner creates the key; record the path, never the value. |
| Tunnel | The SSH host alias that reaches the inbox through loopback. | The owner; the alias stays in the SSH configuration. |
| Watcher | The command that starts the watcher for this reader, and where its state and event files live. | The published onboarding document shipped with the watcher release. |
| Checklist | The checklist's path and its mode line. | Created with the owner from [checklist-template.md](checklist-template.md). |
| First board read | The one-command checklist read that returns the board state, and the date it first succeeded. | The tracker CLI, after the account, key, and tunnel work. |

[tracker-capabilities.md](tracker-capabilities.md) holds the generic capability list; record each answer beside its capability in this document.

## Who does what

The agent does itself:

- Copy this template with the owner to the document's machine-local path and keep it owner-only.
- Fill every row it can read from the tracker CLI and the watcher release, and mark a row it cannot resolve instead of guessing.
- Create the checklist from the template when none exists, and record its mode line.
- Run the first board read once everything else resolves, and record its result.

The agent asks the owner for:

- My tracker account and its credential; the owner creates accounts.
- The tag, naming the coordinator's local resources: the agent proposes one when none is registered, and the owner approves it or gives another value.
- The inbox read key and the tunnel host.
- Any value the CLI cannot show, and confirmation of every field name.

The agent never:

- Writes a credential, key, or token into this document, the repository, a report, or a chat.
- Creates a tracker account, key, or tag on its own, or adopts one the owner did not approve.
- Guesses a field name the CLI does not show.

## Skeleton

```text
# Onboarding - <machine>

- Tracker / board: <names>
- Account: <account name> (one per coordinator or planner)
- Credential file: <path>, owner-only
- Inbox reader: <reader>; key file <path>
- Tunnel host: <alias>
- Watcher: <start command>; state <path>; events <path>
- Checklist: <path>; mode <local|tracker>

## Intents

| Intent | Operation | Fields |
|---|---|---|
| read card | <operation> | <fields> |
| create card | <operation> | <fields> |
| set status | <operation> | <fields> |
| set rank | <operation> | <fields> |
| link | <operation> | <fields> |
| comment | <operation> | <fields> |
| attach | <operation> | <fields> |
| update description | <operation> | <fields> |
| assign | <operation> | <fields> |
| query by assignee (optional tag filter) | <operation> | <fields> |

## Capabilities

<one line per capability from tracker-capabilities.md: present, fallback, or missing>
```
