# Roblox Account Manager for Mac

A native macOS app (SwiftUI) for saving several Roblox accounts, joining games with one click, and running more than one account at the same time.

It reads and writes the same `AccountData.json` format as the Windows Roblox Account Manager by ic3w0lf22 (its unencrypted mode), so accounts can move between the two. This is an unofficial tool, not made by or affiliated with Roblox.

## Features

- **Accounts:** add them by signing in, pasting `.ROBLOSECURITY` cookies, or importing an `AccountData.json` from the Windows manager.
- **Joining:** join by Place ID, Job ID, private server link, or by following a user. Optionally join a random non-full server.
- **Multiple accounts at once:** each account runs in its own copy of Roblox (an APFS clone with its own bundle ID), so the copies don't close each other. Your own Roblox (for example joined from the website) can run alongside them.
- **Fast rejoins:** an account whose copy is already signed in joins without signing in again. New sign-ins are spaced out to avoid Roblox's rate limit (HTTP 429).
- **Per-account options:** max FPS (cap or unlock), Low Graphics (quality 1, uses less RAM), and a RAM warning or auto-close limit.
- **Roblox updates:** Roblox's updater is paused while the app is open (an update closes every Roblox window). An **Update Roblox** button checks for and installs new versions.
- **Kick alerts:** a beep and the reason when an account gets kicked or loses connection.
- **No Keychain:** accounts are stored only in a local JSON file, and Roblox copies run in a sandbox that blocks Keychain access, so there are no Keychain password prompts.
- **Look:** a dark, Windows-style layout with an editable theme.

## Requirements

- macOS 14 (Sonoma) or newer, on Apple Silicon or Intel.
- Roblox installed from [roblox.com/download](https://www.roblox.com/download).
- To build: Xcode or the Command Line Tools (`xcode-select --install`). No Xcode project is needed.

## Build

```bash
./build.sh
```

This compiles the app with `swiftc`, signs it ad hoc, and installs it to `/Applications/Roblox Account Manager.app`. Quit the app first if it's running.

To make a shareable zip (a universal Apple Silicon + Intel app plus a ReadMe) in `../Share`:

```bash
./package.sh
```

The first time you open a build that you downloaded rather than built yourself, macOS checks it. Right-click the app and choose **Open**, or allow it in **System Settings → Privacy & Security**.

## Tests

```bash
./test.sh
```

Compiles the app's sources with `Tests/main.swift` and runs the checks. It doesn't launch Roblox, use the network, or touch your saved accounts. GitHub Actions runs it on every pull request.

## How it works

| Piece | File |
| --- | --- |
| Account list, joining, settings prompts | `AccountStore.swift`, `MainView.swift` |
| `AccountData.json` load/save (Windows-compatible) | `Storage.swift` |
| Roblox web API (auth tickets, servers, thumbnails) | `RobloxAPI.swift` |
| Launching Roblox, game links | `Launcher.swift` |
| Per-account Roblox copies | `RobloxCopies.swift` |
| Reading Roblox's logs (join result, disconnect reason) | `RobloxLog.swift` |
| RAM monitor, process tracking | `RamMonitor.swift` |
| FPS cap and Low Graphics | `FpsCap.swift` |
| Updater pause and Update Roblox | `UpdaterGuard.swift` |
| Sign-in web view | `WebViews.swift` |

Some details:

- **FPS and graphics:** these are set by writing `FramerateCap` and the graphics quality keys into Roblox's `GlobalBasicSettings_*.xml` just before an account launches. Roblox reads that file once at startup. Your own values are put back right after.
- **Copies:** each copy is a clone of `Roblox.app` without the updater or URL handler, re-signed ad hoc. They're rebuilt automatically when Roblox updates.
- **Already signed-in copies:** these join by receiving a `roblox://` link as an Apple Event, so macOS asks once per copy for permission to control it.

## Data and safety

- Accounts are saved only on your Mac, in `~/Library/Application Support/Roblox Account Manager/AccountData.json`.
- That file holds your login cookies in plain text. Anyone with it can sign in to your accounts, so never share it or commit it.
- The app only talks to Roblox's own servers.
- Use at your own risk.
