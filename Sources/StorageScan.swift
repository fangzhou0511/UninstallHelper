import AppKit
import Darwin

private func storageSum(_ a: Int64, _ b: Int64) -> Int64 { min(Int64.max - b, a) + b }

struct AppStorage: Sendable {
    var cache: Int64 = 0
    var settings: Int64 = 0
    var data: Int64 = 0
    var byPath: [String:Int64] = [:]
    var revisions: [String:Int] = [:]
    var protectedCount: Int = 0
    var incomplete: Int = 0
    var related: Int64 { storageSum(storageSum(cache, settings), data) }
}

struct RemnantEvidence: Sendable {
    var locations: [String] = []
    var bytes: Int64 = 0
    var incomplete: Int = 0
    var caution: Bool = false
    var byPath: [String:Int64] = [:]
    var revisions: [String:Int] = [:]
    var strong: Bool { Set(locations).count >= 2 && !caution && incomplete == 0 }
}

enum StorageScan {
    private enum Section { case cache, settings, data, container }
    private typealias Location = (folder: String, name: String, directory: Bool, section: Section)
    private struct Hosts {
        var byID = [String: [String]]()
        var incomplete = false
    }

    static func measure(_ app: AppTarget, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                        includeContainers: Bool = false) throws -> AppStorage {
        try Task.checkCancellation()
        guard AppTarget.validID(app.bundleID), home.isFileURL else { throw POSIXError(.EINVAL) }
        let library = home.appendingPathComponent("Library", isDirectory: true)
        return try scan(app.bundleID, in: library, hosts: hostFiles(library),
                        includeContainers: includeContainers, evidenceOnly: false).0
    }

    static func evidence(_ targets: [AppTarget], installed: [AppTarget],
                         home: URL = FileManager.default.homeDirectoryForCurrentUser,
                         live: Bool = true) throws -> [String: RemnantEvidence] {
        try Task.checkCancellation()
        guard home.isFileURL else { throw POSIXError(.EINVAL) }
        guard !targets.isEmpty else { return [:] }
        let library = home.appendingPathComponent("Library", isDirectory: true)
        let hosts = try hostFiles(library)
        var active = Set(installed.map { $0.bundleID.lowercased() })
        if live {
            active.formUnion(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() })
        }
        for app in installed {
            try Task.checkCancellation()
            if let url = app.url, AppTarget.allowedPath(url, backup: false) {
                try includeComponents(of: url, in: &active)
            }
        }
        var result: [String: RemnantEvidence] = [:]
        var lookups = [String: Bool]()
        for app in targets {
            try Task.checkCancellation()
            let id = app.bundleID
            guard app.url == nil, AppTarget.validID(id), result[app.id] == nil else { continue }
            let key = id.lowercased()
            let parts = key.split(separator: ".")
            guard let first = parts.first, !["apple", "group", "system"].contains(first),
                  first.utf8.allSatisfy({ (97...122).contains($0) }) else { continue }
            // Running and installed parents also own nested helper identifiers. Query
            // Launch Services for copies outside the standard Applications directories.
            var current = id[...]
            var found = false
            while current.contains(".") {
                let candidate = String(current)
                if active.contains(candidate.lowercased()) { found = true; break }
                if live {
                    if lookups[candidate] == nil {
                        lookups[candidate] = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: candidate)
                            .contains { url in
                                guard url.isFileURL, !url.pathComponents.contains(where: {
                                    [".trash", ".trashes"].contains($0.lowercased())
                                }) else { return false }
                                return FileManager.default.fileExists(atPath: url.path)
                            }
                    }
                    if lookups[candidate] == true { found = true; break }
                }
                guard let dot = current.lastIndex(of: ".") else { break }
                current = current[..<dot]
            }
            if found { continue }
            let (storage, locations) = try scan(id, in: library, hosts: hosts,
                                                includeContainers: false, evidenceOnly: true)
            guard !locations.isEmpty else { continue }
            let caution = questionable(key, parts: parts) || active.contains { $0.hasPrefix(key + ".") }
            result[app.id] = RemnantEvidence(locations: locations, bytes: storage.related,
                                             incomplete: storage.incomplete, caution: caution, byPath: storage.byPath, revisions:storage.revisions)
        }
        return result
    }

    private static func questionable(_ id: String, parts: [Substring]) -> Bool {
        guard parts.count >= 3, let last = parts.last, last.count > 1, last != parts[1] else { return true }
        let generic: Set<Substring> = ["shared", "common", "system", "global", "group", "core", "vendor",
            "framework", "services", "defaults", "settings", "preferences", "cache", "data", "sdk", "support"]
        if !generic.isDisjoint(with: parts.dropFirst(2)) { return true }
        let suffixes = ["helper", "agent", "daemon", "extension", "appex", "plugin", "widget", "xpc",
                        "service", "updater", "update", "installer", "launcher", "loginitem", "quicklook",
                        "findersync", "fileprovider", "crashreporter", "crashpad", "sparkle", "revenuecat"]
        return parts.dropFirst(2).contains { component in
            suffixes.contains { component.hasSuffix($0) }
        } || id.hasPrefix("org.webkit.") || UUID(uuidString: String(last)) != nil
    }

    private static func scan(_ id: String, in library: URL, hosts: Hosts,
                             includeContainers: Bool, evidenceOnly: Bool) throws -> (AppStorage, [String]) {
        // All names derive from the exact ID. User data takes precedence over caches
        // when the same physical inode has names in several different locations.
        var sites: [Location] = [
            ("Application Support", id, true, .data),
            ("WebKit", id, true, .data),
            ("HTTPStorages", id, true, .data),
            ("HTTPStorages", id + ".binarycookies", false, .data),
            ("Saved Application State", id + ".savedState", true, .data),
            ("Preferences", id + ".plist", false, .settings)
        ]
        for name in hosts.byID[id] ?? [] {
            sites.append(("Preferences/ByHost", name, false, .settings))
        }
        if !evidenceOnly {
            sites += [
                ("Application Scripts", id, true, .data),
                // Never probe the protected, shared Cookies directory for an inventory.
                ("Containers", id, true, .container),
                ("Logs", id, true, .cache),
                ("Logs", id + ".log", false, .cache)
            ]
        }
        sites.append(("Caches", id, true, .cache))
        var ledger = AppFootprint.Ledger()
        var stats = AppStorage(incomplete: hosts.incomplete ? 1 : 0)
        var locations = [String]()
        for site in sites {
            try Task.checkCancellation()
            let parent = library.appendingPathComponent(site.folder, isDirectory: true)
            // Only inspect the exact name from the parent. Opening another app's
            // container itself is reserved for explicit includeContainers requests.
            let fd = open(parent.path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard fd >= 0 else {
                if errno != ENOENT { stats.incomplete += 1 }
                continue
            }
            defer { close(fd) }
            var info = stat()
            guard fstatat(fd, site.name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno != ENOENT { stats.incomplete += 1 }
                continue
            }
            guard info.st_mode & S_IFMT == (site.directory ? S_IFDIR : S_IFREG) else {
                stats.incomplete += 1
                continue
            }
            if site.section == .container && !includeContainers {
                stats.protectedCount += 1
                continue
            }
            let location = site.folder == "Preferences/ByHost" ? "Preferences" : site.folder
            if !locations.contains(location) { locations.append(location) }
            do {
                let key = "Library/" + site.folder + "/" + site.name
                let bytes: Int64
                if site.directory {
                    let size = try ledger.measure(parent.appendingPathComponent(site.name, isDirectory:true),trackChanges:evidenceOnly)
                    bytes = size.bytes
                    stats.revisions[key] = size.revision
                } else {
                    bytes = try ledger.fileBytes(info)
                    if evidenceOnly {
                        var state = Hasher()
                        state.combine(info.st_dev)
                        state.combine(info.st_ino)
                        state.combine(info.st_size)
                        state.combine(info.st_mtimespec.tv_sec)
                        state.combine(info.st_mtimespec.tv_nsec)
                        state.combine(info.st_ctimespec.tv_sec)
                        state.combine(info.st_ctimespec.tv_nsec)
                        stats.revisions[key] = state.finalize()
                    }
                }
                stats.byPath[key] = bytes
                switch site.section {
                case .cache: stats.cache = storageSum(stats.cache, bytes)
                case .settings: stats.settings = storageSum(stats.settings, bytes)
                case .data, .container: stats.data = storageSum(stats.data, bytes)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { stats.incomplete += 1 }
        }
        try Task.checkCancellation()
        return (stats, locations)
    }

    // One shallow ByHost lookup for a whole set of possible remnants. The host
    // suffix must be a complete UUID, not an arbitrary dotted helper identifier.
    private static func hostFiles(_ library: URL) throws -> Hosts {
        var hosts = Hosts()
        let folder = library.appendingPathComponent("Preferences/ByHost", isDirectory: true)
        do {
            try list(folder) { name in
                guard name.hasSuffix(".plist") else { return }
                let stem = name.dropLast(6)
                guard let dot = stem.lastIndex(of: ".") else { return }
                let uuid = stem[stem.index(after: dot)...]
                guard uuid.utf8.count == 36, UUID(uuidString: String(uuid)) != nil else { return }
                let id = String(stem[..<dot])
                guard AppTarget.validID(id) else { return }
                hosts.byID[id, default: []].append(name)
            }
        } catch is CancellationError { throw CancellationError() }
        catch { hosts.incomplete = true }
        return hosts
    }

    // Embedded components need not share the main identifier. Inspect metadata
    // of immediate code bundles only, without loading code or enumerating app data.
    private static func includeComponents(of app: URL, in ids: inout Set<String>) throws {
        let roots = ["PlugIns", "Extensions", "XPCServices", "Helpers", "Library/LoginItems",
                     "Library/SystemExtensions", "Library/LaunchServices", "Library/QuickLook"]
        for root in roots {
            let folder = app.appendingPathComponent("Contents/" + root, isDirectory: true)
            do {
                try list(folder) { name in
                    let ext = (name as NSString).pathExtension.lowercased()
                    guard ["app", "appex", "xpc", "bundle", "plugin", "systemextension", "qlgenerator"].contains(ext) else { return }
                    let plist = folder.appendingPathComponent(name + "/Contents/Info.plist", isDirectory: false)
                    let fd = open(plist.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
                    guard fd >= 0 else { return }
                    defer { close(fd) }
                    var info = stat()
                    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                          info.st_size > 0, info.st_size <= 4 * 1024 * 1024 else { return }
                    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                    guard let data = try? handle.read(upToCount: Int(info.st_size)),
                          let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                          let id = dict["CFBundleIdentifier"] as? String else { return }
                    ids.insert(id.lowercased())
                }
            } catch is CancellationError { throw CancellationError() }
            catch { continue }
        }
    }

    private static func list(_ folder: URL, visit: (String) -> Void) throws {
        try Task.checkCancellation()
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else {
            if errno == ENOENT { return }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard let dir = fdopendir(fd) else { close(fd); throw POSIXError(.EIO) }
        defer { closedir(dir) }
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let row = readdir(dir) else {
                if errno != 0 { throw POSIXError(.EIO) }
                break
            }
            if row.pointee.d_name.0 == 46 { continue }
            let length = Int(row.pointee.d_namlen)
            if let name = withUnsafeBytes(of: &row.pointee.d_name, { String(bytes: $0.prefix(length), encoding: .utf8) }) {
                visit(name)
            }
        }
    }
}
