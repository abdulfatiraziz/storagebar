<div align="center">

<img src="docs/banner.png" alt="StorageBar: a free, open-source macOS menu bar app that shows what is using your Mac's disk space" width="100%">

# StorageBar: free macOS disk space analyzer for developers

**See what's eating your Mac's storage, right from the menu bar.** StorageBar breaks your disk down into git worktrees, `node_modules`, caches, dev tools and AI CLIs, apps, media and macOS "System Data". It also cleans up finished Claude Code and Codex worktrees safely, after asking you.

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-black?logo=apple)](#install)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](https://swift.org)
[![SwiftUI](https://img.shields.io/badge/UI-SwiftUI%20%2B%20Swift%20Charts-0A84FF)](#how-it-works)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
[![Free](https://img.shields.io/badge/price-free-brightgreen)](#install)

</div>

---

## Why StorageBar?

If you write code on a Mac with a 256 GB or 512 GB disk, you know this one: **"Your disk is almost full"**, and Storage Settings just says *System Data: 60 GB* and *Developer: 40 GB*.

The space usually goes to things that general disk cleaners don't understand:

- **Git worktrees** that AI coding agents (Claude Code, Codex, Cursor) create per task. Each is a full copy of your repo, often with its own `node_modules`, so 1 GB+ each.
- **`node_modules`** in every project and every worktree.
- **Package-manager and app caches**: npm, pnpm, Homebrew, pip, Chrome, Slack, Notion.
- **AI CLI and dev-tool folders**: `~/.claude`, `~/.codex`, `~/.gemini`, `~/.local`, virtualenvs.
- **Swap** quietly using 10 GB+ when memory runs low.

StorageBar shows all of it in one glance and keeps the number in your menu bar, so you notice *before* the disk fills up.

## Features

| | |
|---|---|
| 💾 **Free space in the menu bar** | Always visible. Turns **red under 20 GB**. |
| 🍩 **Donut chart and capacity bar** | Every category in its own color, built with Swift Charts. |
| 🌳 **Git worktree tracking** | Finds every worktree in your code folders and shows its size and status: merged, pushed, local-only commits, or uncommitted changes. |
| 🧹 **Safe one-click cleanup** | Removes only worktrees that are **clean and already merged or pushed** and that no app or terminal is using. Asks first. Branches and commits are kept. |
| 📦 **`node_modules` finder** | Every `node_modules` folder across your projects, biggest first. |
| 🗄️ **Caches, app data, dev tools** | Top folders in each category. Click any item to open it in Finder. |
| 🎬 **Media finder** | Videos and audio over 10 MB, found instantly through Spotlight. |
| 🍎 **Explains "System Data"** | Splits macOS, swap and system data out from your own files. |
| 📈 **Free-space history** | A 7-day trend line, so you can see what filled the disk and when. |
| 🧠 **Memory tab** | RAM used vs total, memory pressure (normal / warning / critical, like Activity Monitor), compressed memory, swap, and swap-ins/outs since boot, live every 3 s while open. |
| 📊 **Top apps by RAM** | Helpers and renderers grouped under their app (every Chrome Helper counts as Chrome), with CPU %. Also counts open Claude Code sessions and nudges you to archive finished ones. |
| 🚨 **Freeze warnings** | The menu bar icon turns into an amber memory chip when pressure is high or swap passes 2 GB, and red when pressure is critical. Shows this week's out-of-memory (Jetsam) events and disk-write / CPU reports for Chrome, Claude, Slack and WindowServer. |
| 🔋 **Battery tab** | Charge and time left, Apple's battery health and condition, charge cycles, what the whole Mac is drawing in watts, charger wattage, heat (normal / warm / hot), which apps are keeping the Mac awake and for how long, the busiest apps, and a 24-hour charge chart. Shows when Optimized Charging is holding the battery at 80%. |
| 🩺 **Health tab** | The last 7 days at a glance: out-of-memory events, hours of high memory pressure, peak swap, lowest free disk, which apps kept the Mac awake and for how long, apps stuck at high CPU, time spent hot, peak Claude Code sessions and battery health. Plus every launch agent and daemon outside macOS that starts with your Mac. |
| 🪄 **One-click care** | **Free up memory** quits big apps you haven't used for 30+ minutes (you tick which). **Clear dev caches** runs `brew cleanup`, `npm cache clean`, `pnpm store prune`, `yarn cache clean`, `bun pm cache rm` and `pip3 cache purge`, and moves Xcode DerivedData to the Trash. **Restart** appears after 5 days of uptime or 3 GB of swap. Every action shows what it will do and asks first; apps always get a normal quit, never a force quit. |
| 🔔 **Notifications** | One macOS notification when memory goes critical, the disk drops under 20 GB, the Mac gets hot, an app keeps it awake on battery for over an hour, or an app stays above 80% CPU for 10 minutes. Never repeated while the problem lasts, at most once every 6 hours each. |
| 🔄 **Background rescans** | A full scan every 30 minutes, about 90 seconds at low priority. Free space updates every minute. |
| 🔒 **Private** | Runs fully offline. No analytics, no network, no account. |

<p align="center">
  <img src="docs/screenshot-light.png" alt="StorageBar panel in light mode: free space, donut chart and storage categories" width="380">
  &nbsp;&nbsp;
  <img src="docs/screenshot-dark.png" alt="StorageBar panel in dark mode showing worktrees, caches, apps and System Data sizes" width="380">
</p>

## Install

StorageBar is a single native Swift app with no dependencies. You don't need Xcode, only Apple's free Command Line Tools.

```bash
xcode-select --install          # once, if you don't have the Command Line Tools yet
git clone https://github.com/abdulfatiraziz/storagebar.git
cd storagebar
./install.sh                    # builds, installs to ~/Applications and starts at login
```

The drive icon with your free space appears in the menu bar. Click it to open the panel.

**Prefer a download?** Grab `StorageBar.zip` from [Releases](https://github.com/abdulfatiraziz/storagebar/releases), unzip it and move `StorageBar.app` to `~/Applications`. The app isn't notarized, so the first time you open it, right-click it and choose **Open**.

**Uninstall:** `./uninstall.sh` removes the app, the login item and the saved history.

## Usage

- **Click the menu bar item** to open the panel. Click a category to see its biggest folders, and click a folder to open it in Finder.
- **Clean worktrees** fetches from your remotes, re-checks every worktree and shows exactly what it will remove before doing anything. It uses plain `git worktree remove` (never `--force`), so git itself refuses anything with changes.
- **Trash size:** macOS only lets apps read the Trash with Full Disk Access. Add StorageBar under *System Settings → Privacy & Security → Full Disk Access* to see it.
- **Your code folders:** by default StorageBar looks in `~/Developer`, `~/Projects`, `~/code`, `~/src`, `~/dev`, `~/repos`, `~/GitHub` and `~/work`. Change the list with:

  ```bash
  defaults write com.abdulfatiraziz.storagebar devRoots -array Developer Projects Work
  ```

- **Memory tab:** switch with the Disk / Memory tabs at the top. Hover an app to quit it; StorageBar asks first and sends a normal quit (never a force quit), so the app can still ask you to save. Click an event to open its report in Console. Change the swap warning level with:

  ```bash
  defaults write com.abdulfatiraziz.storagebar swapWarnGB -float 3
  ```

- **Battery tab:** Battery Settings opens System Settings → Battery. Hover a "keeping your Mac awake" row to see why the app is holding it, or to quit it (asks first).
- **Health tab:** click a startup item to show its file in Finder; **Login Items…** opens System Settings, where you can turn background items off.
- **Notifications:** macOS asks once whether StorageBar may notify you. Turn them off with `defaults write com.abdulfatiraziz.storagebar notifications -bool false`.
- **From the terminal:** `~/Applications/StorageBar.app/Contents/MacOS/StorageBar --report` prints a disk scan, `--memory` prints the memory numbers and top apps, `--battery` prints battery, power and heat, `--cleanup-plan` measures the dev caches without clearing anything, and `--startup` lists startup items and restart advice.

## How it works

| Category | How it's measured |
|---|---|
| Worktrees | `git worktree list` for every repo under your code folders, then `du`. Status comes from `git status`, `merge-base --is-ancestor` and `branch -r --contains`. |
| node_modules | `find -x … -name node_modules -prune`. Folders inside worktrees are counted under Worktrees. |
| Caches | `~/Library/Caches`, `~/.npm`, `~/.cache`, pnpm, bun, Gradle, CocoaPods. |
| Media | Spotlight (`mdfind`) for audio and video files over 10 MB. |
| macOS | APFS system, Preboot, Recovery and Update volumes. |
| System data | Whatever is left: snapshots, logs, and files apps aren't allowed to read. |

| Memory | `host_statistics64` (app, wired, compressed, cached, swap-ins/outs), `sysctl vm.swapusage` and `kern.memorystatus_vm_pressure_level`, plus a memory-pressure dispatch source so the bar reacts at once. |
| Top apps | `proc_listallpids` + `proc_pid_rusage` (physical footprint, the same "Memory" Activity Monitor shows, and CPU time). Each process is grouped under its `.app`, or under the nearest parent app, so MCP servers and shells started by Claude Code count as Claude. Only your own processes are readable, so system daemons aren't listed. |
| Battery | `IOPSCopyPowerSourcesInfo` (charge, charging, time left), the `AppleSmartBattery` registry entry (cycles, capacity in mAh, whole-Mac power draw, Optimized Charging hold), `IOPSCopyExternalPowerAdapterDetails` (charger), `ProcessInfo.thermalState` (heat) and `IOPMCopyAssertionsByProcess` (apps keeping the Mac awake). Apple's "Maximum Capacity" and "Condition" come from `system_profiler SPPowerDataType`, at most every 6 hours, so they match System Settings. |
| Weekly health | A once-a-minute background check adds to one small record per day (`health-log.json`, 8 days kept). |
| Startup items | Launch agents and daemons in `~/Library/LaunchAgents`, `/Library/LaunchAgents` and `/Library/LaunchDaemons`, outside `com.apple.*`. Login items you add in System Settings aren't readable by apps, so the tab links there. |
| Out-of-memory events | `JetsamEvent-*.ips` and `.diag` files in `/Library/Logs/DiagnosticReports` from the last 7 days. Each file is parsed once. |

Memory is read with kernel calls, not by running `top` or `ps`: a background check every 15 seconds for the menu bar, and the full process list every 3 seconds only while the Memory tab is open (about 7 ms each time). The memory monitor only reads; it never quits or kills anything by itself.

Every scan stays on your internal disk (`du -x`, `find -x`), skips network mounts such as `~/OrbStack`, and times out any folder stuck behind a privacy prompt, so a scan never hangs.

## FAQ

**How do I find out what is taking up space on my Mac?**
Install StorageBar and click the menu bar item. It sorts everything on the disk into categories and lists the biggest folders in each.

**What is "System Data" on a Mac, and why is it so big?**
It's the space Storage Settings can't put in another category: caches, logs, swap, local snapshots, developer files and app data. StorageBar splits it into macOS, swap, caches, dev tools, app data and true system data, so you can see which part you can actually clear.

**How do I delete `node_modules` folders on a Mac to free up space?**
Open *node_modules* in StorageBar to see every folder sorted by size, then delete the ones you don't need. `npm install` or `pnpm install` brings them back.

**Claude Code / Codex worktrees are filling up my disk. How do I clean them up?**
Click **Clean** in StorageBar. It removes only worktrees whose work is already merged or pushed, that have no uncommitted changes, and that no session is using.

**Is StorageBar a free alternative to DaisyDisk, CleanMyMac, GrandPerspective or OmniDiskSweeper?**
For developers, yes. It's free and open source, and it understands git worktrees, `node_modules` and dev caches, which general-purpose disk tools don't. It never deletes anything without asking.

**Why does my Mac freeze for a second when I switch apps?**
Usually RAM. When memory pressure is high, macOS compresses and swaps memory to disk, and the app you switch to has to be read back first. The Memory tab shows the pressure, how much was swapped since boot, which apps (Chrome, Electron apps, Claude Code sessions) use the most, and whether macOS had to close apps for memory this week.

**Does it send any data anywhere?**
No. It has no network code except the `git fetch` you trigger when cleaning worktrees.

## Build from source

```bash
./build.sh                                   # compile with swiftc and launch
swift tools/make-icon.swift docs/icon.png    # re-render the app icon
```

Project layout: `scanner.swift` (disk measuring), `memory.swift` (RAM, pressure, processes, diagnostic reports), `memorypanel.swift` (Memory tab), `battery.swift` (battery, charger, heat, sleep blockers), `batterypanel.swift` (Battery tab), `care.swift` (one-click actions, runaway apps, notifications), `health.swift` and `healthpanel.swift` (weekly log, startup items, Health tab), `main.swift` (menu bar app and SwiftUI panel), `tools/` (icon and banner renderers).

## Contributing

Issues and pull requests are welcome, especially new cache locations, other package managers (Yarn, Cargo, Go, Xcode DerivedData) and translations.

## License

[MIT](LICENSE) © [Abdul Fatir Aziz](https://github.com/abdulfatiraziz)

<sub>Keywords: mac disk space analyzer, macOS storage cleaner, menu bar disk usage, free up space on Mac, System Data too large, delete node_modules mac, git worktree cleanup, Claude Code worktrees, Codex worktrees, developer disk cleanup, SwiftUI menu bar app, open source DaisyDisk alternative, CleanMyMac alternative for developers.</sub>
