# Work Tracker

A small time tracker for any app you work in (macOS and Windows). It counts **real work** only: the app is in front **and** you touched the keyboard or mouse in the last 3 minutes. An open-but-idle editor does not count. Nothing is tracked by default: you pick the apps (and websites) with `+`.

<p>
<img src="docs/day-dark.png" width="230"> <img src="docs/week-dark.png" width="230"> <img src="docs/hover-dark.png" width="230">
</p>
<sub>Screenshots use demo data.</sub>

## What it does

- **Sessions, not noise.** Work in one app is grouped into sessions (a new one starts after a 30-minute break). Open a session to see exact from–to times. Short detours (a tutorial in Chrome, a reply in Slack) up to 10 minutes stay inside the session.
- **Today / Week / Month**, light and dark theme. Hover a day to see how it split between apps: *After Effects 97% · 2h 03m, Premiere 3% · 4m*.
- **Any app or website.** `+` → *App* picks any app; `+` → *Website* tracks a domain (`youtube.com`, `frame.io`). Rename, recolour, icons are taken from the app or site itself. Different versions are one app (After Effects 2025 / 2026 / Beta).
- **Starts by itself** at every login, survives reboots. Own window and own icon, no browser tabs.
- **Light:** a 5-second check with near-zero CPU. Everything is stored locally.

## Install

**macOS 11+**

```bash
cd work-tracker && ./install.sh
```

Installs to `~/.worktracker` and `~/Applications/Work Tracker.app`, starts the agent at login and opens the window. For the native window and the `+` button you need Xcode Command Line Tools (`xcode-select --install`); without them the app opens as a Chrome app window. If macOS says the app can't be opened: System Settings → Privacy & Security → *Open Anyway* (the app is not notarized).
For website tracking macOS asks once to let the tracker read your browser's address bar (Chrome, Brave, Edge, Arc, Safari…).

**Windows 10/11**

Double-click `windows\install.bat` (or `powershell -ExecutionPolicy Bypass -File windows\install.ps1`). No admin rights needed. The window is an Edge/Chrome app window. Websites are read from the browser's address bar (Chrome, Edge, Brave, Firefox…).

> The Windows version is new and was written without a Windows machine to run it on: the session logic is checked against the Mac build and the agent, server and page are tested end to end, but the calls into Windows itself (active window, file dialog, icons, address bar) are not tested on a real PC. If something does not work, `%USERPROFILE%\.worktracker\agent-error.log` says why.

Uninstall: `./uninstall.sh` (Mac) or `windows\uninstall.ps1`. Your data stays in `~/.worktracker` until you delete that folder.

## Privacy

Every 5 seconds the tracker writes one line to `~/.worktracker/log/<day>.log`: time, seconds since your last input, and the **name of the frontmost app**. Nothing else: no window titles, no keystrokes, no screenshots, no network, no account.

Websites: only if you add one, and only while a browser is in front, the tracker reads the active tab's address, checks it against the domains **you** added and throws it away. Only a matching domain is logged; every other page leaves no trace. Private windows are skipped. Adding a site makes one request to that site to fetch its icon.

## How it works

```
tracker.sh (Mac) / agent (Windows)   every 5 s: log line per above
build.sh (Mac) / core.cs (Windows)   turns logs + apps.conf into sessions -> data.js
index.html                           the whole UI (vanilla JS, no dependencies)
WorkTracker.swift                    native Mac window (WKWebView), "+" dialog, icons
windows/src/*.cs, *.ps1              Windows agent: logger, local page server (127.0.0.1 only), launcher
```

`~/.worktracker/apps.conf` is one tracked app per line: `label|names it is recognised by (~ separated, a name starting with @ is a website)|color|icon`. Edit it by hand or through the UI.

## License

PolyForm Shield 1.0.0: free to use and modify, including for your paid work; you may not resell it or build a competing product from it. See `LICENSE`.
