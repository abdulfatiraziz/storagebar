// StorageBar memory monitor: RAM, memory pressure, swap, top apps and recent out-of-memory events.
// Read-only. Everything comes from public kernel APIs (host_statistics64, sysctl, libproc); nothing shells out.
import AppKit
import Darwin

/// Swap above this turns the menu bar amber. Override with:
///   defaults write com.abdulfatiraziz.storagebar swapWarnGB -float 3
let swapWarnBytes: Int64 = {
    let gb = UserDefaults.standard.double(forKey: "swapWarnGB")
    return Int64((gb > 0 ? gb : 2) * 1_073_741_824)
}()
let claudeSessionHint = 5          // show the "archive finished sessions" hint from this many sessions
let diagnosticsDir = "/Library/Logs/DiagnosticReports"

// MARK: - System-wide numbers

enum Pressure: Int, Comparable {
    case normal = 1, warning = 2, critical = 4
    var label: String {
        switch self { case .normal: "Normal"; case .warning: "Warning"; case .critical: "Critical" }
    }
    static func < (a: Pressure, b: Pressure) -> Bool { a.rawValue < b.rawValue }
}

struct MemStats {
    var total: Int64 = 0
    var app: Int64 = 0            // Activity Monitor "App Memory"
    var wired: Int64 = 0
    var compressed: Int64 = 0
    var cached: Int64 = 0         // "Cached Files": reclaimable at once
    var swapUsed: Int64 = 0
    var swapTotal: Int64 = 0
    var swapins: UInt64 = 0
    var swapouts: UInt64 = 0
    var pressure: Pressure = .normal
    var freePercent = 100         // kern.memorystatus_level, what `memory_pressure` prints
    var used: Int64 { app + wired + compressed }   // "Memory Used" in Activity Monitor
    var swapHigh: Bool { swapUsed > swapWarnBytes }
}

private let hostPort = mach_host_self()
private let pageSize = Int64(getpagesize())

private func sysctlValue<T: BitwiseCopyable>(_ name: String, _ initial: T) -> T? {
    var value = initial
    var size = MemoryLayout<T>.size
    let ok = withUnsafeMutableBytes(of: &value) { sysctlbyname(name, $0.baseAddress, &size, nil, 0) } == 0
    return ok ? value : nil
}

/// Memory sizes in binary units (16 GB, not 17.18 GB), the way Activity Monitor shows them.
func fmtMem(_ bytes: Int64) -> String {
    if bytes <= 0 { return "0 MB" }   // ByteCountFormatter says "Zero KB"
    let f = ByteCountFormatter()
    f.countStyle = .memory
    f.allowedUnits = [.useGB, .useMB]
    return f.string(fromByteCount: bytes)
}

func readMemStats() -> MemStats {
    var s = MemStats()
    s.total = Int64(ProcessInfo.processInfo.physicalMemory)
    var vm = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &vm) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(hostPort, HOST_VM_INFO64, $0, &count) }
    }
    if kr == KERN_SUCCESS {
        s.app = (Int64(vm.internal_page_count) - Int64(vm.purgeable_count)) * pageSize
        s.wired = Int64(vm.wire_count) * pageSize
        s.compressed = Int64(vm.compressor_page_count) * pageSize
        s.cached = (Int64(vm.external_page_count) + Int64(vm.purgeable_count)) * pageSize
        s.swapins = vm.swapins
        s.swapouts = vm.swapouts
    }
    if let swap = sysctlValue("vm.swapusage", xsw_usage()) {
        s.swapUsed = Int64(swap.xsu_used)
        s.swapTotal = Int64(swap.xsu_total)
    }
    if let level = sysctlValue("kern.memorystatus_vm_pressure_level", Int32(1)) {
        s.pressure = level >= 4 ? .critical : level >= 2 ? .warning : .normal
    }
    if let pct = sysctlValue("kern.memorystatus_level", Int32(100)) { s.freePercent = Int(pct) }
    return s
}

// MARK: - Per-app usage

struct AppUsage: Identifiable {
    var name: String
    var bundlePath: String?
    var bytes: Int64 = 0          // sum of phys_footprint, the "Memory" column in Activity Monitor
    var cpu: Double = 0           // percent of one core, like Activity Monitor
    var processes = 0
    var claudeSessions = 0
    var id: String { name }
}

/// Samples every process this user can see and groups helpers, renderers and child processes under their app.
/// Keeps the previous CPU times so the next call can work out CPU %.
final class ProcessSampler {
    private struct Known { var start: UInt64; var path: String; var ppid: pid_t }
    private var known: [pid_t: Known] = [:]
    private var lastCPU: [pid_t: (start: UInt64, ns: UInt64)] = [:]
    private var lastTime: UInt64 = 0
    private let timebase: (numer: UInt64, denom: UInt64) = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return (UInt64(tb.numer), UInt64(max(tb.denom, 1)))
    }()

    static func isClaudeCode(_ path: String) -> Bool {
        path.contains("/Application Support/Claude/claude-code/") && path.hasSuffix("/MacOS/claude")
    }

    /// Outermost .app bundle, so every "Google Chrome Helper (Renderer)" counts as Google Chrome.
    private static func bundle(_ path: String) -> String? {
        if path.contains("/Application Support/Claude/claude-code/") { return "/Applications/Claude.app" }
        guard let r = path.range(of: ".app/") else { return nil }
        return String(path[..<r.lowerBound]) + ".app"
    }

    func sample() -> [AppUsage] {
        var pids = [pid_t](repeating: 0, count: 4096)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        let now = mach_absolute_time()
        let wallNs = lastTime > 0 ? (now - lastTime) * timebase.numer / timebase.denom : 0
        var rows: [(pid: pid_t, bytes: Int64, cpuNs: UInt64, path: String, ppid: pid_t)] = []
        var nextKnown: [pid_t: Known] = [:]
        var nextCPU: [pid_t: (start: UInt64, ns: UInt64)] = [:]
        for pid in pids.prefix(max(0, n)) where pid > 0 {
            var ri = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &ri) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard ok == 0 else { continue }   // other users' processes (root, WindowServer) aren't readable
            let start = ri.ri_proc_start_abstime
            var k = known[pid]
            if k == nil || k!.start != start {
                var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
                let len = proc_pidpath(pid, &buf, UInt32(buf.count))
                var info = proc_bsdshortinfo()
                let got = proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdshortinfo>.size))
                k = Known(start: start, path: len > 0 ? String(cString: buf) : "",
                          ppid: got > 0 ? pid_t(info.pbsi_ppid) : 1)
            }
            nextKnown[pid] = k
            // On Apple silicon rusage times are in mach ticks, not nanoseconds.
            let cpuNs = (ri.ri_user_time + ri.ri_system_time) * timebase.numer / timebase.denom
            nextCPU[pid] = (start, cpuNs)
            var delta: UInt64 = 0
            if let prev = lastCPU[pid], prev.start == start, cpuNs >= prev.ns { delta = cpuNs - prev.ns }
            rows.append((pid, Int64(ri.ri_phys_footprint), delta, k!.path, k!.ppid))
        }
        known = nextKnown
        lastCPU = nextCPU
        lastTime = now

        // Each process belongs to its own .app, or else to the nearest parent that is an app
        // (MCP servers, shells and builds started by Claude Code count as Claude).
        let byPid = Dictionary(uniqueKeysWithValues: rows.map { ($0.pid, $0) })
        func owner(_ pid: pid_t) -> (name: String, bundle: String?) {
            var cur = pid
            for _ in 0..<32 {
                guard let r = byPid[cur] else { break }
                if let b = Self.bundle(r.path) {
                    let name = ((b as NSString).lastPathComponent as NSString).deletingPathExtension
                    return (name, b)
                }
                if r.ppid <= 1 || r.ppid == cur { break }
                cur = r.ppid
            }
            let path = byPid[pid]?.path ?? ""
            return (path.isEmpty ? "pid \(pid)" : (path as NSString).lastPathComponent, nil)
        }
        var groups: [String: AppUsage] = [:]
        for r in rows {
            let o = owner(r.pid)
            var g = groups[o.name] ?? AppUsage(name: o.name, bundlePath: o.bundle)
            g.bytes += r.bytes
            g.processes += 1
            if wallNs > 0 { g.cpu += Double(r.cpuNs) / Double(wallNs) * 100 }
            if Self.isClaudeCode(r.path) { g.claudeSessions += 1 }
            groups[o.name] = g
        }
        return groups.values.sorted { $0.bytes > $1.bytes }
    }
}

// MARK: - Out-of-memory events and resource reports

struct DiagEvent: Identifiable {
    var file: String
    var date: Date
    var title: String      // clean app name: "Claude", "Google Chrome", "WindowServer"
    var detail: String     // "Out of memory · biggest app", "Disk writes · 8.6 GB in 6.0 h", "CPU 55% for 2 min"
    var isJetsam = false
    var id: String { file }
}

/// "Claude Helper (Renderer)" → "Claude", "Google Chrome Helper (Aperitif)" → "Google Chrome".
func cleanAppName(_ process: String) -> String {
    var n = process
    for cut in [" Helper", " (", " Framework"] {
        if let r = n.range(of: cut) { n = String(n[..<r.lowerBound]) }
    }
    return n.isEmpty ? process : n
}

struct Diagnostics {
    var jetsams: [DiagEvent] = []
    var reports: [DiagEvent] = []
    var readable = true
}

/// Apps whose resource reports (.diag) are worth showing. They are the usual suspects for freezes.
let watchedReportApps = ["Google Chrome", "Claude", "Slack", "WindowServer"]

final class DiagnosticsReader {
    private var cache: [String: DiagEvent] = [:]   // report files never change, so parse each once

    func read(days: Double = 7) -> Diagnostics {
        var d = Diagnostics()
        guard let names = try? fm.contentsOfDirectory(atPath: diagnosticsDir) else { d.readable = false; return d }
        let cutoff = Date().addingTimeInterval(-days * 86_400)
        var seen = Set<String>()
        for name in names where !name.hasPrefix(".") {
            let isJetsam = name.hasPrefix("JetsamEvent-") && name.hasSuffix(".ips")
            let isReport = name.hasSuffix(".diag") && watchedReportApps.contains { name.hasPrefix($0) }
            guard isJetsam || isReport else { continue }
            let path = "\(diagnosticsDir)/\(name)"
            guard let mod = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date, mod > cutoff else { continue }
            seen.insert(name)
            let ev = cache[name] ?? (isJetsam ? parseJetsam(path, name, mod) : parseReport(path, name, mod))
            cache[name] = ev
            if isJetsam { d.jetsams.append(ev) } else { d.reports.append(ev) }
        }
        cache = cache.filter { seen.contains($0.key) }
        d.jetsams.sort { $0.date > $1.date }
        d.reports.sort { $0.date > $1.date }
        return d
    }

    private func head(_ path: String, _ bytes: Int) -> String {
        guard let h = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? h.close() }
        return String(decoding: (try? h.read(upToCount: bytes)) ?? Data(), as: UTF8.self)
    }

    private func parseJetsam(_ path: String, _ name: String, _ mod: Date) -> DiagEvent {
        // "largestProcess" sits near the top of the JSON, before the long process list.
        let text = head(path, 64 * 1024)
        var largest = ""
        if let r = text.range(of: "\"largestProcess\" : \"") {
            largest = String(text[r.upperBound...].prefix { $0 != "\"" })
        }
        return DiagEvent(file: path, date: mod, title: largest.isEmpty ? "Out of memory" : cleanAppName(largest),
                         detail: largest.isEmpty ? "macOS closed apps to free RAM" : "Out of memory · was the biggest app",
                         isJetsam: true)
    }

    private func parseReport(_ path: String, _ name: String, _ mod: Date) -> DiagEvent {
        var fields: [String: String] = [:]
        for line in lines(head(path, 4096)) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmed
            if fields[key] == nil { fields[key] = String(line[line.index(after: colon)...]).trimmed }
        }
        let command = fields["Command"] ?? String(name.prefix { $0 != "_" })
        let raw = fields["Event"] ?? "resource report"
        let event = raw.prefix(1).uppercased() + raw.dropFirst()
        var detail = event
        if let w = fields["Writes caused"], let dur = fields["Writes duration"] {
            let mb = Double(w.prefix { $0.isNumber || $0 == "." }) ?? 0
            detail = "Disk writes · " + (mb >= 1000 ? String(format: "%.1f GB", mb / 1000) : "\(Int(mb)) MB") + " in \(hours(dur))"
        } else if let cpu = fields["CPU"], let avg = cpu.range(of: #"\d+% cpu average"#, options: .regularExpression) {
            detail = "CPU " + cpu[avg].replacingOccurrences(of: " cpu average", with: "")
                + (fields["CPU duration"].map { " for \(hours($0))" } ?? "")
        }
        var date = mod
        if let ds = fields["Date/Time"] {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS Z"
            date = f.date(from: ds) ?? mod
        }
        return DiagEvent(file: path, date: date, title: cleanAppName(command), detail: detail)
    }

    private func hours(_ seconds: String) -> String {
        let s = Double(seconds.prefix { $0.isNumber || $0 == "." }) ?? 0
        return s >= 3600 ? String(format: "%.1f h", s / 3600) : s >= 60 ? "\(Int(s / 60)) min" : "\(Int(s)) s"
    }
}

// MARK: - Store

struct MemPoint: Identifiable {
    var date: Date
    var used: Int64
    var pressure: Pressure
    var id: Date { date }
}

/// Holds the live numbers for the Memory tab and the menu bar warning.
/// `tick()` is cheap (a few syscalls). `sampleApps()` walks every process, so it only runs while the tab is open.
final class MemoryStore: ObservableObject {
    @Published var stats = readMemStats()
    @Published var apps: [AppUsage] = []
    @Published var diagnostics = Diagnostics()
    @Published var history: [MemPoint] = []
    @Published var appsReady = false
    /// Apps above 80% CPU for 10+ minutes (runaway apps), longest first.
    @Published var runaways: [(app: AppUsage, since: Date)] = []
    private let runawayTracker = RunawayTracker()

    private let sampler = ProcessSampler()
    private let diagReader = DiagnosticsReader()
    private var diagAt = Date.distantPast
    private let queue = DispatchQueue(label: "storagebar.memory", qos: .utility)
    private var sampling = false

    var claudeSessions: Int { apps.reduce(0) { $0 + $1.claudeSessions } }
    /// 0 = fine, 1 = amber (pressure warning or swap high), 2 = red (critical).
    var alertLevel: Int { stats.pressure == .critical ? 2 : (stats.pressure == .warning || stats.swapHigh) ? 1 : 0 }

    func tick() {
        stats = readMemStats()
        if history.last.map({ Date().timeIntervalSince($0.date) >= 14 }) ?? true {
            history.append(MemPoint(date: Date(), used: stats.used, pressure: stats.pressure))
            history.removeAll { Date().timeIntervalSince($0.date) > 3600 }
        }
    }

    /// Process list (and every few minutes the diagnostic reports), off the main thread.
    func sampleApps(completion: (() -> Void)? = nil) {
        if sampling { return }
        sampling = true
        let readDiag = Date().timeIntervalSince(diagAt) > 300
        queue.async {
            let apps = self.sampler.sample()
            let diag = readDiag ? self.diagReader.read() : nil
            DispatchQueue.main.async {
                self.apps = apps
                self.runawayTracker.update(apps)
                self.runaways = self.runawayTracker.runaways(apps)
                if let diag { self.diagnostics = diag; self.diagAt = Date() }
                self.appsReady = true
                self.sampling = false
                completion?()
            }
        }
    }

    /// Synchronous version for --memory and --snapshot.
    func sampleNow() {
        apps = sampler.sample()
        runawayTracker.update(apps)
        runaways = runawayTracker.runaways(apps)
        diagnostics = diagReader.read()
        appsReady = true
    }
}
