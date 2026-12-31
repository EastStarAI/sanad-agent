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

`resolveSerperSearchApiKey` is the one place the runtime reads the key:

- A Home with one or more Serper connections reads the stored credential of the
  first connection that has a nonempty key. A Home whose Serper connections are
  all keyless answers an empty key, so the Google option stays unavailable and
  the legacy `.env` value is not resurrected after a connection was deleted.
- A Home with no Serper connection keeps the legacy `.env` `SERPER_API_KEY`
  path (deprecated after carry), so a failed carry, a removed connection or a
  downgrade never breaks search.

### One-time key carry

On daemon start, after the workspace settings migration and after the secret
vault is ready (bounded 10 s wait), `SerperKeyCarryService` runs:

- A Home without `.env` `SERPER_API_KEY` carries nothing and stays on
  DuckDuckGo.
- A nonempty process environment override of `SERPER_API_KEY` is not copied.
- An existing Serper connection with a stored credential marks the carry
  complete; an existing keyless connection leaves the legacy path in use and
  is never duplicated or overwritten.
- Otherwise it creates one `serper` instance (search ability only), stores the
  key through the credential owner, reads it back from the secret owner and
  compares before writing the completion marker `serper_key_carry.json` in
  Sanad Home (no secret in the marker), and marks the instance `ready`.
- A failed carry removes the partial connection and leaves today's `.env`
  search path working; the next start retries. A completed carry never runs
  again, so a second start creates no duplicate connection.

The original `.env` value is left untouched for an older Agent and a
downgrade. Search-only connection verification (`provider.instance.test`)
sends no HTTP request: a stored key marks the connection `ready`, a missing key
reports `invalidCredential` / `needs_auth`.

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
