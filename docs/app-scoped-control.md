# App-Scoped Control: Design and Limits

## Goal

Let an agent inspect and operate a specific macOS app while the user continues working elsewhere on the same Mac. The goal is to avoid global pointer movement, global keystrokes, and Space switching.

## Control model

The Swift MCP server resolves an app by its bundle ID and process ID. It uses macOS Accessibility APIs to enumerate windows, read bounded element trees, request AXPress on supported controls, and set supported non-secure text values. It uses ScreenCaptureKit to capture one exact-title window with the cursor excluded.

The server does not call app activation APIs, post global mouse events, post global keyboard events, move windows, or switch Spaces. These choices keep the agent's requested operations app-scoped at the controller boundary. The target app may still react to an Accessibility request by changing its own UI state.

## Capability and fallback matrix

| Target | Preferred path | App-scoped controller role |
|---|---|---|
| GMT or another web app | Dedicated Playwright/browser session | Inspect or operate a native browser window only when browser automation is unavailable and the user is not concurrently using that window |
| Ableton Live | Ableton API, MIDI/OSC bridge, or project tooling | Inspect window and use accessible controls when supported |
| Logic Pro | Logic-specific scripting or project-level tooling | Inspect window and use accessible controls when supported |
| Other native Mac app | App API or CLI | Accessibility inspection and AX actions |

Do not assume that a process-targeted Accessibility API supports every control in a target app. If the target relies on coordinate-only canvas interaction, unsupported text controls, or foreground keyboard focus, stop and report the gap. Do not silently fall back to global CUA.

## Permissions

- **Accessibility** is required to inspect and act on app UI elements.
- **Screen Recording** is required only for filtered window images.

The server checks permission state without prompting. The user grants permissions to the built executable in System Settings. Only configured bundle IDs can be inspected or changed through the app-scoped tools. The controller does not store screenshots, field values, or transcripts.

Captured images and Accessibility data are returned to the MCP host, where they may become part of the active conversation. Do not capture a window unless its content is relevant to the user's task.

## Current status

The controller compiles on Apple Silicon with Swift 6.4 and the macOS 27.0 SDK. It has not yet been validated end-to-end against Ableton Live, Logic Pro, or GMT. Treat each app integration as experimental until window discovery, app-scoped capture, and a harmless Accessibility action have been confirmed in that app.
