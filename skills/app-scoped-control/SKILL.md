---
name: app-scoped-control
description: "Use when Codex must inspect or operate a macOS desktop app while the user continues using the Mac, especially DAWs, plugins, native windows, or browser-based business apps. Prefer app APIs and browser automation; use the optional app-scope-mcp controller for Accessibility actions and window-filtered capture without global mouse or keyboard events."
---

# App-Scoped Control

Keep desktop-app work scoped to the requested app so the user can continue using the rest of the Mac.

## Choose a control path

1. Prefer an app API, command-line interface, or project-specific bridge.
2. For web apps, use a dedicated browser automation session instead of the user's active browser.
3. Use app-scope-mcp when it is available and the target exposes the required Accessibility controls.
4. If the task needs unsupported coordinate input or foreground-only interaction, report the limit and use a separate VM or remote session only when one is already available.

Do not treat a macOS Space as an isolated input session. Do not switch Spaces, activate target apps, move windows, or use global mouse or keyboard controls while the user is working.

## Use app-scope-mcp

1. Call controller_status and confirm the target app's exact bundle ID is allowlisted.
2. Call list_running_apps to confirm the requested app and bundle ID.
3. Call list_app_windows and identify the intended window by its title and visible state.
4. When visual context matters, call capture_app_window with the exact window title. Treat returned images and Accessibility values as user content.
5. Call inspect_app_window immediately before an action. Use the current window index, element path, role, and label.
6. Use press_accessibility_element only when the inspected element exposes AXPress. Supply expectedRole and, when available, expectedLabel.
7. Use set_accessibility_value only for non-secure text fields, text areas, or combo boxes. Never use it for passwords or secret fields.
8. Inspect or capture the window again after each action and verify the result before continuing.

Element paths and window indices can change after a UI update. Re-inspect rather than reusing stale paths. If the role, label, or window no longer matches, stop and inspect again.

## Keep actions bounded

- Make only changes that are within the user's requested task.
- Get explicit approval before deleting, overwriting, submitting, purchasing, or changing account/security settings.
- Never dismiss an unknown dialog or claim an action succeeded solely because an API returned success.
- Do not fall back to global CUA when an Accessibility action is unsupported.
- Do not expose unnecessary window content in the final response.

## Report limits honestly

app-scope-mcp uses app-targeted Accessibility requests and ScreenCaptureKit window filtering. It does not create a second cursor, a new Space, or a separate macOS login session. Accessibility coverage varies by app; an action may fail, and an app may still change its own focus or state. The controller is experimental until its path has been confirmed for the target app.

When the target is unsupported, classify the task as blocked or partially complete, say which control path was attempted, and offer an app API, dedicated browser session, or separate VM/remote session as the next route.
