import AppKit
import Darwin

let appID = "com.surteesstudios.Bartender"
private let quickLookID = appID + ".BartenderQuickLookExtension"
private let loginID = appID + "StartAtLoginHelper"
private let hideID = "com.surteesstudios.HideMenuBarHelper"
private let helperIDs = [quickLookID, loginID, hideID]
private let appName = "Bartender 5.app"

struct Problem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Kind: String, CaseIterable, Codable, Identifiable {
    case app, settings, cache, helper, group, report
    var id: Self { self }
    var title: String {
        switch self {
        case .app: return "应用程序"
        case .settings: return "配置与支持文件"
        case .cache: return "缓存与网络数据"
        case .helper: return "扩展与登录助手"
        case .group: return "共享容器"
        case .report: return "日志与崩溃报告"
        }
    }
    var hint: String {
        switch self {
        case .app: return "仅包含已核对标识符和版本的应用"
        case .settings: return "菜单栏布局、快捷键和个人偏好"
        case .cache: return "本地缓存及网页存储"
        case .helper: return "快速查看、开机启动与菜单栏助手"
        case .group: return "主程序和扩展共用的数据与脚本"
        case .report: return "由 macOS 保存的诊断信息"
        }
    }
}

struct Identity: Codable, Equatable {
    let device: Int32
    let inode: UInt64
    let directory: Bool
    init(_ s: stat) {
        device = s.st_dev
        inode = s.st_ino
        directory = (s.st_mode & S_IFMT) == S_IFDIR
    }
}

func metadata(_ u: URL) throws -> stat? {
    var s = stat()
    if lstat(u.path, &s) == 0 { return s }
    if errno == ENOENT { return nil }
    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
}

func requireDirectory(_ u: URL) throws {
    guard let info = try metadata(u), Identity(info).directory,
          u.resolvingSymlinksInPath().path == u.path else {
        throw Problem("目录不存在或经过了链接，已跳过。")
    }
}

struct Item: Identifiable, Equatable {
    let id: String
    let url: URL
    let kind: Kind
    let identity: Identity
    let bytes: Int64?
    var ownerName: String? = nil
    var display: String { id.hasPrefix("/") ? id : "~/" + id }
    var isContainer: Bool {
        id.hasPrefix("Library/Containers/") || id.hasPrefix("Library/Group Containers/")
    }
    var containerTitle: String {
        if let ownerName { return ownerName + " 应用数据" }
        switch url.lastPathComponent {
        case quickLookID: return "快速查看扩展"
        case loginID: return "登录助手"
        case hideID: return "菜单栏隐藏助手"
        case appID: return "Bartender 应用数据"
        default: return "Bartender 共享容器"
        }
    }
}

struct Scan {
    var items = [Item]()
    var issues = [String]()
    var installed = [URL]()
    var running = [String]()
    var traces = [Trace]()
    var ownerName: String? = nil
    var blockedReason: String? = nil
    var incompatible: Bool {
        blockedReason != nil || !installed.isEmpty || !running.isEmpty
    }
    var warning: String? {
        if let blockedReason { return blockedReason }
        if !running.isEmpty { return "请先退出正在运行的 " + running.joined(separator: "、") + "，再重新扫描。" }
        if !installed.isEmpty {
            return "发现另一份可能共用数据的 " + (ownerName ?? "Bartender") + "，已暂停清理。\n" + installed.map(\.path).joined(separator: "\n")
        }
        return nil
    }
}

struct Catalog {
    let home: URL
    let applications: URL
    let live: Bool
    let target: AppTarget?
    private let quick: Bool
    private let locations: [String: Kind]
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         applications: URL = URL(fileURLWithPath: "/Applications"), live: Bool = true, target: AppTarget? = nil, quick: Bool = false) {
        self.home = target == nil ? home.resolvingSymlinksInPath() : home
        self.applications = target == nil ? applications.resolvingSymlinksInPath() : applications
        self.live = live
        self.target = target
        self.quick = quick
        locations = target.map(Self.exactLocations) ?? Self.names
    }

    // Never derive generic cleanup paths from a display name, a vendor, an app
    // group or a wildcard. A receipt must reproduce the same closed set of keys.
    private static func exactLocations(_ target: AppTarget) -> [String: Kind] {
        let id = target.bundleID
        guard AppTarget.validID(id) else { return [:] }
        var paths: [String: Kind] = [
            "Library/Application Support/" + id: .settings,
            "Library/Preferences/" + id + ".plist": .settings,
            "Library/Saved Application State/" + id + ".savedState": .settings,
            "Library/Containers/" + id: .settings,
            "Library/Application Scripts/" + id: .settings,
            "Library/Caches/" + id: .cache,
            "Library/WebKit/" + id: .cache,
            "Library/HTTPStorages/" + id: .cache,
            "Library/HTTPStorages/" + id + ".binarycookies": .cache,
            "Library/Cookies/" + id + ".binarycookies": .cache,
            "Library/Logs/" + id: .report,
            "Library/Logs/" + id + ".log": .report
        ]
        if let url = target.url {
            guard AppTarget.allowedPath(url, backup: false) else { return [:] }
            paths[url.path] = .app
        }
        return paths
    }

    func supportsBackup() -> Bool {
        guard let target else { return true }
        guard !locations.isEmpty else { return false }
        guard let url = target.url else { return true }
        // The path has already passed AppTarget.allowedPath. A backup remains
        // readable if an app was moved or upgraded. Recheck its ID and version
        // in scan/verify before any move, not while indexing backup history.
        let parent = url.deletingLastPathComponent()
        let roots = [applications, home.appendingPathComponent("Applications", isDirectory: true)]
        guard let root = roots.first(where: { url.path.hasPrefix($0.path + "/") }),
              parent.pathComponents.dropFirst(root.pathComponents.count).allSatisfy({
                  !$0.hasPrefix(".") && $0.lowercased() != "contents"
              }) else { return false }
        let fd = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return errno == ENOENT }
        defer { close(fd) }
        var info = stat()
        guard fstatat(fd, url.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return errno == ENOENT }
        return info.st_mode & S_IFMT != S_IFLNK
    }

    private static let byHost = "Library/Preferences/ByHost/"
    private func isHostPreference(_ key: String) -> Bool {
        guard let target, !locations.isEmpty else { return false }
        let prefix = Self.byHost + target.bundleID + "."
        guard key.hasPrefix(prefix), key.hasSuffix(".plist") else { return false }
        let uuid = key.dropFirst(prefix.count).dropLast(6)
        return uuid.utf8.count == 36 && UUID(uuidString: String(uuid)) != nil
    }
    private static let names: [String: Kind] = {
        var map: [String: Kind] = [:]
        func add(_ kind: Kind, _ list: [String]) {
            for location in list { map["Library/" + location] = kind }
        }
        map["/Applications/" + appName] = .app
        map["Applications/" + appName] = .app
        add(.settings, [
            "Application Support/Bartender", "Application Support/" + appID,
            "Application Support/" + appID + ".revenuecat",
            "Preferences/" + appID + ".plist", "Saved Application State/" + appID + ".savedState",
            "Containers/" + appID, "Application Scripts/" + appID
        ])
        add(.cache, ["Caches/" + appID, "Caches/" + appID + ".revenuecat",
                     "HTTPStorages/" + appID, "HTTPStorages/" + appID + ".binarycookies",
                     "Cookies/" + appID + ".binarycookies", "WebKit/" + appID])
        for helper in helperIDs {
            add(.helper, ["Containers/" + helper, "Application Scripts/" + helper,
                          "Preferences/" + helper + ".plist", "Caches/" + helper])
        }
        for team in ["8DD663WDX4", "24J875RH8J"] {
            let group = team + "." + appID
            add(.group, ["Application Scripts/" + group, "Group Containers/" + group,
                         "Preferences/" + group + ".plist"])
        }
        add(.report, ["Logs/Bartender", "Logs/Bartender 5", "Logs/" + appID])
        return map
    }()

    private static let uuid = "[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}"
    private static let patterns: [(String, String, Kind)] = [
        ("Library/Preferences/ByHost", #"^com\.surteesstudios\.Bartender\."# + uuid + #"\.plist\z"#, .settings),
        ("Library/Application Support/CrashReporter", "^Bartender 5_" + uuid + #"\.plist\z"#, .report),
        ("Library/Logs/DiagnosticReports", #"^Bartender 5-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}(?:\.[0-9]+)?\.(?:ips|crash|hang|spin)\z"#, .report),
        ("Library/Logs/DiagnosticReports/Retired", #"^Bartender 5-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}(?:\.[0-9]+)?\.(?:ips|crash|hang|spin)\z"#, .report)
    ]
    // Backups never supply a free-form destination. Rebuild it from the same allowlist as discovery.
    func resolve(_ key: String) throws -> (URL, Kind) {
        if let target {
            let allowed = locations[key] ?? (isHostPreference(key) ? .settings : nil)
            guard let kind = allowed else { throw Problem("路径不在此应用的清理范围内。") }
            if kind == .app, let url = target.url { return (url, kind) }
            return (home.appendingPathComponent(key, isDirectory: false), kind)
        }
        var kind = Self.names[key]
        if kind == nil {
            for (dir, pattern, category) in Self.patterns where key.hasPrefix(dir + "/") {
                let name = String(key.dropFirst(dir.count + 1))
                if name.range(of: pattern, options: .regularExpression) != nil { kind = category; break }
            }
        }
        guard let kind else { throw Problem("路径不在 Bartender 清理范围内。") }
        let url = key.hasPrefix("/") ? applications.appendingPathComponent(appName) : home.appendingPathComponent(key)
        return (url, kind)
    }
    private func checkApp(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              dict["CFBundleIdentifier"] as? String == appID,
              let version = dict["CFBundleShortVersionString"] as? String else { return false }
        return version == "5" || version.hasPrefix("5.")
    }
    func verify(_ url: URL, key: String, against expected: Identity? = nil) throws -> Identity {
        let (destination, kind) = try resolve(key)
        if target != nil && destination.path != url.path && expected == nil {
            throw Problem("待处理的路径与扫描结果不符。")
        }
        try requireDirectory(url.deletingLastPathComponent())
        // requireDirectory verified the parent chain. lstat rejects a link at the leaf
        // without asking macOS to open a protected container or resolve its contents.
        guard let s = try metadata(url), [S_IFDIR, S_IFREG].contains(s.st_mode & S_IFMT) else {
            throw Problem("文件缺失或是链接，已跳过。")
        }
        let id = Identity(s)
        if (key.hasPrefix("Library/Containers/") || key.hasPrefix("Library/Group Containers/")) && !id.directory {
            throw Problem("容器不是文件夹，已跳过。")
        }
        if let expected, id != expected { throw Problem("扫描后文件已更换，请重新扫描。") }
        if let target {
            if kind == .app {
                guard id.directory else { throw Problem("应用程序包类型不符。") }
                let actual = url.path == key ? try AppTarget.read(url) : try AppTarget.readBackup(url)
                guard actual.bundleID == target.bundleID, actual.version == target.version else {
                    throw Problem("应用的标识或版本已变化，请重新选择。")
                }
            } else {
                let file = key.hasPrefix("Library/Preferences/") || key.hasPrefix("Library/Cookies/") ||
                    key == "Library/HTTPStorages/" + target.bundleID + ".binarycookies" ||
                    key == "Library/Logs/" + target.bundleID + ".log"
                guard id.directory != file else { throw Problem("项目类型不符，已跳过。") }
            }
            return id
        }
        if kind == .app && (!id.directory || !checkApp(url)) { throw Problem("应用的标识或版本不符。") }
        if Self.names[key] == nil && id.directory { throw Problem("报告类型不符。") }
        return id
    }
    private func estimate(_ url: URL, _ info: stat) -> Int64? {
        guard Identity(info).directory else { return info.st_size }
        // Batch checks need identities and paths, not a recursive walk of every cache.
        if quick { return nil }
        // Avoid probing the contents of other apps' protected containers just to compute a size.
        if ["Containers", "Group Containers"].contains(url.deletingLastPathComponent().lastPathComponent) { return nil }
        var total: Int64 = 0
        var visited = 0
        var ok = true
        guard let iter = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [],
                   errorHandler: { _, _ in ok = false; return false }) else { return nil }
        while let entry = iter.nextObject() as? URL {
            visited += 1
            // Avoid a long traversal of a large app or cache. Unknown is preferable
            // to showing a partial size as the total.
            if target != nil && visited > 4_000 { return nil }
            guard let s = try? metadata(entry), s.st_dev == info.st_dev else { return nil }
            if s.st_mode & S_IFMT == S_IFREG { total = min(Int64.max - s.st_size, total) + s.st_size }
            if s.st_mode & S_IFMT == S_IFLNK { iter.skipDescendants() }
        }
        return ok ? total : nil
    }
    private func scanTarget(_ target: AppTarget) -> Scan {
        let title = target.name.isEmpty ? target.bundleID : target.name
        var result = Scan(ownerName: title)
        guard !locations.isEmpty else {
            result.blockedReason = "应用标识或路径无效，已暂停清理。"
            return result
        }
        if let app = target.url {
            do {
                // The original path is absent while the app is in our backup.
                // A replacement at that same path must never authorize cleanup.
                try requireDirectory(app.deletingLastPathComponent())
                if let info = try metadata(app) {
                    let id = try verify(app, key: app.path)
                    result.items.append(Item(id: app.path, url: app, kind: .app, identity: id, bytes: estimate(app, info)))
                }
            } catch {
                result.blockedReason = "无法确认 \(title) 的应用程序包。\(CleanupDiagnosis.explain(error,url:app))"
                return result
            }
        }

        // The protected shared store is outside the default inventory. Keep
        // resolution support for individual records from older backup receipts.
        var keys = locations.compactMap { info -> String? in
            if info.value == .app { return nil }
            if info.key.hasPrefix("Library/Cookies/") { return nil }
            return info.key
        }
        let byHost = home.appendingPathComponent(Self.byHost, isDirectory: true)
        do {
            if try metadata(byHost) != nil {
                try requireDirectory(byHost)
                for name in try FileManager.default.contentsOfDirectory(atPath: byHost.path)
                    where name.hasPrefix(target.bundleID + ".") && isHostPreference(Self.byHost + name) {
                    keys.append(Self.byHost + name)
                }
            }
        } catch { result.issues.append("~/\(Self.byHost) · \(CleanupDiagnosis.explain(error,url:byHost))") }
        for key in keys.sorted() {
            do {
                let (url, kind) = try resolve(key)
                let parent = url.deletingLastPathComponent()
                guard try metadata(parent) != nil else { continue }
                try requireDirectory(parent)
                guard let info = try metadata(url) else { continue }
                let id = try verify(url, key: key)
                var item = Item(id: key, url: url, kind: kind, identity: id, bytes: estimate(url, info))
                if item.isContainer { item.ownerName = title }
                result.items.append(item)
            } catch { result.issues.append("~/\(key) · \(CleanupDiagnosis.explain(error,url:home.appendingPathComponent(key)))") }
        }

        // Include unregistered copies under the local Applications roots as
        // well as applications registered elsewhere (e.g. an external drive).
        let id = target.bundleID
        let candidates = AppTarget.installed(home: home, applications: applications)
        var duplicates = Set<String>()
        for app in candidates where app.bundleID.caseInsensitiveCompare(id) == .orderedSame {
            if let path = app.url?.path, path != target.url?.path { duplicates.insert(path) }
        }
        if live {
            let workspace = NSWorkspace.shared
            for url in workspace.urlsForApplications(withBundleIdentifier: id)
                where url.path != target.url?.path && !duplicates.contains(url.path) && AppTarget.allowedPath(url, backup: false) {
                if let copy = try? AppTarget.read(url), copy.bundleID.caseInsensitiveCompare(id) == .orderedSame {
                    duplicates.insert(url.path)
                }
            }
            result.running = workspace.runningApplications.compactMap { process in
                let ownID = process.bundleIdentifier?.caseInsensitiveCompare(id) == .orderedSame
                let inside = target.url.map { process.executableURL?.path.hasPrefix($0.path + "/") == true } ?? false
                return ownID || inside ? (process.localizedName ?? title) : nil
            }
        }
        result.installed = duplicates.sorted().map { URL(fileURLWithPath: $0, isDirectory: true) }
        return result
    }

    func scan() -> Scan {
        if let target { return scanTarget(target) }
        var result = Scan()
        var keys = Array(Self.names.keys)
        for (dir, pattern, _) in Self.patterns {
            let base = home.appendingPathComponent(dir)
            do {
                if try metadata(base) == nil { continue }
                try requireDirectory(base)
                for f in try FileManager.default.contentsOfDirectory(atPath: base.path)
                    where f.range(of: pattern, options: .regularExpression) != nil {
                    keys.append(dir + "/" + f)
                }
            } catch { result.issues.append("~/\(dir) · \(CleanupDiagnosis.explain(error,url:base))") }
        }
        for key in keys.sorted() {
            guard let (u, category) = try? resolve(key) else { continue }
            do {
                guard let info = try metadata(u) else { continue }
                let id = try verify(u, key: key)
                result.items.append(Item(id: key, url: u, kind: category, identity: id, bytes: estimate(u, info)))
            } catch {
                if category == .app && checkApp(u) { result.installed.append(u) }
                result.issues.append(key + " · " + CleanupDiagnosis.explain(error,url:home.appendingPathComponent(key)))
            }
        }
        if live {
            let workspace = NSWorkspace.shared
            let ids = [appID, appID + "-setapp"]
            let running = (ids + helperIDs).flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            result.running = running.compactMap { $0.localizedName ?? $0.bundleIdentifier }
            let scannedApps = result.items.filter { $0.kind == .app }.map { $0.url.path }
            let registered = ids.flatMap { workspace.urlsForApplications(withBundleIdentifier: $0) }
            let common = [applications, home.appendingPathComponent("Applications")].flatMap { root in
                ["Bartender", "Bartender 4", "Bartender 5", "Bartender 6", "Setapp/Bartender"].map { root.appendingPathComponent($0 + ".app") }
            }
            for url in registered + common where !scannedApps.contains(url.path) && !url.path.contains("/.Trash/") {
                guard let bid = Bundle(url: url)?.bundleIdentifier, ids.contains(bid),
                      !result.installed.contains(where: { $0.path == url.path }) else { continue }
                result.installed.append(url)
            }
            result.traces = Trace.scan()
        }
        return result
    }
}

enum Registration: Equatable, Sendable {
    case unchecked, reading, found, absent, unavailable
    static func parse(_ text: String, uid: uid_t, identifier: String = appID) -> Registration {
        RegistrationCache.parse(text, uid: uid).status(for: identifier)
    }
}

/// A session snapshot of this user's bundle identifiers, never of authorization
/// credentials, paths or the original multi-account report.
enum RegistrationCache: Equatable, Sendable {
    case unchecked, reading, loaded(Set<String>), unavailable

    func status(for identifier: String?) -> Registration {
        switch self {
        case .unchecked: return .unchecked
        case .reading: return .reading
        case .unavailable: return .unavailable
        case .loaded(let ids):
            guard let identifier else { return .unchecked }
            return ids.contains(identifier) ? .found : .absent
        }
    }

    /// Only a fresh, explicit refresh may replace a result or retry a failure.
    mutating func begin(refresh: Bool) -> Bool {
        guard self != .reading, self == .unchecked || refresh else { return false }
        self = .reading
        return true
    }

    static func parse(_ text: String, uid: uid_t) -> Self {
        var inAccount = false, seen = false
        var ids = Set<String>()
        let header = "Records for UID "
        let field = "Bundle Identifier:"
        for line in text.split(whereSeparator: \.isNewline) {
            let value = line.trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("Records for UID") {
                inAccount = false
                guard value.hasPrefix(header), let colon = value.firstIndex(of: ":") else { continue }
                let account = value[..<colon].dropFirst(header.count).trimmingCharacters(in: .whitespaces)
                inAccount = account == String(uid)
                if inAccount { seen = true }
            } else if inAccount && value.hasPrefix(field) {
                let id = value.dropFirst(field.count).trimmingCharacters(in: .whitespaces)
                if !id.isEmpty, !id.contains("/"), !id.contains(where: \.isWhitespace) { ids.insert(id) }
            }
        }
        return seen ? .loaded(ids) : .unavailable
    }

    static func read(uid: uid_t = getuid(), run: () throws -> (Int32, String) = {
        try command("/usr/bin/sfltool", ["dumpbtm"])
    }) -> Self {
        guard let response = try? run(), response.0 == 0 else { return .unavailable }
        return parse(response.1, uid: uid)
    }
}

private func command(_ path: String, _ arguments: [String]) throws -> (Int32, String) {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    timeout.cancel()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

func resetPrivacy() throws {
    let scan = Catalog().scan()
    guard !scan.incompatible && !scan.items.contains(where: { $0.kind == .app }) else {
        throw Problem("请先退出并移除 Bartender，再重置它的权限。")
    }
    let (status, message) = try command("/usr/bin/tccutil", ["reset", "All", appID])
    if status != 0 {
        throw Problem("macOS 未能重置权限。应用移除后，系统可能已经无法识别它。请在下方对应的设置页中选中 Bartender 5，若有减号请点按移除。\n\n" + String(message.prefix(350)))
    }
}
