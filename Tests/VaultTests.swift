import Foundation

// swiftc -D VAULT_TESTS Sources/Catalog.swift Sources/Vault.swift Tests/VaultTests.swift -o .build/vault-tests
// Run from the project directory. No live catalog, actual preferences, or Trash operations.
#if VAULT_TESTS
struct Trace: Identifiable, Codable, Equatable {
    let id: String
    let title: String
    static func scan() -> [Trace] { fatalError("Unexpected preferences access") }
    func restore() throws { fatalError("Unexpected preferences access") }
    func remove() throws { fatalError("Unexpected preferences access") }
}
#endif

private let fm = FileManager.default
private let preference = "Library/Preferences/" + appID + ".plist"
private let cache = "Library/Caches/" + appID
private let app = "/Applications/Bartender 5.app"

private func check(_ condition: @autoclosure () throws -> Bool, line: Int = #line) throws {
    if try !condition() { throw Problem("Test failed at VaultTests.swift:\(line)") }
}

private func mustReject(_ operation: () throws -> Void, line: Int = #line) throws {
    do { try operation() } catch { return }
    throw Problem("Should have refused at VaultTests.swift:\(line)")
}

private struct Sample {
    let catalog: Catalog
    var vault: Vault { Vault(catalog: catalog) }
    init(_ base: URL) throws {
        let path = base.appendingPathComponent(UUID().uuidString)
        catalog = Catalog(home: path, applications: path.appendingPathComponent("TestApplications"), live: false)
        try fm.createDirectory(at: catalog.applications, withIntermediateDirectories: true)
        try directory("Library/Application Support")
    }

    func url(_ key: String) -> URL {
        if key == app { return catalog.applications.appendingPathComponent("Bartender 5.app") }
        precondition(!key.hasPrefix("/") && !key.contains(".."))
        return catalog.home.appendingPathComponent(key)
    }
    func directory(_ key: String) throws {
        try fm.createDirectory(at: url(key), withIntermediateDirectories: true)
    }
    func file(_ key: String, _ content: String = "sample") throws {
        let target = url(key)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: target, options: .withoutOverwriting)
    }
    func contents(_ key: String) throws -> String {
        try String(contentsOf: url(key), encoding: .utf8)
    }
    func move(_ from: String, _ to: String) throws {
        try fm.moveItem(at: url(from), to: url(to))
    }
    func bundle(_ key: String = app, _ id: String = appID, _ version: String = "5.2.1") throws {
        let contents = url(key).appendingPathComponent("Contents")
        try fm.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"), options: .atomic)
    }
    func onlyBackup() throws -> Backup {
        let list = try vault.history()
        try check(list.count == 1)
        return list[0]
    }
    func cleanAll() throws -> Backup {
        let items = catalog.scan().items
        let result = try vault.clean(items, [])
        try check(result.done == items.count && result.errors.isEmpty)
        return try onlyBackup()
    }
}

// This receiver only moves files inside one disposable sample. It never uses Finder.
private final class SampleTrash {
    let sample: Sample
    let rejected: Set<String>
    private(set) var attempts: [String] = []

    init(_ sample: Sample, rejecting: [String] = []) throws {
        self.sample = sample
        self.rejected = Set(rejecting.map { sample.url($0).path })
        try sample.directory("MockTrash")
    }

    func receive(_ file: URL) throws {
        let path = file.resolvingSymlinksInPath().path
        precondition(path == file.path && path.hasPrefix(sample.catalog.home.path + "/"))
        attempts.append(path)
        if rejected.contains(path) { throw POSIXError(.EACCES) }
        try fm.moveItem(at: file, to: sample.url("MockTrash/" + file.lastPathComponent))
    }

    func verifyNoBackup() throws {
        try check(!fm.fileExists(atPath: sample.vault.root.path))
        try check(sample.vault.history().isEmpty)
    }
}

@main struct VaultTests {
    static func main() async throws {
        let project = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
        try check(fm.fileExists(atPath: project.appendingPathComponent("Sources/Vault.swift").path))
        let build = project.appendingPathComponent(".build")
        try requireDirectory(build)
        let sandbox = build.appendingPathComponent("VaultTests-" + UUID().uuidString)
        try fm.createDirectory(at: sandbox, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: sandbox) }

        let tests: [(String, (Sample) async throws -> Void)] = [
            ("protected container selection and exclusions", containerSelection),
            ("protected container rejection and stale selection", containerGuards),
            ("partial container recycling with denied access", containerPartial),
            ("container recycling requires both removal and a receipt", containerEvidence),
            ("direct cleanup moves only selected items without backup", directSelection),
            ("direct cleanup continues after a file error", directFileError),
            ("direct cleanup stops after an app error", directAppError),
            ("direct cleanup rejects changed selections", directReplaced),
            ("file recognition and round trip", roundTrip),
            ("bundle ID, version, all copies", bundles),
            ("symlink and replacement protection", replacement),
            ("partial restore and collision handling", conflict),
            ("backup identity and path validation", tampering),
            ("corrupt index isolation", damagedIndex),
            ("two app copies and interrupted restore", multipleApps),
            ("login registration parsing", registration),
            ("recover after app + settings conflict", appConflict)
        ]
        var failures = 0
        for (name, test) in tests {
            do {
                try await test(Sample(sandbox))
                print("PASS", name)
            } catch {
                failures += 1
                print("FAIL", name, error.localizedDescription)
            }
        }
        if failures > 0 { exit(1) }
    }

    private static let loginContainer = "Library/Containers/" + appID + "StartAtLoginHelper"
    private static let groupContainer = "Library/Group Containers/8DD663WDX4." + appID

    // Only protected sample containers go through this callback. It never calls NSWorkspace.
    private static func mockRecycle(_ trash: SampleTrash, _ urls: [URL]) -> ([URL: URL], Error?) {
        var receipts: [URL: URL] = [:]
        var failure: Error?
        for url in urls {
            do {
                try trash.receive(url)
                receipts[url] = trash.sample.url("MockTrash/" + url.lastPathComponent)
            } catch { failure = error }
        }
        return (receipts, failure)
    }

    private static func containerSelection(_ s: Sample) async throws {
        let script = "Library/Application Scripts/8DD663WDX4." + appID
        try s.file(script + "/keep")
        try s.file(loginContainer + "/keep")
        try s.file(groupContainer + "/move")
        let trash = try SampleTrash(s)
        let scan = s.catalog.scan().items
        try check(scan.first { $0.id == script }?.isContainer == false)
        let containers = scan.filter(\.isContainer)
        try check(Set(containers.map(\.id)) == [loginContainer, groupContainer])
        let selected = containers.filter { $0.id == groupContainer }
        try check(s.vault.checkedContainers(selected).map(\.path) == [s.url(groupContainer).path])
        let result = try await s.vault.trashWithFinder(selected, recycle: { mockRecycle(trash, $0) })
        try check(result.done == 1 && result.errors.isEmpty)
        try check(trash.attempts == [s.url(groupContainer).path])
        try check(!fm.fileExists(atPath: s.url(groupContainer).path))
        try check(s.contents("MockTrash/8DD663WDX4." + appID + "/move") == "sample")
        try check(s.contents(loginContainer + "/keep") == "sample")
        try check(s.contents(script + "/keep") == "sample")
        try trash.verifyNoBackup()
    }

    private static func containerGuards(_ s: Sample) async throws {
        try s.file(loginContainer + "/data", "before")
        let selected = s.catalog.scan().items.filter(\.isContainer)
        try check(selected.count == 1)
        try mustReject { _ = try s.vault.checkedContainers([]) }
        try s.bundle()
        try mustReject { _ = try s.vault.checkedContainers(selected) }
        try s.move(app, "retired-app")
        try s.move(loginContainer, "retained")
        try s.file(loginContainer + "/data", "second")
        try mustReject { _ = try s.vault.checkedContainers(selected) }
        var called = false
        var refused = false
        do {
            let result = try await s.vault.trashWithFinder(selected, recycle: { _ in
                called = true
                return ([:], POSIXError(.EACCES))
            })
            refused = result.done == 0 && !result.errors.isEmpty
        } catch { refused = true }
        try check(refused && !called)
        try check(s.contents(loginContainer + "/data") == "second")
        try check(s.contents("retained/data") == "before")
    }

    private static func containerPartial(_ s: Sample) async throws {
        try s.file(loginContainer + "/data")
        try s.file(groupContainer + "/data")
        let trash = try SampleTrash(s, rejecting: [loginContainer])
        let selection = s.catalog.scan().items.filter(\.isContainer)
        let result = try await s.vault.trashWithFinder(selection, recycle: { mockRecycle(trash, $0) })
        try check(result.done == 1 && !result.errors.isEmpty)
        try check(Set(trash.attempts) == [s.url(loginContainer).path, s.url(groupContainer).path])
        try check(s.contents(loginContainer + "/data") == "sample")
        try check(!fm.fileExists(atPath: s.url(groupContainer).path))
        try check(s.contents("MockTrash/8DD663WDX4." + appID + "/data") == "sample")
        try trash.verifyNoBackup()
    }

    private static func containerEvidence(_ s: Sample) async throws {
        try s.file(loginContainer + "/data")
        let trash = try SampleTrash(s)
        let selection = s.catalog.scan().items.filter(\.isContainer)
        try check(selection.count == 1)
        // A reported move with the source still present must not count as a success.
        let falseSuccess = try await s.vault.trashWithFinder(selection, recycle: { urls in
            (Dictionary(uniqueKeysWithValues: urls.map { ($0, s.url("MockTrash/unused")) }), nil)
        })
        try check(falseSuccess.done == 0 && !falseSuccess.errors.isEmpty)
        try check(s.contents(loginContainer + "/data") == "sample")
        // Conversely, a missing source without a matching receipt proves nothing.
        let noReceipt = try await s.vault.trashWithFinder(selection, recycle: { urls in
            let (_, failure) = mockRecycle(trash, urls)
            return ([:], failure)
        })
        try check(noReceipt.done == 0 && !noReceipt.errors.isEmpty)
        try check(trash.attempts == [s.url(loginContainer).path])
        try check(!fm.fileExists(atPath: s.url(loginContainer).path))
        try trash.verifyNoBackup()
    }

    private static func directSelection(_ s: Sample) throws {
        try s.file(preference, "keep")
        try s.file(cache + "/nested", "move")
        let trash = try SampleTrash(s)
        let chosen = s.catalog.scan().items.filter { $0.id == cache }
        let result = try s.vault.trashFiles(chosen, sendToTrash: trash.receive)
        try check(result.done == 1 && result.errors.isEmpty)
        try check(trash.attempts == [s.url(cache).path])
        try check(s.contents(preference) == "keep")
        try check(s.contents("MockTrash/" + appID + "/nested") == "move")
        try check(!fm.fileExists(atPath: s.url(cache).path))
        try trash.verifyNoBackup()
    }

    private static func directFileError(_ s: Sample) throws {
        try s.file(cache + "/nested", "retained")
        try s.file(preference, "moved")
        let trash = try SampleTrash(s, rejecting: [cache])
        let selected = s.catalog.scan().items.sorted { $0.id < $1.id }
        let result = try s.vault.trashFiles(selected, sendToTrash: trash.receive)
        try check(result.done == 1 && result.errors.count == 1)
        try check(trash.attempts == [s.url(cache).path, s.url(preference).path])
        try check(s.contents(cache + "/nested") == "retained")
        try check(s.contents("MockTrash/" + appID + ".plist") == "moved")
        try check(!fm.fileExists(atPath: s.url(preference).path))
        try trash.verifyNoBackup()
    }

    private static func directAppError(_ s: Sample) throws {
        try s.bundle()
        try s.file(preference)
        let trash = try SampleTrash(s, rejecting: [app])
        let selected = s.catalog.scan().items.sorted { $0.id > $1.id }
        try check(selected.map(\.id) == [preference, app])
        try mustReject {
            _ = try s.vault.trashFiles([selected[0]], sendToTrash: trash.receive)
        }
        try check(trash.attempts.isEmpty)
        let result = try s.vault.trashFiles(selected, sendToTrash: trash.receive)
        try check(result.done == 0 && !result.errors.isEmpty)
        try check(trash.attempts == [s.url(app).path])
        try check(s.contents(preference) == "sample")
        try check(s.catalog.scan().items.count == 2)
        try trash.verifyNoBackup()
    }

    private static func directReplaced(_ s: Sample) throws {
        try s.file(cache + "/nested")
        try s.file(preference, "before")
        let trash = try SampleTrash(s)
        let selected = s.catalog.scan().items
        try s.move(preference, "retained")
        try s.file(preference, "second")
        try mustReject { _ = try s.vault.trashFiles(selected, sendToTrash: trash.receive) }
        try check(trash.attempts.isEmpty)
        try check(s.contents(preference) == "second")
        try check(s.contents("retained") == "before")
        try check(s.contents(cache + "/nested") == "sample")
        try trash.verifyNoBackup()
    }

    private static func roundTrip(_ s: Sample) throws {
        let uuid = UUID().uuidString
        let report = "Library/Logs/DiagnosticReports/Bartender 5-2026-12-28-053902.ips"
        let expected: [String: Kind] = [
            preference: .settings, cache: .cache,
            "Library/Application Support/Bartender": .settings,
            "Library/Containers/" + appID + "StartAtLoginHelper": .helper,
            "Library/Application Scripts/com.surteesstudios.HideMenuBarHelper": .helper,
            "Library/Group Containers/8DD663WDX4." + appID: .group,
            "Library/Application Scripts/24J875RH8J." + appID: .group,
            "Library/Preferences/ByHost/" + appID + "." + uuid + ".plist": .settings,
            "Library/Application Support/CrashReporter/Bartender 5_" + uuid + ".plist": .report,
            report: .report,
            "Library/Logs/DiagnosticReports/Retired/Bartender 5-2026-11-02-143542.1.spin": .report
        ]
        for key in expected.keys {
            if key.hasSuffix(".plist") || key.hasSuffix(".ips") || key.hasSuffix(".spin") {
                try s.file(key)
            } else { try s.directory(key) }
        }
        try s.file(cache + "/nested")
        try s.file("keep", "outside")
        try fm.createSymbolicLink(at: s.url(cache + "/alias"), withDestinationURL: s.url("keep"))
        let excluded = [preference + ".old", cache + "-setapp", "Documents/Bartender 5",
                        report + ".backup", report + "\n", "Library/Application Support/Bartender Pro"]
        for key in excluded { try s.file(key) }
        let scan = s.catalog.scan()
        try check(scan.issues.isEmpty && !scan.incompatible && scan.traces.isEmpty)
        try check(Dictionary(uniqueKeysWithValues: scan.items.map { ($0.id, $0.kind) }) == expected)
        try check(scan.items.first { $0.id == cache }?.bytes == 6)
        try check(scan.items.first { $0.kind == .helper && $0.id.contains("/Containers/") }?.bytes == nil)
        let backup = try s.cleanAll()
        try check(backup.count == expected.count && s.catalog.scan().items.isEmpty)
        try check(s.contents("keep") == "outside")
        for key in excluded { try check(s.contents(key) == "sample") }
        let result = try s.vault.restore(backup)
        try check(result.done == backup.count && result.errors.isEmpty)
        try check(s.catalog.scan().items == scan.items)
        try check(s.vault.history().isEmpty)
    }

    private static func bundles(_ s: Sample) throws {
        try s.file(preference)
        try s.bundle(app, appID + "-setapp")
        try s.bundle("Applications/Bartender 5.app", appID, "6.0")
        try check(s.catalog.scan().items.map(\.id) == [preference])
        try s.bundle(app, appID, "50.2")
        try check(s.catalog.scan().items.map(\.id) == [preference])
        try s.bundle()
        try s.bundle("Applications/Bartender 5.app", appID, "5")
        let scan = s.catalog.scan()
        try check(scan.items.filter { $0.kind == .app }.count == 2)
        try mustReject { _ = try s.vault.clean(scan.items.filter { $0.id != app }, []) }
        try mustReject { _ = try s.vault.clean([scan.items[0], scan.items[0]], []) }
        try mustReject { _ = try s.vault.clean([], []) }
        let backup = try s.cleanAll()
        try check(backup.files.first?.key == app)
        let restored = try s.vault.restore(backup)
        try check(restored.done == 3 && restored.errors.isEmpty)
        try check(s.catalog.scan().items == scan.items)
    }

    private static func replacement(_ s: Sample) throws {
        try s.directory("Library/Preferences")
        try s.file("safe", "untouched")
        try s.file("outside/" + appID, "untouched")
        try fm.createSymbolicLink(at: s.url(preference), withDestinationURL: s.url("safe"))
        try fm.createSymbolicLink(at: s.url("Library/Caches"), withDestinationURL: s.url("outside"))
        let scan = s.catalog.scan()
        try check(scan.items.isEmpty && scan.issues.count >= 2)
        try s.move(preference, "old-alias")
        try s.file(preference)
        let first = s.catalog.scan().items
        try check(first.count == 1)
        try s.move(preference, "previous")
        try s.file(preference, "second")
        try mustReject { _ = try s.vault.clean(first, []) }
        try check(s.contents(preference) == "second")
        try check(s.contents("safe") == "untouched")
        try check(s.contents("outside/" + appID) == "untouched")
        try check(s.vault.history().isEmpty)
    }

    private static func conflict(_ s: Sample) throws {
        try s.file(preference)
        try s.file(cache + "/one")
        let backup = try s.cleanAll()
        try s.file(preference, "new")
        let result = try s.vault.restore(backup)
        try check(result.done == 1 && result.errors.count == 1)
        try check(s.contents(preference) == "new")
        try check(s.contents(cache + "/one") == "sample")
        let remaining = try s.onlyBackup()
        try check(remaining.files.map(\.key) == [preference])
        try mustReject { _ = try s.vault.restore(backup) }
        try s.move(preference, "preserved")
        try check(s.vault.restore(remaining).done == 1)
        try check(s.contents(preference) == "sample")
        try check(s.contents("preserved") == "new")
    }

    private static func tampering(_ s: Sample) throws {
        try s.file(preference)
        let backup = try s.cleanAll()
        let folder = s.vault.folder(backup)
        let receipt = folder.appendingPathComponent("Backup.json")
        let entry = backup.files[0]
        let payload = folder.appendingPathComponent(entry.token.uuidString)
        var invalid = backup
        for key in ["../outside", "Library/Preferences/../unrelated", "/Applications/Other.app",
                    "Library/Logs/DiagnosticReports/Bartender 5-2026-01-01-010101.ips/../../other"] {
            invalid.files = [Backup.File(key: key, token: entry.token, identity: entry.identity)]
            try JSONEncoder().encode(invalid).write(to: receipt, options: .atomic)
            try mustReject { _ = try s.vault.restore(invalid) }
            try check(fm.fileExists(atPath: payload.path))
        }
        invalid.files = [entry, entry]
        try JSONEncoder().encode(invalid).write(to: receipt, options: .atomic)
        try mustReject { _ = try s.vault.restore(invalid) }
        try JSONEncoder().encode(backup).write(to: receipt, options: .atomic)
        try fm.moveItem(at: payload, to: s.url("payload-original"))
        try fm.createSymbolicLink(at: payload, withDestinationURL: s.url("payload-original"))
        let refused = try s.vault.restore(backup)
        try check(refused.done == 0 && !refused.errors.isEmpty)
        try check(s.contents("payload-original") == "sample")
        try fm.moveItem(at: payload, to: s.url("fake-link"))
        try fm.moveItem(at: s.url("payload-original"), to: payload)
        try s.move("Library/Preferences", "redirected")
        try fm.createSymbolicLink(at: s.url("Library/Preferences"), withDestinationURL: s.url("redirected"))
        try check(s.vault.restore(backup).done == 0)
        try check(!fm.fileExists(atPath: s.url(preference).path))
    }

    private static func damagedIndex(_ s: Sample) throws {
        try s.file(preference)
        let damaged = try s.cleanAll()
        let folder = s.vault.folder(damaged)
        let index = folder.appendingPathComponent("Backup.json")
        let original = try Data(contentsOf: index)
        try Data("{".utf8).write(to: index, options: .atomic)
        try s.file(cache + "/example")
        let valid = try s.cleanAll()
        var issues = [String]()
        let list = try s.vault.history(onIssue: { issues.append($0) })
        try check(list == [valid])
        try check(issues.count == 1 && issues[0].contains(damaged.id.uuidString))
        try mustReject { _ = try s.vault.restore(damaged) }
        try check(s.vault.restore(valid).done == 1)
        try check(s.contents(cache + "/example") == "sample")
        try check(Data(contentsOf: index) == Data("{".utf8))
        try original.write(to: index, options: .atomic)
        try check(s.vault.restore(damaged).done == 1)
        try check(s.contents(preference) == "sample")
    }

    private static func multipleApps(_ s: Sample) throws {
        let local = "Applications/Bartender 5.app"
        try s.bundle()
        try s.bundle(local)
        let backup = try s.cleanAll()
        // A fresh install must block the restore, including the other copy.
        try s.bundle(local)
        try mustReject { _ = try s.vault.restore(backup) }
        try check(!fm.fileExists(atPath: s.url(app).path))
        try s.move(local, "new-install")
        // Simulate interruption just after the first successful rename.
        let payload = s.vault.folder(backup).appendingPathComponent(backup.files[0].token.uuidString)
        try fm.moveItem(at: payload, to: s.url(app))
        try s.file(local, "unrelated")
        let partial = try s.vault.restore(backup)
        try check(!partial.errors.isEmpty)
        try check(s.contents(local) == "unrelated")
        try s.move(local, "kept")
        let retry = try s.vault.restore(s.onlyBackup())
        try check(retry.errors.isEmpty && s.catalog.scan().items.count == 2)
        try check(s.vault.history().isEmpty)
    }

    private static func registration(_ sample: Sample) throws {
        let user = " Records for UID 777 : ABC\n"
        let other = " Records for UID 7771 : XYZ\n"
        let line = "    Bundle Identifier: " + appID + "\n"
        try check(Registration.parse(other + line, uid: 777) == .unavailable)
        try check(Registration.parse(user + other + line, uid: 777) == .absent)
        try check(Registration.parse(user + line, uid: 777) == .found)
        try check(Registration.parse(user + " Bundle Identifier: " + appID + "-setapp", uid: 777) == .absent)
    }

    private static func appConflict(_ s: Sample) throws {
        try s.bundle()
        try s.file(preference)
        let backup = try s.cleanAll()
        try s.file(preference, "new")
        let partial = try s.vault.restore(backup)
        try check(!partial.errors.isEmpty)
        try s.move(preference, "preserved")
        let retry = try s.vault.restore(s.onlyBackup())
        try check(retry.errors.isEmpty)
        try check(s.contents(preference) == "sample")
        try check(s.contents("preserved") == "new")
        try check(s.vault.history().isEmpty)
    }
}
