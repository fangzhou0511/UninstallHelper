import Foundation

// Every root is synthetic. The only recycler moves an allowlisted URL into
// this test's private sibling directory. No NSWorkspace, user settings or Trash.
private let fm = FileManager.default

private func expect(_ condition: @autoclosure () throws -> Bool, line: Int = #line) throws {
    if try !condition() { throw Problem("Test failed at BatchUninstallTests.swift:\(line)") }
}

private struct Fixture: Sendable {
    let root: URL
    var home: URL { root.appendingPathComponent("Home") }
    var apps: URL { root.appendingPathComponent("Applications") }
    var sink: URL { root.appendingPathComponent("TestSink") }
    var batch: BatchUninstall { BatchUninstall(home: home, applications: apps, live: false) }
    var vault: Vault { Vault(catalog: Catalog(home: home, applications: apps, live: false)) }

    init(base: URL) throws {
        root = base.appendingPathComponent(UUID().uuidString)
        for path in [home.appendingPathComponent("Library/Application Support"), home.appendingPathComponent("Applications"),
                     apps, sink] {
            try fm.createDirectory(at: path, withIntermediateDirectories: true)
        }
    }

    func write(_ url: URL, data: Data) throws {
        precondition(url.path.hasPrefix(root.path + "/") && !url.pathComponents.contains(".."))
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    func install(_ name: String, version: String = "1.2", folder: URL? = nil, id: String? = nil) throws -> AppTarget {
        let identifier = id ?? "org.test." + name
        let url = (folder ?? apps).appendingPathComponent(name + ".app", isDirectory: true)
        let plist = ["CFBundlePackageType": "APPL", "CFBundleIdentifier": identifier,
                     "CFBundleName": name, "CFBundleShortVersionString": version]
        try write(url.appendingPathComponent("Contents/Info.plist"),
                  data: PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
        return try AppTarget.read(url)
    }

    func files(_ app: AppTarget) throws -> (prefs: String, cache: String, container: String) {
        let id = app.bundleID
        let keys = ("Library/Preferences/" + id + ".plist", "Library/Caches/" + id, "Library/Containers/" + id)
        for name in [keys.0, keys.1 + "/entry", keys.2 + "/document"] {
            try write(home.appendingPathComponent(name), data: Data(name.utf8))
        }
        return keys
    }

    func exists(_ name: String) -> Bool { fm.fileExists(atPath: home.appendingPathComponent(name).path) }
    func exists(_ app: AppTarget) -> Bool { fm.fileExists(atPath: app.url!.path) }
}

private final class FakeRecycler: @unchecked Sendable {
    private let fixture: Fixture
    private let allowed: Set<String>
    private let lock = NSLock()
    private var history: [[String]] = []
    private var updates: [String] = []
    var calls: [[String]] { lock.withLock { history } }
    var progress: [String] { lock.withLock { updates } }

    init(_ fixture: Fixture, _ allowed: [URL]) {
        self.fixture = fixture
        self.allowed = Set(allowed.map(\.path))
    }

    func run(_ plans: [BatchPlan], extras: [String: Set<String>] = [:], backup: Bool = false,
             reject: Set<String> = [], phantom: Set<String> = [], missingReceipt: Set<String> = [],
             afterMove: @escaping @Sendable (URL) throws -> Void = { _ in }) async -> BatchReport {
        await fixture.batch.run(plans, extras: extras, backup: backup, recycle: { [self] urls in
            lock.withLock { history.append(urls.map(\.path)) }
            var moved: [URL: URL] = [:]
            var failure: Error?
            for url in urls {
                precondition(allowed.contains(url.path) && url.path.hasPrefix(fixture.root.path + "/"))
                precondition(url.resolvingSymlinksInPath().path == url.path)
                if reject.contains(url.path) { failure = Problem("模拟系统拒绝"); continue }
                let destination = fixture.sink.appendingPathComponent(UUID().uuidString)
                do {
                    if !phantom.contains(url.path) {
                        try fm.moveItem(at: url, to: destination)
                        try afterMove(url)
                    }
                    if !missingReceipt.contains(url.path) { moved[url] = destination }
                } catch { failure = error }
            }
            return (moved, failure)
        }, progress: { [self] number, name in
            lock.withLock { updates.append("\(number)-\(name)") }
        })
    }
}

@main struct BatchUninstallTests {
    static func main() async throws {
        let project = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
        try expect(fm.fileExists(atPath: project.appendingPathComponent("Sources/BatchUninstall.swift").path))
        let build = project.appendingPathComponent(".build", isDirectory: true)
        try requireDirectory(build)
        let base = build.appendingPathComponent("Batch-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: base) }

        let tests: [(String, (Fixture) async throws -> Void)] = [
            ("app only, explicit extras, deduplication and progress", selection),
            ("isolated backups and restoration", backup),
            ("missing, custom, linked, duplicate and blocked apps", blocked),
            ("version, swapped app and replaced extras", changed),
            ("invalid extra IDs and forged items", forged),
            ("overlapping identities skip both apps", overlap),
            ("failed or unconfirmed main moves retain data", failure),
            ("partial failure still confirms main app", partial),
            ("replacement app prevents data cleanup", race),
            ("changed file after a confirmed app move", replacedData)
        ]
        var failures = 0
        for (name, test) in tests {
            do {
                try await test(Fixture(base: base))
                print("PASS", name)
            } catch {
                failures += 1
                print("FAIL", name, error.localizedDescription)
            }
        }
        if failures > 0 { exit(1) }
    }

    private static func selection(_ f: Fixture) async throws {
        let a = try f.install("One"), b = try f.install("Two", folder: f.home.appendingPathComponent("Applications"))
        let first = try f.files(a), second = try f.files(b)
        let one = f.batch.prepare(a), two = f.batch.prepare(b)
        try expect(one.blocked == nil && two.blocked == nil && one.items.count == 4 && two.items.count == 4)
        let extras = [second.cache, second.container]
        let data = extras.map { f.home.appendingPathComponent($0) }
        let fake = FakeRecycler(f, [a.url!, b.url!] + data)
        let result = await fake.run([one, one, two], extras: [b.id: Set(extras)])
        try expect(result.completed == [a.id, b.id] && result.problems.isEmpty)
        try expect(fake.progress == ["1-One", "2-Two"] && fake.calls.count == 3)
        try expect(fake.calls[0] == [a.url!.path] && fake.calls[1] == [b.url!.path])
        try expect(Set(fake.calls[2]) == Set(data.map(\.path)))
        try expect(!f.exists(a) && !f.exists(b))
        try expect(f.exists(first.prefs) && f.exists(first.cache) && f.exists(first.container))
        try expect(f.exists(second.prefs) && !f.exists(second.cache) && !f.exists(second.container))
        try expect(f.vault.history().isEmpty)
    }

    private static func backup(_ f: Fixture) async throws {
        let a = try f.install("One"), b = try f.install("Two")
        let first = try f.files(a), second = try f.files(b)
        let fake = FakeRecycler(f, [])
        let result = await fake.run([a, b].map(f.batch.prepare), extras: [a.id: [first.prefs]], backup: true)
        try expect(fake.calls.isEmpty && result.completed == [a.id, b.id] && result.problems.isEmpty)
        try expect(!f.exists(a) && !f.exists(b) && !f.exists(first.prefs))
        try expect(f.exists(first.cache) && f.exists(second.prefs))
        let history = try f.vault.history()
        try expect(history.count == 2 && history.allSatisfy { $0.traces.isEmpty })
        try expect(history.first { $0.target == a }?.count == 2 && history.first { $0.target == b }?.count == 1)
        for receipt in history { try expect(f.vault.restore(receipt).done == receipt.count) }
        try expect(f.exists(a) && f.exists(b) && f.exists(first.prefs))
    }

    private static func blocked(_ f: Fixture) async throws {
        let a = try f.install("One"), external = try f.install("Outside", folder: f.root)
        let first = f.batch.prepare(a)
        _ = try f.install("Copy", id: a.bundleID)
        let duplicate = f.batch.prepare(a)
        let alias = f.apps.appendingPathComponent("Link.app")
        try fm.createSymbolicLink(at: alias, withDestinationURL: a.url!)
        let linked = AppTarget(name: "Link", bundleID: a.bundleID, url: alias, version: a.version)
        let missing = AppTarget(name: "Gone", bundleID: "org.test.Gone", url: f.apps.appendingPathComponent("Gone.app"), version: "1")
        let leftover = AppTarget(name: "Old", bundleID: "org.test.Old", url: nil, version: nil)
        let plans = [duplicate] + [external, linked, missing, leftover].map(f.batch.prepare)
        try expect(plans.allSatisfy { $0.blocked != nil })
        let b = try f.install("Running")
        let blocked = BatchPlan(app: b, items: f.batch.prepare(b).items, blocked: "请先退出应用", issues: [])
        let fake = FakeRecycler(f, [])
        let outcome = await fake.run([first, blocked] + plans.dropFirst())
        try expect(outcome.completed.isEmpty && outcome.problems.count == 6 && fake.calls.isEmpty)
        try expect(outcome.problems.contains { $0.contains("请先退出") })
        try expect(f.exists(a) && f.exists(external) && f.exists(b))
    }

    private static func changed(_ f: Fixture) async throws {
        let a = try f.install("One"), b = try f.install("Two"), c = try f.install("Three")
        let data = try f.files(c)
        let plans = [a, b, c].map(f.batch.prepare)
        _ = try f.install("One", version: "9")
        try fm.moveItem(at: b.url!, to: f.sink.appendingPathComponent("old"))
        _ = try f.install("Two")
        try f.write(f.home.appendingPathComponent(data.prefs), data: Data([1, 2]))
        let fake = FakeRecycler(f, [])
        for backup in [false, true] {
            let result = await fake.run(plans, extras: [c.id: [data.prefs]], backup: backup)
            try expect(result.completed.isEmpty && result.problems.count == 3)
        }
        try expect(fake.calls.isEmpty && f.exists(a) && f.exists(b) && f.exists(c) && f.exists(data.prefs))
    }

    private static func forged(_ f: Fixture) async throws {
        let a = try f.install("One"), b = try f.install("Two")
        let data = try f.files(b)
        let one = f.batch.prepare(a), two = f.batch.prepare(b)
        let forged = BatchPlan(app: a, items: one.items + two.items.filter { $0.kind != .app }, blocked: nil, issues: [])
        let fake = FakeRecycler(f, [])
        for (plan, key) in [(one, "../Other"), (one, a.url!.path), (forged, data.cache)] {
            let result = await fake.run([plan], extras: [a.id: [key]])
            try expect(result.completed.isEmpty && result.problems.count == 1)
        }
        try expect(f.exists(a) && f.exists(b) && f.exists(data.cache))
    }

    private static func overlap(_ f: Fixture) async throws {
        let a = try f.install("One"), b = try f.install("Two"), c = try f.install("Three")
        let first = try f.files(a)
        let second = "Library/Preferences/" + b.bundleID + ".plist"
        try fm.linkItem(at: f.home.appendingPathComponent(first.prefs), to: f.home.appendingPathComponent(second))
        let fake = FakeRecycler(f, [c.url!])
        let result = await fake.run([a, b, c].map(f.batch.prepare), extras: [a.id: [first.prefs], b.id: [second]])
        try expect(result.completed == [c.id] && result.problems.count == 2)
        try expect(f.exists(a) && f.exists(b) && f.exists(first.prefs) && f.exists(second))
    }

    private static func failure(_ f: Fixture) async throws {
        let apps = try ["One", "Two", "Three", "Four"].map { try f.install($0) }
        var extras: [String: Set<String>] = [:]
        for app in apps { extras[app.id] = [try f.files(app).cache] }
        let urls = apps.compactMap(\.url)
        let fake = FakeRecycler(f, urls)
        let result = await fake.run(apps.map(f.batch.prepare), extras: extras.filter { $0.key != apps[3].id },
                                    reject: [urls[0].path], phantom: [urls[1].path], missingReceipt: [urls[2].path])
        try expect(result.completed == [apps[3].id] && result.problems.count == 3)
        try expect(fake.calls.count == 4 && extras.values.allSatisfy { $0.allSatisfy(f.exists) })
    }

    private static func partial(_ f: Fixture) async throws {
        let a = try f.install("One")
        let data = try f.files(a)
        let cache = f.home.appendingPathComponent(data.cache), box = f.home.appendingPathComponent(data.container)
        let fake = FakeRecycler(f, [a.url!, cache, box])
        let result = await fake.run([f.batch.prepare(a)], extras: [a.id: [data.cache, data.container]], reject: [box.path])
        try expect(result.completed == [a.id] && result.problems.contains { $0.contains(data.container) })
        try expect(!f.exists(a) && !f.exists(data.cache) && f.exists(data.container) && f.exists(data.prefs))
    }

    private static func race(_ f: Fixture) async throws {
        let a = try f.install("One")
        let data = try f.files(a)
        let fake = FakeRecycler(f, [a.url!])
        let result = await fake.run([f.batch.prepare(a)], extras: [a.id: [data.cache]], afterMove: { _ in
            _ = try f.install("One", version: "3")
        })
        try expect(result.completed.isEmpty && !result.problems.isEmpty && fake.calls.count == 1)
        try expect(f.exists(a) && f.exists(data.cache))
    }

    private static func replacedData(_ f: Fixture) async throws {
        let app = try f.install("One")
        let data = try f.files(app)
        let original = f.home.appendingPathComponent(data.prefs)
        let fake = FakeRecycler(f, [app.url!])
        let result = await fake.run([f.batch.prepare(app)], extras: [app.id: [data.prefs]], afterMove: { _ in
            try fm.moveItem(at: original, to: f.sink.appendingPathComponent("earlier-prefs"))
            try f.write(original, data: Data([1, 2, 3]))
        })
        try expect(result.completed == [app.id] && !result.problems.isEmpty && fake.calls.count == 1)
        try expect(!f.exists(app) && f.exists(data.prefs))
    }
}
