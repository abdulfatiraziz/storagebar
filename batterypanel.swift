// StorageBar Battery tab: charge, health, cycles, power draw, heat, apps keeping the Mac awake, busiest apps
// and a 24-hour charge chart. Uses the same spacing, cards and section headers as the Memory tab.
import AppKit
import Charts
import SwiftUI

extension Heat {
    var color: Color { [Color.green, .orange, .red, .red][rawValue] }
}

struct BatteryPanel: View {
    @ObservedObject var bat: BatteryStore
    @ObservedObject var mem: MemoryStore
    var quit: (AppUsage) -> Void = { _ in }

    var body: some View {
        let b = bat.stats
        VStack(alignment: .leading, spacing: Space.m) {
            header(b)
            tiles(b)
            let list = alerts(b)
            if !list.isEmpty { AlertCard(alerts: list) }
            awake
            busiest
            if b.present { ChargeChart(history: bat.history) }
        }
    }

    private func header(_ b: BatteryStats) -> some View {
        HStack(alignment: .center, spacing: Space.l) {
            VStack(alignment: .leading, spacing: 2) {
                Text("BATTERY")
                    .font(.caption2.weight(.semibold)).tracking(0.8)
                    .foregroundStyle(.secondary)
                Text(b.present ? "\(b.percent)%" : "—")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                Text(b.statusLine)
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Space.s)
            ChargeRing(stats: b).frame(width: 80, height: 80)
        }
    }

    private func tiles(_ b: BatteryStats) -> some View {
        let healthNote = [b.condition, b.designMah > 0 ? "\(b.fullMah.formatted()) of \(b.designMah.formatted()) mAh" : nil]
            .compactMap { $0 }.joined(separator: " · ")
        let source = b.pluggedIn ? (b.adapterWatts.map { "from \($0) W charger" } ?? "from the charger") : "from the battery"
        return Grid(horizontalSpacing: Space.s, verticalSpacing: Space.s) {
            GridRow {
                Tile(title: "Health", value: b.health.map { "\($0)%" } ?? "—", note: healthNote.isEmpty ? "reading…" : healthNote,
                     color: b.conditionOK ? .primary : .red)
                Tile(title: "Charge cycles", value: b.present ? "\(b.cycles)" : "—",
                     note: "of \(b.designCycles.formatted()) rated", color: .primary)
            }
            GridRow {
                Tile(title: "Power now", value: b.systemWatts.map { String(format: "%.1f W", $0) } ?? "—",
                     note: source + (b.lowPowerMode ? " · Low Power" : ""), color: .primary)
                Tile(title: "Heat", value: b.heat.label, note: b.heat.note,
                     color: b.heat == .nominal ? .primary : b.heat.color)
            }
        }
        .help("Health and condition are Apple's own figures (System Settings → Battery). Power now is what the whole Mac draws.")
    }

    private func alerts(_ b: BatteryStats) -> [Alert] {
        var out: [Alert] = []
        switch b.heat {
        case .serious, .critical:
            out.append(Alert(text: "Your Mac is hot and slowing itself down. Close heavy apps.",
                             symbol: "thermometer.high", color: .red))
        case .fair:
            out.append(Alert(text: "Your Mac is warm. Heavy work will slow it down soon.",
                             symbol: "thermometer.medium", color: .orange))
        case .nominal: break
        }
        for r in mem.runaways.prefix(2) {
            out.append(Alert(text: "\(r.app.name) has used \(Int(r.app.cpu))% CPU for \(durationText(Date().timeIntervalSince(r.since))).",
                             symbol: "flame.fill", color: .orange))
        }
        if b.present && !b.conditionOK, let c = b.condition {
            out.append(Alert(text: "Battery condition: \(c). Check System Settings → Battery.",
                             symbol: "exclamationmark.triangle.fill", color: .red))
        }
        if b.present && !b.pluggedIn {
            if b.percent <= 20 && !b.lowPowerMode {
                out.append(Alert(text: "Battery is low. Turn on Low Power Mode or plug in.",
                                 symbol: "battery.25percent", color: .orange))
            }
            if !bat.blockers.isEmpty {
                let n = bat.blockers.count
                out.append(Alert(text: "\(n) app\(n == 1 ? " is" : "s are") keeping your Mac awake on battery.",
                                 symbol: "moon.zzz.fill", color: .orange))
            }
        }
        return out
    }

    private var awake: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            SectionHeader(title: "Keeping your Mac awake") {
                Text("\(bat.blockers.count)")
                    .font(.caption.weight(.bold)).monospacedDigit()
                    .foregroundStyle(bat.blockers.isEmpty ? Color.green : Color.orange)
            }
            if bat.blockers.isEmpty {
                Text("Nothing. Your Mac can sleep normally.").font(.caption).foregroundStyle(.tertiary)
            } else {
                VStack(spacing: 0) {
                    ForEach(bat.blockers.prefix(3)) { k in
                        BlockerRow(blocker: k, quit: {
                            let usage = mem.apps.first { $0.bundlePath == k.bundlePath }
                            quit(usage ?? AppUsage(name: k.app, bundlePath: k.bundlePath))
                        })
                    }
                }
                .padding(.horizontal, -rowBleed)
            }
        }
    }

    private var busiest: some View {
        let top = Array(mem.apps.filter { $0.cpu >= 0.5 }.sorted { $0.cpu > $1.cpu }.prefix(4))
        return VStack(alignment: .leading, spacing: Space.s) {
            SectionHeader(title: "Using the most power · bar = one CPU core") {
                Text("CPU").font(.caption2).foregroundStyle(.tertiary)
            }
            if !mem.appsReady {
                HStack(spacing: Space.s) {
                    ProgressView().controlSize(.small)
                    Text("Reading processes…").font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 40)
            } else if top.isEmpty {
                Text("Nothing busy right now.").font(.caption).foregroundStyle(.tertiary)
            } else {
                VStack(spacing: 0) {
                    ForEach(top) { a in CPURow(app: a) }
                }
                .padding(.horizontal, -rowBleed)
            }
        }
    }
}

struct ChargeRing: View {
    let stats: BatteryStats

    var body: some View {
        let frac = Double(stats.percent) / 100
        let color: Color = !stats.present ? .gray : stats.percent <= 10 ? .red : stats.percent <= 20 ? .orange : .green
        let (symbol, word): (String, String) = !stats.present ? ("powerplug.fill", "no battery")
            : stats.charging ? ("bolt.fill", "charging")
            : stats.pluggedIn ? ("powerplug.fill", stats.paused ? "on hold" : "plugged in")
            : ("battery.75percent", "on battery")
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: 9)
            Circle()
                .trim(from: 0, to: stats.present ? min(1, frac) : 0)
                .stroke(color.gradient, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.smooth, value: frac)
            VStack(spacing: 1) {
                Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(color)
                Text(word).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(4.5)
    }
}

struct BlockerRow: View {
    let blocker: SleepBlocker
    var quit: () -> Void = {}
    @State private var hover = false

    var body: some View {
        HStack(alignment: .center, spacing: Space.s) {
            Group {
                if let b = blocker.bundlePath { Image(nsImage: appIcon(b)).resizable() }
                else { Image(systemName: "app.fill").foregroundStyle(.secondary) }
            }
            .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(blocker.app).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text(blocker.what).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: Space.s)
            if hover && blocker.bundlePath != nil {
                Button(action: quit) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Quit \(blocker.app)… (asks first)")
            }
            Text("for " + durationText(Date().timeIntervalSince(blocker.since)))
                .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.horizontal, rowBleed).padding(.vertical, 3)
        .contentShape(Rectangle())
        .background(hover ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hover = $0 }
        .help(blocker.reason.isEmpty ? blocker.what : "\(blocker.what) (\(blocker.reason)). Finish or quit it to let the Mac sleep.")
    }
}

struct CPURow: View {
    let app: AppUsage

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: Space.s) {
                Group {
                    if let b = app.bundlePath { Image(nsImage: appIcon(b)).resizable() }
                    else { Image(systemName: "gearshape.fill").font(.system(size: 12)).foregroundStyle(.secondary) }
                }
                .frame(width: 18, height: 18)
                Text(app.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                if app.processes > 1 {
                    Text("\(app.processes) proc").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(String(format: "%.0f%%", app.cpu))
                    .font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(app.cpu >= 80 ? Color.orange : Color.primary)
                    .frame(width: 48, alignment: .trailing)
            }
            GeometryReader { g in
                Capsule().fill(Color.primary.opacity(0.08))
                    .overlay(alignment: .leading) {
                        Capsule().fill((app.cpu >= 80 ? Color.orange : Color.green).gradient)
                            .frame(width: max(4, g.size.width * min(1, app.cpu / 100)))
                    }
            }
            .frame(height: 3)
        }
        .padding(.horizontal, rowBleed).padding(.vertical, 4)
        .help("\(app.name): \(Int(app.cpu))% of one CPU core. Busy apps drain the battery and heat the Mac.")
    }
}

struct ChargeChart: View {
    let history: [ChargePoint]

    var body: some View {
        let recent = history.filter { Date().timeIntervalSince($0.date) <= 24 * 3600 }
        VStack(alignment: .leading, spacing: Space.s) {
            SectionHeader(title: "Charge · last 24 hours") {
                if recent.contains(where: { $0.plugged }) {
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).fill(Color.green.opacity(0.25)).frame(width: 10, height: 8)
                        Text("plugged in").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            if recent.count < 3 {
                Text("Recording every 5 minutes. The chart fills in over the day.")
                    .font(.caption).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            } else {
                let start = recent.first!.date
                let end = recent.last!.date
                let ticks = [start, start.addingTimeInterval(end.timeIntervalSince(start) / 2), end]
                Chart {
                    ForEach(Array(zip(recent, recent.dropFirst())), id: \.0.id) { a, b in
                        if a.plugged {
                            RectangleMark(xStart: .value("From", a.date), xEnd: .value("To", b.date),
                                          yStart: .value("Low", 0), yEnd: .value("High", 100))
                                .foregroundStyle(Color.green.opacity(0.14))
                        }
                    }
                    ForEach(recent) { p in
                        AreaMark(x: .value("Time", p.date), y: .value("Charge", p.percent))
                            .foregroundStyle(LinearGradient(colors: [.green.opacity(0.28), .green.opacity(0.03)],
                                                            startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value("Time", p.date), y: .value("Charge", p.percent))
                            .foregroundStyle(Color.green)
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                    }
                }
                .chartYScale(domain: 0...100)
                .chartXScale(domain: start...end)
                .chartYAxis {
                    AxisMarks(position: .trailing, values: [0, 50, 100]) { v in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        AxisValueLabel(anchor: .leading) {
                            Text("\(v.as(Int.self) ?? 0)%").font(.caption2).foregroundStyle(.secondary)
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
}
