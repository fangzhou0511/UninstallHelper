import Foundation

// Synthetic data only. The injected recycler can move nothing outside the
// current test's private .build tree and does not use the real Trash.
private let fm = FileManager.default

private func check(_ condition: @autoclosure () throws -> Bool, line: Int = #line) throws {
    if try !condition() { throw Problem("SlimTests.swift failed at line \(line)") }
}

private struct Fixture: Sendable {
    let root: URL
    var home: URL { root.appendingPathComponent("Home") }
    var applications: URL { root.appendingPathComponent("Applications") }
    var sink: URL { root.appendingPathComponent("FakeTrash") }
    var service: SlimService { SlimService(home: home, applications: applications, live: false) }

    init(_ base: URL) throws {
        root = base.appendingPathComponent(UUID().uuidString)
        for path in [home, applications, sink] { try fm.createDirectory(at: path, withIntermediateDirectories: true) }
    }

    func url(_ key: String) -> URL {
        precondition(!key.contains("..") && !key.hasPrefix("/"))
        return home.appendingPathComponent("Library/" + key)
    }

    func write(_ key: String, _ bytes: Int = 9000) throws {
        let file = url(key)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 12, count: bytes).write(to: file, options: .atomic)
    }

    func install(_ name: String = "Paper", version: String = "1", bundleID: String? = nil) throws -> AppTarget {
        let app = applications.appendingPathComponent(name + ".app", isDirectory: true)
        let info = app.appendingPathComponent("Contents/Info.plist")
        try fm.createDirectory(at: info.deletingLastPathComponent(), withIntermediateDirectories: true)
        let plist = ["CFBundleIdentifier": bundleID ?? "org.test." + name,
                     "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: info, options: .atomic)
        return try AppTarget.read(app)
    }

    func clean(_ selected: [SlimEntry], allow: [URL] = [], running: Set<String> = [],
               reject: Set<String> = [], phantom: Set<String> = [], noReceipt: Set<String> = []) async -> SlimReport {
        let safe = Set(allow.map(\.path))
        return await service.clean(selected, runningIDs: running) { sources in
            var moved: [URL: URL] = [:], failure: Error?
            for source in sources {
                precondition(source.path.hasPrefix(home.path + "/Library/") && safe.contains(source.path))
                precondition(source.resolvingSymlinksInPath().path == source.path)
                if reject.contains(source.path) { failure = Problem("模拟拒绝"); continue }
                let dest = sink.appendingPathComponent(UUID().uuidString)
                do {
                    if !phantom.contains(source.path) { try fm.moveItem(at: source, to: dest) }
                    if !noReceipt.contains(source.path) { moved[source] = dest }
                } catch { failure = error }
            }
            return (moved, failure)
        }
    }
}

@main struct SlimTests {
    static func main() async throws {
        let project = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
        try check(fm.fileExists(atPath: project.appendingPathComponent("Sources/SlimService.swift").path))
        let build = project.appendingPathComponent(".build", isDirectory: true)
        try requireDirectory(build)
        let base = build.appendingPathComponent("Slim-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: base) }
        let tests: [(String, (Fixture) async throws -> Void)] = [
            ("closed set, sizes, selection and exclusions", locations),
            ("running and duplicate copies", duplicates),
            ("malformed targets and linked locations", paths),
            ("replaced apps and software updates", updates),
            ("changed files, replaced directories and links", changed),
            ("partial failures and receipt verification", partial),
            ("uninstalled apps and stale targets", removed),
            ("cancellation", cancellation)
        ]
        var failures = 0
        for (name, test) in tests {
            do {
                try await test(Fixture(base))
                print("PASS", name)
            } catch {
                failures += 1
                print("FAIL", name, error.localizedDescription)
            }
        }
        if failures > 0 { exit(1) }
    }

    private static func locations(_ f: Fixture) async throws {
        let app = try f.install(), id = app.bundleID
        let cache = "Caches/" + id, logs = "Logs/" + id
        try f.write(cache + "/cache.dat")
        try f.write(cache + "/nested/content.bin", 400)
        try f.write(logs + "/current")
        try f.write(logs + ".log")
        let excluded = [
            "WebKit/" + id + "/records", "Cookies/" + id + ".binarycookies",
            "HTTPStorages/" + id + "/state", "Preferences/" + id + ".plist",
            "Application Support/" + id + "/document", "Containers/" + id + "/content",
            "Caches/" + id + ".helper/item", "Caches/Paper/item", "Logs/" + id + ".old.log"
        ]
        for item in excluded { try f.write(item) }
        try fm.createSymbolicLink(at: f.url(cache + "/link"), withDestinationURL: f.url("Application Support"))
        let scan = try f.service.scan([app, app])
        try check(scan.issues.isEmpty && scan.entries.count == 3)
        try check(Set(scan.entries.map(\.id)) == ["Library/" + cache, "Library/" + logs, "Library/" + logs + ".log"])
        guard let selected = scan.entries.first(where: { $0.kind == .cache }) else { throw Problem("Missing cache") }
        try check(selected.logical == 9400 && selected.bytes == (try AppFootprint.measure(f.url(cache))).bytes)
        let result = await f.clean([selected, selected], allow: [f.url(cache)])
        try check(result.moved == [selected] && result.problems.isEmpty)
        try check(!fm.fileExists(atPath: f.url(cache).path))
        try check(fm.fileExists(atPath: f.url(logs).path) && fm.fileExists(atPath: f.url(logs + ".log").path))
        try check(excluded.allSatisfy { fm.fileExists(atPath: f.url($0).path) })
        try check(AppTarget.read(app.url!) == app)
    }

    private static func duplicates(_ f: Fixture) async throws {
        let app = try f.install()
        try f.write("Caches/" + app.bundleID + "/data")
        let initial = try f.service.scan([app])
        let active = await f.clean(initial.entries, running: [app.bundleID.lowercased()])
        try check(active.moved.isEmpty && active.problems.count == 1)
        let copy = try f.install("Copy", bundleID: app.bundleID)
        let blocked = try f.service.scan([app, copy])
        try check(blocked.entries.isEmpty && !blocked.issues.isEmpty)
        let after = await f.clean(initial.entries)
        try check(after.moved.isEmpty && !after.problems.isEmpty)
    }

    private static func paths(_ f: Fixture) async throws {
        let app = try f.install()
        try f.write("Elsewhere/" + app.bundleID + ".log")
        try fm.createSymbolicLink(at: f.url("Logs"), withDestinationURL: f.url("Elsewhere"))
        try fm.createDirectory(at: f.url("Caches"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: f.url("Caches/" + app.bundleID), withDestinationURL: f.url("Elsewhere"))
        let invalid = AppTarget(name: "Fake", bundleID: "../x", url: app.url, version: nil)
        let missing = AppTarget(name: "Lost", bundleID: "org.example.old", url: nil, version: nil)
        let outside = f.root.appendingPathComponent("Other.app", isDirectory: true)
        try fm.copyItem(at: app.url!, to: outside)
        let result = try f.service.scan([app, invalid, missing])
        try check(result.entries.isEmpty && result.issues.count >= 3)
        try check(f.service.scan([AppTarget.read(outside)]).entries.isEmpty)
    }

    private static func updates(_ f: Fixture) async throws {
        let a = try f.install("Alpha"), b = try f.install("Beta")
        for app in [a, b] { try f.write("Logs/" + app.bundleID + ".log") }
        let scan = try f.service.scan([a, b])
        _ = try f.install("Alpha", version: "4")
        try fm.moveItem(at: b.url!, to: f.sink.appendingPathComponent("Old"))
        _ = try f.install("Beta")
        let outcome = await f.clean(scan.entries)
        try check(outcome.moved.isEmpty && outcome.problems.count == 2)
    }

    private static func changed(_ f: Fixture) async throws {
        let app = try f.install(), id = app.bundleID
        try f.write("Caches/" + id + "/payload")
        try f.write("Logs/" + id + "/entry")
        try f.write("Logs/" + id + ".log")
        let entries = try f.service.scan([app]).entries
        try f.write("Caches/" + id + "/payload", 10314)
        try fm.moveItem(at: f.url("Logs/" + id), to: f.sink.appendingPathComponent("Old"))
        try fm.createSymbolicLink(at: f.url("Logs/" + id), withDestinationURL: f.sink)
        try f.write("Logs/" + id + ".log")
        let result = await f.clean(entries)
        try check(result.moved.isEmpty && result.problems.count == 3)
    }

    private static func partial(_ f: Fixture) async throws {
        let apps = try ["One", "Two", "Three", "Four"].map { try f.install($0) }
        for app in apps { try f.write("Logs/" + app.bundleID + ".log") }
        let entries = try f.service.scan(apps).entries
        try check(entries.count == 4)
        let urls = entries.map(\.url)
        let report = await f.clean(entries, allow: urls, reject: [urls[1].path], phantom: [urls[2].path],
                                   noReceipt: [urls[3].path])
        try check(report.moved == [entries[0]] && report.problems.count >= 3)
        try check(apps.allSatisfy { fm.fileExists(atPath: $0.url!.path) })
    }

    private static func removed(_ f: Fixture) async throws {
        let app = try f.install()
        try f.write("Caches/" + app.bundleID + "/entry")
        let items = try f.service.scan([app]).entries
        try fm.moveItem(at: app.url!, to: f.sink.appendingPathComponent("Removed"))
        let report = await f.clean(items)
        try check(report.moved.isEmpty && !report.problems.isEmpty)
        try check(f.service.scan([app]).entries.isEmpty)
    }

    private static func cancellation(_ f: Fixture) async throws {
        let app = try f.install()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try f.service.scan([app])
        }
        do {
            _ = try await task.value
            throw Problem("Cancelled scan unexpectedly completed")
        } catch is CancellationError {}
    }
}
