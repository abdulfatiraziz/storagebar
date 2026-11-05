// StorageBar Health tab: the week at a glance (7), restart advice (3) and what starts with the Mac (8).
import AppKit
import SwiftUI

final class HealthStore: ObservableObject {
    @Published var summary = WeekSummary()
    @Published var startup: [StartupItem] = []
    let log = HealthLog()
    private var startupAt = Date.distantPast

    func refresh() {
        summary = log.summary()
        if Date().timeIntervalSince(startupAt) > 30 {   // a handful of small plist reads
            startupAt = Date()
            startup = readStartupItems()
        }
    }
}

struct HealthActions {
    var restart: () -> Void
    var loginItems: () -> Void
    var reveal: (String) -> Void
}

struct HealthPanel: View {
    @ObservedObject var health: HealthStore
    @ObservedObject var mem: MemoryStore
    @ObservedObject var bat: BatteryStore
    let actions: HealthActions

    var body: some View {
        let s = health.summary
        VStack(alignment: .leading, spacing: Space.m) {
            header(s)
            if let reason = restartReason(mem.stats) {
                RestartCard(reason: reason, restart: actions.restart)
            }
            week(s)
            startup
        }
    }

    private func header(_ s: WeekSummary) -> some View {
        let problems = weekProblems(s)
        return HStack(alignment: .center, spacing: Space.l) {
            VStack(alignment: .leading, spacing: 2) {
                Text("MAC HEALTH · LAST 7 DAYS")
                    .font(.caption2.weight(.semibold)).tracking(0.8)
                    .foregroundStyle(.secondary)
                Text(problems == 0 ? "All good" : "\(problems) thing\(problems == 1 ? "" : "s") to fix")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                Text(trackingNote(s)).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: Space.s)
            Image(systemName: problems == 0 ? "checkmark.seal.fill" : "stethoscope")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(problems == 0 ? Color.green : Color.orange)
                .frame(width: 80, height: 64)
        }
    }

    private func trackingNote(_ s: WeekSummary) -> String {
        guard let since = s.since, s.days < 7 else { return "From StorageBar's checks every minute" }
        return "Tracking since \(since.formatted(.dateTime.month(.abbreviated).day())) · fills in over the week"
    }

    /// Things worth acting on this week.
    private func weekProblems(_ s: WeekSummary) -> Int {
        var n = 0
        if !mem.diagnostics.jetsams.isEmpty { n += 1 }
        if s.pressureMinutes >= 120 { n += 1 }
        if (s.lowestFree ?? .max) < lowSpaceBytes { n += 1 }
        if s.awake.contains(where: { $0.minutes >= 8 * 60 }) { n += 1 }
        if !s.runaway.isEmpty { n += 1 }
        if s.hotMinutes >= 30 { n += 1 }
        if restartReason(mem.stats) != nil { n += 1 }
        return n
    }

    private func week(_ s: WeekSummary) -> some View {
        let jetsams = mem.diagnostics.jetsams.count
        let awake = s.awake.prefix(2).map { "\($0.app) \(hoursText($0.minutes))" }.joined(separator: " · ")
        let runaway = s.runaway.prefix(2).map { "\($0.app) \(hoursText($0.minutes))" }.joined(separator: " · ")
        var battery = "—"
        if let now = s.healthNow ?? bat.stats.health {
            battery = "\(now)%"
            if let then = s.healthThen, then != now { battery = "\(then)% → \(now)%" }
            if let c = s.cyclesAdded, c > 0 { battery += " · +\(c) cycles" }
        }
        return VStack(alignment: .leading, spacing: Space.s) {
            SectionHeader(title: "This week") { EmptyView() }
            VStack(spacing: 0) {
                HealthRow(symbol: "exclamationmark.octagon.fill", title: "Out-of-memory events",
                          value: "\(jetsams)", bad: jetsams > 0)
                HealthRow(symbol: "memorychip", title: "Memory pressure high",
                          value: s.pressureMinutes == 0 ? "never" : hoursText(s.pressureMinutes), bad: s.pressureMinutes >= 120)
                HealthRow(symbol: "arrow.up.arrow.down", title: "Swap peaked at",
                          value: fmtMem(s.peakSwap), bad: s.peakSwap >= restartSwapBytes)
                HealthRow(symbol: "internaldrive", title: "Lowest free disk",
                          value: s.lowestFree.map(fmt) ?? "—", bad: (s.lowestFree ?? .max) < lowSpaceBytes)
                HealthRow(symbol: "moon.zzz.fill", title: "Kept the Mac awake",
                          value: awake.isEmpty ? "nothing" : awake, bad: s.awake.contains { $0.minutes >= 8 * 60 })
                HealthRow(symbol: "flame.fill", title: "Apps stuck at high CPU",
                          value: runaway.isEmpty ? "none" : runaway, bad: !s.runaway.isEmpty)
                HealthRow(symbol: "thermometer.medium", title: "Hot and slowed down",
                          value: s.hotMinutes == 0 ? "never" : hoursText(s.hotMinutes), bad: s.hotMinutes >= 30)
                HealthRow(symbol: "bubble.left.and.bubble.right.fill", title: "Most Claude Code sessions",
                          value: "\(max(s.peakClaudeSessions, mem.claudeSessions))",
                          bad: max(s.peakClaudeSessions, mem.claudeSessions) >= claudeSessionHint * 2)
                if bat.hasBattery {
                    HealthRow(symbol: "battery.100percent", title: "Battery health", value: battery,
                              bad: !bat.stats.conditionOK)
                }
            }
        }
    }

    private var startup: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            SectionHeader(title: "Starts with your Mac") {
                Button(action: actions.loginItems) {
                    Text("Login Items…").font(.caption2)
                }
                .buttonStyle(.link)
                .help("Open System Settings → General → Login Items & Extensions, where you can turn these off")
            }
            if health.startup.isEmpty {
                Text("No extra background items found.").font(.caption).foregroundStyle(.tertiary)
            } else {
                VStack(spacing: 0) {
                    ForEach(health.startup.prefix(8)) { item in StartupRow(item: item, reveal: actions.reveal) }
                }
                .padding(.horizontal, -rowBleed)
                if health.startup.count > 8 {
                    Text("+ \(health.startup.count - 8) more").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            Text("Apps you added as login items are listed in System Settings, not here.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }
}

struct HealthRow: View {
    let symbol: String
    let title: String
    let value: String
    let bad: Bool

    var body: some View {
        HStack(spacing: Space.s) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(bad ? Color.orange : Color.secondary)
                .frame(width: 18)
            Text(title).font(.system(size: 12))
            Spacer(minLength: Space.s)
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(bad ? Color.orange : Color.primary)
                .lineLimit(1).truncationMode(.tail)
        }
        .padding(.vertical, 4)
    }
}

struct RestartCard: View {
    let reason: String
    let restart: () -> Void

    var body: some View {
        HStack(spacing: Space.s) {
            Label(reason, systemImage: "arrow.clockwise.circle.fill")
                .font(.callout.weight(.medium))
                .foregroundStyle(.blue)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.s)
            Button("Restart…", action: restart).controlSize(.small)
        }
        .padding(.horizontal, Space.m).padding(.vertical, Space.s)
        .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: Space.radius, style: .continuous))
    }
}

struct StartupRow: View {
    let item: StartupItem
    let reveal: (String) -> Void
    @State private var hover = false

    var body: some View {
        Button { reveal(item.plist) } label: {
            HStack(spacing: Space.s) {
                Group {
                    if let b = item.bundlePath { Image(nsImage: appIcon(b)).resizable() }
                    else { Image(systemName: "gearshape.2.fill").font(.system(size: 11)).foregroundStyle(.secondary) }
                }
                .frame(width: 18, height: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.owner).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Text(item.label).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: Space.s)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(item.scope).font(.caption2).foregroundStyle(.secondary)
                    if item.alwaysOn { Text("always running").font(.caption2).foregroundStyle(.orange) }
                }
            }
            .padding(.horizontal, rowBleed).padding(.vertical, 3)
            .contentShape(Rectangle())
            .background(hover ? Color.primary.opacity(0.06) : .clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Show \(item.plist) in Finder")
    }
}
