# Platform playbooks

A playbook is a complete, tested walkthrough of connecting one external
service to Sanad. It records what worked, how it was verified, and which
pitfalls cost time, so a later setup on the same or a different service
starts from evidence instead of guesses.

Add a new file here when a real setup succeeds; do not rewrite old playbooks
with untested guesses. Use placeholders and never record a real secret,
account email, or private user data.

## Template

1. **Context** — service, goal, install date, Sanad version, OS class.
2. **Plan suitability** — free tier or trial facts, verified on the pricing
   page that day, with the date.
3. **Account** — sign-up path, identity used (describe the kind of account,
   never the address), consent steps.
4. **Secret** — where the key is created, its documented shape/prefix, how it
   is moved without exposure.
5. **Sanad setup** — the exact daemon command or Client path used, and the
   server configuration fields.
6. **Verification** — inspection result, tool count, and one real tool call
   with its safe typed result.
7. **Cleanup** — what temporary artifacts were removed and what to rotate if
   anything leaked.
8. **Transferable rules** — what applies to any platform vs. what is specific
   to this one.

## Index

- [Firecrawl](firecrawl.md) — Google sign-up, API key, local Firecrawl MCP
  server, 39 tools, credit check via a deferred tool call.
