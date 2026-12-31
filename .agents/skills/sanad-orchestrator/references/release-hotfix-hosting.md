# Release, hotfix, and hosting

Read on demand when coordinating a release card, a hotfix, CI/hosting load, or tracker attachment storage.

## Release card

A release card is only a pointer into the existing authorized release path and CI rules (D14/D17, `sanad-pull-request-lifecycle`); it creates no new trigger, tag, or hierarchy. A release build starts only after the owner's remarks are finished and the complete macOS suite is green on the final commit; after that only a repair that blocks publication enters.

## Hotfix path

A bug card uses the bug-card start condition (`../SKILL.md` §2) and the existing risk-based delegation and landing. A `main`-owned fix uses `base_branch: main`, `merge_into: main`, and `sync_to` only when a plan needs the landed fix.

## Hosting safety (D30)

Protect hosted accounts: no wasted runs or API calls locally or in the cloud. Safe public-repository envelope:

- light PR checks of about ten minutes;
- about 25 runs on a busy day;
- at most 8 concurrent jobs and 2 macOS jobs;
- macOS minutes kept to release work.

No polling loops against any hosting or tracker API; backups never refetch everything. CI implementation and the bounded watch tool belong to their own documents — this skill adds no new CI command and does not rewrite CI.

## Attachments (D32)

When tracker storage runs short, old attachments on closed cards are removed first; no other retention policy.
