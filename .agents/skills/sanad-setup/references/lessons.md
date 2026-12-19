# Field lessons

Living list of operational lessons from real Sanad setups. Keep each entry
short, dated, and generalizable; add a new entry when a setup teaches
something the next setup needs. Never include secret values, account emails,
or private user data.

1. **Per-turn tool catalog (2026-12).** A server saved during a turn is not
   listed by `tool_search` in that same turn. Verify in the next turn, or
   schedule a one-shot task a few seconds ahead and end the turn. The
   scheduled run is a fresh turn in the same session.
2. **`sanad mcp list` parity (2026-12).** Older builds could print an empty
   configuration even after a successful daemon save. Trust the Client,
   `inspect_mcp_server`, or `list_mcp_servers`; the list fix is in #553.
3. **Daemon PATH is narrow (2026-12).** STDIO servers get the daemon's
   allowlisted environment, not the interactive shell's `PATH`. `npx` not
   found is an environment problem, not a server-config problem: make `npx`
   resolvable from the daemon's `PATH` before changing the configuration.
4. **First STDIO launch is slower (2026-12).** `npx -y` may download the
   package on first inspection. Allow a bounded timeout long enough for the
   download and keep the output summary small.
5. **Browser identity split (2026-12).** Give the agent its own browser
   profile and recommend its own Google account. It keeps the user's
   personal email and cookies out of services the agent signs up for, and
   matches how platforms expect a human account to sign in.
6. **Local command framing (2026-12).** The loopback socket authenticates
   with the owner-only `x-sanad-local-token` header only; do not add an
   `Origin` header. Match responses by the unique `request_id` inside
   `payload`, and keep all payload logging off while a secret is in flight.
7. **Connectors are reviewed data (2026-12).** Do not invent catalog entries
   or embed a static list. Read the live catalog for suggestions, and let
   the user choose between connecting in the Client or asking the agent to
   configure the service as an MCP server.
