// StorageBar Memory tab: RAM, pressure, swap, top apps, Claude Code sessions and recent out-of-memory events.
import AppKit
import Charts
import SwiftUI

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

struct MemoryPanel: View {
    @ObservedObject var mem: MemoryStore
    let quit: (AppUsage) -> Void
    let open: (String) -> Void

    var body: some View {
        let s = mem.stats
        VStack(alignment: .leading, spacing: 12) {
            header(s)
            MemoryBar(stats: s)
            tiles(s)
            ForEach(alerts(s), id: \.text) { a in
                Banner(text: a.text, symbol: a.symbol, color: a.color)
            }
            appsList
            MemoryHistoryChart(history: mem.history, total: s.total)
            events
        }
    }

    private func header(_ s: MemStats) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("MEMORY")
                    .font(.caption2.weight(.semibold)).tracking(0.8)
                    .foregroundStyle(.secondary)
                Text(fmtMem(s.used))
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                Text("used of \(fmtMem(s.total))")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            PressureRing(stats: s).frame(width: 92, height: 92)
        }
    }

    private func tiles(_ s: MemStats) -> some View {
        let uptime = ProcessInfo.processInfo.systemUptime
        let since = uptime >= 86_400 ? "\(Int(uptime / 86_400)) d" : "\(Int(uptime / 3600)) h"
        let page = Int64(getpagesize())
        return HStack(spacing: 8) {
            Tile(title: "Swap used", value: fmtMem(s.swapUsed),
                 note: s.swapTotal > 0 ? "of \(fmtMem(s.swapTotal)) file" : "none",
                 color: s.swapHigh ? .orange : .primary)
            Tile(title: "Swapped out", value: compactCount(s.swapouts),
                 note: "\(fmtMem(Int64(s.swapouts) * page)) · \(since)", color: .primary)
            Tile(title: "Swapped in", value: compactCount(s.swapins),
                 note: "\(fmtMem(Int64(s.swapins) * page)) · \(since)", color: .primary)
        }
        .help("Pages macOS moved between RAM and the swap file since the Mac started. Big numbers mean RAM is running out.")
    }

    private struct Alert { var text: String; var symbol: String; var color: Color }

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

    private var appsList: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Top apps").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text("Memory · CPU").font(.caption2).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8)
            if !mem.appsReady {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading processes…").font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                let top = Array(mem.apps.prefix(5))
                let biggest = top.first?.bytes ?? 1
                VStack(spacing: 0) {
                    ForEach(top) { a in AppRow(app: a, maxBytes: biggest, quit: quit) }
                }
            }
        }
    }

    private var events: some View {
        let d = mem.diagnostics
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Out-of-memory events · last 7 days").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text("\(d.jetsams.count)")
                    .font(.caption.weight(.bold)).monospacedDigit()
                    .foregroundStyle(d.jetsams.isEmpty ? Color.green : Color.red)
            }
            .padding(.horizontal, 8)
            if !d.readable {
                Text("Can't read \(diagnosticsDir).").font(.caption).foregroundStyle(.tertiary).padding(.horizontal, 8)
            } else if d.jetsams.isEmpty && d.reports.isEmpty {
                Text("None. macOS hasn't had to close apps for memory this week.")
                    .font(.caption).foregroundStyle(.tertiary).padding(.horizontal, 8)
            }
            VStack(spacing: 0) {
                ForEach(d.jetsams.prefix(3)) { e in EventRow(event: e, color: .red, open: open) }
                ForEach(d.reports.prefix(2)) { e in EventRow(event: e, color: .orange, open: open) }
            }
            if d.reports.count > 2 {
                Text("+ \(d.reports.count - 2) more disk-write / CPU reports (Chrome, Claude, Slack, WindowServer)")
                    .font(.caption2).foregroundStyle(.tertiary).lineLimit(1).padding(.horizontal, 8)
            }
        }
    }
}

struct PressureRing: View {
    let stats: MemStats

    var body: some View {
        let frac = stats.total > 0 ? Double(stats.used) / Double(stats.total) : 0
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: 12)
            Circle()
                .trim(from: 0, to: min(1, frac))
                .stroke(stats.pressure.color.gradient, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.smooth, value: frac)
            VStack(spacing: -1) {
                Text(stats.pressure.label)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(stats.pressure.color)
                Text("pressure").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(6)
        .help("Memory pressure, as in Activity Monitor. Kernel free level: \(stats.freePercent)%.")
    }
}

struct MemoryBar: View {
    let stats: MemStats

    var body: some View {
        let parts: [(String, Int64, Color)] = [
            ("App", stats.app, .blue), ("Wired", stats.wired, .indigo),
            ("Compressed", stats.compressed, .purple), ("Cached", stats.cached, Color(white: 0.6)),
        ]
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { g in
                HStack(spacing: 1.5) {
                    ForEach(parts, id: \.0) { p in
                        Rectangle()
                            .fill(p.2.gradient)
                            .frame(width: stats.total > 0 ? max(2, g.size.width * CGFloat(p.1) / CGFloat(stats.total)) : 0)
                            .help("\(p.0) · \(fmtMem(p.1))")
                    }
                    Spacer(minLength: 0)
                }
                .background(Color.primary.opacity(0.08))
                .clipShape(Capsule())
            }
            .frame(height: 10)
            HStack(spacing: 0) {
                ForEach(parts, id: \.0) { p in
                    HStack(spacing: 3) {
                        Circle().fill(p.2).frame(width: 6, height: 6)
                        Text(p.0).foregroundStyle(.secondary)
                        Text(String(format: "%.1f GB", Double(p.1) / 1_073_741_824)).monospacedDigit()
                    }
                    .font(.system(size: 10))
                    .fixedSize()
                    if p.0 != "Cached" { Spacer(minLength: 4) }
                }
            }
        }
    }
}

struct Tile: View {
    let title: String
    let value: String
    let note: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(color)
            Text(note).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

struct Banner: View {
    let text: String
    let symbol: String
    let color: Color

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.callout.weight(.medium))
            .foregroundStyle(color)
            .lineLimit(2)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct AppRow: View {
    let app: AppUsage
    let maxBytes: Int64
    let quit: (AppUsage) -> Void
    @State private var hover = false

    private var canQuit: Bool {
        guard let b = app.bundlePath, b != Bundle.main.bundlePath else { return false }
        return NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.path == b }
    }

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let b = app.bundlePath {
                    Image(nsImage: appIcon(b)).resizable()
                } else {
                    Image(systemName: "gearshape.fill").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(app.name).font(.system(size: 13, weight: .medium)).lineLimit(1).layoutPriority(1)
                    Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(fmtMem(app.bytes)).font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(String(format: "%.0f%%", app.cpu))
                        .font(.system(size: 11, design: .rounded)).monospacedDigit()
                        .foregroundStyle(app.cpu >= 50 ? Color.orange : Color.secondary)
                        .frame(width: 34, alignment: .trailing)
                }
                GeometryReader { g in
                    Capsule().fill(Color.primary.opacity(0.08))
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color.blue.gradient)
                                .frame(width: maxBytes > 0 ? max(3, g.size.width * CGFloat(app.bytes) / CGFloat(maxBytes)) : 0)
                        }
                }
                .frame(height: 3)
            }
            Button { quit(app) } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Quit \(app.name)… (asks first)")
            .opacity(hover && canQuit ? 1 : 0)
            .disabled(!(hover && canQuit))
        }
        .padding(.vertical, 5).padding(.horizontal, 8)
        .contentShape(Rectangle())
        .background(hover ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onHover { hover = $0 }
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
    let color: Color
    let open: (String) -> Void
    @State private var hover = false

    var body: some View {
        Button { open(event.file) } label: {
            HStack(spacing: 8) {
                Circle().fill(color.opacity(0.85)).frame(width: 6, height: 6)
                (Text(event.title).font(.system(size: 12))
                    + Text("  " + event.detail).font(.caption2).foregroundStyle(.secondary))
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                Text(event.date.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                    .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
            .contentShape(Rectangle())
            .background(hover ? Color.primary.opacity(0.06) : .clear,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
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
        VStack(alignment: .leading, spacing: 6) {
            Text("Memory used · last hour").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if history.count < 3 {
                Text("Recording every 15 seconds. The trend appears in a minute.")
                    .font(.caption).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            } else {
                Chart {
                    ForEach(history) { p in
                        AreaMark(x: .value("Time", p.date), y: .value("Used", gb(p.used)))
                            .foregroundStyle(LinearGradient(colors: [.blue.opacity(0.3), .blue.opacity(0.02)],
                                                            startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Time", p.date), y: .value("Used", gb(p.used)))
                            .foregroundStyle(Color.blue)
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                            .interpolationMethod(.monotone)
                    }
                    ForEach(history.filter { $0.pressure != .normal }) { p in
                        PointMark(x: .value("Time", p.date), y: .value("Used", gb(p.used)))
                            .foregroundStyle(p.pressure.color)
                            .symbolSize(14)
                    }
                }
                .chartYScale(domain: 0...max(1, gb(total)))
                .chartYAxis {
                    AxisMarks(position: .trailing, values: [0, Int((gb(total) / 2).rounded()), Int(gb(total).rounded())]) { v in
                        AxisGridLine()
                        AxisValueLabel { Text("\(Int(v.as(Double.self) ?? 0)) GB") }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisValueLabel(format: .dateTime.hour().minute())
                    }
                }
                .frame(height: 50)
            }
        }
    }

    private func gb(_ b: Int64) -> Double { Double(b) / 1_073_741_824 }
}
