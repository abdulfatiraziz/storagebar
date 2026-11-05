// StorageBar weekly health log and startup items.
// The log keeps one small record per day (8 days) built from the once-a-minute background check, so the
// Health tab can say "this week: pressure high for 14 h, swap peaked at 3 GB, Claude kept the Mac awake 40 h".
import AppKit

// MARK: - Weekly log (7)

struct DayStats: Codable {
    var day: String                       // yyyy-MM-dd, local time
    var minutes = 0                       // minutes recorded (the Mac was awake and StorageBar running)
    var pressureMinutes = 0               // memory pressure warning or critical
    var criticalMinutes = 0
    var hotMinutes = 0                    // heat serious or critical
    var maxSwap: Int64 = 0
    var minFree: Int64 = .max             // free disk space
    var maxClaudeSessions = 0
    var awakeMinutes: [String: Int] = [:] // app → minutes it held the Mac awake
    var runawayMinutes: [String: Int] = [:]
    var batteryHealth: Int?
    var cycles: Int?
}

struct WeekSummary {
    var days = 0
    var since: Date?
    var pressureMinutes = 0
    var criticalMinutes = 0
    var hotMinutes = 0
    var peakSwap: Int64 = 0
    var lowestFree: Int64?
    var peakClaudeSessions = 0
    var awake: [(app: String, minutes: Int)] = []
    var runaway: [(app: String, minutes: Int)] = []
    var healthThen: Int?
    var healthNow: Int?
    var cyclesAdded: Int?
}

let healthLogURL = historyURL.deletingLastPathComponent().appendingPathComponent("health-log.json")

final class HealthLog {
    private(set) var days: [DayStats] = []
    private var dirty = 0
    private let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    init() {
        if let data = try? Data(contentsOf: healthLogURL),
           let saved = try? JSONDecoder().decode([DayStats].self, from: data) { days = saved }
    }

    /// Called once a minute. Saves to disk every 10 minutes.
    func record(mem: MemStats, claudeSessions: Int, free: Int64, bat: BatteryStats,
                blockers: [SleepBlocker], runaways: [String]) {
        let key = dayFormat.string(from: Date())
        if days.last?.day != key { days.append(DayStats(day: key)) }
        var d = days.removeLast()
        d.minutes += 1
        if mem.pressure != .normal { d.pressureMinutes += 1 }
        if mem.pressure == .critical { d.criticalMinutes += 1 }
        if bat.heat.rawValue >= Heat.serious.rawValue { d.hotMinutes += 1 }
        d.maxSwap = max(d.maxSwap, mem.swapUsed)
        if free > 0 { d.minFree = min(d.minFree, free) }
        d.maxClaudeSessions = max(d.maxClaudeSessions, claudeSessions)
        for app in Set(blockers.map(\.app)) { d.awakeMinutes[app, default: 0] += 1 }
        for app in runaways { d.runawayMinutes[app, default: 0] += 1 }
        if bat.present {
            d.batteryHealth = bat.health ?? d.batteryHealth
            d.cycles = bat.cycles > 0 ? bat.cycles : d.cycles
        }
        days.append(d)
        days = Array(days.suffix(8))
        dirty += 1
        if dirty >= 10 { save() }
    }

    func save() {
        dirty = 0
        if let data = try? JSONEncoder().encode(days) { try? data.write(to: healthLogURL) }
    }

    /// The last 7 days (fewer while the log is new).
    func summary() -> WeekSummary {
        let week = Array(days.suffix(7))
        var s = WeekSummary()
        s.days = week.count
        s.since = week.first.flatMap { dayFormat.date(from: $0.day) }
        var awake: [String: Int] = [:]
        var runaway: [String: Int] = [:]
        for d in week {
            s.pressureMinutes += d.pressureMinutes
            s.criticalMinutes += d.criticalMinutes
            s.hotMinutes += d.hotMinutes
            s.peakSwap = max(s.peakSwap, d.maxSwap)
            if d.minFree != .max { s.lowestFree = min(s.lowestFree ?? .max, d.minFree) }
            s.peakClaudeSessions = max(s.peakClaudeSessions, d.maxClaudeSessions)
            for (k, v) in d.awakeMinutes { awake[k, default: 0] += v }
            for (k, v) in d.runawayMinutes { runaway[k, default: 0] += v }
        }
        s.awake = awake.map { ($0.key, $0.value) }.sorted { $0.minutes > $1.minutes }
        s.runaway = runaway.map { ($0.key, $0.value) }.sorted { $0.minutes > $1.minutes }
        s.healthThen = week.first(where: { $0.batteryHealth != nil })?.batteryHealth
        s.healthNow = week.last(where: { $0.batteryHealth != nil })?.batteryHealth
        if let a = week.first(where: { $0.cycles != nil })?.cycles, let b = week.last(where: { $0.cycles != nil })?.cycles {
            s.cyclesAdded = b - a
        }
        return s
    }
}

func hoursText(_ minutes: Int) -> String {
    minutes < 60 ? "\(minutes) min" : minutes < 600 ? String(format: "%.1f h", Double(minutes) / 60) : "\(minutes / 60) h"
}

// MARK: - Startup and background items (8)

struct StartupItem: Identifiable {
    var label: String
    var owner: String          // the app it belongs to, or a readable vendor name
    var bundlePath: String?
    var plist: String
    var scope: String          // "At your login" / "For all users" / "System background"
    var alwaysOn: Bool         // KeepAlive: restarted whenever it stops
    var id: String { plist }
}

/// Launch agents and daemons outside macOS itself. Login items added in System Settings aren't readable
/// by apps, so the Health tab links to that page for them.
func readStartupItems() -> [StartupItem] {
    let dirs: [(String, String)] = [
        ("\(home)/Library/LaunchAgents", "At your login"),
        ("/Library/LaunchAgents", "At every login"),
        ("/Library/LaunchDaemons", "System background"),
    ]
    var out: [StartupItem] = []
    for (dir, scope) in dirs {
        for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where name.hasSuffix(".plist") && !name.hasPrefix("com.apple.") {
            let path = "\(dir)/\(name)"
            let p = NSDictionary(contentsOfFile: path) as? [String: Any] ?? [:]
            let label = p["Label"] as? String ?? String(name.dropLast(6))
            let program = p["Program"] as? String ?? (p["ProgramArguments"] as? [String])?.first ?? ""
            // The app it belongs to: the .app in its program path, or one found from the label's vendor.
            var bundle: String? = program.range(of: ".app/").map { String(program[..<$0.lowerBound]) + ".app" }
            if bundle == nil, let args = p["ProgramArguments"] as? [String] {
                bundle = args.compactMap { a in a.range(of: ".app").map { String(a[..<$0.upperBound]) } }.first
            }
            if let b = bundle, !fm.fileExists(atPath: b) { bundle = nil }
            let owner = bundle.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
                ?? vendorName(label)
            let keepAlive = (p["KeepAlive"] as? Bool) ?? (p["KeepAlive"] is [String: Any])
            out.append(StartupItem(label: label, owner: owner, bundlePath: bundle, plist: path, scope: scope, alwaysOn: keepAlive))
        }
    }
    return out.sorted { ($0.scope, $0.owner) < ($1.scope, $1.owner) }
}

/// "com.google.keystone.agent" → "Google", "us.zoom.ZoomDaemon" → "Zoom".
private func vendorName(_ label: String) -> String {
    let parts = label.split(separator: ".").map(String.init)
    guard parts.count >= 2 else { return label }
    let v = parts[1]
    return v.prefix(1).uppercased() + v.dropFirst()
}
