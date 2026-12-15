# Stash AI for Claude Code

Let Claude see the app it is building. With the Stash AI plugin, Claude takes a screenshot of your running app's window, with its accessibility tree, and checks its own UI work before telling you it is done. It can also read the screenshots, screen recordings and copied text you save in Stash.

Works with native Mac apps, Electron apps, the iOS Simulator and web pages in Chrome or Safari.

## What you need

- A Mac with macOS 14 or later
- The free [Stash app](https://yourstash.ai), opened once

If Stash is not installed, the plugin says so and Claude tells you where to get it.

## Install

```
/plugin marketplace add djfunboy/stash-claude-plugin
/plugin install stash-ai@stash
```

Then restart Claude Code.

The plugin was called `stash` before version 1.1.0. If you installed it under that name, switch with:

```
/plugin marketplace update stash
/plugin uninstall stash@stash
/plugin install stash-ai@stash
```

## What Claude can do

| Tool | What it does |
|---|---|
| `capture_now` | Screenshot of an app's window, with its accessibility tree |
| `get_capture` | Read a Stash capture by its ID: the app, display, your markup, keyboard focus and accessibility tree |
| `get_bundle` | Read a screen recording: its written report, frame details and file paths |
| `list_recent` | Your latest captures and recordings |
| `search` | Find captures by app name, window title, bookmark name, copied text or browser URL |

The `stash` skill tells Claude when to look: after a UI edit, before saying a UI task is done, and when you say something looks wrong.

You don't have to ask. When Claude changes files you would see (views, styles, templates) and goes to finish without having looked, the plugin's hook asks it once to relaunch or reload the app and take a screenshot. Edits to backend code, tests and docs don't trigger it. It stays quiet when Stash isn't running or Agent Screenshots is off in Stash Settings.

## Privacy

Everything stays on your Mac. The plugin starts the Stash app's own local MCP server (`/Applications/Stash.app/Contents/Helpers/stash-mcp`); it sends nothing anywhere. Screenshots Claude takes go to Claude like any image you paste. The hook (`scripts/stash-ui-check.sh`) keeps the names of the UI files Claude edited in a small file in Stash's private folder (`~/Library/Application Support/Stash/agent-setup/ui-check`) until Claude looks or finishes, and never reads what is in them beyond a Swift file's imports. It reads no other files of yours, except Stash's own Agent Screenshots setting.

## License

MIT. The Stash app itself is free and is not part of this repository.
