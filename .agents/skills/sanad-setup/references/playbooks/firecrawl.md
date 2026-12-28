# Firecrawl playbook

Complete worked example of connecting a service that has no native Sanad
connector: create the account, get an API key without exposing it, add the
vendor's MCP server to Sanad through the daemon, verify a real tool call, and
clean up. Use it as the pattern for any similar platform or new MCP server.

Context: tested December 2026 against a source-run Sanad Agent 1.0.29 on
macOS, with a visible dedicated browser profile. Provider plans and pricing
change; re-verify on the pricing page.

## 1. Plan suitability

- Free plan: 1,000 credits per month, no card required, 2 concurrent
  requests, low rate limits. Roughly 500 searches or 1,000 scraped pages.
  Credits reset each billing period (the account page shows dates).
- Onboarding may offer optional bonus credits (for example for starring the
  GitHub repo or joining community channels); they are optional.
- Check `https://www.firecrawl.dev/pricing` before promising any quota.

## 2. Account

1. In the dedicated agent browser profile, open `https://www.firecrawl.dev`.
2. Choose **Sign up** → **Continue with Google**, and pick the dedicated
   Google account reserved for the agent (not the user's personal account).
3. If the browser shows an account chooser, a sign-in form, or an unexpected
   identity, stop and ask the user to complete it. Never assume an email
   address or ask for a password in chat.
4. Accept the consent screen, then skip optional onboarding steps when they
   block the dashboard.
5. The account lands on the Personal team dashboard. The pricing free tier
   is confirmed there by the credit balance shown.

## 3. API key

1. Open `https://www.firecrawl.dev/app/api-keys`.
2. Create a key with a descriptive name (for example `sanad-firecrawl`) and
   **Create**.
3. Reveal or copy the key. It matches `^fc-[A-Za-z0-9_-]{30,}$`.
4. From this moment it is a live secret: no console printing, no argv, no
   shell history, no log line, no config file.

## 4. Move the key without exposure

- Preferred: store it directly as a user secret named `FIRECRAWL_API_KEY`
  through the Agent's secret form, or keep it only in the automation process
  and write it to a private file (Unix mode `0600`, owner-only ACL on
  Windows) while stdout is muted.
- Extract from the page DOM into that file or into the secret form. Do not
  echo the file, and do not embed it in a command line.
- Keep a boolean check only: report "key captured" or a match on the prefix
  regex, never the value.

## 5. Add the MCP server

Use the daemon local command route from
[../mcp-setup.md](../mcp-setup.md). Server configuration:

- `name`: `firecrawl`
- `transport`: `stdio`
- `authType`: `none`
- `command`: `npx`
- `args`: `["-y", "firecrawl-mcp"]`
- `secrets.secret_env`: `{"FIRECRAWL_API_KEY": "<the key>"}`

Keep the key in the secret mutation only. Do not place it in `env`, `args`,
arguments, or a file under the workspace.

If the daemon reports `npx` not found, fix `PATH` reachability first (see the
pitfalls in `../mcp-setup.md`), then preflight once:
`npm exec --yes --package=firecrawl-mcp -- node -e "console.log('ok')"`.

On success, check `$SANAD_HOME/mcp_config.json`: the `firecrawl` entry must
carry `secretEnv.FIRECRAWL_API_KEY` as a reference only, and a prefix scan
for `fc-` must find nothing. Delete the temporary file unless `system_secrets`
save already removed it.

## 6. Verify inside Sanad

1. `inspect_mcp_server` for `firecrawl`, scope `global` → `success: true`,
   `transport: stdio`, and a non-empty tool list. At the time of testing it
   was 39 tools, including `firecrawl_search`, `firecrawl_scrape`,
   `firecrawl_crawl`, `firecrawl_map`, `firecrawl_parse`,
   `firecrawl_interact`, `firecrawl_agent`, `firecrawl_credit_usage`, and
   monitoring/research tools. Tool counts change with the server version;
   assert only that it is non-empty and includes the tools the task needs.
2. In a fresh turn, `tool_search` for `firecrawl credit usage`, then
   `tool_describe` for the schema, then `tool_call` on
   `mcp__firecrawl__firecrawl_credit_usage` with `{"view": "current"}`.
   A typed result with `remainingCredits` and `planCredits` is end-to-end
   proof. Use the scheduled one-shot turn when you must verify within the
   same conversation immediately after saving.

## 7. Cleanup

- Close the automation browser cleanly and delete temporary scripts/files.
- If the key value appeared in any output, log, or tracked artifact, have
  the user create a new key and delete the exposed one in the dashboard.

## 8. Transferable rules

- Treat account creation as an identity step: use the dedicated agent
  identity, let the user handle any sign-in or consent challenge.
- Every platform playbook has the same spine: account → secret → vault →
  daemon save → inspect → one real call in a fresh turn → cleanup.
- Confirm quotas and field names from the provider's current documentation;
  record only safe evidence (success flags, counts, typed results).
