import Foundation
import Darwin

struct AppTarget: Codable, Equatable, Sendable, Identifiable {
    let name: String
    let bundleID: String
    let url: URL?
    let version: String?
    // Multiple installed copies can share a bundle identifier and their preferences.
    var id: String { bundleID + "|" + (url?.path ?? "") }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func validID(_ value: String) -> Bool {
        guard value.utf8.count <= 240, let first = value.utf8.first, letter(first) else { return false }
        let parts = value.utf8.split(separator: 46, omittingEmptySubsequences: false)
        guard parts.count > 1 else { return false }
        for part in parts {
            var hasText = false
            for byte in part {
                if letter(byte) || (48...57).contains(byte) { hasText = true }
                else if byte != 45 && byte != 95 { return false } // '-' and '_'
            }
            if !hasText { return false }
        }
        let key = value.lowercased()
        for protected in ["com.apple", "group.com.apple", "systemgroup.com.apple", "cn.local.uninstallhelper"] {
            if key == protected || key.hasPrefix(protected + ".") { return false }
        }
        return true
    }

    private static func letter(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte)
    }

    static func read(_ url: URL) throws -> AppTarget {
        try readBundle(url, backup: false)
    }

    static func readBackup(_ url: URL) throws -> AppTarget {
        try readBundle(url, backup: true)
    }

    private static let packageExtensions: Set<String> = [
        "app", "appex", "framework", "bundle", "plugin", "xpc", "kext", "prefpane", "saver",
        "photoslibrary", "photolibrary", "musiclibrary", "imovielibrary", "fcpbundle", "pkg", "mpkg",
        "xcarchive", "xcframework", "xcodeproj", "xcworkspace", "playground", "vst", "vst3", "component",
        "qlgenerator", "rtfd", "pages", "numbers", "key", "band", "logicx", "sparsebundle", "vmwarevm", "pvm"
    ]
    private static let blockedRoots: Set<String> = [
        "system", "bin", "sbin", "usr", "etc", "dev", "cores", "library", "var", "private"
    ]

    static func allowedPath(_ url: URL, backup: Bool) -> Bool {
        guard url.isFileURL, url.baseURL == nil, url.host?.isEmpty != false,
              url.query == nil, url.fragment == nil, url.user == nil, url.port == nil,
              url.standardizedFileURL.path == url.path, !url.path.utf8.contains(0) else { return false }
        let parts = url.pathComponents
        guard parts.count >= 2, parts[0] == "/" else { return false }
        let top = parts[1].lowercased()
        // /private/tmp is useful for locally built apps and isolated fixtures.
        if blockedRoots.contains(top) && !(top == "private" && parts.count > 2 && parts[2].lowercased() == "tmp") {
            return false
        }
        for component in parts.dropFirst().dropLast() {
            let key = component.lowercased()
            if [".", "..", ".trash", ".trashes"].contains(key) { return false }
            if packageExtensions.contains((key as NSString).pathExtension) { return false }
        }
        let leaf = url.lastPathComponent.lowercased()
        guard !leaf.isEmpty, !leaf.hasPrefix(".") else { return false }
        return backup || (url.pathExtension.lowercased() == "app" && leaf.count > 4)
    }

    private static func label(_ any: Any?) -> String? {
        guard let raw = any as? String else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value != ".", value != "..", value.utf8.count <= 240,
              !value.contains(where: { "/\\:*?[]".contains($0) }),
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return value
    }

    private static func readBundle(_ url: URL, backup: Bool) throws -> AppTarget {
        guard allowedPath(url, backup: backup) else {
            throw Failure("请选择独立的 .app 应用。不能选择系统目录、废纸篓或其他应用内的组件。")
        }
        // Read a fresh, bounded property list relative to open descriptors. Do not launch the
        // selected app, import its code or rely on Bundle's process-wide metadata cache.
        let dirFlags = O_RDONLY | O_DIRECTORY | O_CLOEXEC
        let root = open(url.path, dirFlags | O_NOFOLLOW_ANY)
        guard root >= 0 else { throw Failure("应用已移动、路径含符号链接或没有访问权限。") }
        defer { close(root) }
        let contents = openat(root, "Contents", dirFlags | O_NOFOLLOW)
        guard contents >= 0 else { throw Failure("无法验证应用的 Contents 目录。") }
        defer { close(contents) }
        let info = openat(contents, "Info.plist", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard info >= 0 else { throw Failure("无法安全读取应用的 Info.plist 文件。") }
        defer { close(info) }
        var status = stat()
        guard fstat(info, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
              status.st_size > 0, status.st_size <= 16 * 1024 * 1024 else {
            throw Failure("应用信息文件类型或大小异常。")
        }
        let handle = FileHandle(fileDescriptor: info, closeOnDealloc: false)
        guard let data = try? handle.read(upToCount: Int(status.st_size) + 1), data.count == status.st_size,
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              dict["CFBundlePackageType"] == nil || dict["CFBundlePackageType"] as? String == "APPL" else {
            throw Failure("找不到有效的 macOS 应用信息。")
        }
        guard let bundle = dict["CFBundleIdentifier"] as? String, validID(bundle) else {
            throw Failure("不能选择 Apple 系统组件、卸载助手自身或标识符无效的应用。")
        }
        let fallback = backup ? nil : label(url.deletingPathExtension().lastPathComponent)
        let name = label(dict["CFBundleDisplayName"]) ?? label(dict["CFBundleName"]) ?? fallback
            ?? bundle.components(separatedBy: ".").last ?? bundle
        let version = label(dict["CFBundleShortVersionString"]) ?? label(dict["CFBundleVersion"])
        return AppTarget(name: name, bundleID: bundle, url: url, version: version)
    }

    // Physical, one-level names only. Neither a symlink to a folder nor a symlink in
    // any ancestor is followed. The caller decides which directories to descend into.
    private static func children(_ url: URL, visit: (String, Bool) -> Void) {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return }
        guard let dir = fdopendir(fd) else { close(fd); return }
        defer { closedir(dir) }
        while !Task.isCancelled, let next = readdir(dir) {
            var row = next.pointee
            let length = Int(row.d_namlen)
            guard length > 0, row.d_name.0 != 46 else { continue }
            let string = withUnsafeBytes(of: &row.d_name) { bytes in
                String(bytes: bytes.prefix(length), encoding: .utf8)
            }
            guard let name = string else { continue }
            let directory: Bool
            switch Int32(row.d_type) {
            case DT_DIR: directory = true
            case DT_REG: directory = false
            case DT_UNKNOWN:
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                let kind = info.st_mode & S_IFMT
                guard kind == S_IFDIR || kind == S_IFREG else { continue }
                directory = kind == S_IFDIR
            default: continue
            }
            visit(name, directory)
        }
    }

    static func installed(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                          applications: URL = URL(fileURLWithPath: "/Applications")) -> [AppTarget] {
        var apps: [AppTarget] = []
        var scanned = Set<String>()
        func walk(_ base: URL, depth: Int) {
            guard base.isFileURL, scanned.insert(base.path).inserted else { return }
            children(base) { name, isDirectory in
                guard isDirectory else { return }
                let candidate = base.appendingPathComponent(name, isDirectory: true)
                let ext = candidate.pathExtension.lowercased()
                if ext == "app" {
                    if let target = try? read(candidate) { apps.append(target) }
                    return
                }
                guard depth < 3, !packageExtensions.contains(ext),
                      ![".trash", ".trashes", "contents", "__macosx"].contains(name.lowercased()) else { return }
                if !ext.isEmpty, (try? candidate.resourceValues(forKeys: [.isPackageKey]).isPackage) == true { return }
                walk(candidate, depth: depth + 1)
            }
        }
        walk(applications, depth: 0)
        walk(home.appendingPathComponent("Applications", isDirectory: true), depth: 0)
        return apps.sorted(by: ordered)
    }

    /// These are hints inferred from filenames, not evidence that an app was removed.
    /// Do not read preference contents, open app containers or crawl nested directories.
    static func remnants(excluding installed: [AppTarget],
                         home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [AppTarget] {
        guard home.isFileURL else { return [] }
        let active = Set(installed.map { $0.bundleID.lowercased() })
        var candidates: [String: AppTarget] = [:]
        for location in ["Preferences", "Caches", "Application Support", "HTTPStorages", "WebKit", "Saved Application State"] {
            let base = home.appendingPathComponent("Library/" + location, isDirectory: true)
            children(base) { name, directory in
                var value = name
                switch location {
                case "Preferences":
                    guard !directory, name.hasSuffix(".plist") else { return }
                    value.removeLast(6)
                case "Saved Application State":
                    guard directory, name.hasSuffix(".savedState") else { return }
                    value.removeLast(11)
                case "HTTPStorages" where !directory:
                    guard name.hasSuffix(".binarycookies") else { return }
                    value.removeLast(14)
                default:
                    guard directory else { return }
                    // The generic catalog only owns the exact bundle ID. RevenueCat's
                    // separate storage and cookie file names must not become app IDs.
                    guard !value.lowercased().hasSuffix(".binarycookies") else { return }
                }
                guard validID(value) else { return }
                let key = value.lowercased()
                guard !key.hasSuffix(".revenuecat") else { return }
                let parts = value.split(separator: ".")
                guard let first = parts.first, let last = parts.last, !last.isEmpty,
                      first.utf8.allSatisfy(letter), first.count >= 2,
                      !["group", "apple", "system"].contains(first.lowercased()),
                      parts.count >= 3 || ["com", "net", "org", "app", "dev", "io", "ai", "cn", "cc", "me", "co"].contains(first.lowercased()),
                      UUID(uuidString: String(last)) == nil, candidates[key] == nil else { return }
                // A running installation's helper or extension often appends another component.
                var prefix = key[...]
                while true {
                    if active.contains(String(prefix)) { return }
                    guard let dot = prefix.lastIndex(of: ".") else { break }
                    prefix = prefix[..<dot]
                }
                candidates[key] = AppTarget(name: String(last), bundleID: value, url: nil, version: nil)
            }
        }
        return candidates.values.sorted(by: ordered)
    }

    private static func ordered(_ a: AppTarget, _ b: AppTarget) -> Bool {
        let result = a.name.localizedStandardCompare(b.name)
        return result == .orderedSame ? a.id < b.id : result == .orderedAscending
    }
}
