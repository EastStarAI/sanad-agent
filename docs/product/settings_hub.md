---
title: "Settings Hub"
description: "Information architecture, scope semantics, and device-management UX for Sanad's unified Settings destination."
---

# Settings Hub

> **Owning task:** `docs/plans/tasks/34-settings-hub-and-device-runtime-settings.md`
> **Protocol:** `docs/technical/device_runtime_settings_protocol.md`

## Purpose

Settings is the single place to manage the Sanad client, account, installed agents, and agent-owned workspace resources. A device represents one installation of Sanad Agent. Local and cloud are connection routes to the same device protocol, not different device feature sets.

## Navigation

The primary Settings navigation contains Profile, General, and **Sessions & Devices**, followed by devices. Sessions & Devices is account-scoped: Client Sessions shows the current Client marker, normalized platform/app details, a privacy-safe stable short reference that matches Agent lifecycle logs, authoritative `Online` or `Offline` status, independent Last active time, and confirmed revoke. A presence-registry outage is shown as `Status unavailable` while retaining the last snapshot; it is never presented as Offline. Connected Agents reuses the existing device inventory, opens the selected device's Overview, and offers account revoke only for an account-backed device. Per-row operations are single-flight, and unknown outcomes refresh rather than claiming success. A confirmed revoke of the current Client completes the normal logout flow.

The remaining device navigation follows these rules. On desktop, the current local device is pinned first; remaining devices are oldest-to-newest. Web and mobile show the complete device list oldest-to-newest. Selecting a device reveals its destinations under the **Device settings** heading: Overview, Providers, Privacy & Security, and its Workspaces. Up to six workspaces are visible initially; Show all and Show less expand or collapse the remainder. Capabilities is not a Settings destination: it opens from the conversation sidebar in the main pane.

Selecting a device changes only the Settings inspection target. The conversation device changes only through Set as active in Overview.

A workspace opens one detail page with Overview and Capabilities tabs. It does not create a nested sidebar. The Capabilities tab hosts the same Skills, Connectors, and Tools surfaces as the device page, scoped to that workspace and opening on Tools; a workspace can only narrow what the device allows. The conversation sidebar exposes a hover-only settings gear that deep-links to this page with the exact inspection device and workspace selected. Workspace Overview owns **Rename Workspace** for the Sanad display name and offers **Change Path** for every online device: a confirmed same-desktop local connection opens the native folder picker, and a device reached over the cloud opens the confined in-app browser inside its Sanad workspaces root, states that scope before the pick, and asks for one confirmation naming the resolved folder. These actions keep the workspace UUID stable. **Remove workspace** deletes only the registered workspace record after explicit confirmation; it preserves the folder, files, sessions, and messages.

Compact layouts move the same navigation into a drawer. Destinations and capabilities remain identical to the wide layout.

## Appearance

General holds the appearance controls: theme style, primary color, font family, font size scale, and background. Appearance is device-scoped and applied from the Client's local cache. The Client also syncs changes to the active Agent when connected, on a best-effort basis.

The font family choice offers System Default, Cairo, Inter, and Roboto. **Cairo is the default**: a profile with no saved preference renders in Cairo, which ships with the Client and therefore works offline on the first launch on every platform. A profile that already carries a stored choice keeps it, including an explicit System Default, because a stored value is never migrated to the new default; a user who wants Cairo selects it in General.

The selected font applies to every text surface in the Client: conversation content, tool cards, composer chips, dialogs, overlays, settings pages, and empty states. Code blocks, diffs, terminals, paths, shell commands, and raw JSON stay monospace by design and do not follow the selection. Cairo covers Arabic and Latin, so the same default serves the English and Arabic interfaces.

The primary color defaults to **Blue**, the Sanad accent: `0xFF2563EB` on the light styles and `0xFF60A5FA` on the dark ones. A saved `neutral` id, or any unknown id, resolves to Blue without a migration, so an existing profile is never left without a selection. The Dark style uses `#252525` for the main background; Light, Midnight, and Sepia keep their own backgrounds.

## Notifications

Settings → Notifications states the platform's notification permission and owns
the global plus per-kind switches. Every Agent-owned kind is on by default; a
kind the user turns off is silenced on this Client but never cancels the Agent's
escalation to their other devices. Seeing a reply is decided by the notification
policy (`docs/product/notification_policy.md`): the conversation must be in front,
its end (or an ask card) on screen, and on desktop or web the user must have
interacted with Sanad within the last minute. The Client reports only that seen
change and the last-used device to the Agent; leaving a conversation by itself no
longer counts as seen, and merely backgrounding the app still lets a notification
arrive.

Desktop shows a native OS notification for an ask that is still news. The browser
Client follows the same rules with one extra condition: **on iPhone and iPad, web
notifications work only in the Sanad app installed from the Safari share menu
(Add to Home Screen)**. A Safari tab cannot request notification permission, so
the page explains the install requirement and offers no permission button
instead of pretending it can work. The same page states when a build carries no
push configuration, when this browser has no notification surface, when the
browser blocked notifications for the site (the user allows them in the site
settings; the Client cannot open that pane for them), and when delivery could not
be registered with the account. That last state persists until the relay accepts
the registration and offers a retry, so the page never reports a delivery it does
not have.

Turning browser notifications on is always an explicit action on this page.
Turning them off, or signing out, withdraws the browser subscription from the
account. Browser and operating-system settings — including Focus and
Notification Summary on iOS — always win; the product documents that instead of
trying to override it.

## Privacy & Security

Selecting a device reveals Overview, Providers, **Privacy & Security**, and its Workspaces. Privacy & Security currently contains **Secrets** (Task 140). Capabilities is reached from the conversation sidebar instead.

Secrets lists the device's own user secrets: the ones the Agent stores in its local vault, keyed by environment variable name. Provider credentials and MCP credentials never appear here; they keep their own screens.

- Each row shows the name, a source pill (Added by you, or Requested by the agent), the description or a "No description" placeholder, and the last-updated date in the client locale.
- Add asks for a name, an optional description, and the value in a masked field with a show/hide toggle. The name is validated against the Agent's own grammar before the request leaves the Client, so a malformed name is reported inline; a reserved name is reported by the Agent.
- Replace opens the same dialog with the name read-only, the description editable, and the value field empty. The current value is never displayed, and no surface offers a reveal. Submitting an empty description clears the stored one, because the submitted description is authoritative.
- Delete asks for confirmation and states that the deletion is permanent.
- A Home with nothing stored shows "No secrets stored" and the Add action.
- A device that is not online shows an Unavailable banner, disables every action, and never presents the previous list as current; it reads again when the device comes back. A failed read or mutation is reported as a typed reason plus Retry, never as raw Agent text.
- The page states only what is stored and that values are write-only. It does not restate the Full Access prompt rule, which is unchanged.

A secret lives in one device's Home vault, so this destination is device-scoped like Providers. The screen speaks only the shared device-command protocol, so its behavior does not depend on whether the device is reached locally or through the cloud. Any other Client on the same device refreshes its list after a change instead of showing a stale row.

## Capabilities

Capabilities is one device-scoped page opened from the conversation sidebar, where it renders in the main pane like Schedules. It replaced the separate MCP Servers and Skills destinations, and its tabs are ordered **Connectors**, **Skills**, **Tools**; the page opens on Connectors.

- **Connectors** is a unified directory of reviewed connectors and custom servers, device-scoped on the device page and workspace-scoped on a workspace page. The header holds the search field, a category filter, an add-custom-server icon, and a manage-servers icon. A capsule state filter (All, Connected, Needs attention, Not connected) narrows the list, and needs-attention entries render first. Entries are grouped into category sections with a heading and a one-line description; custom servers form the last section. A wide directory shows two cards per row and a narrow one shows a single list. Each card shows the real connector icon, its name, a one-line description, and only the state or action that needs attention: a subtle status dot when connected or needing attention, a compact Connect/Reconnect action, the enable switch, and an overflow menu. Tapping a card opens a dedicated detail dialog with Overview, Authorization, Settings, and Tools sections; Settings stays reachable above a bounded, separately scrollable tool list. Custom-server management still provides the typed add and edit form, import with preview, export, and one-server Advanced JSON. The tab owns its reads and OAuth polling, and custom-server surfaces use the term **custom server** rather than MCP. Opening **Manage custom servers** and returning without an edit issues no extra catalog, server, or inspection reads; a real change refreshes only the affected server, and management cards inspect their server on expand or Test instead of probing every enabled server when the screen opens.
- **Skills** lists installed skills with origin and active or shadowed state, plus an **Unavailable** marker when the effective tool policy blocks one. Each row carries the switch for the inspected scope: the device baseline on the device page, the workspace narrowing on a workspace page. It keeps its own read, cached for the current device and workspace and refreshed only when that scope changes.
- **Tools** lists the Agent's tool groups plus one row per connector, each stating its effective state in the inspected scope. On the device page the switches write the device-wide baseline; on a workspace page they write that workspace's narrowing, and a group the baseline switched off is reported locked instead of offering an override. Connector rows mirror the state their connector owns and link to the Connectors tab, which keeps the single writable control for a connector's own enablement; a connector group's detail lists each connector tool with its own switch honoring the member's locked or editable state, and the tool-control document it writes narrows individual connector tools. The switch for a group lives in its detail, beside its members and, for computer use, its permission state and single grant action, so the list row and detail never present two controls for one setting.

Switching tabs keeps each visited tab's state, so returning to a tab does not re-run its initial reads or lose drafts and polls. The selected tab is remembered for the current launch, including when the page is recreated or another destination is opened and revisited; it is not persisted across launches. A removed destination keeps working: `?section=mcp`, `?section=skills`, and `?section=tools` open Capabilities on the tab that owns that content, `?section=capabilities&tab=<tab>` opens a named tab, and the legacy `/settings/mcp/*` routes redirect to the Connectors tab instead of rendering a second entry.

On compact widths the tab strip scrolls horizontally and a tool-group detail is pushed as its own page. A wide layout shows that detail in a side pane beside the group list; no list-detail pair is rendered side by side on a compact window.

## Scope presentation

- Device Connectors lists and edits only device-level connectors and custom servers; its detail dialog keeps authorization, tools, and configuration for one row in one place.
- Device Skills lists only user-level skills discovered by the agent.
- Workspace MCP shows Device and Workspace origins. A same-name workspace definition is effective and the inherited device definition is identified as overridden.
- MCP management is card-first: each server presents enabled, connection, authentication, tools, transport, and origin independently. Add and Edit share a typed Remote/Local form with structured arguments, environment variables, headers, configured-secret replacement, real daemon testing, and tool review.
- Import is a secondary preview-first action. Export always excludes credentials. Advanced JSON is available per server only and requires validation plus a reviewed diff before Save; no raw JSON pane appears in normal management.
- Workspace Skills shows Device and Workspace origins plus active and shadowed state returned by the agent.

## Device Overview

Overview presents identity, online and active state, current route, version, explicit activation, supported runtime actions, and a separate danger area. The Agent version row shows only Agent-reported values—non-empty device metadata, an explicit Check for updates result, or the cached device capability—and otherwise shows the localized Not reported state; it never shows the Client version and never runs an update check on page load. After Update agent, the reconnect wait resolves the returning Agent's version from non-empty device metadata, otherwise the cached device capability refreshed by the online transition; a reported version that differs from the target still times out, while an older Agent that reports no version completes after that capability refresh window settles and relies on an explicit Check for updates to confirm the running version.

The displayed device name includes an edit action for account-backed devices. Rename opens a focused dialog seeded with the current name, rejects blank or unchanged input, and keeps the dialog open with an actionable error until the authoritative account inventory accepts the mutation. A merged local/cloud entry edits the cloud-backed name while retaining its stable local UI identity. A local-only placeholder does not show rename because it has no durable account record.

Cloud Connection is shown only on a currently local route. Computer Use includes OS permission state. Web Search supports DuckDuckGo and Serper while exposing only whether a Serper key is configured. If the agent daemon reports an unknown provider value (e.g. a value the client build has not shipped yet), the selector quietly renders the empty state instead of tripping Flutter's `DropdownButton` "exactly one item" assertion. Diagnostics are deferred.

## Providers

The existing provider setup flow remains the provider editor. Current provider templates advertise one authentication method, so setup derives it and does not display an authentication-method selector. API-key setup collects the key once in Provider details, stores it on the newly created provisional instance, and proceeds directly to model discovery; Default Model is selected only in the model step. Local request-rate limiting is dormant: the compatibility field remains in the runtime, but Settings does not expose a Rate Limit control and every instance is unlimited. Device codes are displayed exactly as supplied by the provider with an adjacent copy action. Copy success and failure use the application's global Success/Error Toast system—never a SnackBar—and the verification-page copy must not claim that a browser opened until a launcher attempt actually succeeds.

The provider picker above the setup forms presents the agent catalog as one flat list of provider cards with a search field directly above it. Search filters live as the user types: it is case-insensitive, trims surrounding whitespace, and matches the provider's display name, template id, and any alias the template declares. The filtered result keeps the registry's own order, an empty query shows the complete catalog unchanged, the field's clear action restores the full list, and a query with no match shows a localized empty state instead of a blank list. Search is presentation-only: it never reorders, re-requests, or replaces the authoritative catalog, and it stays usable in the Arabic right-to-left interface. The field never takes focus on open, so entering provider setup does not raise a keyboard or steal focus from the host surface.

During new-provider setup, Back preserves the current details and reuses the same provisional provider identity. Cancel after that identity exists asks `Discard provider setup?`; Discard removes only the provider created by the current attempt. Cancel while editing an existing provider never deletes it. If cleanup fails, the incomplete provider remains visible in the configured list instead of becoming a hidden orphan. Configured draft cards expose Resume setup and Delete instead of hiding incomplete work.

Model discovery has explicit loading, loaded, failed, and manual-entry states. A failed live request stays visibly failed and offers Retry, Add Model, and Back; fallback names may appear only as `Cached suggestions`. Add Model asks for the exact model identifier and persists it only after Confirm Model. Save failures keep that manual input visible.

Edit keeps Base URL and Protocol visible as selectable read-only connection identity. Read-only connection, credential, and current-model values use a subdued theme-aware gray border rather than a bright white outline. Protocol wire values are formatted consistently in Add and Edit (`openai_compatible` as `OpenAI API Compatible`, `anthropic_compatible` as `Anthropic API Compatible`) and raw identifiers are never shown as display copy. Display Name, credential actions, and auto-failover remain editable, while API-key replacement/removal and OAuth reconnect are explicit actions. Stored API-key and connected-account presentation reads the daemon credential summary's canonical `configured`, `masked_key_hint`, `account_label`, and `account_name` fields, so a working configured provider is never shown as Not set or Disconnected. OAuth provider cards and Edit show the account email/username when available and show the account name separately only when it differs; providers whose tokens expose no usable identity claims retain the neutral Connected fallback. Auto-failover is always visible in both Add and Edit rather than hidden behind Advanced; its switch uses the warning/error color while enabled, and persistent red warning copy without a colored background explains that Sanad may automatically use this provider when another provider fails. Provider-card Test, Make Default, Delete, and reconnect feedback is scoped to the target card and never replaces the configured list with a loading page. Test results consume the daemon's canonical Boolean `success` field so a successful Codex model refresh is presented as success. Deleting the default provider includes a routing-readiness warning.

The **Manage** action opens the provider manage page instead of the setup editor. It keeps the connection card (key, account, or address shape), the usage panel, chat/default-model/per-provider auto-failover settings, Test connection, and Delete on one page, with rename in the header. Address edits with a stored key ask for the key again or save without it when the origin changes; other metadata edits keep the stored credential. The address editor is offered only when the Agent announces combined address/credential writes (an older Agent shows the address with a localized unavailable reason), a chat-off replacement is offered only from providers the Agent's shared runtime readiness decision says can run (projected as `runtime_ready`, not the stored status alone), and deleting the only provider says no provider will remain.

Provider details, OAuth, and model selection use a persistent action footer in bounded overlays, with only their body scrolling. The same shared views remain in normal document flow when Settings owns the outer scroll.

Provider Auto Failover is a device-level master switch. Turning it off preserves each provider instance's failover preference and disables those instance controls until the master is enabled again.
