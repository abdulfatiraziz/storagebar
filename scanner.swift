// StorageBar scanner: measures free space and what is using it.
import AppKit

let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser.path
let lowSpaceBytes: Int64 = 20_000_000_000          // bar turns red below this
let fullScanEvery: TimeInterval = 30 * 60
let freeSpaceEvery: TimeInterval = 60
/// Folders that hold code. Override with:
///   defaults write com.abdulfatiraziz.storagebar devRoots -array Developer Projects
let devRoots: [String] = {
    let names = UserDefaults.standard.stringArray(forKey: "devRoots")
        ?? ["Developer", "Projects", "code", "src", "dev", "repos", "GitHub", "work"]
    var seen = Set<String>()
    return names.map { "\(home)/\($0)" }.filter { path in
        // The disk is case-insensitive, so "code" and "Code" are the same folder: count it once.
        guard fm.fileExists(atPath: path) else { return false }
        return seen.insert((path as NSString).resolvingSymlinksInPath.lowercased()).inserted
    }
}()

// MARK: - Helpers

extension String { var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) } }

func fmt(_ bytes: Int64) -> String {
    if bytes < 0 { return "?" }
    let f = ByteCountFormatter()
    f.countStyle = .file
    f.allowedUnits = [.useGB, .useMB]
    return f.string(fromByteCount: bytes)
}

func short(_ path: String) -> String { path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path }

/// Node version managers keep npm/pnpm/yarn outside the PATH an app started by launchd gets,
/// so look in their stable "default" folders too (fnm, nvm, Volta, asdf, mise).
let toolDirs: [String] = {
    var dirs = ["\(home)/.local/share/fnm/aliases/default/bin",
                "\(home)/Library/Application Support/fnm/aliases/default/bin",
                "\(home)/.fnm/aliases/default/bin",
                "\(home)/.volta/bin", "\(home)/.asdf/shims", "\(home)/.local/share/mise/shims",
                "\(home)/.bun/bin", "\(home)/.local/bin"]
    let nvm = "\(home)/.nvm/versions/node"
    if let versions = try? fm.contentsOfDirectory(atPath: nvm) {
        dirs += versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(nvm)/\($0)/bin" }
    }
    return dirs
}()

let childEnv: [String: String] = {
    var e = ProcessInfo.processInfo.environment
    e["GIT_TERMINAL_PROMPT"] = "0"   // never hang on a credentials prompt
    e["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes -o ConnectTimeout=10"
    e["PATH"] = (["/usr/bin", "/bin", "/usr/sbin", "/sbin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/homebrew/bin"]
                 + toolDirs.filter { fm.fileExists(atPath: $0) }).joined(separator: ":")
    return e
}()

@discardableResult
func run(_ exe: String, _ args: [String], timeout: TimeInterval = 300) -> (out: String, code: Int32) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    p.environment = childEnv
    p.qualityOfService = .utility
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return ("", -1) }
    // Never let one stuck command (a privacy prompt, a dead mount) freeze the whole scan.
    let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    killer.cancel()
    return (String(decoding: data, as: UTF8.self), p.terminationStatus)
}

@discardableResult
func git(_ dir: String, _ args: String...) -> (out: String, code: Int32) {
    run("/usr/bin/git", ["-C", dir] + args)
}

func lines(_ s: String) -> [String] { s.split(separator: "\n").map(String.init) }

/// Folders macOS guards with a privacy prompt; sized one at a time so a pending prompt only blanks that one.
let guarded = Set(["Desktop", "Documents", "Downloads", "Music", "Pictures", "Movies"].map { "\(home)/\($0)" })

/// Sizes on disk for many paths at once (du -skx, batched).
func duSizes(_ paths: [String]) -> [String: Int64] {
    var result: [String: Int64] = [:]
    let normal = paths.filter { !guarded.contains($0) }
    var chunks = stride(from: 0, to: normal.count, by: 150).map { Array(normal[$0..<min($0 + 150, normal.count)]) }
    chunks += paths.filter { guarded.contains($0) }.map { [$0] }
    for chunk in chunks {
        let timeout: TimeInterval = chunk.count == 1 && guarded.contains(chunk[0]) ? 20 : 300
        for line in lines(run("/usr/bin/du", ["-skx"] + chunk, timeout: timeout).out) {
            let parts = line.split(separator: "\t", maxSplits: 1)
            if parts.count == 2, let kb = Int64(parts[0]) { result[String(parts[1])] = kb * 1024 }
        }
    }
    return result
}

func device(_ path: String) -> Int? {
    ((try? fm.attributesOfItem(atPath: path))?[.systemNumber] as? NSNumber)?.intValue
}

/// Sub-folders on the same disk. Mounts such as ~/OrbStack (NFS) are skipped: they hang when the app is closed.
func children(_ dir: String) -> [String] {
    let dev = device(dir)
    return ((try? fm.contentsOfDirectory(atPath: dir)) ?? [])
        .filter { $0 != ".DS_Store" }
        .map { "\(dir)/\($0)" }
        .filter { ((try? fm.attributesOfItem(atPath: $0))?[.type] as? FileAttributeType) == .typeDirectory
                  && device($0) == dev }
}

// MARK: - Model

struct Item { var name: String; var path: String; var bytes: Int64; var note = "" }

struct Worktree {
    var path: String, repo: String, bytes: Int64, dirty: Int, state: String   // merged | pushed | local
    var name: String { (repo as NSString).lastPathComponent + " / " + (path as NSString).lastPathComponent }
    var safeToRemove: Bool { state != "local" && dirty == 0 }
}

struct Report {
    var worktrees: [Worktree] = []
    var nodeModules: [Item] = []
    var caches: [Item] = []
    var media: [Item] = []
    var folders: [Item] = []
    var trash: Int64 = -1
    var swap: Int64 = 0
    var apps: Int64 = 0
    var at = Date()
}

func totalBytes(_ items: [Item]) -> Int64 { items.reduce(0) { $0 + $1.bytes } }

func diskSpace() -> (free: Int64, total: Int64) {
    let v = try? URL(fileURLWithPath: home).resourceValues(
        forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
    return (v?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(v?.volumeTotalCapacity ?? 0))
}

/// Space used by macOS's own volumes (system, Preboot, Recovery, Update), read from df.
func systemVolumesUsed() -> Int64 {
    let mounts: Set<String> = ["/", "/System/Volumes/Preboot", "/System/Volumes/Update", "/Volumes/Recovery"]
    return lines(run("/bin/df", ["-k"]).out).reduce(0) { sum, line in
        let cols = line.split(separator: " ", omittingEmptySubsequences: true)
        guard cols.count >= 9, let mount = cols.last, mounts.contains(String(mount)), let kb = Int64(cols[2]) else { return sum }
        return sum + kb * 1024
    }
}

// MARK: - Scanning

func mainRef(_ repo: String) -> String {
    let head = git(repo, "symbolic-ref", "-q", "--short", "refs/remotes/origin/HEAD").out.trimmed
    if !head.isEmpty { return head }
    for c in ["origin/main", "origin/master", "main", "master"]
    where git(repo, "rev-parse", "--verify", "-q", c).code == 0 { return c }
    return "HEAD"
}

func scanWorktrees() -> [Worktree] {
    let gitDirs = lines(run("/usr/bin/find", ["-x"] + devRoots + ["-maxdepth", "4", "-name", ".git", "-type", "d",
                                                         "-not", "-path", "*/node_modules/*"]).out)
    var found: [(path: String, repo: String)] = []
    for g in gitDirs {
        let repo = String(g.dropLast(5))
        let paths = lines(git(repo, "worktree", "list", "--porcelain").out)
            .filter { $0.hasPrefix("worktree ") }.map { String($0.dropFirst(9)) }
        for p in paths.dropFirst() where fm.fileExists(atPath: p) { found.append((p, repo)) }   // first = main checkout
    }
    let sizes = duSizes(found.map { $0.path })
    var mains: [String: String] = [:]
    return found.map { wt in
        let main = mains[wt.repo] ?? mainRef(wt.repo)
        mains[wt.repo] = main
        let dirty = lines(git(wt.path, "status", "--porcelain").out).count
        let head = git(wt.path, "rev-parse", "HEAD").out.trimmed
        var state = "local"
        if !head.isEmpty {
            if git(wt.repo, "merge-base", "--is-ancestor", head, main).code == 0 { state = "merged" }
            else if !git(wt.repo, "branch", "-r", "--contains", head).out.trimmed.isEmpty { state = "pushed" }
        }
        return Worktree(path: wt.path, repo: wt.repo, bytes: sizes[wt.path] ?? 0, dirty: dirty, state: state)
    }.sorted { $0.bytes > $1.bytes }
}

func scanNodeModules() -> [Item] {
    let paths = lines(run("/usr/bin/find", ["-x"] + devRoots + ["-name", "node_modules", "-type", "d", "-prune"]).out)
    let sizes = duSizes(paths)
    return paths.map { Item(name: short(String($0.dropLast("/node_modules".count))), path: $0, bytes: sizes[$0] ?? 0) }
        .sorted { $0.bytes > $1.bytes }
}

func scanCaches() -> [Item] {
    let extra = [".npm", ".cache", "Library/pnpm", ".bun/install/cache", ".gradle/caches", ".cocoapods"]
        .map { "\(home)/\($0)" }.filter { fm.fileExists(atPath: $0) }
    let paths = children("\(home)/Library/Caches") + extra
    let sizes = duSizes(paths)
    return paths.map { Item(name: short($0).replacingOccurrences(of: "~/Library/Caches/", with: ""),
                            path: $0, bytes: sizes[$0] ?? 0) }
        .filter { $0.bytes > 0 }.sorted { $0.bytes > $1.bytes }
}

func scanMedia() -> [Item] {
    // Spotlight answers in under a second; walking the whole home folder with find took 10+ minutes.
    let query = "kMDItemContentTypeTree == 'public.audiovisual-content' && kMDItemFSSize > 10000000"
    let files = lines(run("/usr/bin/mdfind", ["-onlyin", home, query]).out)
        .filter { !$0.hasPrefix("\(home)/Library/") && !$0.hasPrefix("\(home)/.Trash/") }
    var byFolder: [String: (bytes: Int64, count: Int)] = [:]
    for file in files {
        let size = ((try? fm.attributesOfItem(atPath: file))?[.size] as? NSNumber)?.int64Value ?? 0
        let dir = (file as NSString).deletingLastPathComponent
        byFolder[dir, default: (0, 0)].bytes += size
        byFolder[dir, default: (0, 0)].count += 1
    }
    return byFolder.map { Item(name: short($0.key), path: $0.key, bytes: $0.value.bytes,
                               note: "\($0.value.count) file\($0.value.count == 1 ? "" : "s")") }
        .sorted { $0.bytes > $1.bytes }
}

func scanTrash() -> Int64 {
    let t = "\(home)/.Trash"
    guard (try? fm.contentsOfDirectory(atPath: t)) != nil else { return -1 }   // needs Full Disk Access
    return duSizes([t])[t] ?? -1
}

func scanSwap() -> Int64 {
    let out = run("/usr/sbin/sysctl", ["-n", "vm.swapusage"]).out           // "... used = 7686.81M ..."
    guard let part = out.components(separatedBy: "used = ").dropFirst().first,
          let mb = Double(part.prefix { $0 != "M" }) else { return 0 }
    return Int64(mb * 1_048_576)
}

func scanFolders() -> [Item] {
    let skip = Set(["Library", ".Trash"].map { "\(home)/\($0)" } + devRoots)
    var paths = children(home).filter { !skip.contains($0) }
    for root in devRoots { paths += children(root).flatMap { children($0).isEmpty ? [$0] : children($0) } }
    paths += children("\(home)/Library/Application Support") + children("\(home)/Library/Containers")
    let sizes = duSizes(paths)
    return paths.map { Item(name: short($0), path: $0, bytes: sizes[$0] ?? 0) }
        .sorted { $0.bytes > $1.bytes }
}

func scanAll() -> Report {
    var r = Report()
    r.worktrees = scanWorktrees()
    r.nodeModules = scanNodeModules()
    r.caches = scanCaches()
    r.media = scanMedia()
    r.trash = scanTrash()
    r.swap = scanSwap()
    r.folders = scanFolders()
    let appDirs = ["/System/Volumes/Data/Applications", "\(home)/Applications"]
    r.apps = duSizes(appDirs).values.reduce(0, +)
    r.at = Date()
    return r
}

func busyPaths() -> [String] {
    lines(run("/usr/sbin/lsof", ["-d", "cwd", "-F", "n"]).out).filter { $0.hasPrefix("n") }.map { String($0.dropFirst()) }
}
