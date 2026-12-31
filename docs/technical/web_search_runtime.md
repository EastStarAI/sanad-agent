---
title: "Web Search Runtime"
description: "Daemon-owned web search providers, the Serper connection and its carried key, DuckDuckGo redirect normalization, fallback behavior, and SSRF filtering."
---

# Web Search Runtime

The `web_search` tool is assembled by the daemon's local runtime catalog. The
service resolves `WEB_SEARCH_PROVIDER` and the Serper key at execution time, so
settings changes apply without rebuilding the service.

## Providers

The default provider is the keyless DuckDuckGo HTML provider (`ddg`). Serper
(`serper`) is the paid option and runs only when `WEB_SEARCH_PROVIDER=serper`;
a free or unknown selection never falls through to Serper inside the service.
The chosen Serper is tried first and falls back to the free DuckDuckGo provider
when it is unavailable or returns no usable hits. A chosen Serper behaves as a
configured provider today: no permission ask exists on this base (part 2 owns
it).

## Serper connection and key resolution

Serper is a curated connection: the `serper` template (`place: cloud`,
`defaultBaseUrl: https://google.serper.dev`, declared ability `search`, wire
`serper_search`, `apiKeyRequirement: required`) is added and edited through the
existing provider paths (Add provider, credential edit, delete). Its credential
lives in the secret owner keyed by the instance id, is never written to logs,
snapshots, events or test names, and is never copied into `.env`.

`SerperCredentialOwner` is the single owner that answers which Serper key is in
use. Dispatch, the device settings snapshot, the provider page `has_key` and the
legacy `serper_api_key` settings call all ask it. Its resolution table, in order:

1. A nonempty process environment override `SERPER_API_KEY` is used and never
   copied anywhere; settings report it as managed outside.
2. The stored credential of the user's single Serper connection (a hidden
   pending carry connection is excluded). A keyless user connection is not a
   key and stops here; no `.env` value revives beneath it.
3. Only while the durable carry state is unfinished (`none` or `pending`): the
   legacy `.env` `SERPER_API_KEY` value, as before.
4. After a finished carry (`done`) or any removal by the user (`removed`): no
   key. The configured provider falls back to its keyless DuckDuckGo path.

A user connection with a stored key wins over a pending carry, and a user
credential edit or removal wins over an in-flight carry. Every Serper
credential and carry mutation (the startup carry, create, key set, key clear,
explicit delete and the legacy settings call) runs under one lock owned by
`SerperCredentialOwner`. Every explicit delete or key clear goes through that
owner and writes the durable `removed` state before the row or credential goes,
including before any carry ran. Dispatch ignores a stored entry left behind by
an interrupted removal as well as the legacy `.env` value; a successful explicit
replacement re-enables the connection. One Serper connection at
most is enforced when an instance is created: the Agent refuses a second
Serper instance, and the Client Add provider path surfaces the existing save
refusal without adding a second connection or a new screen.

### Durable key carry

On daemon start, after the workspace settings migration and after the secret
vault is ready (bounded 10 s wait), `SerperKeyCarryService` runs:

- Carry state lives in `serper_key_carry.json` in Sanad Home (owner-only, no
  secret): `none` when untouched, `pending` with the connection id and the
  credential revision baseline, `done`, or `removed`. A round-1 completion
  marker `{completed: true}` is read as `done`.
- A Home without `.env` `SERPER_API_KEY` stays `none` on DuckDuckGo. A nonempty
  process override is not copied. A user Serper connection with a stored key
  wins and the carry stops without writing anything; a keyless user connection
  also stops without writing and leaves the legacy `.env` path active.
- Otherwise the service records `pending` with a fresh connection id before
  writing, creates that one `serper` connection (search ability only) when the
  row is missing, stores the key through the credential owner, reads it back,
  and only then writes `done`. A restart at any boundary resumes the same id
  and never creates a second connection; a locked vault leaves `pending` and
  retries on a later start. If the user edits or removes the credential while
  pending, the user wins and the hidden draft is abandoned or adopted.
- A pending carry connection is hidden from `provider.instances.list`, the
  provider page and `provider_instances_changed`, and is not treated as the
  user's connection. Inside the owner lock the carry reads durable state again
  after every awaited step; if it finds a user edit, a user-made Serper
  connection or `removed`, it stops and writes nothing. Startup failures are
  logged with only the error type, never the error object's content or key.

The original `.env` value is left untouched for an older Agent and a
downgrade, and this Agent never reads it again after `done` or `removed`. The
old settings call that sets or clears `serper_api_key` acts on the single
connection (a fresh connection is reported configured) and never writes or
clears `.env`. The provider page's search projection carries `connection_id`
only when a connection actually supplies the effective key. The Search Change
sheet names a Serper connection as selectable only when that connection
supplies a usable key; a key from a process override or an unfinished `.env`
carry shows as unnamed Serper, still selectable, and a keyless connection's
Add key row opens its editor instead of claiming a saved key. The legacy
raw-key row appears only for a Home with no connection.

Search-only connection verification (`provider.instance.test`) sends no HTTP
request: a stored key marks the connection `ready`, a missing key reports
`invalidCredential` / `needs_auth`.

## DuckDuckGo redirects

DuckDuckGo result links may be either `/l/?...` paths or protocol-relative
`//duckduckgo.com/l/?...` URLs. The provider normalizes both forms before
extracting the `uddg` target. `Uri.queryParameters` performs the one required
percent-decoding pass; decoding the extracted target again can corrupt valid
percent-encoded path segments.

## Safety boundary

Search hits are passed through `UrlSafetyValidator` before they are returned.
Only HTTP(S) URLs resolving exclusively to public addresses are allowed. This
prevents search results from becoming an SSRF path to loopback, private,
link-local, or multicast hosts. Provider failures and safety-filtered results
are intentionally represented as an empty search result by the service.

The provider regression tests use a representative DuckDuckGo HTML response so
redirect-shape changes are detected without depending on a live search engine.
