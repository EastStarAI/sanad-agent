---
title: "Desktop Background Lifecycle and System Tray QA"
description: "Gate-linked pass/fail coverage for close-to-hide background operation, tray projection, and platform scope."
---

# Desktop Background Lifecycle and System Tray QA

Owning plan: `docs/plans/102-client-cli-remote-relay-and-desktop-tray.md`
Owning task: `docs/plans/tasks/102c-desktop-background-system-tray.md`
Technical spec: `docs/technical/desktop_background_and_system_tray.md`

---

## G0 — Platform and lifecycle contract

| Area | Pass | Fail |
|---|---|---|
| Platform scope | Tray integration is initialized on macOS, Windows, and Linux desktop; web and mobile never advertise a tray | Tray initialized or advertised on web/mobile |
| Linux behavior | Closing the window hides it, a real `StatusNotifierItem` is registered on the session bus, and the panel menu carries every action including `Show` | Linux exits on window close, advertises no item, or registers an icon with no menu |
| Dependency compatibility | Linux desktop build succeeds on the supported toolchain baseline (GLib < 2.74 included) | Deferred tray dependency breaks the Linux build |
| Web compilation boundary | The Client Web build compiles without the native tray/FFI library: only `tray_manager_backend_native.dart` imports `package:tray_manager`, and the Web artifact carries the no-op unsupported adapter | Web build fails on `cnativeapi`/`ffi` (`Only JS interop members may be 'external'`), a shared library imports `package:tray_manager`, or a runtime `kIsWeb` check substitutes for the compile-time boundary |
| Explicit quit ownership | Only `Quit` destroys the app: tray, CLI endpoint, cache flush, state disposal, window destroy | Window close disposes sockets, CLI endpoint, or application state |
| Tray restart invariant | After any Client hot restart the menu bar still shows exactly one tray icon, and the previous isolate's icon and callbacks are gone | A second tray icon appears per hot restart, or clicking a stale icon reaches a dead isolate |
| Tray artwork | macOS shows the white background-free mark in the menu bar tint; Windows/Linux show the brand-blue mark; both come from `client/assets/tray/` | The icon draws the opaque app logo as a black square, or is tinted wrong for the platform |
| macOS close survivor | On macOS, closing the last window hides it and the process, tray icon, sockets, and CLI endpoint stay alive, because `macos/Runner/AppDelegate.swift` answers `false` to `applicationShouldTerminateAfterLastWindowClosed` | macOS terminates the process on window close (`Platform exit requested` right after `Hiding desktop window`) and the tray icon disappears |
| Single instance (Windows) | Launching the same installed executable again signals the running Client to restore/focus its window and exits before creating a window, engine, or tray icon; process count and tray icon count stay at one, including when the window is hidden, minimized, or the first instance is still starting | A second process, window, or tray icon appears on repeated launch, or the running window stays hidden |
| Single instance (macOS) | Normal Finder/Dock/`open -a` launches focus the running app through LaunchServices and `applicationShouldHandleReopen`; `open -n` and direct binary launches bypass single-instance protection (no repository mutex on macOS) and are documented as a scope limit | A normal Dock/Finder launch creates a duplicate, or the docs claim `open -n` is protected |
| Single instance (Linux) | Launching the same executable again forwards activation to the running Client over D-Bus, keeps process, window, and tray icon count at one, restores and focuses the existing window (including when hidden to the tray), and exits successfully before creating a window, engine, or tray icon; builds from another executable path run independently; a session without a D-Bus session bus still launches (non-unique fallback) | A second process, window, or tray icon appears on repeated launch, the running window stays hidden, a path-scoped build is blocked by another path, or a bus-less session fails to launch |

Automated owners:
- `client/test/tool/desktop_window_contract_test.dart`
- `client/test/unit/infrastructure/platform/desktop_lifecycle_manager_test.dart`
- `client/test/widget/home_platform_pack_test.dart` (tray manager backend boundary cases)
- `client/linux/CMakeLists.txt` GLib compatibility shim (verified by `fvm flutter build linux --debug`)
- Real Web compilation (verified by `fvm flutter build web --debug --target lib/driver_main.dart`)

---

## G1 — Background lifecycle

| Area | Pass | Fail |
|---|---|---|
| Close-to-hide | `handleWindowClose()` hides the window and keeps sockets, caches, and the CLI endpoint alive | Process exits, or state/sockets are disposed on close |
| Restore | `showWindow()` shows and focuses the existing window | A second window is created or focus is lost |
| Dock reopen (macOS) | After closing the window, clicking the Dock icon, opening the app from Finder/Spotlight, or running `open -a <bundle>` restores and focuses the window and logs `Restoring desktop window from background` | Nothing happens and only the tray `Show` item can restore the window |
| Repeated launch (Windows) | After hiding, minimizing, or leaving the window visible, launching the same installed Client again keeps the same PID, restores and foregrounds the window, and logs `Restoring desktop window from background`; no second window, process, tray icon, or gateway socket is created | The duplicate opens a second window/tray, the hidden window stays hidden, or focus does not move to the running window |
| Re-entrancy | Repeated close/show/quit requests stay deterministic; `quit()` runs its cleanup once | Duplicate cleanup, double exit, or a half-disposed app |
| Quit cleanup | Each cleanup step is attempted even when an earlier step throws | One failing step aborts the remaining teardown |

Automated owner:
- `client/test/unit/infrastructure/platform/desktop_lifecycle_manager_test.dart`

---

## G2 — Tray projection and actions

| Area | Pass | Fail |
|---|---|---|
| Menu layout | Show, up to five conversations, Agent state, Start/Restart Agent, Client CLI state, Quit | Missing action, or a conversation list longer than five |
| Conversation ordering | `lastMessageAt` desc, then `updatedAt` desc, then `id` asc; empty titles rendered as `New Chat`; long titles truncated | Unstable ordering, duplicate rows, or crash on a missing title |
| Selection navigation | Selected conversation opens the client window and navigates only to that destination | Other conversation state mutated implicitly |
| Agent availability | Unavailable → `Start Agent`; available → `Restart Agent`; each invokes the existing controller once | Both actions shown, duplicate invocation, or no status refresh |
| Client CLI state | Label reflects the settings owner and toggling reuses `setEnabled` | Tray keeps its own enablement state or drifts from Settings |
| Refresh cost | Menu refresh is debounced and skips identical menus | Refresh loop under constant repaint |

Automated owners:
- `client/test/unit/infrastructure/platform/tray_menu_builder_test.dart`
- `client/test/unit/infrastructure/platform/tray_manager_service_test.dart`

---

## Linux evidence (verified 2026-10-15)

| Check | Evidence |
|---|---|
| Tray icon registered | Client log: `NativeTrayManagerAdapter: System tray icon initialized` |
| Session-bus item | `RegisteredStatusNotifierItems` lists `org.kde.StatusNotifierItem-<client pid>-1` |
| Menu published | `com.canonical.dbusmenu.GetLayout` returns 10 entries: `Show`, five recent conversations, `Agent: Running`, `Restart Agent`, `Client CLI: Enabled`, `Quit` |
| Menu ownership | The item exposes the client-pid-based bus name and a `Menu` object path, so the panel menu belongs to the running Client |
| Close-to-hide | `Desktop window close intercepted` + `Hiding desktop window to background` on every window close, with the process, sockets, Agent link, and CLI endpoint still active in the background |
| Show | `Restoring desktop window from background` after selecting `Show`, with the previous session state intact |
| Quit | `Explicit quit initiated: executing deterministic shutdown`, followed by gateway/local socket disconnect, CLI runtime-record release, tray item unregistration, and process exit while the Agents kept running |

## Manual platform verification (macOS / Windows)

Still required on real macOS/Windows hardware before the tray release is declared
complete:

| Step | Expected |
|---|---|
| Close the window with the tray icon visible | Client keeps running; tray icon remains; sockets and the CLI endpoint stay available |
| On macOS, close the window and then click the Dock icon (or run `open -a <bundle>`) | The window returns and is focused; the tray icon count stays at one |
| On macOS, quit from the tray `Quit` item (or `Cmd+Q`) | Full shutdown: deterministic teardown runs and the tray icon is removed |
| `sanad-client devices` while the window is hidden | Same result as with the window visible |
| Tray → Show, and tray icon click | Window restored and focused |
| Tray → recent conversation | Window foregrounded on that conversation only |
| Tray → `Start Agent` / `Restart Agent` | Existing controller action runs once; menu status refreshes |
| Tray → `Client CLI` | Toggles the same setting as Settings → Client CLI |
| Tray → Quit | Tray removed, CLI ownership released, cache flushed, process exits |
| `sanad-dev restart client` (hot restart) with the tray icon visible | Menu bar still shows exactly one tray icon; its menu still acts on the live Client |
| Linux control | Window close hides the window, the tray item and CLI endpoint stay alive, and `Quit` ends the process |

### Windows single-instance verification

Preflight (expect 0 running instances; exit any running Client through the tray
right-click `Quit` first):

```powershell
(Get-Process sanad-client -ErrorAction SilentlyContinue | Measure-Object).Count
Get-Process sanad-client -ErrorAction SilentlyContinue | Select-Object Id, MainWindowTitle, MainWindowHandle
```

| Step | Expected |
|---|---|
| Launch once from `Sanad.lnk` | Process count 1; one window; one tray icon |
| Click `Sanad.lnk` five more times while visible | Process count stays 1, same PID, no second window or tray icon, existing window restored and focused |
| Bring another app (for example Notepad) to the front, click `Sanad.lnk`, run the focus probe | Foreground process is `sanad-client` |
| Close with X (hide-to-tray), click `Sanad.lnk` | Count stays 1, same PID, hidden window restored and focused; log shows `Restoring desktop window from background` |
| Minimize the window, click `Sanad.lnk` | Window restores and is focused; count stays 1, same PID |
| Launch and click `Sanad.lnk` immediately before the first frame | Final count 1 and the first window is visible; no duplicate process survives |
| Tray regression: left-click, right-click menu, `Show`, `Quit` | Left-click and `Show` restore the window; right-click menu opens; `Quit` ends the process and removes its tray icon; close-to-tray is unchanged |
| Launch a separate source/debug Windows build from another executable path | It starts independently of the installed Client (path-scoped mutex) |
| Repeated-launch log check | No second `System tray icon initialized` line; a successful repeated launch logs `Restoring desktop window from background` |

Foreground probe:

```powershell
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class SanadFocusProbe {
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);
}
'@
$fg = [SanadFocusProbe]::GetForegroundWindow()
$fgPid = 0
[void][SanadFocusProbe]::GetWindowThreadProcessId($fg, [ref]$fgPid)
(Get-Process -Id $fgPid).ProcessName
```

Expected: `sanad-client`.

### Linux single-instance verification

Preflight (expect 0 running instances; exit any running Client through the tray
`Quit` or kill it first):

```bash
pgrep -c -x sanad-client || true
```

Window inspection on a Wayland session needs the X11 backend so the windows are
visible to X tooling; with no `wmctrl`/`xdotool` installed, `xwininfo` reports the
map state directly:

```bash
GDK_BACKEND=x11 SANAD_HOME=/tmp/sanad-qa-home client/build/linux/x64/release/bundle/sanad-client &
sleep 8
pgrep -c -x sanad-client                                     # 1
xwininfo -root -tree | grep -c 'com.eaststarai.sanad'         # one main window
xprop -id <main-window-id> WM_CLASS                          # "com.eaststarai.sanad", "Com.eaststarai.sanad"
gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
  --method org.freedesktop.DBus.ListNames | tr ',' '\n' | grep -c 'com.eaststarai.sanad.a'   # 1
```

| Step | Expected |
|---|---|
| Launch the same binary as above, then launch it again from the same path | Process count stays 1, one main window, the duplicate exits 0 within a second, and the running window is restored and focused |
| Bring another app to the front, launch the Client again | Process count stays 1 and the running window is raised (focus is best effort under Wayland; the compositor may only mark it urgent) |
| Close the window (X), then launch the same binary again | Process count stays 1, the hidden window is mapped again (`xwininfo -id <id>` reports `IsViewable`) with the same window id; no new window |
| Launch a build copied to another executable path | It starts independently of the first Client (path-scoped application id); process count 2, one window each |
| Launch with an unavailable session bus (`DBUS_SESSION_BUS_ADDRESS=unix:path=<missing>`) | The Client still launches and opens its window; uniqueness degrades to a local non-unique instance |
| Tray regression on a session with the panel tray watcher: close-to-tray, `Show`, `Quit` | `Show` and a repeated launch restore the window; `Quit` ends the process and removes its tray item |

Scope limits:
- **Linux:** the guard rides on the D-Bus session bus, so a bus-less session falls back to a local non-unique instance; a host without a `StatusNotifierWatcher` (for example GNOME without the AppIndicator extension) shows no tray icon, so the hide-then-relaunch restore is the observable path there; under Wayland the compositor owns focus, so the restored window may not steal focus.
- **macOS:** normal LaunchServices launches reopen the running app through `applicationShouldHandleReopen`; `open -n` and direct binary launches can still create duplicates (no repository mutex on macOS).

---

## Verification commands

```bash
cd client && fvm flutter analyze 2>&1 | tail -5
cd client && fvm flutter test test/tool/desktop_window_contract_test.dart test/unit/infrastructure/platform/desktop_lifecycle_manager_test.dart 2>&1 | tail -5
cd client && fvm flutter test test/unit/infrastructure/platform/ 2>&1 | tail -5
cd client && fvm flutter build web --debug --target lib/driver_main.dart 2>&1 | tail -5
cd client && fvm flutter build linux --debug 2>&1 | tail -5
```

macOS tray-icon count per running Client process (one `statusItems` entry is expected;
virtualization-free, no click required):

```bash
osascript -e 'tell application "System Events"
set o to ""
repeat with p in (every process whose name is "Sanad")
set n to 0
repeat with mb in (menu bars of p)
set n to n + 1
if n > 1 then set o to o & "pid " & (unix id of p) & " statusItems=" & (count of menu bar items of mb) & linefeed
end repeat
end repeat
return o
end tell'
```
