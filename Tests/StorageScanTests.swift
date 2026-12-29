import Foundation
import Darwin

// All lookup roots are explicitly supplied and live workspace queries are disabled.
private let fm = FileManager.default
private let bundle = "io.sample.Example"

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

private func check(_ value: @autoclosure () throws -> Bool, line: Int = #line) throws {
    if try !value() { throw Failure("StorageScanTests.swift:\(line)") }
}

private struct Fixture {
    let home: URL
    init(_ root: URL) throws {
        home = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
    }
    func url(_ key: String) -> URL {
        precondition(!key.hasPrefix("/") && !key.contains(".."))
        return home.appendingPathComponent("Library/" + key)
    }
    func app(_ id: String = bundle, installed: Bool = false) -> AppTarget {
        AppTarget(name: "NeverMatchByName", bundleID: id,
                  url: installed ? home.appendingPathComponent("Applications/Editor.app", isDirectory: true) : nil,
                  version: nil)
    }
    func file(_ key: String, _ count: Int = 101) throws {
        let target = url(key)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 12, count: count).write(to: target, options: .withoutOverwriting)
    }
    func bytes(_ keys: [String]) throws -> Int64 {
        var total: Int64 = 0
        for key in keys {
            var info = stat()
            try check(lstat(url(key).path, &info) == 0)
            total += info.st_blocks * 512
        }
        return total
    }
    func measure(_ include: Bool = false) throws -> AppStorage {
        try StorageScan.measure(app(), home: home, includeContainers: include)
    }
    func evidence(_ apps: [AppTarget]? = nil, installed: [AppTarget] = []) throws -> [String: RemnantEvidence] {
        let targets = apps ?? AppTarget.remnants(excluding: installed, home: home)
        return try StorageScan.evidence(targets, installed: installed, home: home, live: false)
    }
    func component(_ id: String, installed: AppTarget) throws {
        let dest = installed.url!.appendingPathComponent("Contents/PlugIns/Plugin.appex/Contents/Info.plist")
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: .binary, options: 0)
        try payload.write(to: dest, options: .withoutOverwriting)
    }
}

@main struct StorageScanTests {
    static func main() async throws {
        let project = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
        try check(fm.fileExists(atPath: project.appendingPathComponent("Sources/StorageScan.swift").path))
        let build = project.appendingPathComponent(".build", isDirectory: true)
        try check(build.path == build.resolvingSymlinksInPath().path)
        let root = build.appendingPathComponent("StorageTests-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let groups: [(String, (Fixture) async throws -> Void)] = [
            ("exact locations, physical allocation and ByHost", locations),
            ("hard links shared by cache and personal data", hardLinks),
            ("protected and inaccessible subtrees", permissions),
            ("no following links or forged IDs", boundaries),
            ("independent evidence and conservative grading", grade),
            ("installed apps, nested identifiers and independent extensions", installed),
            ("cancelled storage measurements and candidate scans", cancellation)
        ]
        var failures = 0
        for (name, test) in groups {
            do {
                try await test(Fixture(root))
                print("PASS", name)
            } catch {
                failures += 1
                print("FAIL", name, error)
            }
        }
        if failures > 0 { exit(1) }
    }

    private static func locations(_ f: Fixture) throws {
        let cache = ["Caches/" + bundle + "/.hidden", "Logs/" + bundle + "/record", "Logs/" + bundle + ".log"]
        let settings = ["Preferences/" + bundle + ".plist", "Preferences/ByHost/" + bundle + "." + UUID().uuidString + ".plist"]
        let data = ["Application Support/" + bundle + "/Documents/personal",
                    "Saved Application State/" + bundle + ".savedState/win",
                    "Application Scripts/" + bundle + "/tool",
                    "WebKit/" + bundle + "/LocalStorage",
                    "HTTPStorages/" + bundle + "/state", "HTTPStorages/" + bundle + ".binarycookies"]
        let containers = ["Containers/" + bundle + "/Data/file"]
        let ignored = ["Cookies/" + bundle + ".binarycookies", "Group Containers/" + bundle + "/file", "Application Support/NeverMatchByName/document",
                       "Caches/" + bundle + ".Helper/other", "Preferences/ByHost/" + bundle + ".NotAUUID.plist",
                       "Preferences/ByHost/" + bundle + ".Helper." + UUID().uuidString + ".plist"]
        for (i, file) in (cache + settings + data + containers + ignored).enumerated() {
            try f.file(file, 5000 * (i + 1))
        }
        let first = try f.measure()
        try check(first.cache == f.bytes(cache))
        try check(first.settings == f.bytes(settings))
        try check(first.data == f.bytes(data))
        try check(first.protectedCount == 1 && first.incomplete == 0)
        try check(first.related == f.bytes(cache + settings + data))
        let all = try f.measure(true)
        try check(all.protectedCount == 0 && all.incomplete == 0)
        try check(all.data == f.bytes(data + containers))
    }

    private static func hardLinks(_ f: Fixture) throws {
        let source = "Application Support/" + bundle + "/content"
        try f.file(source, 8642)
        let links = ["Caches/" + bundle + "/alias", "Logs/" + bundle + ".log", "Preferences/" + bundle + ".plist"]
        for name in links {
            try fm.createDirectory(at: f.url(name).deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.linkItem(at: f.url(source), to: f.url(name))
        }
        let result = try f.measure()
        try check(result.related == f.bytes([source]))
        try check(result.cache == 0 && result.settings == 0 && result.data == result.related)
        try check(f.evidence()[f.app().id]?.bytes == result.related)
    }

    private static func permissions(_ f: Fixture) throws {
        guard geteuid() != 0 else { return }
        let prefs = "Preferences/" + bundle + ".plist"
        try f.file(prefs)
        try f.file("Containers/" + bundle + "/private/file")
        let protected = f.url("Containers/" + bundle)
        try check(chmod(protected.path, 0) == 0)
        defer { _ = chmod(protected.path, 0o700) }
        let safe = try f.measure()
        try check(safe.protectedCount == 1 && safe.incomplete == 0)
        try check(f.measure(true).incomplete == 1)
        try f.file("Application Support/" + bundle + "/denied/file")
        let other = f.url("Application Support/" + bundle + "/denied")
        try check(chmod(other.path, 0) == 0)
        defer { _ = chmod(other.path, 0o700) }
        let result = try f.measure()
        try check(result.incomplete == 1 && result.related == f.bytes([prefs]))
        let item = try f.evidence()[f.app().id]
        try check(item?.strong == false && item?.incomplete == 1)
    }

    private static func boundaries(_ f: Fixture) throws {
        try check(f.measure().related == 0)
        try f.file("other/" + bundle + "/document", 16384)
        try fm.createSymbolicLink(at: f.url("Caches"), withDestinationURL: f.url("other"))
        try fm.createDirectory(at: f.url("Application Support"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: f.url("Application Support/" + bundle), withDestinationURL: f.url("other/" + bundle))
        try f.file("WebKit/" + bundle)
        let stats = try f.measure()
        try check(stats.incomplete == 3 && stats.related == 0)
        try check(f.evidence([f.app()]).isEmpty)
        for id in ["com.apple.Sample", "cn.local.UninstallHelper", "org.foo.*", "com.vendor/secret", "../outside"] {
            do { _ = try StorageScan.measure(f.app(id), home: f.home) }
            catch { continue }
            throw Failure("Unsafe identifier was accepted")
        }
    }

    private static func grade(_ f: Fixture) throws {
        let one = "org.example.One"
        let http = "org.example.Session"
        let helper = "org.example.ServiceHelper"
        let vendor = "com.example"
        for id in [bundle, helper, vendor] {
            try f.file("Application Support/" + id + "/data")
            try f.file("Preferences/" + id + ".plist")
        }
        try f.file("Preferences/" + one + ".plist")
        try f.file("Preferences/ByHost/" + one + "." + UUID().uuidString + ".plist")
        try f.file("HTTPStorages/" + http + "/content")
        try f.file("HTTPStorages/" + http + ".binarycookies")
        let index = try f.evidence()
        try check(index.count == 5)
        try check(index[f.app().id]?.strong == true)
        try check(Set(index[f.app().id]?.locations ?? []) == ["Application Support", "Preferences"])
        try check(index[f.app(one).id]?.locations == ["Preferences"])
        try check(index[f.app(one).id]?.strong == false)
        try check(index[f.app(http).id]?.locations == ["HTTPStorages"])
        try check(index[f.app(http).id]?.strong == false)
        for id in [helper, vendor] {
            try check(index[f.app(id).id]?.caution == true && index[f.app(id).id]?.strong == false)
        }
    }

    private static func installed(_ f: Fixture) throws {
        let live = f.app(bundle, installed: true)
        let ext = "net.unrelated.Plugin"
        try f.component(ext, installed: live)
        let ids = [bundle, bundle + ".Extension", ext, "org.example.Removed"]
        for id in ids { try f.file("Preferences/" + id + ".plist") }
        let origin = ids.map { f.app($0) } + [live, f.app("com.apple.System"), f.app("com.example.NotFound")]
        let results = try f.evidence(origin, installed: [live])
        try check(results.count == 1 && results[f.app("org.example.Removed").id] != nil)
    }

    private static func cancellation(_ f: Fixture) async throws {
        for evidence in [true, false] {
            let task = Task.detached {
                withUnsafeCurrentTask { $0?.cancel() }
                if evidence { _ = try f.evidence([f.app()]) }
                else { _ = try f.measure() }
            }
            do { try await task.value; throw Failure("Cancellation ignored") }
            catch is CancellationError {}
        }
    }
}
