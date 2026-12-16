---
title: "Desktop Background Lifecycle and System Tray"
description: "Close-to-hide background persistence, macOS/Windows system tray projection, recent conversations, and Agent/CLI lifecycle controls."
---

# Desktop Background Lifecycle and System Tray

This document specifies the background execution lifecycle and system tray integration for the Sanad Flutter Desktop Client on macOS and Windows (Plan 102c).

---

## 1. Overview

By default on desktop platforms, closing the main window in standard desktop applications terminates the process. For Sanad Client, background persistence is critical:
- The Client acts as an authenticated routing relay and host for local command-line tools (`sanad-client`), executing commands against remote connected agents.
- Sockets and push subscriptions (gateway connection, device presence, remote command relay) must remain operational even when the UI window is dismissed.

Under the background lifecycle model:
- Closing the window **hides** the UI rather than destroying the process or terminating connections.
- The system tray icon (macOS menu bar / Windows notification area) provides continuous status visibility and quick access to common actions.
- An explicit **Quit** action owned by the application lifecycle is the sole path for application termination.

---

## 2. Platform Scope and Support Boundaries

| Platform | System Tray Support | Background Close-to-Hide | Notes |
| :--- | :---: | :---: | :--- |
| **macOS** | Supported | Supported | `NSStatusItem` menu in top system bar; click opens menu or restores window. |
| **Windows** | Supported | Supported | `Shell_NotifyIcon` in taskbar tray; right-click context menu, left-click restores window. |
| **Linux** | Supported | Supported | `StatusNotifierItem` over D-Bus; the panel hosts the icon and opens the menu, so click events stay with the panel. On GNOME this requires the AppIndicator extension (Ubuntu ships and enables it). |
| **Web / Mobile** | N/A | N/A | Background lifecycle and system tray are native desktop only. The Web build resolves the no-op tray backend at compile time and never links the native tray library (see 5.1). |

---

## 3. Background Lifecycle Model

### 3.1 Window Close Interception (`WindowManagerService`)

On every desktop platform:
1. During application bootstrap, `WindowManagerService.initialize()` sets `setPreventClose(true)`.
2. When the user clicks the window close button:
   - The native platform event is intercepted by `WindowListener.onWindowClose()`.
   - `WindowManagerService` delegates to `DesktopLifecycleManager.handleWindowClose()`.
   - `DesktopLifecycleManager` invokes `hideWindow()`, which calls `windowManager.hide()`.
   - The Flutter process, event loop, sockets, `ClientCliHost`, and in-memory caches remain fully active.
3. During an explicit quit the manager already released `setPreventClose(false)` and destroys the window itself, so a close request that arrives while shutting down never hides the window again.

### 3.2 Restoring the Window (`Show`)

The main application window is restored and focused whenever:
- The user clicks "Show" in the system tray menu.
- The user left-clicks the tray icon.
- The user selects any conversation from the "Recent Conversations" submenu/list in the tray.
- macOS asks the running app to reopen it (a Dock-icon click, a Finder/Spotlight open, or `open -a` on the bundle). The Runner's `applicationShouldHandleReopen` forwards that request to Dart over `com.eaststarai.sanad/windowLifecycle`, and `DesktopLifecycleManager.handleReopenRequest()` runs the Show path below, so window state keeps a single owner instead of being duplicated in Swift.
- Windows asks the running Client to reopen on a repeated launch. Before creating any window, Flutter engine, or tray icon, `client/windows/runner/main.cpp` acquires a `Local\SanadClient.SingleInstance.<hash>` named mutex scoped to the case-folded canonical executable path (`client/windows/runner/single_instance.cpp`). The first process keeps the mutex for its lifetime. A duplicate closes its handle, calls `AllowSetForegroundWindow(existingPid)`, posts the registered `SanadClient.ReopenRequested` window message to the running top-level `FLUTTER_RUNNER_WIN32_WINDOW` whose executable path matches, and exits successfully — even if the first instance is still starting and has no window yet. `FlutterWindow` forwards the registered message as `reopenRequested` over `com.eaststarai.sanad/windowLifecycle`, so `DesktopLifecycleManager.handleReopenRequest()` runs the same Show path. Unexpected `CreateMutexW` failures fail open and still launch.
- Linux asks the running Client to reopen on a repeated launch. `client/linux/runner/my_application.cc` removes the Flutter template's non-unique opt-out and registers the GTK application through GApplication's D-Bus uniqueness, with an application id derived from an FNV-1a hash of the resolved executable path (`com.eaststarai.sanad.a<hash>`); `g_set_prgname` keeps the `com.eaststarai.sanad` desktop identity for X11 `WM_CLASS` and the Wayland `app_id` (GDK derives both from the program name during `gtk_init`). A repeated launch registers against the running primary, forwards activation over D-Bus, and exits successfully without creating a window, Flutter engine, or tray icon. The primary's `activate` handler creates the window only when none exists and otherwise calls `reopenRequested` on `com.eaststarai.sanad/windowLifecycle`, so `DesktopLifecycleManager.handleReopenRequest()` runs the same Show path, including for a window hidden to the tray. The guarantee rides on the session bus: without one, GApplication falls back to a local non-unique instance and launches normally. Under Wayland the compositor decides whether the restored window receives focus, so restoring the window is guaranteed and focus is best effort.
- Implementation: `DesktopLifecycleManager.showWindow()` invokes `windowManager.show()` followed by `windowManager.focus()`.

`WindowManagerService` registers the Dart `windowLifecycle` channel handler on
every desktop platform, so the macOS, Windows, and Linux reopen signals reach the
same lifecycle owner.

Platform single-instance scope:
- **Windows** is guarded by the per-executable named mutex above. Builds from
  different executable paths (installed Client, source/debug builds, worktree
  builds) remain independent, preserving the documented multi-Client
  development flows.
- **macOS** relies on LaunchServices plus `applicationShouldHandleReopen`;
  normal Finder/Dock/`open -a` launches focus the running app, but `open -n`
  and direct binary launches (including `flutter run`) bypass that protection
  because no repository mutex is installed on macOS.
- **Linux** is guarded by the path-scoped GApplication id above. Builds from
  different executable paths (installed Client, source/debug builds, worktree
  builds) remain independent, preserving the documented multi-Client
  development flows. Because the guard rides on D-Bus, a session without a
  session bus falls back to a local non-unique instance.

macOS keeps the app alive behind those paths because `macos/Runner/AppDelegate.swift`
answers `false` from `applicationShouldTerminateAfterLastWindowClosed`. Flutter's
template answers `true`, which makes AppKit terminate the process as soon as the last
window closes and silently discards the tray icon on macOS only; Windows has no
equivalent policy. Flutter's delegate also implements no reopen handling and AppKit
never un-hides a window that `window_manager` ordered out, so a missing reopen
handler leaves the app running with no way back except the tray menu.

### 3.3 Explicit Shutdown (`Quit`)

"Quit" is the only path that performs full application shutdown. When triggered from the tray menu item "Quit":
1. **Tray Disposal**: Destroys the native tray icon and unhooks listeners (`AppTrayService.destroy()`).
2. **Client CLI Host Shutdown**: Unbinds the Unix domain socket / named pipe and stops the HTTP listener (`ClientCliHost.stop()`).
3. **Cache Flushing**: Synchronously flushes in-memory conversation drafts and snapshots to persistent storage (`ConversationCachePersistor.flush()`).
4. **Service Disposal**: Disposes `AppState`, `SanadSocketService`, and `DeviceConnectionCoordinator`.
5. **Window Teardown**: Disables `setPreventClose(false)` and destroys the native window (`windowManager.destroy()`).
6. **Process Exit**: Calls `exit(0)`.

Errors during any individual cleanup step are caught and logged; subsequent steps always proceed to ensure deterministic termination.

---

## 4. System Tray Projection and Actions

The system tray menu is constructed via `TrayMenuBuilder.buildMenu()` and updated reactively by `AppTrayService`.

### 4.1 Menu Layout

```text
Show
---
[Recent Conversation 1]
[Recent Conversation 2]
... (up to 5 conversations)
---
Agent: Running (or Stopped)
Restart Agent (or Start Agent)
---
Client CLI: Enabled (or Disabled)
---
Quit
```

### 4.2 Recent Conversations Projection

- **Source**: Aggregated from `ConversationCacheStore` across all cached devices.
- **Ordering**:
  1. `lastMessageAt` descending (nulls last).
  2. `updatedAt` descending.
  3. `id` ascending (stable tie-breaker).
- **Cap**: At most 5 conversations are displayed (never more than 5).
- **Formatting**: Titles longer than 35 characters are safely truncated with `...`. Empty or whitespace-only titles display as `New Chat`.
- **Safe Fallback**: If no conversations exist in cache, a disabled informational item labeled `No recent conversations` is shown.
- **Navigation Behavior**: Selecting a conversation brings the client window to the foreground via `showWindow()`, then navigates directly to `ConversationDestination.session(deviceId: ..., sessionId: ...)`. Only the selected conversation is activated; no other conversation state is mutated.

### 4.3 Local Agent Availability and Controls

- **Query**: Queried via `LocalDaemonController.isDaemonRunning()`.
- **State Projection**:
  - If running: displays disabled informational item `Agent: Running`, followed by clickable action `Restart Agent`.
  - If stopped: displays disabled informational item `Agent: Stopped`, followed by clickable action `Start Agent`.
- **Execution**:
  - Clicking `Restart Agent` calls `LocalDaemonController.restartDaemon()`.
  - Clicking `Start Agent` calls `LocalDaemonController.startDaemon()`.
  - Re-entrancy guard ensures actions are executed exactly once per click.
  - The menu status refreshes immediately upon completion.

### 4.4 Client CLI State and Toggle

- **State Projection**: Reflects `ClientCliCubit.state.enabled` (`Client CLI: Enabled` vs `Client CLI: Disabled`).
- **Toggle Action**: Clicking the item toggles the state via `ClientCliCubit.setEnabled(!enabled)`, which updates `SharedPreferences` and starts or stops `ClientCliHost`.
- **Reactive Refresh**: `AppTrayService` subscribes to `ClientCliCubit.stream` and updates the menu label dynamically.

---

## 5. Architectural Seams and Testability

All native platform plugins (`window_manager`, `tray_manager`) are wrapped behind abstract adapters:
- `DesktopWindowManagerAdapter`: encapsulates window show, hide, focus, preventClose, and destroy.
- `TrayManagerAdapter`: encapsulates tray initialization, context menu updates, and destruction.
- `TrayMenuBuilder`: pure function producing `TrayMenuItemDescriptor` lists, allowing 100% test coverage of menu layout, sorting, truncation, and callbacks without requiring native C++ or platform channel execution.

### 5.1 Compile-time tray backend boundary

`tray_manager` reaches the native `nativeapi`/`cnativeapi` FFI library. That library
cannot be compiled for the Web (`dart:ffi unsupported`; `Only JS interop members
may be 'external'`), and a runtime platform guard cannot remove it from the
transitive compile graph. Abstracting the tray behind `TrayManagerAdapter` is
therefore not sufficient on its own: the *import* of the tray package must be
platform-conditional.

All tray files are workspace-relative under
`client/lib/infrastructure/platform/`:

| File | Compiled for | Contents |
| :--- | :--- | :--- |
| `tray_manager_adapter.dart` | every target | `TrayManagerAdapter` contract, no native import |
| `tray_manager_backend.dart` | every target | Conditional import selecting the backend, plus `createPlatformTrayManagerAdapter()` |
| `tray_manager_backend_native.dart` | `dart.library.io` | `NativeTrayManagerAdapter`; the only library that imports `package:tray_manager` |
| `tray_manager_backend_unsupported.dart` | every non-`dart.library.io` target, including Web | `UnsupportedTrayManagerAdapter`, a total no-op |

Rules:
- No library other than `tray_manager_backend_native.dart` may import `package:tray_manager`
  or another native FFI plugin.
- `tray_manager_service.dart` re-exports the contract and the factory, so consumers keep
  importing the tray surface from one place.
- Dependency injection resolves the adapter only through `createPlatformTrayManagerAdapter()`;
  it must not name a concrete backend class.
- Desktop behavior is unchanged: macOS, Windows, and Linux still receive the native adapter,
  and any target without a native backend gets a silent no-op instead of a compile failure.

---

## 6. Dependency and Toolchain Compatibility

### 6.1. Native tray icon lifetime

The tray icon is a native object owned by the process (`NSStatusItem` on macOS,
`Shell_NotifyIcon` on Windows, a `StatusNotifierItem` on Linux), not by the Dart
isolate. `tray_manager` 0.8.0 and its `nativeapi` 0.5.1+ core release those
handles through a `NativeFinalizer` when the isolate group shuts down, and revoke
the callbacks the previous isolate registered.

Earlier versions released the handles only through a Dart `Finalizer`, which does
not run on a Flutter hot restart: every restart left one more tray icon behind in
the operating system and could call into a dead isolate on the next click. The
Client therefore pins `tray_manager` at 0.8.0 or newer, and tray changes are
verified with an actual hot restart (`sanad-dev restart client`), because a fresh
process launch never exercises this boundary.

### 6.2. Tray icon assets

| Platform | Asset | Why |
| :--- | :--- | :--- |
| macOS | `client/assets/tray/sanad-tray-macos.png` | The bar owns the colour: the icon is a white monochrome glyph (`isIconTemplate = true`) drawn in the menu bar's own tint |
| Windows / Linux | `client/assets/tray/sanad-tray-default.png` | The icon is drawn as-is, in brand blue `#60A5FA` |

Both assets are 36x36 renders of
`docs/assets/brand/sanad-adaptive-foreground-source.svg` (the same artwork as
`client/assets/sanad_adaptive_foreground.png`): the artwork's alpha bounding box
is centred on a square canvas with a 2% margin, so it fills the icon instead of
floating inside the source file's empty margins, and the square canvas keeps the
lockup's aspect ratio when the platform stretches the image to 18x18 points.
Never point the tray at `client/assets/app-logo.png`: that artwork is fully
opaque, so it draws as a black square in the menu bar. Regenerate both assets if
the brand artwork changes, keeping the same canvas geometry and colours.

macOS keeps the platform default icon size (18x18 points) and no explicit size is
set; the tray adapter also releases any previously created icon before creating a
replacement, so a re-initialization inside one isolate cannot orphan an icon.

### 6.3. Linux build compatibility

Tray support is macOS/Windows only, but the tray dependency is a normal
cross-platform Flutter plugin, so its Linux backend is compiled for every Linux
desktop build. `tray_manager` pulls in `nativeapi`, whose GTK/GIO backend calls
`G_APPLICATION_DEFAULT_FLAGS`, a name that only exists from GLib 2.74 onwards.

`client/linux/CMakeLists.txt` defines that symbol to the identical legacy flag
`G_APPLICATION_FLAGS_NONE` only when the local GLib predates 2.74, and only
before the generated plugin subdirectories are added. This keeps supported Linux
development toolchains (for example Ubuntu 22.04 with GLib 2.72) building the
Client with the Linux tray enabled.

### 6.4. Linux runtime surface

- The tray icon is a `StatusNotifierItem` published over the session D-Bus by
  `tray_manager`, so no `libappindicator` package is required at runtime; the
  panel (GNOME with the AppIndicator extension, KDE Plasma, and most others)
  hosts the icon and opens the menu itself, which means tray click events never
  reach the application on Linux. Every action must therefore exist as a menu
  entry, including `Show`.
- `client/linux/runner/my_application.cc` sets the GTK application display name
  to `Sanad`; without it the desktop shell labels the running window with the raw
  application id.
- Bootstrap initializes the tray service on every desktop platform, and a window
  close hides the window instead of exiting.
