import Foundation
import Darwin

// Every scan uses live:false and a unique fixture. The only recycler in these
// tests can rename explicitly allowlisted sample files into a sibling directory.
private let fm = FileManager.default

private func check(_ condition: @autoclosure () throws -> Bool, line: Int = #line) throws {
    if try !condition() { throw Problem("Assertion at RemnantBatchTests.swift:\(line)") }
}

private struct Sample: Sendable {
    let app: AppTarget
    var cache: String { "Library/Caches/" + app.bundleID }
    var pref: String { "Library/Preferences/" + app.bundleID + ".plist" }
    var container: String { "Library/Containers/" + app.bundleID }
    var log: String { "Library/Logs/" + app.bundleID + ".log" }
    var keys: Set<String> { [cache, pref] }

    init(_ name: String, id: String? = nil) {
        app = AppTarget(name: name, bundleID: id ?? "org.fixture." + name, url: nil, version: nil)
    }
}

private struct Fixture: Sendable {
    let root: URL
    var home: URL { root.appendingPathComponent("Home", isDirectory: true) }
    var apps: URL { root.appendingPathComponent("Applications", isDirectory: true) }
    var sink: URL { root.appendingPathComponent("MockRecycle", isDirectory: true) }
    var batch: RemnantBatch { RemnantBatch(home: home, applications: apps, live: false) }

    init(_ base: URL) throws {
        root = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        for directory in [home, apps, sink] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    func url(_ key: String) -> URL {
        precondition(!key.hasPrefix("/") && !key.contains(".."))
        return home.appendingPathComponent(key)
    }
    func exists(_ key: String) -> Bool { fm.fileExists(atPath: url(key).path) }
    func file(_ key: String, _ text: String = "original") throws {
        try fm.createDirectory(at: url(key).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url(key), options: .withoutOverwriting)
    }
    func original(_ key: String) throws -> String { try String(contentsOf: url(key), encoding: .utf8) }
    func sample(_ name: String, id: String? = nil) throws -> Sample {
        let sample = Sample(name, id: id)
        try file(sample.cache + "/entry")
        try file(sample.pref)
        return sample
    }
    func install(_ id: String, plugin: String? = nil) throws {
        let app = apps.appendingPathComponent(UUID().uuidString + ".app", isDirectory: true)
        func plist(_ folder: URL, _ bundle: String, _ type: String) throws {
            let info = folder.appendingPathComponent("Contents/Info.plist")
            try fm.createDirectory(at: info.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fields = ["CFBundleIdentifier": bundle, "CFBundlePackageType": type, "CFBundleShortVersionString": "1"]
            try PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0)
                .write(to: info, options: .withoutOverwriting)
        }
        try plist(app, id, "APPL")
        if let plugin {
            try plist(app.appendingPathComponent("Contents/PlugIns/Widget.appex"), plugin, "XPC!")
        }
    }
    func plan(_ sample: Sample) throws -> RemnantPlan {
        let plans = try batch.prepare([sample.app])
        try check(plans.count == 1 && plans[0].id == sample.app.id)
        return plans[0]
    }
}

// Unexpected sources are recorded but never touched. Tests check the attempted
// names as well as contents, so an accidental request cannot masquerade as a pass.
private final class MockRecycler: @unchecked Sendable {
    private let fixture: Fixture
    private let allowed: Set<String>
    private let lock = NSLock()
    private var calls: [String] = []
    private var updates: [Int] = []
    var attempts: [String] { lock.withLock { calls } }
    var progress: [Int] { lock.withLock { updates } }

    init(_ fixture: Fixture, allow keys: Set<String> = []) {
        self.fixture = fixture
        self.allowed = Set(keys.map { fixture.url($0).path })
    }

    func run(_ plans: [RemnantPlan], _ selections: [String: Set<String>],
             running: Set<String> = [], denied: Set<String> = [], phantom: Set<String> = [],
             missingReceipt: Set<String> = []) async -> RemnantReport {
        var service = fixture.batch
        service.runningIDs = { running }
        return await service.run(plans, picks: selections, recycle: { [self] urls in
            lock.withLock { calls.append(contentsOf: urls.map(\.path)) }
            var receipts: [URL: URL] = [:]
            var failure: Error?
            for source in urls {
                guard allowed.contains(source.path), source.path.hasPrefix(fixture.home.path + "/Library/"),
                      source.resolvingSymlinksInPath().path == source.path else {
                    failure = Problem("Unexpected test URL")
                    continue
                }
                let key = String(source.path.dropFirst(fixture.home.path.count + 1))
                if denied.contains(key) { failure = POSIXError(.EACCES); continue }
                let destination = fixture.sink.appendingPathComponent(UUID().uuidString)
                do {
                    if !phantom.contains(key) { try fm.moveItem(at: source, to: destination) }
                    if !missingReceipt.contains(key) { receipts[source] = destination }
                } catch { failure = error }
            }
            return (receipts, failure)
        }, progress: { [self] number, _ in lock.withLock { updates.append(number) } })
    }
}

@main struct RemnantBatchTests {
    static func main() async throws {
        let project = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
        try check(fm.fileExists(atPath: project.appendingPathComponent("Sources/RemnantBatch.swift").path))
        let build = project.appendingPathComponent(".build", isDirectory: true)
        try requireDirectory(build)
        let root = build.appendingPathComponent("RemnantTests-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }

        let tests: [(String, (Fixture) async throws -> Void)] = [
            ("two default selections, exact IDs, no backup", defaults),
            ("per-item exclusions and unselected application", exclusions),
            ("installed apps, nested components and invalid IDs", blocked),
            ("reinstall, newly attached extension and running app", recheck),
            ("changed file, replaced directory and redirected paths", changed),
            ("in-place edits under selected directories with unchanged allocation", nestedEdit),
            ("unexpected and cross-application keys", malicious),
            ("partial failure and independent success", partial),
            ("missing receipt and false success", receipts),
            ("component risk requires explicit confirmation", caution),
            ("duplicate owners and hard-linked preferences", duplicates),
            ("cancelled preparation and execution", cancellation)
        ]
        var failures = 0
        for (name, test) in tests {
            do {
                let fixture = try Fixture(root)
                try await test(fixture)
                try check(!fixture.exists("Library/Application Support/cn.local.UninstallHelper/Backups"))
                print("PASS", name)
            } catch {
                failures += 1
                print("FAIL", name, error.localizedDescription)
            }
        }
        if failures > 0 { exit(1) }
    }

    private static func defaults(_ f: Fixture) async throws {
        let a = try f.sample("Paper"), b = try f.sample("Reader")
        let retained = [a.container + "/Data/private", a.log, b.log,
                        "Library/Logs/" + b.app.bundleID + "/record",
                        "Library/Caches/" + a.app.bundleID + ".helper/keep",
                        "Library/Application Support/" + b.app.name + "/document",
                        "Documents/" + a.app.bundleID + ".plist"]
        for key in retained { try f.file(key) }
        let plans = try f.batch.prepare([a.app, b.app, a.app])
        try check(plans.count == 2 && Set(plans.map(\.id)) == [a.app.id, b.app.id])
        for sample in [a, b] {
            guard let plan = plans.first(where: { $0.id == sample.app.id }) else { throw Problem("Missing plan") }
            try check(plan.blocked == nil && plan.evidence.strong && plan.defaults == sample.keys)
            try check(plan.items.contains { $0.id == sample.log })
        }
        try check(plans.flatMap(\.items).contains { $0.id == a.container })
        let keys = a.keys.union(b.keys)
        let fake = MockRecycler(f, allow: keys)
        let picks = Dictionary(uniqueKeysWithValues: plans.map { ($0.id, $0.defaults) })
        let result = await fake.run(plans, picks)
        try check(result.moved == 4 && result.problems.isEmpty)
        try check(result.completed.count == 2 && Set(result.completed) == [a.app.id, b.app.id])
        try check(fake.attempts.count == 4 && !fake.progress.isEmpty)
        try check(keys.allSatisfy { !f.exists($0) })
        for name in retained { try check(f.original(name) == "original") }
    }

    private static func exclusions(_ f: Fixture) async throws {
        let a = try f.sample("Paper"), b = try f.sample("Reader")
        let data = "Library/Application Support/" + a.app.bundleID + "/document"
        try f.file(data)
        let plans = try f.batch.prepare([a.app, b.app])
        let fake = MockRecycler(f, allow: [a.cache])
        let result = await fake.run(plans, [a.app.id: [a.cache], b.app.id: []])
        try check(result.completed == [a.app.id] && result.moved == 1)
        try check(fake.attempts == [f.url(a.cache).path])
        try check(!f.exists(a.cache) && f.exists(a.pref) && f.exists(data))
        try check(b.keys.allSatisfy(f.exists))
    }

    private static func blocked(_ f: Fixture) async throws {
        let main = try f.sample("Primary")
        let child = try f.sample("Child", id: main.app.bundleID + ".Extension")
        let extensionApp = try f.sample("External", id: "com.unrelated.Widget")
        try f.install(main.app.bundleID, plugin: extensionApp.app.bundleID)
        let invalid = Sample("Unsafe", id: "com.apple.NotAnApp")
        let samples = [main, child, extensionApp, invalid]
        let plans = try f.batch.prepare(samples.map(\.app))
        try check(plans.count == samples.count && plans.allSatisfy { $0.blocked != nil && $0.defaults.isEmpty })
        let fake = MockRecycler(f)
        let picks = Dictionary(uniqueKeysWithValues: samples.map { ($0.app.id, $0.keys) })
        let result = await fake.run(plans, picks)
        try check(result.moved == 0 && result.completed.isEmpty && fake.attempts.isEmpty)
        for sample in [main, child, extensionApp] { try check(sample.keys.allSatisfy(f.exists)) }
    }

    private static func recheck(_ f: Fixture) async throws {
        let app = try f.sample("Paper"), plugin = try f.sample("Browser")
        let runner = try f.sample("Reader")
        let samples = [app, plugin, runner]
        let plans = try f.batch.prepare(samples.map(\.app))
        try check(plans.allSatisfy { $0.blocked == nil })
        try f.install(app.app.bundleID, plugin: plugin.app.bundleID)
        let fake = MockRecycler(f)
        let picks = Dictionary(uniqueKeysWithValues: samples.map { ($0.app.id, $0.keys) })
        let result = await fake.run(plans, picks, running: [runner.app.bundleID.lowercased()])
        try check(result.moved == 0 && result.completed.isEmpty && !result.problems.isEmpty)
        try check(fake.attempts.isEmpty)
        for sample in samples { try check(sample.keys.allSatisfy(f.exists)) }
    }

    private static func changed(_ f: Fixture) async throws {
        let changed = try f.sample("Paper"), swapped = try f.sample("Reader")
        let link = try f.sample("Cloud"), redirect = try f.sample("Folder")
        let plans = try f.batch.prepare([changed.app, swapped.app, link.app, redirect.app])
        let handle = try FileHandle(forWritingTo: f.url(changed.pref))
        try handle.write(contentsOf: Data("modified".utf8))
        try handle.close()
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1234567)], ofItemAtPath: f.url(changed.pref).path)
        try fm.moveItem(at: f.url(swapped.cache), to: f.url("retained"))
        try f.file(swapped.cache + "/entry", "replaced")
        try fm.moveItem(at: f.url(link.cache), to: f.url("kept"))
        try fm.createSymbolicLink(at: f.url(link.cache), withDestinationURL: f.url("kept"))
        let fake = MockRecycler(f)
        let partial = await fake.run(plans, [changed.app.id: [changed.pref], swapped.app.id: [swapped.cache],
                                             link.app.id: [link.cache], redirect.app.id: []])
        try check(partial.moved == 0 && partial.completed.isEmpty && !partial.problems.isEmpty)
        try check(fake.attempts.isEmpty)
        try check(f.original(changed.pref) == "modified")
        try check(f.original(swapped.cache + "/entry") == "replaced")
        try check(f.original("kept/entry") == "original")
        let fresh = try f.plan(link)
        try check(!fresh.items.contains { $0.id == link.cache })
        try fm.moveItem(at: f.url("Library/Preferences"), to: f.url("retained-prefs"))
        try fm.createSymbolicLink(at: f.url("Library/Preferences"), withDestinationURL: f.url("retained-prefs"))
        let result = await fake.run(plans, [redirect.app.id: [redirect.pref]])
        try check(result.moved == 0 && fake.attempts.isEmpty)
        try check(f.original("retained-prefs/" + redirect.app.bundleID + ".plist") == "original")
    }

    private static func nestedEdit(_ f: Fixture) async throws {
        let a = try f.sample("Paper"), b = try f.sample("Reader")
        let support = "Library/Application Support/" + b.app.bundleID
        let roots = [a.cache, support]
        for root in roots { try f.file(root + "/inner/document") }
        let plans = try f.batch.prepare([a.app, b.app])
        for root in roots {
            try check(plans.flatMap(\.items).contains { $0.id == root })
            let leaf = f.url(root + "/inner/document")
            var before = stat(), after = stat()
            try check(lstat(leaf.path, &before) == 0)
            let handle = try FileHandle(forWritingTo: leaf)
            try handle.write(contentsOf: Data("modified".utf8))
            try handle.close()
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1234567)], ofItemAtPath: leaf.path)
            try check(lstat(leaf.path, &after) == 0)
            try check(before.st_ino == after.st_ino && before.st_size == after.st_size && before.st_blocks == after.st_blocks)
        }
        let fake = MockRecycler(f)
        let report = await fake.run(plans, [a.app.id: [a.cache], b.app.id: [support]])
        try check(report.moved == 0 && report.completed.isEmpty && !report.problems.isEmpty)
        try check(fake.attempts.isEmpty)
        for root in roots { try check(f.original(root + "/inner/document") == "modified") }
    }

    private static func malicious(_ f: Fixture) async throws {
        let a = try f.sample("Paper"), b = try f.sample("Reader")
        try f.file("Documents/untouched")
        let plans = try f.batch.prepare([a.app, b.app])
        let fake = MockRecycler(f)
        for key in ["Library/../Documents/untouched", f.url("Documents/untouched").path, b.cache, b.pref] {
            let result = await fake.run(plans, [a.app.id: [key]])
            try check(result.moved == 0 && result.completed.isEmpty && fake.attempts.isEmpty)
        }
        try check(f.original("Documents/untouched") == "original")
        try check(a.keys.union(b.keys).allSatisfy(f.exists))
    }

    private static func partial(_ f: Fixture) async throws {
        let a = try f.sample("Paper"), b = try f.sample("Reader")
        let plans = try f.batch.prepare([a.app, b.app])
        let fake = MockRecycler(f, allow: a.keys.union(b.keys))
        let result = await fake.run(plans, [a.app.id: a.keys, b.app.id: b.keys], denied: [a.pref])
        try check(result.moved == 3 && result.completed == [b.app.id] && !result.problems.isEmpty)
        try check(f.exists(a.pref) && !f.exists(a.cache) && !f.exists(b.pref) && !f.exists(b.cache))
    }

    private static func receipts(_ f: Fixture) async throws {
        let a = try f.sample("Paper"), b = try f.sample("Reader")
        let plans = try f.batch.prepare([a.app, b.app])
        let fake = MockRecycler(f, allow: [a.cache, b.pref])
        let result = await fake.run(plans, [a.app.id: [a.cache], b.app.id: [b.pref]],
                                    phantom: [a.cache], missingReceipt: [b.pref])
        try check(result.moved == 0 && result.completed.isEmpty && !result.problems.isEmpty)
        try check(f.exists(a.cache) && f.exists(a.pref) && !f.exists(b.pref) && f.exists(b.cache))
        try check(fake.attempts.count == 2)
    }

    private static func duplicates(_ f: Fixture) async throws {
        let a = try f.sample("Paper")
        let plan = try f.plan(a)
        let fake = MockRecycler(f)
        let duplicate = await fake.run([plan, plan], [plan.id: [a.cache]])
        try check(duplicate.moved == 0 && duplicate.completed.isEmpty && !duplicate.problems.isEmpty)
        try check(fake.attempts.isEmpty)
        try fm.linkItem(at: f.url(a.pref), to: f.url("protected"))
        let update = try f.plan(a)
        try check(!update.items.contains { $0.id == a.pref } && !update.defaults.contains(a.pref))
        let stale = await fake.run([plan], [plan.id: [a.pref]])
        try check(stale.moved == 0 && stale.completed.isEmpty && fake.attempts.isEmpty)
        try check(f.original("protected") == "original" && f.exists(a.pref))
    }

    private static func cancellation(_ f: Fixture) async throws {
        let a = try f.sample("Paper")
        let preparation = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try f.batch.prepare([a.app])
        }
        do { _ = try await preparation.value; throw Problem("Preparation ignored cancellation") }
        catch is CancellationError {}
        let plan = try f.plan(a)
        let fake = MockRecycler(f)
        let execution = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return await fake.run([plan], [plan.id: plan.defaults])
        }
        let result = await execution.value
        try check(result.moved == 0 && !result.problems.isEmpty && result.completed.isEmpty)
        try check(fake.attempts.isEmpty && a.keys.allSatisfy(f.exists))
    }

    private static func caution(_ f: Fixture) async throws {
        let app = try f.sample("SyncHelper")
        let plan = try f.plan(app)
        try check(plan.blocked == nil && plan.evidence.caution && plan.defaults.isEmpty)
        let fake = MockRecycler(f, allow: [app.pref])
        let none = await fake.run([plan], [plan.id: []])
        try check(none.moved == 0 && fake.attempts.isEmpty)
        let confirmed = await fake.run([plan], [plan.id: [app.pref]])
        try check(confirmed.moved == 1 && confirmed.completed == [app.app.id])
        try check(fake.attempts == [f.url(app.pref).path] && !f.exists(app.pref) && f.exists(app.cache))
    }
}
