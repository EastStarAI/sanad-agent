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
so the Agent refuses a second Serper connection.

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

The settings snapshot reports the source in use: `serper_configured` is true
when any of the three gives a key, and `serper_connection_name` is set only when
a connection supplies it. The page's search row and the Change sheet show that
name; the old or external key is shown as plain Serper and stays selectable.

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
