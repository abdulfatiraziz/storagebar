// StorageBar battery monitor: charge, health, charger, power draw, heat and apps keeping the Mac awake.
// Read-only. Live numbers come from public IOKit APIs (IOPowerSources, the AppleSmartBattery registry entry,
// IOPMCopyAssertionsByProcess); Apple's own "Maximum Capacity" figure is read from system_profiler a few
// times a day, because macOS doesn't publish it anywhere else.
import AppKit
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

// MARK: - Model

enum Heat: Int {
    case nominal = 0, fair, serious, critical
    init(_ s: ProcessInfo.ThermalState) {
        switch s { case .nominal: self = .nominal; case .fair: self = .fair; case .serious: self = .serious
                   case .critical: self = .critical; @unknown default: self = .nominal }
    }
    var label: String { ["Normal", "Warm", "Hot", "Very hot"][rawValue] }
    var note: String {
        ["Full speed", "Slightly slowed", "Slowed to cool down", "Heavily slowed"][rawValue]
    }
}

struct BatteryStats {
    var present = false
    var percent = 0
    var charging = false
    var pluggedIn = false
    var fullyCharged = false
    var paused = false                 // plugged in but not charging below full: Optimized Charging or a limit
    var minutesToEmpty: Int?           // nil while macOS is still estimating
    var minutesToFull: Int?
    var cycles = 0
    var designCycles = 1000
    var designMah = 0
    var fullMah = 0                    // what a full charge holds now
    var appleHealth: Int?              // "Maximum Capacity" as System Settings shows it
    var condition: String?             // "Normal", "Service Recommended", …
    var adapterWatts: Int?
    var adapterName: String?
    var systemWatts: Double?           // the whole Mac's power draw right now
    var lowPowerMode = false
    var heat = Heat.nominal

    /// Health from the battery itself when Apple's figure isn't available yet.
    var health: Int? { appleHealth ?? (designMah > 0 && fullMah > 0 ? min(100, fullMah * 100 / designMah) : nil) }
    var conditionOK: Bool { condition.map { $0.lowercased() == "normal" } ?? true }

    var statusLine: String {
        if !present { return pluggedIn ? "Desktop Mac on mains power" : "No battery found" }
        if fullyCharged && pluggedIn { return "Fully charged · plugged in" }
        if charging { return "Charging" + (minutesToFull.map { " · \(hm($0)) to full" } ?? "") }
        if paused { return "Plugged in · holding at \(percent)% to protect the battery" }
        if pluggedIn { return "Plugged in" }
        return "On battery" + (minutesToEmpty.map { " · \(hm($0)) left" } ?? " · estimating time left")
    }
}

func hm(_ minutes: Int) -> String { minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min" }

func durationText(_ seconds: TimeInterval) -> String {
    let m = Int(seconds / 60)
    if m < 1 { return "under a minute" }
    if m < 60 { return "\(m) min" }
    let h = m / 60
    return h >= 24 ? "\(h / 24) d \(h % 24) h" : "\(h) h \(m % 60) min"
}

/// An app holding a power assertion that stops the Mac from sleeping.
struct SleepBlocker: Identifiable {
    var app: String
    var bundlePath: String?
    var since: Date
    var what: String          // "Stops idle sleep" / "Keeps the display on"
    var reason: String        // the assertion's own name, e.g. "Electron" or "Playing audio"
    var id: String { app + what }
}

struct ChargePoint: Codable, Identifiable {
    var date: Date
    var percent: Int
    var plugged: Bool
    var id: Date { date }
}

// MARK: - Reading

private func registry() -> [String: Any] {
    let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    guard svc != 0 else { return [:] }
    defer { IOObjectRelease(svc) }
    var props: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return [:] }
    return props?.takeRetainedValue() as? [String: Any] ?? [:]
}

func readBattery() -> BatteryStats {
    var b = BatteryStats()
    b.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    b.heat = Heat(ProcessInfo.processInfo.thermalState)

    let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    let sources = IOPSCopyPowerSourcesList(info).takeRetainedValue() as Array
    for ps in sources {
        guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
              d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
        b.present = d[kIOPSIsPresentKey] as? Bool ?? true
        let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0
        let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
        b.percent = max > 0 ? cur * 100 / max : cur
        b.charging = d[kIOPSIsChargingKey] as? Bool ?? false
        b.pluggedIn = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        b.fullyCharged = d[kIOPSIsChargedKey] as? Bool ?? false
        if let t = d[kIOPSTimeToEmptyKey] as? Int, t > 0 { b.minutesToEmpty = t }
        if let t = d[kIOPSTimeToFullChargeKey] as? Int, t > 0 { b.minutesToFull = t }
    }
    if !b.present { b.pluggedIn = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? == kIOPMACPowerKey }

    let r = registry()
    b.cycles = r["CycleCount"] as? Int ?? 0
    b.designCycles = r["DesignCycleCount9C"] as? Int ?? 1000
    if let d = r["BatteryData"] as? [String: Any] {
        b.designMah = d["DesignCapacity"] as? Int ?? 0
        b.fullMah = d["NominalChargeCapacity"] as? Int ?? d["FullChargeCapacity"] as? Int ?? 0
    }
    if b.pluggedIn, !b.charging, !b.fullyCharged, b.percent < 100,
       let c = r["ChargerData"] as? [String: Any], (c["NotChargingReason"] as? Int ?? 0) != 0 {
        b.paused = true
    }
    if let t = r["PowerTelemetryData"] as? [String: Any], let mw = t["SystemLoad"] as? Int, mw > 0 {
        b.systemWatts = Double(mw) / 1000
    }
    if b.pluggedIn, let a = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
        b.adapterWatts = a[kIOPSPowerAdapterWattsKey] as? Int
        b.adapterName = a["Name"] as? String
    }
    return b
}

/// Apps (not macOS itself) that currently keep the Mac awake or the display on.
func readSleepBlockers() -> [SleepBlocker] {
    var ref: Unmanaged<CFDictionary>?
    guard IOPMCopyAssertionsByProcess(&ref) == kIOReturnSuccess,
          let byPid = ref?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
    let display: Set<String> = ["PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion"]
    let system: Set<String> = ["PreventUserIdleSystemSleep", "NoIdleSleepAssertion", "PreventSystemSleep"]
    var out: [String: SleepBlocker] = [:]
    for (pidNum, list) in byPid {
        let pid = pidNum.int32Value
        // Only real apps: macOS's own holders (powerd, WindowServer, coreaudiod) aren't something the user can change.
        guard let app = NSRunningApplication(processIdentifier: pid), let bundle = app.bundleURL?.path,
              !bundle.hasPrefix("/System/") else { continue }
        let name = app.localizedName ?? ((bundle as NSString).lastPathComponent as NSString).deletingPathExtension
        for a in list {
            guard let type = a["AssertType"] as? String, display.contains(type) || system.contains(type) else { continue }
            let since = a["AssertStartWhen"] as? Date ?? Date()
            let what = display.contains(type) ? "Keeps the display on" : "Stops the Mac from sleeping"
            let key = name + what
            if let existing = out[key], existing.since <= since { continue }
            out[key] = SleepBlocker(app: name, bundlePath: bundle, since: since, what: what,
                                    reason: a["AssertName"] as? String ?? "")
        }
    }
    return out.values.sorted { $0.since < $1.since }
}

/// Apple's "Maximum Capacity" and "Condition", as System Settings → Battery shows them.
func readAppleHealth() -> (health: Int?, condition: String?) {
    let out = run("/usr/sbin/system_profiler", ["SPPowerDataType"], timeout: 20).out
    var health: Int?
    var condition: String?
    for line in lines(out) {
        let t = line.trimmed
        if t.hasPrefix("Maximum Capacity:") { health = Int(String(t.dropFirst(17)).trimmed.replacingOccurrences(of: "%", with: "")) }
        if t.hasPrefix("Condition:") { condition = String(t.dropFirst(10)).trimmed }
    }
    return (health, condition)
}

// MARK: - Store

let chargeHistoryURL = historyURL.deletingLastPathComponent().appendingPathComponent("battery-history.json")

final class BatteryStore: ObservableObject {
    @Published var stats = readBattery()
    @Published var blockers: [SleepBlocker] = []
    @Published var history: [ChargePoint] = []

    private var healthAt = Date.distantPast
    private var health: (Int?, String?) = (nil, nil)
    private let queue = DispatchQueue(label: "storagebar.battery", qos: .utility)

    var hasBattery: Bool { stats.present }
    /// 0 = fine, 1 = amber (warm, low on battery), 2 = red (hot, or the battery needs service).
    var alertLevel: Int {
        let s = stats
        if s.heat.rawValue >= Heat.serious.rawValue || (s.present && !s.conditionOK) { return 2 }
        if s.heat == .fair || (s.present && !s.pluggedIn && s.percent <= 15) { return 1 }
        return 0
    }

    init() {
        if let data = try? Data(contentsOf: chargeHistoryURL),
           let saved = try? JSONDecoder().decode([ChargePoint].self, from: data) { history = saved }
    }

    /// Cheap: a few IOKit reads. Runs every 3 s while the Battery tab is open.
    func refresh() {
        var s = readBattery()
        s.appleHealth = health.0
        s.condition = health.1
        stats = s
        blockers = readSleepBlockers()
        record()
        // Apple's health figure changes over weeks; read it at most every 6 hours, off the main thread.
        if Date().timeIntervalSince(healthAt) > 6 * 3600 {
            healthAt = Date()
            queue.async {
                let h = readAppleHealth()
                DispatchQueue.main.async {
                    self.health = h
                    self.stats.appleHealth = h.health
                    self.stats.condition = h.condition
                }
            }
        }
    }

    /// Background: one charge point every 5 minutes, a day and a half kept.
    func record() {
        guard stats.present else { return }
        if history.last.map({ Date().timeIntervalSince($0.date) >= 300 }) ?? true {
            history.append(ChargePoint(date: Date(), percent: stats.percent, plugged: stats.pluggedIn))
            history.removeAll { Date().timeIntervalSince($0.date) > 36 * 3600 }
            if let data = try? JSONEncoder().encode(history) { try? data.write(to: chargeHistoryURL) }
        }
    }

    func backgroundTick() {
        stats = { var s = readBattery(); s.appleHealth = health.0; s.condition = health.1; return s }()
        record()
    }

    /// Synchronous version for --battery and --snapshot.
    func refreshNow() {
        health = readAppleHealth()
        healthAt = Date()
        refresh()
    }
}
