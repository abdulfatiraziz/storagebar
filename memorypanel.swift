// StorageBar Memory tab: RAM, pressure, swap, top apps, Claude Code sessions and recent out-of-memory events.
// Layout rules: every section header and row starts at the panel's content edge (rows draw their hover
// background slightly outside it), spacing comes from Space, and cards and banners share one corner radius.
import AppKit
import Charts
import SwiftUI

enum Space {
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let radius: CGFloat = 10
}

extension Pressure {
    var color: Color {
        switch self { case .normal: .green; case .warning: .orange; case .critical: .red }
    }
}

private var iconCache: [String: NSImage] = [:]
func appIcon(_ bundlePath: String) -> NSImage {
    if let i = iconCache[bundlePath] { return i }
    let i = NSWorkspace.shared.icon(forFile: bundlePath)
    i.size = NSSize(width: 32, height: 32)
    iconCache[bundlePath] = i
    return i
}

func compactCount(_ n: UInt64) -> String {
    let d = Double(n)
    return d >= 1e6 ? String(format: "%.1fM", d / 1e6) : d >= 1e3 ? String(format: "%.0fK", d / 1e3) : "\(n)"
}

/// Rows extend their hover highlight this far past the content edge, so their text still lines up with headers.
let rowBleed: CGFloat = 6

struct SectionHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            trailing
        }
    }
}

struct MemoryPanel: View {
    @ObservedObject var mem: MemoryStore
    let quit: (AppUsage) -> Void
    let open: (String) -> Void
    var freeUp: () -> Void = {}
    var restart: () -> Void = {}

    var body: some View {
        let s = mem.stats
        VStack(alignment: .leading, spacing: Space.m) {
            header(s)
            MemoryBar(stats: s)
            tiles(s)
            let list = alerts(s)
            if !list.isEmpty { AlertCard(alerts: list) }
            if let reason = restartReason(s) { RestartCard(reason: reason, restart: restart) }
            appsList(total: s.total)
            MemoryHistoryChart(history: mem.history, total: s.total)
            events
        }
    }

    private func header(_ s: MemStats) -> some View {
        HStack(alignment: .center, spacing: Space.l) {
            VStack(alignment: .leading, spacing: 2) {
                Text("MEMORY")
                    .font(.caption2.weight(.semibold)).tracking(0.8)
                    .foregroundStyle(.secondary)
                Text(fmtMem(s.used))
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                Text("used of \(fmtMem(s.total))")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            PressureRing(stats: s).frame(width: 80, height: 80)
        }
    }

    private func tiles(_ s: MemStats) -> some View {
        let uptime = ProcessInfo.processInfo.systemUptime
        let since = uptime >= 86_400 ? "\(Int(uptime / 86_400)) d" : "\(max(1, Int(uptime / 3600))) h"
        let page = Int64(getpagesize())
        return HStack(spacing: Space.s) {
            Tile(title: "Swap used", value: fmtMem(s.swapUsed),
                 note: s.swapTotal > 0 ? "of \(fmtMem(s.swapTotal)) swap file" : "no swap file",
                 color: s.swapHigh ? .orange : .primary)
            Tile(title: "Swapped out", value: fmtMem(Int64(s.swapouts) * page),
                 note: "\(compactCount(s.swapouts)) pages · \(since)", color: .primary)
            Tile(title: "Swapped in", value: fmtMem(Int64(s.swapins) * page),
                 note: "\(compactCount(s.swapins)) pages · \(since)", color: .primary)
        }
        .help("Memory macOS moved between RAM and the swap file since the Mac started (\(since) ago). "
              + "Large numbers mean RAM keeps running out.")
    }

    private func alerts(_ s: MemStats) -> [Alert] {
        var out: [Alert] = []
        switch s.pressure {
        case .critical:
            out.append(Alert(text: "Memory is critical. Quit a big app below.",
                             symbol: "exclamationmark.octagon.fill", color: .red))
        case .warning:
            out.append(Alert(text: "Memory is tight. Switching apps may stall.",
                             symbol: "exclamationmark.triangle.fill", color: .orange))
        case .normal:
            if s.swapHigh {
                out.append(Alert(text: "Swap is over \(fmtMem(swapWarnBytes)). Quit a big app or restart.",
                                 symbol: "exclamationmark.triangle.fill", color: .orange))
            }
        }
        let sessions = mem.claudeSessions
        if sessions >= claudeSessionHint {
            out.append(Alert(text: "\(sessions) Claude Code sessions open: archive finished ones.",
                             symbol: "bubble.left.and.bubble.right.fill", color: .purple))
        }
        return out
    }

    private func appsList(total: Int64) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                Button(action: freeUp) {
                    Label("Free up memory…", systemImage: "wand.and.sparkles")
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .controlSize(.small)
                .help("Pick big apps you haven't used for a while and quit them normally. Asks first.")
                Text("quits idle apps you pick").font(.caption2).foregroundStyle(.tertiary)
            }
            SectionHeader(title: "Top apps · bar = share of \(fmtMem(total))") {
                AppColumns(memory: Text("Memory"), cpu: Text("CPU"))
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            if !mem.appsReady {
                HStack(spacing: Space.s) {
                    ProgressView().controlSize(.small)
                    Text("Reading processes…").font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                VStack(spacing: 0) {
                    ForEach(mem.apps.prefix(5)) { a in AppRow(app: a, total: total, quit: quit) }
                }
                .padding(.horizontal, -rowBleed)
            }
        }
    }

    private var events: some View {
        let d = mem.diagnostics
        // Three rows at most: out-of-memory events first, keeping one row for the newest resource report.
        let shownJetsams = Array(d.jetsams.prefix(d.reports.isEmpty ? 3 : 2))
        let shownReports = Array(d.reports.prefix(3 - shownJetsams.count))
        let moreJetsams = d.jetsams.count - shownJetsams.count
        let moreReports = d.reports.count - shownReports.count
        let more = [moreJetsams > 0 ? "\(moreJetsams) out-of-memory event\(moreJetsams == 1 ? "" : "s")" : nil,
                    moreReports > 0 ? "\(moreReports) disk-write / CPU report\(moreReports == 1 ? "" : "s")" : nil]
            .compactMap { $0 }.joined(separator: " and ")
        return VStack(alignment: .leading, spacing: Space.s) {
            SectionHeader(title: "Out-of-memory events · last 7 days") {
                Text("\(d.jetsams.count)")
                    .font(.caption.weight(.bold)).monospacedDigit()
                    .foregroundStyle(d.jetsams.isEmpty ? Color.green : Color.red)
            }
            if !d.readable {
                Text("Can't read \(diagnosticsDir).").font(.caption).foregroundStyle(.tertiary)
            } else if d.jetsams.isEmpty && d.reports.isEmpty {
                Text("None. macOS hasn't had to close apps for memory this week.")
                    .font(.caption).foregroundStyle(.tertiary)
            } else {
                VStack(spacing: 0) {
                    ForEach(shownJetsams + shownReports) { e in EventRow(event: e, open: open) }
                }
                .padding(.horizontal, -rowBleed)
                if !more.isEmpty {
                    Button { open(diagnosticsDir) } label: {
                        Text("+ \(more) · show all").font(.caption2).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Open \(diagnosticsDir) in Finder")
                }
            }
        }
    }
}

/// The two right-hand columns of the Top apps table. Header and rows use the same widths, so they line up.
private struct AppColumns<M: View, C: View>: View {
    let memory: M
    let cpu: C
    static var memoryWidth: CGFloat { 70 }
    static var cpuWidth: CGFloat { 36 }
    var body: some View {
        HStack(spacing: Space.s) {
            memory.frame(width: Self.memoryWidth, alignment: .trailing)
            cpu.frame(width: Self.cpuWidth, alignment: .trailing)
        }
    }
}

struct PressureRing: View {
    let stats: MemStats

    var body: some View {
        let frac = stats.total > 0 ? Double(stats.used) / Double(stats.total) : 0
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: 9)
            Circle()
                .trim(from: 0, to: min(1, frac))
                .stroke(stats.pressure.color.gradient, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.smooth, value: frac)
            VStack(spacing: 0) {
                Text(stats.pressure.label)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(stats.pressure.color)
                Text("pressure").font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(4.5)   // keeps the stroke inside the frame
        .help("Memory pressure, as in Activity Monitor. The ring shows memory used. Kernel free level: \(stats.freePercent)%.")
    }
}

struct MemoryBar: View {
    let stats: MemStats

    private var parts: [(name: String, bytes: Int64, color: Color)] {
        [("App", stats.app, .blue), ("Wired", stats.wired, .indigo),
         ("Compressed", stats.compressed, .purple), ("Cached files", stats.cached, Color(white: 0.6))]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.name) { p in
                        Rectangle()
                            .fill(p.color.gradient)
                            .frame(width: stats.total > 0 ? max(2, (g.size.width - 6) * CGFloat(p.bytes) / CGFloat(stats.total)) : 0)
                            .help("\(p.name) · \(fmtMem(p.bytes))")
                    }
                    Spacer(minLength: 0)
                }
                .background(Color.primary.opacity(0.08))
                .clipShape(Capsule())
            }
            .frame(height: 10)
            Grid(alignment: .leading, horizontalSpacing: Space.l, verticalSpacing: 2) {
                GridRow { legend(parts[0]); legend(parts[1]) }
                GridRow { legend(parts[2]); legend(parts[3]) }
            }
        }
    }

    private func legend(_ p: (name: String, bytes: Int64, color: Color)) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(p.color).frame(width: 8, height: 8)
            Text(p.name).foregroundStyle(.secondary)
            Spacer(minLength: Space.s)
            Text(fmtMem(p.bytes)).monospacedDigit()
        }
        .font(.caption)
        .frame(maxWidth: .infinity)
    }
}

struct Tile: View {
    let title: String
    let value: String
    let note: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.8)
            Text(note).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: Space.radius, style: .continuous))
    }
}

struct Alert { var text: String; var symbol: String; var color: Color }

/// All current warnings in one card, tinted by the first (most serious) one.
struct AlertCard: View {
    let alerts: [Alert]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(alerts, id: \.text) { a in
                Label(a.text, systemImage: a.symbol)
                    .foregroundStyle(a.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout.weight(.medium))
        .padding(.horizontal, Space.m).padding(.vertical, Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((alerts.first?.color ?? .orange).opacity(0.12),
                    in: RoundedRectangle(cornerRadius: Space.radius, style: .continuous))
    }
}

struct AppRow: View {
    let app: AppUsage
    let total: Int64
    let quit: (AppUsage) -> Void
    @State private var hover = false

    private var canQuit: Bool {
        guard let b = app.bundlePath, b != Bundle.main.bundlePath else { return false }
        return NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.path == b }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: Space.s) {
                Group {
                    if let b = app.bundlePath {
                        Image(nsImage: appIcon(b)).resizable()
                    } else {
                        Image(systemName: "gearshape.fill").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 18, height: 18)
                Text(app.name).font(.system(size: 13, weight: .medium)).lineLimit(1).layoutPriority(1)
                Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                if hover && canQuit {
                    Button { quit(app) } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Quit \(app.name)… (asks first)")
                }
                AppColumns(
                    memory: Text(fmtMem(app.bytes)).font(.system(size: 13, weight: .semibold, design: .rounded)),
                    cpu: Text(String(format: "%.0f%%", app.cpu)).font(.system(size: 12, design: .rounded))
                        .foregroundStyle(app.cpu >= 50 ? Color.orange : Color.secondary))
                    .monospacedDigit()
            }
            // Share of physical RAM, from the icon's left edge to the CPU column's right edge.
            GeometryReader { g in
                Capsule().fill(Color.primary.opacity(0.08))
                    .overlay(alignment: .leading) {
                        Capsule().fill(Color.blue.gradient)
                            .frame(width: total > 0 ? max(4, g.size.width * min(1, CGFloat(app.bytes) / CGFloat(total))) : 0)
                    }
            }
            .frame(height: 3)
        }
        .padding(.horizontal, rowBleed).padding(.vertical, 4)
        .contentShape(Rectangle())
        .background(hover ? Color.primary.opacity(0.06) : .clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hover = $0 }
        .help(total > 0 ? "\(app.name): \(Int((Double(app.bytes) / Double(total) * 100).rounded()))% of RAM" : app.name)
    }

    private var note: String {
        if app.claudeSessions > 0 {
            return "\(app.processes) proc · \(app.claudeSessions) Code session\(app.claudeSessions == 1 ? "" : "s")"
        }
        return app.processes > 1 ? "\(app.processes) proc" : ""
    }
}

struct EventRow: View {
    let event: DiagEvent
    let open: (String) -> Void
    @State private var hover = false

    var body: some View {
        Button { open(event.file) } label: {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Circle().fill((event.isJetsam ? Color.red : Color.orange).opacity(0.85))
                    .frame(width: 6, height: 6)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] }
                VStack(alignment: .leading, spacing: 1) {
                    Text(event.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Text(event.detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: Space.s)
                Text(event.date.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                    .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 96, alignment: .trailing)
            }
            .padding(.horizontal, rowBleed).padding(.vertical, 3)
            .contentShape(Rectangle())
            .background(hover ? Color.primary.opacity(0.06) : .clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Open the report in Console")
    }
}

struct MemoryHistoryChart: View {
    let history: [MemPoint]
    let total: Int64

    var body: some View {
        let top = (gb(total)).rounded()
        VStack(alignment: .leading, spacing: Space.s) {
            SectionHeader(title: "Memory used · last hour") {
                if history.contains(where: { $0.pressure != .normal }) {
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).fill(Color.orange.opacity(0.25)).frame(width: 10, height: 8)
                        Text("pressure high").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            if history.count < 3 {
                Text("Recording every 15 seconds. The trend appears in a minute.")
                    .font(.caption).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            } else {
                let start = history.first!.date
                let end = history.last!.date
                let ticks = [start, start.addingTimeInterval(end.timeIntervalSince(start) / 2), end]
                Chart {
                    // Pressure as a shaded band behind the line, one block per interval that wasn't normal.
                    ForEach(Array(zip(history, history.dropFirst())), id: \.0.id) { a, b in
                        if a.pressure != .normal {
                            RectangleMark(xStart: .value("From", a.date), xEnd: .value("To", b.date),
                                          yStart: .value("Low", 0), yEnd: .value("High", top))
                                .foregroundStyle(a.pressure.color.opacity(a.pressure == .critical ? 0.3 : 0.18))
                        }
                    }
                    ForEach(history) { p in
                        AreaMark(x: .value("Time", p.date), y: .value("Used", gb(p.used)))
                            .foregroundStyle(LinearGradient(colors: [.blue.opacity(0.28), .blue.opacity(0.03)],
                                                            startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Time", p.date), y: .value("Used", gb(p.used)))
                            .foregroundStyle(Color.blue)
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                            .interpolationMethod(.monotone)
                    }
                }
                .chartYScale(domain: 0...top)
                .chartXScale(domain: start...end)
                .chartYAxis {
                    AxisMarks(position: .trailing, values: [0, top / 2, top]) { v in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        AxisValueLabel(anchor: .leading) {
                            Text("\(Int(v.as(Double.self) ?? 0)) GB").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: ticks) { v in
                        AxisValueLabel(anchor: v.index == 0 ? .topLeading : v.index == 2 ? .topTrailing : .top) {
                            if let d = v.as(Date.self) {
                                Text(d.formatted(.dateTime.hour().minute())).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .frame(height: 76)
            }
        }
    }

    private func gb(_ b: Int64) -> Double { Double(b) / 1_073_741_824 }
}
