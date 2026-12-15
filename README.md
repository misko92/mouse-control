# Mouse Control

A small macOS menu bar app (Swift/SwiftUI, no dependencies) that makes a regular mouse nicer on a Mac.
Built for a Logitech MX Anywhere 3, works with most mice.

**Scrolling**
- Reverse the mouse wheel independently of the trackpad
- Smooth, eased scrolling with speed and glide controls; free-spin wheels are detected so flicks don't overshoot
- Shift + scroll, or hold a side button + scroll, for horizontal scrolling

**Side buttons**
- Back / Forward by default; or Mission Control, App Exposé, Show Desktop, Launchpad, switch desktops, middle click, or any keyboard shortcut
- Hold a side button and move: up = Mission Control, down = App Exposé, left/right = switch desktops

**Pointer**
- Acceleration: system default, flat, or custom strength (restored on quit)

**Battery**
- Shows the battery level of Logitech mice (Bluetooth or receiver) in the menu bar, with a charging indicator

**Updates**
- Checks `dist/latest.json` in this repo and installs new versions in place. Updates are only installed if
  they're signed with the same certificate as the running app.

## Install
Download [`MouseControl.zip`](https://raw.githubusercontent.com/misko92/mouse-control/main/dist/MouseControl.zip), unzip, drag to Applications, open it.
macOS will say it can't verify the developer: go to System Settings → Privacy & Security → **Open Anyway** (once).
Then allow it under Privacy & Security → **Accessibility** (and Input Monitoring if asked).

## Build from source
Requires Xcode or the Command Line Tools, macOS 13+.

    ./setup-signing.command   # once: creates a local signing certificate so permissions survive rebuilds
    ./build.command           # builds, zips, and relaunches the app

`fix-permissions.command` clears stale Accessibility entries if the app keeps asking for access.
