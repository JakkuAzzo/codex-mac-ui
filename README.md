# codex-mac-ui

An open-source Codex skill and local macOS MCP controller for inspecting and operating desktop app windows without moving the shared mouse pointer.

The project grew from visual proof workflows for native apps and DAWs. It now includes an **experimental app-scoped control path**: Accessibility actions target an allowlisted app process, and ScreenCaptureKit can return a filtered image of one named app window.

## What it does

- lists running GUI apps and their bundle IDs
- reads Accessibility windows and element trees for explicitly allowlisted apps
- captures one app window without capturing the whole desktop or drawing the cursor
- presses accessible controls and sets supported, non-secure text fields through the macOS Accessibility API
- avoids global mouse and keyboard event injection
- provides a Codex skill with rules for choosing app APIs, browser automation, Accessibility, and honest blocked-state reporting

## Important limits

This does not create a second macOS cursor or make Spaces independent. It uses app-scoped Accessibility actions and window-filtered screenshots. Some apps and controls do not expose enough Accessibility data, and an app may still change its own focus or state in response to an Accessibility action. The controller refuses unsupported actions instead of falling back to global clicks or keystrokes.

The controller has not yet been validated end-to-end with Ableton Live, Logic Pro, or GMT. Treat it as experimental until each app’s control path has been confirmed. Prefer an app-specific API for DAWs and a dedicated browser automation session for web apps.

## Requirements

- macOS 14 or later
- Swift 5.9 or later and Xcode Command Line Tools
- Codex with local MCP server support
- Accessibility permission for app-scope-mcp
- Screen Recording permission only if you use capture_app_window

## Build

From the repository root:

~~~sh
swift build -c release
~~~

The executable is .build/release/app-scope-mcp.

## Install the skill

Copy the skill folder into Codex’s skills directory:

~~~sh
mkdir -p ~/.codex/skills
cp -R skills/app-scoped-control ~/.codex/skills/
~~~

Restart Codex or reload skills after installing.

## Configure the local MCP server

Add this to ~/.codex/config.toml, replacing the executable path with its absolute path. Start with no allowlisted apps, call list_running_apps to identify the exact bundle IDs you need, then add only those IDs to the environment value.

~~~toml
[mcp_servers.app_scope]
command = "/absolute/path/to/codex-mac-ui/.build/release/app-scope-mcp"
env = { APP_SCOPE_ALLOWED_BUNDLE_IDS = "com.example.app" }
~~~

Restart Codex after changing the allowlist. In Codex, call controller_status to check permissions and list_running_apps to discover bundle IDs.

On first use, enable Accessibility for the built executable under **System Settings → Privacy & Security → Accessibility**. Enable Screen Recording for the executable only if you need filtered window images. The server does not request either permission automatically.

## Available MCP tools

| Tool | Purpose |
|---|---|
| controller_status | Report permissions and the current allowlist |
| list_running_apps | Discover running GUI apps and bundle IDs |
| list_app_windows | Read window titles and frames through Accessibility |
| inspect_app_window | Read a bounded Accessibility tree |
| capture_app_window | Capture one exact-title window through ScreenCaptureKit |
| press_accessibility_element | Request AXPress on a freshly inspected element |
| set_accessibility_value | Set a supported non-secure text field value |

Element paths are temporary. Inspect again after each UI change and confirm the role and label before acting.

## Privacy

The controller runs locally over MCP stdio and does not open a network listener. It does not store screenshots or log field values. Window images and Accessibility data are returned to the connected MCP host, so they may be included in the active Codex conversation. The app allowlist limits which processes can be inspected or changed.

## Existing visual-proof workflow

The original step-by-step audit guidance remains in [SKILLS.md](SKILLS.md). The installable skill for app-scoped control is [skills/app-scoped-control/SKILL.md](skills/app-scoped-control/SKILL.md). See [docs/app-scoped-control.md](docs/app-scoped-control.md) for design and capability details.

## License

MIT. See [LICENSE](LICENSE).
