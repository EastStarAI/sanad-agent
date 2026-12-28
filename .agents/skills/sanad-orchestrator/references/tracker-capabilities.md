# Tracker capabilities

What a tracker must or should offer before this workflow runs on it. Read this file on demand when a tracker is chosen or onboarded; it names no product, endpoint, command, or private value, and the mapping of each capability to the tracker in use stays in the machine-local onboarding document.

Each row cites the decision it serves instead of restating it: the owning skill keeps the full rule, and the `D` numbers are this project's workflow decisions. The fallback column says what the coordinator does when the capability is missing.

## Required

A missing Required row stops `tracker` mode: use its fallback, or stay in `local` mode.

| Capability | Decision served | Fallback when missing |
|---|---|---|
| An API with per-user keys of limited scope | D36 (the tracker CLI is built on it) | `tracker` mode cannot start; run `local` mode. |
| Signed outgoing webhooks for card created or updated, comment, and attachment | D7, D38 | An unsigned webhook counts as missing: `local` mode, or one catch-up read on wake (D7, D42). |
| Custom statuses with free transitions | D2 | Keep the status in one single-list field with the same values and free movement. |
| A Decision card type and a Discussion card type | D9 | Tag a normal card as a decision or discussion and link it as the blocker. |
| Custom fields of type number, single list, multi list, and boolean | D4, D8, D44, D47 | Record the value in a tag or in the card description and read it from there. |
| Tags compared case-insensitively | D5 | Normalize case in the CLI before every compare and write. |
| Subtasks and a blocking relation | D10 | Link parent and children in the description and record the blocker as a tag or link. |
| Comments carrying their author | — | Take the key's user as author when known. If the watcher cannot identify the author, use `local` mode unless the account contract's fallback applies. |
| An assignee per card, and a separate account per coordinator or planner | — | Use the tag and signature fallback in the [account contract](../SKILL.md#3-communication). |
| Attachments | D8, D32 | Keep the file beside the task and link it in a comment. |
| Saved filtered queries | D9, D40 | Run the same filter as an ad-hoc query; the view stays transient and capped. |
| Import, export, and backup | D28, T6, D30 | Missing import: an owner-approved manual import path, or `local` mode. Missing native backup: the inbox event log plus a one-time export when export exists; with no usable baseline export, `local` mode. |

## Preferred

A missing Preferred row is acceptable: use its fallback.

| Capability | Decision served | Fallback when missing |
|---|---|---|
| A readable and writable manual order | D4 | The `Rank` field carries the order. |
| A board view | D2, D4 | A saved query grouped by status. |
| Phone notifications | D37 | The watcher inbox on the machine, read on the next wake. |
| Right-to-left display in the owner's language | D33 | Card text stays in the owner's language; only the display direction is lost. |
| Custom task numbers | D11 | The tracker's native id, or the issue number where an issue exists. |
| Event aggregation in a time window | D38 | The tracker CLI aggregates the inbox events itself. |
| Self-hosting or data ownership | D30, D32 | Use the hosted tracker and keep the backup. |

## Choosing a tracker with the user

Walk these yes/no questions with the user in order. A `no` on a Required question means its row's fallback or `local` mode; a `no` on a Preferred question means its fallback, never a stop.

Required:

- [ ] Can agents reach it through an API with per-user keys of limited scope?
- [ ] Does it send signed webhooks for card created or updated, comment, and attachment?
- [ ] Can statuses be defined freely and changed in any order?
- [ ] Is there a dedicated card type for a decision and a discussion?
- [ ] Does it have number, single-list, multi-list, and boolean fields?
- [ ] Are tags compared case-insensitively?
- [ ] Does it have subtasks and a blocking relation?
- [ ] Do comments carry their author?
- [ ] Does a card carry an assignee, with a separate account for each agent?
- [ ] Does it accept attachments?
- [ ] Can it save filtered queries?
- [ ] Can its data be imported, exported, and backed up?

Preferred:

- [ ] Is there a readable and writable manual order?
- [ ] Is there a board view?
- [ ] Can the owner's phone show its events?
- [ ] Does it display right to left in the owner's language?
- [ ] Does it support custom task numbers?
- [ ] Does it aggregate events in a time window?
- [ ] Can it be self-hosted or keep the data in the owner's hands?

Record each answer beside its capability in the machine-local onboarding document, which maps this list to the tracker in use.
