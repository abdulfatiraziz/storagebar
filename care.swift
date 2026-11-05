// StorageBar one-click care: idle apps to quit, dev caches to clear, restart advice, runaway apps and
// notifications. Every action that changes something is shown first and confirmed by the user in App
// (main.swift); nothing here runs on its own. Apps get a normal quit, never a force quit.
import AppKit
import UserNotifications

// MARK: - Idle apps (1. Free up memory)

/// Remembers when each app was last in front. Only knows about switches since StorageBar started.
final class ActivityTracker {
    private(set) var lastActive: [String: Date] = [:]   // bundle path → last time it was frontmost
    private var current: String?
    let startedAt = Date()

    init() {
        current = NSWorkspace.shared.frontmostApplication?.bundleURL?.path
        if let c = current { lastActive[c] = Date() }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self else { return }
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if let prev = self.current { self.lastActive[prev] = Date() }   // it was in use until now
            self.current = app?.bundleURL?.path
            if let c = self.current { self.lastActive[c] = Date() }
        }
    }

    /// Seconds since the app was last in front (0 if it is in front now).
    func idle(_ bundlePath: String) -> TimeInterval {
        if bundlePath == current { return 0 }
        return Date().timeIntervalSince(lastActive[bundlePath] ?? startedAt)
    }
    func seenSinceLaunch(_ bundlePath: String) -> Bool { lastActive[bundlePath] != nil }
}

struct IdleCandidate {
    var app: AppUsage
    var running: NSRunningApplication
    var idle: TimeInterval
    var suggested: Bool    // pre-ticked: big and idle 30+ minutes
}

let idleQuitAfter: TimeInterval = 30 * 60
let idleQuitMinBytes: Int64 = 300 * 1_048_576

/// Regular apps using 300 MB+, biggest first. Idle 30+ minutes ones are pre-ticked; apps with running
/// Claude Code sessions never are.
func idleCandidates(apps: [AppUsage], tracker: ActivityTracker) -> [IdleCandidate] {
    let running = NSWorkspace.shared.runningApplications
    return apps.compactMap { a -> IdleCandidate? in
        guard let b = a.bundlePath, b != Bundle.main.bundlePath, a.bytes >= idleQuitMinBytes,
              !b.hasPrefix("/System/"), (b as NSString).lastPathComponent != "Finder.app",
              let r = running.first(where: { $0.bundleURL?.path == b && $0.activationPolicy == .regular }) else { return nil }
        let idle = tracker.idle(b)
        return IdleCandidate(app: a, running: r, idle: idle, suggested: idle >= idleQuitAfter && a.claudeSessions == 0)
    }
    .sorted { $0.app.bytes > $1.app.bytes }
}

// MARK: - Dev caches (2. Clear dev caches)

/// One cache, cleared by the tool's own command (or moved to the Trash for Xcode DerivedData).
struct CacheJob {
    var name: String
    var detail: String      // what will run
    var bytes: Int64        // current size; for pnpm, the whole store (prune only removes unused packages)
    var upTo = false
    var run: () -> Bool
}

private func tool(_ name: String) -> String? {
    let p = run("/usr/bin/which", [name], timeout: 10).out.trimmed   // PATH includes toolDirs (scanner.swift)
    return p.isEmpty ? nil : p
}

private func size(_ path: String) -> Int64 {
    guard !path.isEmpty, fm.fileExists(atPath: path) else { return 0 }
    return duSizes([path])[path] ?? 0
}

/// Measures every cache that exists. Slow-ish (du), so call it off the main thread. Changes nothing.
func cacheJobs() -> [CacheJob] {
    var jobs: [CacheJob] = []
    if let brew = tool("brew") {
        let dir = run(brew, ["--cache"], timeout: 30).out.trimmed
        jobs.append(CacheJob(name: "Homebrew downloads", detail: "brew cleanup --prune=all -s", bytes: size(dir),
                             run: { run(brew, ["cleanup", "--prune=all", "-s"], timeout: 600).code == 0 }))
    }
    if let npm = tool("npm") {
        jobs.append(CacheJob(name: "npm cache", detail: "npm cache clean --force", bytes: size("\(home)/.npm/_cacache"),
                             run: { run(npm, ["cache", "clean", "--force"], timeout: 600).code == 0 }))
    }
    if let pnpm = tool("pnpm") {
        let dir = run(pnpm, ["store", "path"], timeout: 30).out.trimmed
        jobs.append(CacheJob(name: "pnpm store (unused packages)", detail: "pnpm store prune", bytes: size(dir), upTo: true,
                             run: { run(pnpm, ["store", "prune"], timeout: 600).code == 0 }))
    }
    if let yarn = tool("yarn") {
        let dir = run(yarn, ["cache", "dir"], timeout: 30).out.trimmed
        jobs.append(CacheJob(name: "Yarn cache", detail: "yarn cache clean", bytes: size(dir),
                             run: { run(yarn, ["cache", "clean"], timeout: 600).code == 0 }))
    }
    if let bun = tool("bun") {
        jobs.append(CacheJob(name: "Bun cache", detail: "bun pm cache rm", bytes: size("\(home)/.bun/install/cache"),
                             run: { run(bun, ["pm", "cache", "rm"], timeout: 600).code == 0 }))
    }
    if let pip = tool("pip3") {
        let dir = run(pip, ["cache", "dir"], timeout: 30).out.trimmed
        jobs.append(CacheJob(name: "pip cache", detail: "pip3 cache purge", bytes: size(dir),
                             run: { run(pip, ["cache", "purge"], timeout: 600).code == 0 }))
    }
    let derived = "\(home)/Library/Developer/Xcode/DerivedData"
    if fm.fileExists(atPath: derived) {
        jobs.append(CacheJob(name: "Xcode DerivedData", detail: "moved to the Trash", bytes: size(derived),
                             run: { (try? fm.trashItem(at: URL(fileURLWithPath: derived), resultingItemURL: nil)) != nil }))
    }
    return jobs.filter { $0.bytes > 0 }.sorted { $0.bytes > $1.bytes }
}

// MARK: - Restart advice (3)

let restartAfterDays = 5.0
let restartSwapBytes: Int64 = 3 * 1_073_741_824

/// Why a restart would help right now, or nil.
func restartReason(_ s: MemStats) -> String? {
    let days = ProcessInfo.processInfo.systemUptime / 86_400
    if days >= restartAfterDays && s.swapUsed >= 1_073_741_824 {
        return "Up \(Int(days)) days with \(fmtMem(s.swapUsed)) in swap. A restart clears it."
    }
    if days >= restartAfterDays { return "Up \(Int(days)) days. A restart clears leftover memory and caches." }
    if s.swapUsed >= restartSwapBytes { return "\(fmtMem(s.swapUsed)) in swap. A restart (or quitting big apps) clears it." }
    return nil
}

/// Asks macOS to restart the normal way: apps can still ask to save, and any app can cancel it.
@discardableResult
func requestRestart() -> Bool {
    var err: NSDictionary?
    NSAppleScript(source: "tell application \"loginwindow\" to «event aevtrrst»")?.executeAndReturnError(&err)
    return err == nil
}

// MARK: - Runaway apps (5)

let runawayCPU = 80.0                 // percent of one core
let runawayAfter: TimeInterval = 10 * 60

/// Tracks how long each app has stayed above runawayCPU. Fed by every process sample.
final class RunawayTracker {
    private(set) var busySince: [String: Date] = [:]

    func update(_ apps: [AppUsage]) {
        let now = Date()
        var next: [String: Date] = [:]
        for a in apps where a.cpu >= runawayCPU && a.name != "StorageBar" {
            next[a.name] = busySince[a.name] ?? now
        }
        busySince = next
    }

    /// Apps busy for runawayAfter or longer, longest first.
    func runaways(_ apps: [AppUsage]) -> [(app: AppUsage, since: Date)] {
        let now = Date()
        return apps.compactMap { a in
            busySince[a.name].flatMap { now.timeIntervalSince($0) >= runawayAfter ? (a, $0) : nil }
        }
        .sorted { $0.since < $1.since }
    }
}

// MARK: - Notifications (6)

/// One notification per problem: sent when it starts, not again until it has cleared, and at most once
/// every 6 hours per kind. Turn off with `defaults write com.abdulfatiraziz.storagebar notifications -bool false`.
final class Notifier {
    private var active = Set<String>()
    private var lastSent: [String: Date] = [:]
    private var asked = false
    var enabled: Bool { UserDefaults.standard.object(forKey: "notifications") as? Bool ?? true }

    func update(_ key: String, when condition: Bool, title: String, body: @autoclosure () -> String) {
        guard condition else { active.remove(key); return }
        guard !active.contains(key) else { return }
        active.insert(key)
        guard enabled, Date().timeIntervalSince(lastSent[key] ?? .distantPast) > 6 * 3600 else { return }
        lastSent[key] = Date()
        send(title: title, body: body())
    }

    /// Forgets problems with these key prefixes that are no longer happening, so they can notify again later.
    func clear(prefixes: [String], except keep: Set<String>) {
        active = active.filter { k in keep.contains(k) || !prefixes.contains { k.hasPrefix($0) } }
    }

    private func send(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        let post = {
            let c = UNMutableNotificationContent()
            c.title = title
            c.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
        if asked { post(); return }
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            self.asked = true
            if granted { post() }
        }
    }
}
