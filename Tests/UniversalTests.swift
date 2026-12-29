import Foundation

// All discovery roots, installations, mock backups and links use our private
// .build fixture. Never inspect the user's Applications, preferences or Trash.
private let fm = FileManager.default
private let identifier = "org.example.PaperNotes"
private let pref = "Library/Preferences/" + identifier + ".plist"
private let container = "Library/Containers/" + identifier
private let cache = "Library/Caches/" + identifier
private let version = "2.4.1"

private func check(_ condition: @autoclosure () throws -> Bool, line: Int = #line) throws {
    if try !condition() { throw Problem("Assertion at UniversalTests.swift:\(line)") }
}

private func reject(_ operation: () throws -> Void, line: Int = #line) throws {
    do { try operation() } catch { return }
    throw Problem("Unexpected success at UniversalTests.swift:\(line)")
}

private struct Fixture {
    let base: URL
    var home: URL { url("Home") }
    var applications: URL { url("Applications") }
    var app: URL { url("Applications/Paper Notes.app") }

    init(_ base: URL) throws {
        self.base = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try directory("Home/Library/Application Support")
        try directory("Home/Applications")
        try directory("Applications")
        try directory("Payload")
    }

    func url(_ name: String) -> URL {
        precondition(!name.hasPrefix("/") && !name.contains(".."))
        return base.appendingPathComponent(name, isDirectory: false)
    }

    func directory(_ name: String) throws {
        try fm.createDirectory(at: url(name), withIntermediateDirectories: true)
    }

    func file(_ name: String) throws {
        let location = url(name)
        try fm.createDirectory(at: location.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("test".utf8).write(to: location, options: .withoutOverwriting)
    }

    func bundle(_ location: URL, id: String = identifier, release: String = version) throws {
        precondition(location.path.hasPrefix(base.path + "/"))
        let contents = location.appendingPathComponent("Contents", isDirectory: true)
        try fm.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = ["CFBundleIdentifier": id, "CFBundleShortVersionString": release,
                     "CFBundlePackageType": "APPL", "CFBundleName": "Paper Notes"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"), options: .atomic)
    }

    func target(_ url: URL?, id: String = identifier) -> AppTarget {
        AppTarget(name: "Paper Notes", bundleID: id, url: url, version: url == nil ? nil : version)
    }

    func catalog(_ target: AppTarget) -> Catalog {
        Catalog(home: home, applications: applications, live: false, target: target)
    }
}

@main struct UniversalTests {
    static func main() throws {
        let project = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
        try check(fm.fileExists(atPath: project.appendingPathComponent("Sources/Catalog.swift").path))
        let build = project.appendingPathComponent(".build", isDirectory: true)
        try requireDirectory(build)
        let root = build.appendingPathComponent("Universal-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let cases: [(String, (Fixture) throws -> Void)] = [
            ("installed app, exact locations and containers", exact),
            ("uninstalled app, duplicate copies and conflicts", duplicates),
            ("version, identifier and file identity changes", changed),
            ("custom location and both Applications roots", backupRoots),
            ("payload without .app suffix", backupPayload),
            ("excluded identifiers, paths and receipt keys", unsafe),
            ("links and unexpected item types", links),
            ("targeted login registration", registration)
        ]
        var failures = 0
        for (name, test) in cases {
            do {
                try test(Fixture(root))
                print("PASS", name)
            } catch {
                failures += 1
                print("FAIL", name, error.localizedDescription)
            }
        }
        if failures != 0 { exit(1) }
    }

    private static func exact(_ f: Fixture) throws {
        try f.bundle(f.app)
        // A normal app may contain a symlink for its framework's current version.
        try f.directory("Applications/Paper Notes.app/Contents/Frameworks/Versions/A")
        let versions = f.app.appendingPathComponent("Contents/Frameworks/Versions")
        try fm.createSymbolicLink(at: versions.appendingPathComponent("Current"),
                                  withDestinationURL: versions.appendingPathComponent("A"))
        let byHost = "Library/Preferences/ByHost/" + identifier + "." + UUID().uuidString + ".plist"
        let directories = [
            container, cache, "Library/Application Support/" + identifier,
            "Library/Saved Application State/" + identifier + ".savedState",
            "Library/Application Scripts/" + identifier, "Library/WebKit/" + identifier,
            "Library/Logs/" + identifier, "Library/HTTPStorages/" + identifier
        ]
        let files = [
            pref, byHost, "Library/Logs/" + identifier + ".log",

            "Library/HTTPStorages/" + identifier + ".binarycookies"
        ]
        try f.file("Home/Library/Cookies/" + identifier + ".binarycookies")
        for key in directories { try f.directory("Home/" + key) }
        for key in files { try f.file("Home/" + key) }
        try f.file("Home/" + cache + "/test")
        let unrelated = [
            "Library/Application Support/Example", "Library/Application Support/Paper Notes",
            "Library/Application Support/" + identifier + ".helper",
            "Library/Group Containers/ABCD123XYZ." + identifier, cache + "-beta",
            "Library/Logs/Paper Notes", "Library/Containers/com.surteesstudios.Bartender"
        ]
        for key in unrelated { try f.directory("Home/" + key) }
        try f.file("Home/Library/Preferences/ByHost/" + identifier + ".non-uuid.plist")
        try f.file("Home/Library/Preferences/" + identifier + ".other.plist")
        let catalog = f.catalog(try AppTarget.read(f.app))
        let scan = catalog.scan()
        try check(scan.warning == nil && scan.issues.isEmpty && scan.traces.isEmpty)
        try check(Set(scan.items.map(\.id)) == Set(directories + files + [f.app.path]))
        try check(scan.items.first { $0.id == cache }?.bytes == 4)
        let boxes = scan.items.filter(\.isContainer)
        try check(boxes.count == 1 && boxes[0].bytes == nil && boxes[0].containerTitle.contains("Paper Notes"))
        for item in scan.items {
            let (actual, kind) = try catalog.resolve(item.id)
            try check(actual.path == item.url.path && kind == item.kind)
            try check(catalog.verify(actual, key: item.id, against: item.identity) == item.identity)
        }
        for key in unrelated { try reject { _ = try catalog.resolve(key) } }
    }

    private static func duplicates(_ f: Fixture) throws {
        try f.file("Home/" + pref)
        let remnants = f.catalog(f.target(nil))
        try check(remnants.supportsBackup())
        let first = remnants.scan()
        try check(first.warning == nil && first.items.map(\.id) == [pref] && first.traces.isEmpty)
        try reject { _ = try remnants.resolve(f.app.path) }
        try f.bundle(f.app)
        let obsolete = remnants.scan()
        try check(obsolete.incompatible && obsolete.installed.map(\.path) == [f.app.path])
        let app = f.catalog(try AppTarget.read(f.app))
        let copy = f.url("Home/Applications/Tools/Renamed.app")
        try f.bundle(copy, release: "4.1")
        let conflict = app.scan()
        try check(conflict.incompatible && conflict.installed.map(\.path) == [copy.path])
        try check(conflict.warning?.contains("Paper Notes") == true && conflict.warning?.contains("Bartender") == false)
        try check(conflict.items.filter { $0.kind == .app }.map(\.id) == [f.app.path])
        try reject { _ = try app.resolve(copy.path) }
        try f.bundle(copy, id: identifier + "Pro")
        try check(app.scan().warning == nil)
    }

    private static func changed(_ f: Fixture) throws {
        try f.bundle(f.app)
        try f.file("Home/" + pref)
        let catalog = f.catalog(try AppTarget.read(f.app))
        let scan = catalog.scan()
        guard let original = scan.items.first(where: { $0.kind == .app }),
              let settings = scan.items.first(where: { $0.id == pref }) else { throw Problem("Missing test item") }
        try fm.moveItem(at: settings.url, to: f.url("Payload/original.plist"))
        try f.file("Home/" + pref)
        try reject { _ = try catalog.verify(settings.url, key: pref, against: settings.identity) }
        try f.bundle(f.app, release: "2.5")
        try reject { _ = try catalog.verify(f.app, key: original.id, against: original.identity) }
        try check(catalog.supportsBackup() && catalog.scan().incompatible)
        try f.bundle(f.app, id: identifier + ".other")
        try reject { _ = try catalog.verify(f.app, key: original.id) }
        try check(catalog.scan().items.isEmpty)
        try fm.moveItem(at: f.app, to: f.url("Payload/old"))
        try f.bundle(f.app)
        try reject { _ = try catalog.verify(f.app, key: original.id, against: original.identity) }
    }

    private static func backupRoots(_ f: Fixture) throws {
        for path in ["Applications/Paper Notes.app", "Home/Applications/Subfolder/Paper Notes.app", "Other/Paper Notes.app"] {
            let url = f.url(path)
            try f.bundle(url)
            let catalog = f.catalog(try AppTarget.read(url))
            try check(catalog.supportsBackup() == !path.hasPrefix("Other/"))
            let scan = catalog.scan()
            try check(!scan.incompatible && scan.items.map(\.id) == [url.path])
            try check(catalog.resolve(url.path).0.path == url.path)
            try fm.moveItem(at: url, to: f.url("Payload/" + UUID().uuidString))
        }
    }

    private static func backupPayload(_ f: Fixture) throws {
        try f.bundle(f.app)
        let catalog = f.catalog(try AppTarget.read(f.app))
        guard let item = catalog.scan().items.first else { throw Problem("Missing sample app") }
        let backup = f.url("Payload/" + UUID().uuidString)
        try fm.moveItem(at: item.url, to: backup)
        try check(catalog.supportsBackup() && catalog.scan().warning == nil)
        try check(catalog.verify(backup, key: item.id, against: item.identity) == item.identity)
        try check(catalog.resolve(item.id).0.path == f.app.path)
        try f.bundle(backup, release: "9")
        try reject { _ = try catalog.verify(backup, key: item.id, against: item.identity) }
        try f.bundle(backup, id: "com.example.Foreign")
        try reject { _ = try catalog.verify(backup, key: item.id, against: item.identity) }
    }

    private static func unsafe(_ f: Fixture) throws {
        for id in ["", "..", "a.b/../c", "com.apple.Finder", "CN.LOCAL.UninstallHelper", "com.test\0file",
                   "com.example.*", "org..example", "/etc/passwd"] {
            let invalid = f.catalog(f.target(nil, id: id))
            try check(!invalid.supportsBackup() && invalid.scan().incompatible)
            try reject { _ = try invalid.resolve("Library/Caches/" + id) }
        }
        let catalog = f.catalog(f.target(nil))
        for key in [pref + "/..", "/" + pref, cache + "/child", "Library/Preferences/../Caches/" + identifier,
                    "Library/Preferences/ByHost/" + identifier + ".x.plist", "Applications/Paper Notes.app",
                    "/Applications/Bartender 5.app", "Library/Group Containers/" + identifier] {
            try reject { _ = try catalog.resolve(key) }
        }
        try check(f.catalog(f.target(f.url("Home/Applications/Removed/Old.app"))).supportsBackup())
        try f.directory("Applications/Host.app/Contents")
        try f.directory("Applications/Lib.framework")
        let traversal = URL(string: f.applications.absoluteString + "/%2e%2e/Other.app")!
        for url in [f.url("Applications/Host.app/Contents/Nested.app"),
                    f.url("Applications/Lib.framework/Nested.app"), f.url("ApplicationsBackup/Unrelated.app"),
                    f.url("Applications/Info.plist"), traversal, URL(string: "https://example.invalid/name.app")!] {
            try check(!f.catalog(f.target(url)).supportsBackup())
        }
    }

    private static func links(_ f: Fixture) throws {
        try f.directory("Elsewhere")
        try f.file("Elsewhere/" + identifier + ".plist")
        try fm.createSymbolicLink(at: f.url("Home/Library/Preferences"), withDestinationURL: f.url("Elsewhere"))
        try f.directory("Home/Library/Caches")
        try fm.createSymbolicLink(at: f.url("Home/" + cache), withDestinationURL: f.url("Elsewhere"))
        try f.file("Home/" + container)
        let scan = f.catalog(f.target(nil)).scan()
        try check(scan.items.isEmpty && scan.issues.count >= 3)
        try f.bundle(f.app)
        let alias = f.url("Applications/Alias.app")
        try fm.createSymbolicLink(at: alias, withDestinationURL: f.app)
        let linked = f.catalog(f.target(alias))
        try check(!linked.supportsBackup() && linked.scan().incompatible)
        try fm.createSymbolicLink(at: f.url("Applications/Indirect"), withDestinationURL: f.url("Elsewhere"))
        try check(!f.catalog(f.target(f.url("Applications/Indirect/Fake.app"))).supportsBackup())
        let info = f.app.appendingPathComponent("Contents/Info.plist")
        try fm.moveItem(at: info, to: f.url("Elsewhere/Info.plist"))
        try fm.createSymbolicLink(at: info, withDestinationURL: f.url("Elsewhere/Info.plist"))
        try check(f.catalog(f.target(f.app)).scan().incompatible)
    }

    private static func registration(_ f: Fixture) throws {
        let dump = """
        Records for UID 100 :
        Bundle Identifier: \(identifier)
        Records for UID 501 :
        Bundle Identifier: \(identifier).helper
        Bundle Identifier: \(appID)
        """
        try check(Registration.parse(dump, uid: 100, identifier: identifier) == .found)
        try check(Registration.parse(dump, uid: 501, identifier: identifier) == .absent)
        try check(Registration.parse(dump, uid: 501) == .found)
        try check(Registration.parse(dump, uid: 777, identifier: identifier) == .unavailable)
    }
}
