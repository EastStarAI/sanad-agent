---
title: "Web Search Runtime"
description: "Daemon-owned web search providers, the Serper connection and its key order, DuckDuckGo redirect normalization, fallback behavior, and SSRF filtering."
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

## Serper connection and key order

Serper is a curated `cloud` template with the single ability `search` (wire
`serper_search`, API key required). Its connection is added, edited, rolled back
and deleted by the same code as every other provider connection, and its key
lives in the secret store under the connection id. Search has one Serper choice,
so the Agent refuses a second Serper connection and the template declares
`supports_multiple_instances: false`.

The connection's address is fixed at `https://google.serper.dev`. A blank
address uses the default on create and leaves the address unchanged on edit;
a trailing slash is normalized away. An edit to a different origin is refused
before a key is written. An Agent older than this template treats the stored row
as a chat connection, so on downgrade the address saved by this build still
points to Serper. The older Agent does not enforce the fixed-address rule on
subsequent edits.

`SerperSearchKey` (`agent/lib/core/provider_runtime/serper_search_key.dart`)
decides the key on every search:

1. a nonempty process environment override `SERPER_API_KEY`;
2. the key of a stored Serper connection whose search ability is on;
3. the `.env` `SERPER_API_KEY` of the device settings (the old key).

Nothing is copied, moved or deleted between the three. A Home with only the old
key works as before, and after the connection or its key is removed the old key
counts again. The device settings call `serper_api_key` sets and clears only the
old key. The template names no `.env` key, so generic provider code neither
lists the old key as a configured provider nor removes it.

The settings snapshot keeps two facts apart. `serper_configured` is the old or
external key only, the one the Device Overview key editor owns, so that editor
never offers to clear a connection's key. `serper_key_available` is true when
any of the three gives a key; the Change sheet reads it and falls back to
`serper_configured` with an older Agent. `serper_connection_name` is set only
when a connection supplies the key. The page's search row and the Change sheet
show that name; the old or external key is shown as plain Serper and stays
selectable.

Verifying a search-only connection (`provider.instance.test`) sends no HTTP
request: a stored key marks it `ready`, a missing key is `needs_auth`. A wrong
key is therefore found only by a real search, which falls back to DuckDuckGo.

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
