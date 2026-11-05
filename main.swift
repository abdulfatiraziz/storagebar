// StorageBar: menu bar app that shows free disk space and what is using it
// (worktrees, node_modules, caches, media, Trash, swap, biggest folders), plus a live Memory tab
// (RAM, pressure, swap, top apps, out-of-memory events; see memory.swift).
// Build with ./build.sh. Nothing is ever deleted without a confirmation dialog.
import AppKit
import Charts
import SwiftUI

// MARK: - History (free space over time)

struct Sample: Codable, Identifiable {
    var date: Date
    var free: Int64
    var id: Date { date }
}

let historyURL: URL = {
    let dir = URL(fileURLWithPath: "\(home)/Library/Application Support/StorageBar")
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("history.json")
}()

// MARK: - Store

struct Category: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let color: Color
    let bytes: Int64
    let note: String
    var items: [Item] = []
    var openPath: String?
}

final class Store: ObservableObject {
    @Published var report: Report?
    @Published var free: Int64 = 0
    @Published var total: Int64 = 0
    @Published var scanning = false
    @Published var cleaning = false
    @Published var clearingCaches = false
    @Published var history: [Sample] = []
    /// Tallest the whole popover may be: the usable height of the menu bar's screen, minus room for the arrow.
    /// Set each time the panel opens; anything taller scrolls.
    @Published var maxPanelHeight: CGFloat = (NSScreen.main?.visibleFrame.height ?? 900) - 24
    /// "disk" or "memory": which tab the panel shows. Remembered between launches.
    @Published var tab = UserDefaults.standard.string(forKey: "tab") ?? "disk" {
        didSet { UserDefaults.standard.set(tab, forKey: "tab") }
    }

    var low: Bool { free < lowSpaceBytes }
    var used: Int64 { max(0, total - free) }
    var safeWorktrees: [Worktree] { report?.worktrees.filter { $0.safeToRemove } ?? [] }

    init() {
        if let data = try? Data(contentsOf: historyURL),
           let saved = try? JSONDecoder().decode([Sample].self, from: data) { history = saved }
        refreshFree()
    }

    func refreshFree() {
        (free, total) = diskSpace()
        // One point every 20 minutes, two weeks kept.
        if history.last.map({ Date().timeIntervalSince($0.date) > 20 * 60 }) ?? true {
            history.append(Sample(date: Date(), free: free))
            history.removeAll { Date().timeIntervalSince($0.date) > 14 * 86_400 }
            if let data = try? JSONEncoder().encode(history) { try? data.write(to: historyURL) }
        }
    }

    /// Non-overlapping slices of used space (node_modules and media inside worktrees count as worktrees).
    var categories: [Category] {
        guard let r = report else { return [] }
        let wtPaths = r.worktrees.map { $0.path + "/" }
        let outside = { (items: [Item]) in items.filter { i in !wtPaths.contains { i.path.hasPrefix($0) } } }
        let wtBytes = r.worktrees.reduce(0) { $0 + $1.bytes }
        let safe = safeWorktrees
        let dirty = r.worktrees.filter { $0.dirty > 0 }.count
        let nm = outside(r.nodeModules)
        let media = outside(r.media)
        let wtItems = r.worktrees.map { w -> Item in
            let state = ["merged": "merged", "pushed": "pushed", "local": "local only"][w.state] ?? w.state
            return Item(name: w.name, path: w.path, bytes: w.bytes,
                        note: w.dirty > 0 ? "\(state) · \(w.dirty) changes" : state)
        }
        var cats = [
            Category(id: "wt", title: "Worktrees", symbol: "arrow.triangle.branch", color: .purple, bytes: wtBytes,
                     note: "\(r.worktrees.count) total · \(dirty) with changes · \(fmt(safe.reduce(0) { $0 + $1.bytes })) cleanable",
                     items: wtItems),
            Category(id: "nm", title: "node_modules", symbol: "shippingbox.fill", color: .green, bytes: totalBytes(nm),
                     note: "\(nm.count) outside worktrees", items: nm),
            Category(id: "cache", title: "Caches", symbol: "archivebox.fill", color: .orange, bytes: totalBytes(r.caches),
                     note: "Apps rebuild these when cleared", items: r.caches),
            Category(id: "media", title: "Media", symbol: "film.stack.fill", color: .pink, bytes: totalBytes(media),
                     note: "Video & audio over 10 MB · \(media.count) folders", items: media),
            Category(id: "swap", title: "Swap", symbol: "memorychip.fill", color: .yellow, bytes: r.swap,
                     note: "Memory spill-over · a restart clears it"),
        ]
        if r.trash >= 0 {
            cats.append(Category(id: "trash", title: "Trash", symbol: "trash.fill", color: Color(white: 0.55), bytes: r.trash,
                                 note: "Empty it in Finder to free this", openPath: "\(home)/.Trash"))
        }
        // Split the rest so nothing hides in one giant slice.
        let inDev = { (p: String) in devRoots.contains { p.hasPrefix($0 + "/") } }
        let inHome = { (p: String) in (p as NSString).deletingLastPathComponent == home }
        let name = { (p: String) in (p as NSString).lastPathComponent }
        let devTotal = r.folders.filter { inDev($0.path) }.reduce(0) { $0 + $1.bytes }
        let projects = max(0, devTotal - wtBytes - totalBytes(nm) - totalBytes(media.filter { inDev($0.path) }))
        let appData = r.folders.filter { $0.path.hasPrefix("\(home)/Library/") }
        let cacheDirs: Set<String> = [".cache", ".npm", ".Trash"]
        let tools = r.folders.filter { inHome($0.path) && (name($0.path).hasPrefix(".") || name($0.path) == "homebrew")
                                       && !cacheDirs.contains(name($0.path)) }
        let homeFolders = r.folders.filter { inHome($0.path) && !name($0.path).hasPrefix(".")
                                             && !["homebrew", "Applications"].contains(name($0.path)) }
        cats += [
            Category(id: "system", title: "macOS", symbol: "apple.logo", color: .indigo, bytes: systemVolumesUsed(),
                     note: "The system itself, Preboot and Recovery"),
            Category(id: "apps", title: "Apps", symbol: "square.grid.2x2.fill", color: .blue, bytes: r.apps,
                     note: "/Applications and ~/Applications", openPath: "/Applications"),
            Category(id: "appdata", title: "App data", symbol: "folder.fill.badge.gearshape", color: .cyan,
                     bytes: totalBytes(appData), note: "Application Support & Containers", items: appData),
            Category(id: "tools", title: "Dev tools & AI CLIs", symbol: "terminal.fill", color: .brown,
                     bytes: totalBytes(tools), note: "Hidden folders: .claude, .codex, .gemini, .local, homebrew…",
                     items: tools),
            Category(id: "projects", title: "Projects", symbol: "chevron.left.forwardslash.chevron.right", color: .mint,
                     bytes: projects, note: "Code in Developer, minus worktrees & node_modules",
                     items: r.folders.filter { inDev($0.path) }),
            Category(id: "home", title: "Documents & home", symbol: "house.fill", color: .blue.opacity(0.6),
                     bytes: totalBytes(homeFolders), note: "Documents, Downloads, Desktop, Pictures…", items: homeFolders),
        ]
        let known = cats.reduce(0) { $0 + max(0, $1.bytes) }
        cats.append(Category(id: "other", title: "System data", symbol: "gearshape.2.fill", color: .gray,
                             bytes: max(0, used - known),
                             note: "Snapshots, logs, system caches and files apps can't read"))
        cats.sort { $0.bytes > $1.bytes }
        if r.trash < 0 {
            cats.append(Category(id: "trash", title: "Trash", symbol: "trash.fill", color: Color(white: 0.55), bytes: -1,
                                 note: "Give StorageBar Full Disk Access to measure", openPath: "\(home)/.Trash"))
        }
        return cats
    }
}

// MARK: - Panel

struct PanelActions {
    var rescan: () -> Void
    var clean: () -> Void
    var settings: () -> Void
    var quit: () -> Void
    var open: (String) -> Void
    var showMemory: () -> Void = {}
    var quitApp: (AppUsage) -> Void = { _ in }
    var batterySettings: () -> Void = {}
    var activityMonitor: () -> Void = {}
    var freeUpMemory: () -> Void = {}
    var clearCaches: () -> Void = {}
    var restart: () -> Void = {}
    var loginItems: () -> Void = {}
    var reveal: (String) -> Void = { _ in }
}

private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct PanelView: View {
    @ObservedObject var store: Store
    @ObservedObject var mem: MemoryStore
    @ObservedObject var bat: BatteryStore
    @ObservedObject var health: HealthStore
    let actions: PanelActions
    /// false only for --snapshot, which renders the full length (ImageRenderer can't draw a ScrollView).
    var scrolls = true
    @State var expanded: String?
    @State var showAll = false
    @State private var contentHeight: CGFloat = .infinity   // starts at the cap until the real height is measured

    /// Tab bar, footer, divider, gaps and padding: everything outside the scrolling part.
    private let chromeHeight: CGFloat = 132

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            tabPicker.padding(.horizontal, 16)
            if scrolls {
                // The tab bar and footer stay put; the middle scrolls when it's taller than the screen allows
                // (an expanded category, or a short screen).
                let cap = max(200, store.maxPanelHeight - chromeHeight)
                ScrollView(.vertical) {
                    content.background(GeometryReader { g in
                        Color.clear.preference(key: ContentHeightKey.self, value: g.size.height)
                    })
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(contentHeight, cap))
                .mask {   // a soft bottom edge says "there's more below" when the content doesn't fit
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .black.opacity(contentHeight > cap ? 0 : 1)],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: 20)
                    }
                }
                .onPreferenceChange(ContentHeightKey.self) { contentHeight = $0 }
            } else {
                content
            }
            Divider().padding(.horizontal, 16)
            Group {
                switch store.tab {
                case "memory": memoryFooter
                case "battery": batteryFooter
                case "health": healthFooter
                default: footer
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.vertical, 16)
        .frame(width: 400)
        .onChange(of: store.tab) { _, tab in if tab != "disk" { actions.showMemory() } }
    }

    /// The part between the tab bar and the footer. Padded inside the scroll view so row highlights aren't clipped.
    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            if store.tab == "memory" {
                MemoryPanel(mem: mem, quit: actions.quitApp, open: actions.open,
                            freeUp: actions.freeUpMemory, restart: actions.restart)
            } else if store.tab == "battery" {
                BatteryPanel(bat: bat, mem: mem, quit: actions.quitApp)
            } else if store.tab == "health" {
                HealthPanel(health: health, mem: mem, bat: bat,
                            actions: HealthActions(restart: actions.restart, loginItems: actions.loginItems,
                                                   reveal: actions.reveal))
            } else {
                diskPanel
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 2)
        .padding(.bottom, 14)   // clears the fade when scrolled to the end
    }

    private var tabPicker: some View {
        HStack(spacing: 2) {
            tabButton("disk", "Disk", "internaldrive", dot: store.low ? .red : nil)
            tabButton("memory", "Memory", "memorychip",
                      dot: mem.alertLevel == 2 ? .red : mem.alertLevel == 1 ? .orange : nil)
            tabButton("battery", bat.hasBattery ? "Battery" : "Power",
                      bat.stats.charging ? "battery.100percent.bolt" : bat.hasBattery ? "battery.75percent" : "powerplug",
                      dot: bat.alertLevel == 2 ? .red : bat.alertLevel == 1 ? .orange : nil)
            tabButton("health", "Health", "heart.text.square",
                      dot: restartReason(mem.stats) != nil || !mem.runaways.isEmpty ? .orange : nil)
        }
        .padding(2)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func tabButton(_ id: String, _ title: String, _ symbol: String, dot: Color?) -> some View {
        let on = store.tab == id
        return Button {
            withAnimation(.snappy(duration: 0.2)) { store.tab = id }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                Text(title)
                if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
            }
            .font(.system(size: 12, weight: on ? .semibold : .regular))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .background(on ? Color(nsColor: .controlBackgroundColor) : .clear,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .shadow(color: .black.opacity(on ? 0.12 : 0), radius: 1, y: 0.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var healthFooter: some View {
        HStack(spacing: 6) {
            Text("Checked every minute in the background").font(.caption).foregroundStyle(.secondary)
            Spacer()
            IconButton(symbol: "power", help: "Quit StorageBar", action: actions.quit)
        }
    }

    private var batteryFooter: some View {
        HStack(spacing: 6) {
            Text("Live · updates every \(Int(memoryLiveEvery)) s").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button(action: actions.batterySettings) {
                Label("Battery Settings", systemImage: "gearshape")
            }
            .controlSize(.small)
            IconButton(symbol: "power", help: "Quit StorageBar", action: actions.quit)
        }
    }

    private var memoryFooter: some View {
        HStack(spacing: 6) {
            Text("Live · updates every \(Int(memoryLiveEvery)) s").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button(action: actions.activityMonitor) {
                Label("Activity Monitor", systemImage: "chart.bar.xaxis")
            }
            .controlSize(.small)
            IconButton(symbol: "power", help: "Quit StorageBar", action: actions.quit)
        }
    }

    @ViewBuilder private var diskPanel: some View {
            header
            CapacityBar(categories: store.categories, total: store.total)
            if store.low { warning }
            if store.report == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("First scan… about a minute and a half").font(.callout).foregroundStyle(.secondary)
                }
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity)
            } else {
                VStack(spacing: 2) {
                    let cats = store.categories
                    let biggest = cats.map(\.bytes).max() ?? 1
                    ForEach(showAll ? cats : Array(cats.prefix(7))) { cat in
                        CategoryRow(category: cat, maxBytes: biggest, expanded: $expanded, open: actions.open)
                    }
                    if cats.count > 7 {
                        Button {
                            withAnimation(.snappy(duration: 0.25)) { showAll.toggle() }
                        } label: {
                            Label(showAll ? "Show less" : "Show \(cats.count - 7) more",
                                  systemImage: showAll ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, -8)   // rows pad 8 pt inside their hover background; this lines icons up with the header
            }
            HStack(spacing: 8) {
                Button(action: actions.clearCaches) {
                    Label(store.clearingCaches ? "Measuring caches…" : "Clear dev caches…", systemImage: "archivebox")
                }
                .controlSize(.small)
                .disabled(store.clearingCaches)
                .help("Runs each tool's own cleanup (Homebrew, npm, pnpm, Yarn, Bun, pip) and moves Xcode DerivedData "
                      + "to the Trash. Shows sizes and asks first.")
                Text("brew · npm · pnpm · pip · Xcode").font(.caption2).foregroundStyle(.tertiary)
            }
            HistoryChart(history: store.history)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("MACINTOSH HD")
                    .font(.caption2.weight(.semibold)).tracking(0.8)
                    .foregroundStyle(.secondary)
                Text(fmt(store.free))
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .foregroundStyle(store.low ? Color.red : Color.primary)
                    .contentTransition(.numericText())
                Text("free of \(fmt(store.total))")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Donut(categories: store.categories, free: store.free, total: store.total, low: store.low)
                .frame(width: 104, height: 104)
        }
    }

    private var warning: some View {
        Label("Under 20 GB free. Clean worktrees or caches below.", systemImage: "exclamationmark.triangle.fill")
            .font(.callout.weight(.medium))
            .foregroundStyle(.red)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var footer: some View {
        HStack(spacing: 6) {
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                Text(statusText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            let safeBytes = store.safeWorktrees.reduce(0) { $0 + $1.bytes }
            Button(action: actions.clean) {
                Label(store.cleaning ? "Checking…" : (safeBytes > 0 ? "Clean \(fmt(safeBytes))" : "Clean worktrees"),
                      systemImage: "wand.and.sparkles")
            }
            .buttonStyle(.borderedProminent)
            .tint(.purple)
            .controlSize(.small)
            .disabled(store.cleaning || store.report == nil)
            .help("Remove worktrees that are clean and already merged or pushed. Asks first.")
            IconButton(symbol: "arrow.clockwise", help: "Rescan now", busy: store.scanning, action: actions.rescan)
            IconButton(symbol: "gearshape", help: "Open Storage Settings", action: actions.settings)
            IconButton(symbol: "power", help: "Quit StorageBar", action: actions.quit)
        }
    }

    private var statusText: String {
        if store.scanning { return "Scanning…" }
        guard let at = store.report?.at else { return "Not scanned yet" }
        if Date().timeIntervalSince(at) < 60 { return "Scanned just now" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return "Scanned \(f.localizedString(for: at, relativeTo: Date()))"
    }
}

struct Donut: View {
    let categories: [Category]
    let free: Int64
    let total: Int64
    let low: Bool

    struct Slice: Identifiable { let id: String; let bytes: Int64; let color: Color }

    var body: some View {
        let slices = categories.filter { $0.bytes > 0 }.map { Slice(id: $0.id, bytes: $0.bytes, color: $0.color) }
            + [Slice(id: "free", bytes: free, color: Color.primary.opacity(0.08))]
        let pct = total > 0 ? Int((Double(total - free) / Double(total) * 100).rounded()) : 0
        ZStack {
            Chart(slices) { s in
                SectorMark(angle: .value("Size", Double(s.bytes)), innerRadius: .ratio(0.66), angularInset: 1.2)
                    .cornerRadius(3)
                    .foregroundStyle(s.color.gradient)
            }
            .chartLegend(.hidden)
            VStack(spacing: -2) {
                Text("\(pct)%")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundStyle(low ? Color.red : Color.primary)
                Text("used").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

struct CapacityBar: View {
    let categories: [Category]
    let total: Int64

    var body: some View {
        GeometryReader { g in
            HStack(spacing: 1.5) {
                ForEach(categories.filter { $0.bytes > 0 }) { c in
                    Rectangle()
                        .fill(c.color.gradient)
                        .frame(width: total > 0 ? max(2, g.size.width * CGFloat(c.bytes) / CGFloat(total)) : 0)
                        .help("\(c.title) · \(fmt(c.bytes))")
                }
                Spacer(minLength: 0)
            }
            .background(Color.primary.opacity(0.08))
            .clipShape(Capsule())
        }
        .frame(height: 10)
    }
}

struct CategoryRow: View {
    let category: Category
    let maxBytes: Int64
    @Binding var expanded: String?
    let open: (String) -> Void
    @State private var hover = false

    private var isOpen: Bool { expanded == category.id }
    private var canExpand: Bool { !category.items.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                if canExpand {
                    withAnimation(.snappy(duration: 0.25)) { expanded = isOpen ? nil : category.id }
                } else if let p = category.openPath {
                    open(p)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: category.symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(category.color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(category.title).font(.system(size: 13, weight: .medium))
                            Spacer()
                            Text(fmt(category.bytes))
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                        }
                        GeometryReader { g in
                            Capsule().fill(Color.primary.opacity(0.08))
                                .overlay(alignment: .leading) {
                                    Capsule().fill(category.color.gradient)
                                        .frame(width: maxBytes > 0 && category.bytes > 0
                                               ? max(3, g.size.width * CGFloat(category.bytes) / CGFloat(maxBytes)) : 0)
                                }
                        }
                        .frame(height: 4)
                        Text(category.note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Image(systemName: canExpand ? "chevron.right" : "arrow.up.forward.square")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .opacity(canExpand || category.openPath != nil ? 1 : 0)
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 8)
                .contentShape(Rectangle())
                .background(hover ? Color.primary.opacity(0.06) : .clear,
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { hover = $0 }

            if isOpen {
                VStack(spacing: 0) {
                    ForEach(category.items.prefix(8), id: \.path) { item in
                        ItemRow(item: item, color: category.color, open: open)
                    }
                    if category.items.count > 8 {
                        Text("+ \(category.items.count - 8) more")
                            .font(.caption).foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                    }
                }
                .padding(.leading, 38)
                .padding(.bottom, 4)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

struct ItemRow: View {
    let item: Item
    let color: Color
    let open: (String) -> Void
    @State private var hover = false

    var body: some View {
        Button { open(item.path) } label: {
            HStack(spacing: 8) {
                Circle().fill(color.opacity(0.8)).frame(width: 6, height: 6)
                VStack(alignment: .leading, spacing: 0) {
                    Text(item.name)
                        .font(.system(size: 12))
                        .lineLimit(1).truncationMode(.middle)
                    if !item.note.isEmpty {
                        Text(item.note).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Text(fmt(item.bytes)).font(.system(size: 12, design: .rounded)).monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .contentShape(Rectangle())
            .background(hover ? Color.primary.opacity(0.06) : .clear,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Open \(short(item.path)) in Finder")
    }
}

struct HistoryChart: View {
    let history: [Sample]

    var body: some View {
        let recent = history.filter { Date().timeIntervalSince($0.date) < 7 * 86_400 }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Free space · last 7 days").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if let first = recent.first, let last = recent.last, recent.count > 1 {
                    let delta = last.free - first.free
                    Text("\(delta >= 0 ? "+" : "−")\(fmt(abs(delta)))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(delta >= 0 ? Color.green : Color.red)
                }
            }
            if recent.count < 3 {
                Text("Recording free space every 20 minutes. The trend appears in about an hour.")
                    .font(.caption).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            } else {
                Chart {
                    ForEach(recent) { s in
                        AreaMark(x: .value("Time", s.date), y: .value("Free", gb(s.free)))
                            .foregroundStyle(LinearGradient(colors: [.accentColor.opacity(0.35), .accentColor.opacity(0.02)],
                                                            startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Time", s.date), y: .value("Free", gb(s.free)))
                            .foregroundStyle(Color.accentColor)
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                            .interpolationMethod(.monotone)
                    }
                    RuleMark(y: .value("Low", gb(lowSpaceBytes)))
                        .foregroundStyle(Color.red.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                        AxisGridLine()
                        AxisValueLabel { Text("\(Int(v.as(Double.self) ?? 0)) GB") }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisValueLabel(format: .dateTime.weekday(.abbreviated))
                    }
                }
                .frame(height: 84)
            }
        }
    }

    private func gb(_ b: Int64) -> Double { Double(b) / 1_000_000_000 }
}

struct IconButton: View {
    let symbol: String
    let help: String
    var busy = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            ZStack {
                if busy { ProgressView().controlSize(.mini) } else { Image(systemName: symbol) }
            }
            .font(.system(size: 12, weight: .medium))
            .frame(width: 24, height: 24)
            .background(hover ? Color.primary.opacity(0.1) : .clear, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .onHover { hover = $0 }
        .help(help)
    }
}

// MARK: - App

let memoryLiveEvery: TimeInterval = 3        // while the Memory tab is open
let memoryBackgroundEvery: TimeInterval = 15 // otherwise: RAM/pressure/swap only, for the menu bar warning

/// The drive icon follows the menu bar's own color (template) unless the disk is low, then it's red.
/// Menu bar buttons ignore contentTintColor for template images, so colors are baked into the image.
func menuBarDriveIcon(low: Bool) -> NSImage? {
    guard let base = NSImage(systemSymbolName: "internaldrive", accessibilityDescription: "Free disk space") else { return nil }
    if !low { base.isTemplate = true; return base }
    let img = base.withSymbolConfiguration(.init(paletteColors: [.systemRed])) ?? base
    img.isTemplate = false
    return img
}

/// " 36.3 GB" in the menu bar font, plus an amber (pressure warning or swap high) or red (critical)
/// memory chip when RAM is tight.
func menuBarTitle(free: Int64, low: Bool, memLevel: Int) -> NSAttributedString {
    let font = NSFont.menuBarFont(ofSize: 0)
    var attrs: [NSAttributedString.Key: Any] = [.font: font]
    if low { attrs[.foregroundColor] = NSColor.systemRed }
    let title = NSMutableAttributedString(string: " " + fmt(free), attributes: attrs)
    if memLevel > 0, let chip = NSImage(systemSymbolName: "memorychip.fill", accessibilityDescription: "Memory is tight")?
        .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .regular)
            .applying(.init(paletteColors: [memLevel == 2 ? .systemRed : .systemOrange]))) {
        chip.isTemplate = false
        let a = NSTextAttachment()
        a.image = chip
        a.bounds = CGRect(x: 0, y: (font.capHeight - chip.size.height) / 2, width: chip.size.width, height: chip.size.height)
        title.append(NSAttributedString(string: "  ", attributes: [.font: font]))
        title.append(NSAttributedString(attachment: a))
    }
    return title
}

final class App: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let popover = NSPopover()
    let store = Store()
    let mem = MemoryStore()
    let bat = BatteryStore()
    let health = HealthStore()
    let tracker = ActivityTracker()
    let notifier = Notifier()
    var bgTicks = 0
    let queue = DispatchQueue(label: "storagebar.scan", qos: .utility)
    var liveTimer: Timer?
    var pressureSource: DispatchSourceMemoryPressure?

    func applicationDidFinishLaunching(_ n: Notification) {
        status.button?.imagePosition = .imageLeading
        status.button?.target = self
        status.button?.action = #selector(togglePanel)

        let actions = PanelActions(
            rescan: { [weak self] in self?.rescan() },
            clean: { [weak self] in self?.clean() },
            settings: { [weak self] in
                self?.popover.performClose(nil)
                if let u = URL(string: "x-apple.systempreferences:com.apple.settings.Storage") { NSWorkspace.shared.open(u) }
            },
            quit: { NSApp.terminate(nil) },
            open: { [weak self] path in
                self?.popover.performClose(nil)
                NSWorkspace.shared.open(URL(fileURLWithPath: path))
            },
            showMemory: { [weak self] in self?.liveTick() },
            quitApp: { [weak self] app in self?.confirmQuit(app) },
            batterySettings: { [weak self] in
                self?.popover.performClose(nil)
                if let u = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") {
                    NSWorkspace.shared.open(u)
                }
            },
            activityMonitor: { [weak self] in
                self?.popover.performClose(nil)
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
            },
            freeUpMemory: { [weak self] in self?.freeUpMemory() },
            clearCaches: { [weak self] in self?.clearCaches() },
            restart: { [weak self] in self?.confirmRestart() },
            loginItems: { [weak self] in
                self?.popover.performClose(nil)
                if let u = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                    NSWorkspace.shared.open(u)
                }
            },
            reveal: { [weak self] path in
                self?.popover.performClose(nil)
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            })
        let host = NSHostingController(rootView: PanelView(store: store, mem: mem, bat: bat, health: health, actions: actions))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        updateBar()
        rescan()
        Timer.scheduledTimer(withTimeInterval: freeSpaceEvery, repeats: true) { [weak self] _ in
            self?.minuteTick()
        }
        let bg = Timer.scheduledTimer(withTimeInterval: memoryBackgroundEvery, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.mem.tick()
            self.updateBarIcon()
            // Every 30 s, a process sample for runaway apps (the open panel already samples every 3 s).
            self.bgTicks += 1
            if self.bgTicks % 2 == 0 && !(self.popover.isShown && self.store.tab != "disk") {
                self.mem.sampleApps { [weak self] in self?.checkAlerts() }
            }
        }
        bg.tolerance = 5
        // The kernel tells us the moment pressure changes, so the bar reacts before the next tick.
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        src.setEventHandler { [weak self] in
            self?.mem.tick()
            self?.updateBarIcon()
        }
        src.resume()
        pressureSource = src
        Timer.scheduledTimer(withTimeInterval: fullScanEvery, repeats: true) { [weak self] _ in self?.rescan() }
    }

    func applicationWillTerminate(_ n: Notification) { health.log.save() }

    @objc func togglePanel() {
        if popover.isShown {
            popover.performClose(nil)
        } else if let button = status.button {
            updateBar()
            if let screen = button.window?.screen ?? NSScreen.main {
                store.maxPanelHeight = screen.visibleFrame.height - 24
            }
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    func updateBar() {
        store.refreshFree()
        updateBarIcon()
    }

    /// Disk icon + free disk space, always. When RAM is tight a colored memory chip is added after the number.
    func updateBarIcon() {
        let s = mem.stats
        status.button?.image = menuBarDriveIcon(low: store.low)
        status.button?.attributedTitle = menuBarTitle(free: store.free, low: store.low, memLevel: mem.alertLevel)
        status.button?.toolTip = "\(fmt(store.free)) free on disk\n"
            + "Memory \(fmtMem(s.used)) of \(fmtMem(s.total)) · pressure \(s.pressure.label.lowercased()) · swap \(fmtMem(s.swapUsed))"
    }

    // MARK: Memory tab

    func popoverDidShow(_ n: Notification) {
        liveTick()
        liveTimer?.invalidate()
        liveTimer = Timer.scheduledTimer(withTimeInterval: memoryLiveEvery, repeats: true) { [weak self] _ in self?.liveTick() }
        liveTimer?.tolerance = 0.5
    }

    func popoverDidClose(_ n: Notification) {
        liveTimer?.invalidate()
        liveTimer = nil
    }

    /// Full process sample, only while the panel is open on the Memory or Battery tab.
    func liveTick() {
        guard popover.isShown, store.tab != "disk" else { return }
        if store.tab == "health" { health.refresh(); return }
        if store.tab == "battery" { bat.refresh() } else { mem.tick() }
        mem.sampleApps { [weak self] in self?.updateBarIcon() }
    }

    /// Once a minute: disk free space, battery history, sleep blockers, the weekly log and notifications.
    func minuteTick() {
        updateBar()
        bat.backgroundTick()
        health.log.record(mem: mem.stats, claudeSessions: mem.claudeSessions, free: store.free, bat: bat.stats,
                          blockers: bat.blockers, runaways: mem.runaways.map { $0.app.name })
        checkAlerts()
    }

    /// 6. One notification when a problem starts (see Notifier).
    func checkAlerts() {
        let s = mem.stats
        let top = mem.apps.prefix(2).map { "\($0.name) \(fmtMem($0.bytes))" }.joined(separator: ", ")
        notifier.update("memory", when: s.pressure == .critical, title: "Memory is critical",
                        body: "Apps may freeze. Biggest: \(top). Open StorageBar → Memory → Free up memory.")
        notifier.update("disk", when: store.low, title: "Disk almost full",
                        body: "\(fmt(store.free)) free. Open StorageBar to clean worktrees or dev caches.")
        let b = bat.stats
        notifier.update("heat", when: b.heat.rawValue >= Heat.serious.rawValue, title: "Your Mac is hot",
                        body: "macOS is slowing it down to cool off. Close heavy apps for a while.")
        var keys = Set<String>()
        for k in bat.blockers where b.present && !b.pluggedIn && Date().timeIntervalSince(k.since) > 3600 {
            let key = "awake-" + k.app
            keys.insert(key)
            notifier.update(key, when: true, title: "\(k.app) is keeping your Mac awake",
                            body: "For \(durationText(Date().timeIntervalSince(k.since))) while on battery. Finish or quit it to let the Mac sleep.")
        }
        for r in mem.runaways {
            let key = "runaway-" + r.app.name
            keys.insert(key)
            notifier.update(key, when: true, title: "\(r.app.name) is using a lot of CPU",
                            body: "\(Int(r.app.cpu))% for \(durationText(Date().timeIntervalSince(r.since))). It drains the battery and heats the Mac.")
        }
        notifier.clear(prefixes: ["awake-", "runaway-"], except: keys)
    }

    // MARK: One-click care (each asks first)

    /// Lets the user tick boxes in a normal alert. Returns the ticked indexes, or nil on Cancel.
    func checklist(_ title: String, _ info: String, _ items: [(String, Bool)], confirm: String) -> [Int]? {
        popover.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        let boxes = items.map { item -> NSButton in
            let b = NSButton(checkboxWithTitle: item.0, target: nil, action: nil)
            b.state = item.1 ? .on : .off
            stack.addArrangedSubview(b)
            return b
        }
        stack.setFrameSize(NSSize(width: max(360, stack.fittingSize.width), height: stack.fittingSize.height))
        a.accessoryView = stack
        a.addButton(withTitle: confirm)
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        return boxes.indices.filter { boxes[$0].state == .on }
    }

    /// 1. Quit big apps you haven't used for a while. Normal quit only.
    func freeUpMemory() {
        let list = idleCandidates(apps: mem.apps, tracker: tracker)
        guard !list.isEmpty else {
            popover.performClose(nil)
            let a = NSAlert()
            a.messageText = "No big apps to quit"
            a.informativeText = "No open app is using more than \(fmtMem(idleQuitMinBytes)). Try archiving finished Claude Code sessions."
            a.runModal()
            return
        }
        let items = list.map { c -> (String, Bool) in
            var t = "\(c.app.name) · \(fmtMem(c.app.bytes)) · "
            if c.idle < 60 { t += "in use now" }
            else if tracker.seenSinceLaunch(c.app.bundlePath ?? "") { t += "not used for \(durationText(c.idle))" }
            else { t += "not used since StorageBar started (\(durationText(c.idle)))" }
            if c.app.claudeSessions > 0 { t += " · stops \(c.app.claudeSessions) Claude Code sessions" }
            return (t, c.suggested)
        }
        guard let picked = checklist("Quit apps to free memory?",
                                     "Ticked apps haven't been used for 30+ minutes. Each gets a normal quit, so it can still ask you to save.",
                                     items, confirm: "Quit selected"), !picked.isEmpty else { return }
        for i in picked { list[i].running.terminate() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.mem.tick() }
    }

    /// 2. Clear dev caches with each tool's own command.
    func clearCaches() {
        guard !store.clearingCaches else { return }
        store.clearingCaches = true
        queue.async {
            let jobs = cacheJobs()
            DispatchQueue.main.async {
                guard !jobs.isEmpty else {
                    self.store.clearingCaches = false
                    self.popover.performClose(nil)
                    let a = NSAlert()
                    a.messageText = "No dev caches to clear"
                    a.runModal()
                    return
                }
                let items = jobs.map { j in ("\(j.name) · \(j.upTo ? "up to " : "")\(fmt(j.bytes))  (\(j.detail))", j.bytes > 50_000_000) }
                guard let picked = self.checklist("Clear dev caches?",
                                                  "Each tool clears its own cache and downloads things again when it needs them. "
                                                  + "Your projects and installed packages are not touched.",
                                                  items, confirm: "Clear selected"), !picked.isEmpty else {
                    self.store.clearingCaches = false
                    return
                }
                let before = diskSpace().free
                self.queue.async {
                    let failed = picked.filter { !jobs[$0].run() }.map { jobs[$0].name }
                    let freed = diskSpace().free - before
                    DispatchQueue.main.async {
                        self.store.clearingCaches = false
                        let done = NSAlert()
                        done.messageText = "Freed about \(fmt(max(0, freed)))"
                        if !failed.isEmpty { done.informativeText = "These didn't finish: " + failed.joined(separator: ", ") }
                        done.runModal()
                        self.rescan()
                    }
                }
            }
        }
    }

    /// 3. Restart the normal way, after asking.
    func confirmRestart() {
        popover.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Restart your Mac?"
        a.informativeText = (restartReason(mem.stats).map { $0 + "\n\n" } ?? "")
            + "Apps get a normal quit, so they can ask you to save. Any app can still stop the restart."
        a.addButton(withTitle: "Restart")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        if !requestRestart() {
            let e = NSAlert()
            e.messageText = "Couldn't ask macOS to restart"
            e.informativeText = "Use Apple menu → Restart… instead. (StorageBar may need permission under "
                + "System Settings → Privacy & Security → Automation.)"
            e.runModal()
        }
    }

    /// Normal quit (like Cmd-Q), never force: the app can still ask to save. Always asks first.
    func confirmQuit(_ app: AppUsage) {
        guard let b = app.bundlePath, b != Bundle.main.bundlePath,
              let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.path == b }) else { return }
        popover.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Quit \(app.name)?"
        var info = (app.bytes > 0 ? "It's using about \(fmtMem(app.bytes)). " : "")
            + "\(app.name) gets a normal quit, so it can still ask you to save your work."
        if app.claudeSessions > 0 {
            info += "\n\nThis also stops \(app.claudeSessions) running Claude Code session\(app.claudeSessions == 1 ? "" : "s"). "
                + "Archiving finished sessions in the Claude app is usually enough."
        }
        a.informativeText = info
        a.addButton(withTitle: "Quit \(app.name)")
        a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn { running.terminate() }
    }

    func rescan() {
        if store.scanning { return }
        store.scanning = true
        queue.async {
            let r = scanAll()
            DispatchQueue.main.async {
                withAnimation(.smooth) {
                    self.store.report = r
                    self.store.scanning = false
                }
                self.updateBar()
            }
        }
    }

    func clean() {
        guard !store.cleaning, let r = store.report else { return }
        store.cleaning = true
        queue.async {
            // Refresh remote branches so "merged/pushed" is current, then re-check everything.
            for repo in Set(r.worktrees.map { $0.repo }) { git(repo, "fetch", "--all", "--prune", "-q") }
            let busy = busyPaths()
            let candidates = scanWorktrees().filter { w in
                w.safeToRemove && !busy.contains { $0 == w.path || $0.hasPrefix(w.path + "/") }
            }
            DispatchQueue.main.async { self.confirm(candidates) }
        }
    }

    func confirm(_ candidates: [Worktree]) {
        popover.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)
        guard !candidates.isEmpty else {
            let a = NSAlert()
            a.messageText = "Nothing to clean"
            a.informativeText = "Every worktree either has uncommitted changes, has commits that aren't merged or pushed, or is open in an app."
            a.runModal()
            store.cleaning = false
            return
        }
        let bytes = candidates.reduce(0) { $0 + $1.bytes }
        var list = candidates.prefix(20).map { "• \($0.name)  (\(fmt($0.bytes)), \($0.state))" }
        if candidates.count > 20 { list.append("…and \(candidates.count - 20) more") }
        let a = NSAlert()
        a.messageText = "Remove \(candidates.count) worktree\(candidates.count == 1 ? "" : "s") and free \(fmt(bytes))?"
        a.informativeText = "Each one has no uncommitted changes, its commits are already merged or pushed, "
            + "and no app or terminal is using it. Branches and commits are kept.\n\n" + list.joined(separator: "\n")
        a.addButton(withTitle: "Remove \(candidates.count)")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else {
            store.cleaning = false
            return
        }
        queue.async {
            // Plain `git worktree remove` (no --force): git itself refuses anything with changes.
            let failed = candidates.filter { git($0.repo, "worktree", "remove", $0.path).code != 0 }
            DispatchQueue.main.async {
                self.store.cleaning = false
                let removed = candidates.count - failed.count
                let done = NSAlert()
                done.messageText = "Removed \(removed) worktree\(removed == 1 ? "" : "s")"
                if !failed.isEmpty {
                    done.informativeText = "Git kept these:\n" + failed.map { "• \($0.name)" }.joined(separator: "\n")
                }
                done.runModal()
                self.rescan()
            }
        }
    }
}

// `StorageBar --report` prints one scan to the terminal and exits (handy for checking numbers).
if CommandLine.arguments.contains("--report") {
    let (free, size) = diskSpace()
    let r = scanAll()
    print("Free \(fmt(free)) of \(fmt(size))")
    print("Worktrees \(fmt(r.worktrees.reduce(0) { $0 + $1.bytes })) (\(r.worktrees.count), \(r.worktrees.filter { $0.safeToRemove }.count) safe to clean)")
    for (label, items) in [("node_modules", r.nodeModules), ("Caches", r.caches), ("Media", r.media), ("Biggest folders", r.folders)] {
        print("\(label) \(fmt(totalBytes(items))) (\(items.count))")
        items.prefix(5).forEach { print("   \(fmt($0.bytes))  \($0.name) \($0.note)") }
    }
    print("Trash \(fmt(r.trash))\nSwap \(fmt(r.swap))")
    exit(0)
}

// `StorageBar --memory` prints RAM, pressure, swap, top apps and recent out-of-memory events.
if CommandLine.arguments.contains("--memory") {
    let mem = MemoryStore()
    mem.sampleNow()
    Thread.sleep(forTimeInterval: 1)   // a second sample gives CPU %
    mem.sampleNow()
    let s = mem.stats
    print("Used \(fmtMem(s.used)) of \(fmtMem(s.total)) · app \(fmtMem(s.app)) · wired \(fmtMem(s.wired)) · compressed \(fmtMem(s.compressed)) · cached \(fmtMem(s.cached))")
    print("Pressure \(s.pressure.label) (\(s.freePercent)% free) · swap \(fmtMem(s.swapUsed)) of \(fmtMem(s.swapTotal)) · swapins \(s.swapins) · swapouts \(s.swapouts)")
    print("Claude Code sessions: \(mem.claudeSessions)")
    for a in mem.apps.prefix(12) {
        print(String(format: "   %@  %5.1f%% CPU  %3d proc  %@", fmtMem(a.bytes), a.cpu, a.processes, a.name))
    }
    let d = mem.diagnostics
    print("Out-of-memory events (7 days): \(d.jetsams.count)\(d.readable ? "" : " (can't read \(diagnosticsDir))")")
    for e in d.jetsams + d.reports { print("   \(e.date.formatted(date: .abbreviated, time: .shortened))  \(e.title): \(e.detail)") }
    exit(0)
}

// `StorageBar --cleanup-plan` measures the dev caches "Clear dev caches" would offer. It clears nothing.
if CommandLine.arguments.contains("--cleanup-plan") {
    for j in cacheJobs() { print("\(j.upTo ? "up to " : "")\(fmt(j.bytes))  \(j.name)  (\(j.detail))") }
    exit(0)
}

// `StorageBar --startup` lists launch agents and daemons outside macOS (what the Health tab shows).
if CommandLine.arguments.contains("--startup") {
    for i in readStartupItems() { print("\(i.scope): \(i.owner) · \(i.label)\(i.alwaysOn ? " · always running" : "")") }
    print("Restart advice: \(restartReason(readMemStats()) ?? "none")")
    exit(0)
}

// `StorageBar --battery` prints charge, health, charger, power draw, heat, sleep blockers and top power users.
if CommandLine.arguments.contains("--battery") {
    let bat = BatteryStore()
    bat.refreshNow()
    let mem = MemoryStore()
    mem.sampleNow()
    Thread.sleep(forTimeInterval: 2)
    mem.sampleNow()
    let b = bat.stats
    print("\(b.percent)% · \(b.statusLine)")
    print("Health \(b.health.map { "\($0)%" } ?? "?") (\(b.condition ?? "condition unknown")) · \(b.cycles) of \(b.designCycles) cycles · \(b.fullMah) of \(b.designMah) mAh")
    print("Charger \(b.adapterName ?? "none") · Mac drawing \(b.systemWatts.map { String(format: "%.1f W", $0) } ?? "?") · heat \(b.heat.label) · low power mode \(b.lowPowerMode ? "on" : "off")")
    for k in bat.blockers { print("   awake: \(k.app) · \(k.what) for \(durationText(Date().timeIntervalSince(k.since))) (\(k.reason))") }
    for a in mem.apps.sorted(by: { $0.cpu > $1.cpu }).prefix(6) {
        print(String(format: "   %5.1f%% CPU  %@", a.cpu, a.name))
    }
    exit(0)
}

// `StorageBar --menubar-snapshot out.png` draws the menu bar item in its three memory states (for checking).
if let i = CommandLine.arguments.firstIndex(of: "--menubar-snapshot"), i + 1 < CommandLine.arguments.count {
    let free = diskSpace().free
    let size = NSSize(width: 200, height: 3 * 26)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: Int(size.height) * 2, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor(white: 0.93, alpha: 1).setFill()
    NSRect(origin: .zero, size: size).fill()
    for level in 0...2 {
        let y = size.height - CGFloat(level + 1) * 26 + 6
        menuBarDriveIcon(low: false)?.draw(in: NSRect(x: 8, y: y, width: 16, height: 14))
        menuBarTitle(free: free, low: false, memLevel: level).draw(at: NSPoint(x: 26, y: y - 1))
    }
    NSGraphicsContext.restoreGraphicsState()
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
    exit(0)
}

// `StorageBar --snapshot out.png [dark] [open-id]` renders the panel to an image (for checking the design).
if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
    let args = CommandLine.arguments
    let store = Store()
    let mem = MemoryStore()
    let bat = BatteryStore()
    let health = HealthStore()
    if args.contains("health") {
        store.tab = "health"
        bat.refreshNow()
        mem.sampleNow()
        health.refresh()
        if health.log.days.count < 2 {   // fake a week so the summary renders
            health.summary = WeekSummary(days: 7, since: Date().addingTimeInterval(-6 * 86_400), pressureMinutes: 14 * 60,
                                         criticalMinutes: 20, hotMinutes: 0, peakSwap: 3_300_000_000,
                                         lowestFree: 33_800_000_000, peakClaudeSessions: 16,
                                         awake: [("Claude", 40 * 60), ("ChatGPT", 12 * 60)], runaway: [("spotlightknowledged", 25)],
                                         healthThen: 99, healthNow: 99, cyclesAdded: 9)
        }
    } else if args.contains("battery") {
        store.tab = "battery"
        bat.refreshNow()
        mem.sampleNow()
        Thread.sleep(forTimeInterval: 1)
        mem.sampleNow()
        if bat.history.count < 3 {   // fake a day of history so the chart renders
            bat.history = (0..<96).map { i in
                let h = Double(i) / 4
                let pct = h < 9 ? 100 - Int(h * 8) : h < 11 ? 28 + Int((h - 9) * 26) : 80
                return ChargePoint(date: Date().addingTimeInterval(Double(i - 96) * 900), percent: pct, plugged: h >= 9)
            }
        }
    } else if args.contains("memory") {
        store.tab = "memory"
        mem.sampleNow()
        Thread.sleep(forTimeInterval: 1)
        mem.sampleNow()
        for i in 0..<30 {   // fake an hour of history so the chart renders
            mem.history.append(MemPoint(date: Date().addingTimeInterval(Double(i - 30) * 120),
                                        used: mem.stats.used - Int64(30 - i) * 40_000_000, pressure: i > 24 ? .warning : .normal))
        }
    } else {
        store.tab = "disk"
        store.report = scanAll()
    }
    let dark = args.contains("dark")
    let actions = PanelActions(rescan: {}, clean: {}, settings: {}, quit: {}, open: { _ in })
    // "window" draws through a real AppKit window with scrolling on, capped to a screen of `screen=<pt>`
    // usable height (default: this Mac's); "expanded" opens every disk category and the first one's items.
    let inWindow = args.contains("window")
    let expandedState = args.contains("expanded")
    if let h = args.first(where: { $0.hasPrefix("screen=") }).flatMap({ Double($0.dropFirst(7)) }) {
        store.maxPanelHeight = CGFloat(h) - 24
    }
    let view = PanelView(store: store, mem: mem, bat: bat, health: health, actions: actions, scrolls: inWindow,
                         expanded: expandedState ? store.categories.first(where: { !$0.items.isEmpty })?.id : nil,
                         showAll: expandedState)
        .background(dark ? Color(white: 0.16) : Color(white: 0.97))
        .environment(\.colorScheme, dark ? .dark : .light)
        .environment(\.controlActiveState, .key)
    if inWindow {
        MainActor.assumeIsolated {
            let host = NSHostingView(rootView: view)
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.contentView = host
            for _ in 0..<4 {   // let the height preference settle
                host.layoutSubtreeIfNeeded()
                window.setContentSize(host.fittingSize)
                RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            }
            print("panel height: \(Int(host.fittingSize.height)) pt (cap \(Int(store.maxPanelHeight)) pt)")
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1]))
            }
        }
        exit(0)
    }
    MainActor.assumeIsolated {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        renderer.isOpaque = true
        renderer.colorMode = .nonLinear   // plain 8-bit sRGB; the default can come out as HDR and look washed out
        // Redraw into an 8-bit sRGB context: the renderer's own image can carry an HDR profile and look washed out.
        if let cg = renderer.cgImage, let srgb = CGColorSpace(name: CGColorSpace.sRGB),
           let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
           case _ = ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height)),
           let flat = ctx.makeImage(),
           let png = NSBitmapImageRep(cgImage: flat).representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: args[i + 1]))
        }
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
