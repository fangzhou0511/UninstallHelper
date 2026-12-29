import Foundation
import Darwin

private let fm = FileManager.default

private struct CheckError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}
private func check(_ condition: @autoclosure () throws -> Bool, line: Int = #line) throws {
    if try !condition() { throw CheckError("Assertion at AppTargetTests.swift:\(line)") }
}
private func rejects(_ url: URL, backup: Bool = false, line: Int = #line) throws {
    do { _ = try backup ? AppTarget.readBackup(url) : AppTarget.read(url) }
    catch { return }
    throw CheckError("Unexpected acceptance at AppTargetTests.swift:\(line)")
}

private struct Sample {
    let root: URL
    var home: URL { url("Home") }
    var apps: URL { url("Applications") }
    var installed: [AppTarget] { AppTarget.installed(home: home, applications: apps) }
    var removed: [AppTarget] { AppTarget.remnants(excluding: installed, home: home) }

    init(_ base: URL) throws {
        root = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        try directory("Home")
        try directory("Applications")
    }
    func url(_ key: String) -> URL {
        precondition(!key.hasPrefix("/") && !key.contains(".."))
        return root.appendingPathComponent(key)
    }
    func directory(_ key: String) throws {
        try fm.createDirectory(at: url(key), withIntermediateDirectories: true)
    }
    func file(_ key: String) throws {
        try fm.createDirectory(at: url(key).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("invalid preferences".utf8).write(to: url(key), options: .withoutOverwriting)
    }
    func link(_ key: String, _ target: String) throws {
        try fm.createDirectory(at: url(key).deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: url(key), withDestinationURL: url(target))
    }
    @discardableResult
    func bundle(_ key: String, _ id: String = "io.example.Example", _ fields: [String: Any] = [:]) throws -> URL {
        try directory(key + "/Contents")
        var dict: [String: Any] = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL"]
        dict.merge(fields) { _, new in new }
        let plist = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
        try plist.write(to: url(key + "/Contents/Info.plist"), options: .atomic)
        return url(key)
    }
}

@main struct AppTargetTests {
    static func main() throws {
        let project = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
        try check(fm.fileExists(atPath: project.appendingPathComponent("Sources/AppTarget.swift").path))
        let build = project.appendingPathComponent(".build", isDirectory: true)
        try check(build.resolvingSymlinksInPath().path == build.path)
        let base = build.appendingPathComponent("AppTargetTests-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: base) }
        let groups: [(String, (Sample) throws -> Void)] = [
            ("identifier allowlist", identifiers),
            ("read app, version, refreshed metadata and backup", read),
            ("reject invalid packages and protected identifiers", invalid),
            ("reject symlinks at every component", symlinks),
            ("two install roots and multiple copies", discovery),
            ("top-level remnants and exclusions", remnants),
            ("no linked roots and no container discovery", linksInLibrary)
        ]
        var failures = 0
        for (name, test) in groups {
            do {
                try test(Sample(base))
                print("PASS", name)
            } catch {
                failures += 1
                print("FAIL", name, error)
            }
        }
        if failures > 0 { exit(1) }
    }

    private static func identifiers(_ s: Sample) throws {
        for id in ["com.surteesstudios.Bartender", "com.example.My_App-v2", "io.tools", "cn.company.3D_Edit",
                   "org.example.underscore_root", "com.appleton.app", "io.foo-bar.app"] {
            try check(AppTarget.validID(id))
        }
        for id in ["", "app", ".com.id", "foo..bar", "foo.bar.", "com.ex/ample.app", "com.ex\\app",
                   "com.vendor.*", "com.vendor.?", "io.vendor.[x]", "com.test\n.name", "net.name:app",
                   "com.example\u{0000}.tool", "io...App", "-app.id", "com.---.id", "cn.local.UninstallHelper",
                   "CN.LOCAL.UNINSTALLHELPER.Addon", "com.apple", "CoM.aPple.Test", "group.com.apple.Tool", "systemgroup.com.apple.Tool",
                   "com." + String(repeating: "x", count: 260)] {
            try check(!AppTarget.validID(id))
        }
    }

    private static func read(_ s: Sample) throws {
        let path = "Home/Downloads/手动选择.app"
        let source = try s.bundle(path, "io.example.App_1", [
            "CFBundleDisplayName": "示例应用", "CFBundleName": "App", "CFBundleShortVersionString": "1.2",
            "CFBundleVersion": "55"
        ])
        let target = try AppTarget.read(source)
        try check(target.name == "示例应用" && target.version == "1.2" && target.bundleID == "io.example.App_1")
        try check(target.url?.path == source.path)
        try check(JSONDecoder().decode(AppTarget.self, from: JSONEncoder().encode(target)) == target)
        try s.bundle(path, "io.example.New", ["CFBundleDisplayName": "../fake", "CFBundleVersion": "56"])
        let next = try AppTarget.read(source)
        try check(next.bundleID == "io.example.New" && next.name == "手动选择" && next.version == "56")
        let backup = s.url("Home/Library/Application Support/cn.local.UninstallHelper/Backups/AAAA/" + UUID().uuidString)
        try fm.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: source, to: backup)
        try rejects(backup)
        let restored = try AppTarget.readBackup(backup)
        try check(restored.bundleID == next.bundleID && restored.version == next.version && restored.url == backup)
        try check(s.installed.isEmpty)
    }

    private static func invalid(_ s: Sample) throws {
        for path in ["Home/.Trash/App.app", "Home/.Trashes/501/App.app", "Applications/.Hidden.app",
                     "Applications/Other.app/Contents/Tools/Child.app", "Applications/Tools.framework/Sub.app"] {
            let app = try s.bundle(path)
            try rejects(app)
            try rejects(app, backup: true)
        }
        try rejects(s.bundle("Applications/Lookalike.app", "com.apple.Test"))
        try rejects(s.bundle("Applications/Helper.app", "cn.local.UninstallHelper"))
        try rejects(s.bundle("Applications/NotAnApp.app", "io.company.Product", ["CFBundlePackageType": "BNDL"]))
        try rejects(s.bundle("Applications/Bad.app", "io.company.Tool", ["CFBundleIdentifier": 42]))
        try rejects(s.bundle("Applications/Unsafe.app", "io.company.*"))
        try s.directory("Applications/Missing.app")
        try rejects(s.url("Applications/Missing.app"))
        try s.file("Applications/Invalid.app/Contents/Info.plist")
        try rejects(s.url("Applications/Invalid.app"))
        try s.directory("Applications/Fifo.app/Contents")
        try check(mkfifo(s.url("Applications/Fifo.app/Contents/Info.plist").path, 0o600) == 0)
        try rejects(s.url("Applications/Fifo.app"))
        try check(s.installed.isEmpty)
    }

    private static func symlinks(_ s: Sample) throws {
        try s.bundle("Other/Source.app")
        try s.link("Applications/Copy.app", "Other/Source.app")
        try s.link("Applications/Parent", "Other")
        try s.link("Applications/LinkedContents.app/Contents", "Other/Source.app/Contents")
        try s.link("Applications/LinkedInfo.app/Contents/Info.plist", "Other/Source.app/Contents/Info.plist")
        for key in ["Copy.app", "Parent/Source.app", "LinkedContents.app", "LinkedInfo.app"] {
            let file = s.url("Applications/" + key)
            try rejects(file)
            try rejects(file, backup: true)
        }
        try check(s.installed.isEmpty)
    }

    private static func discovery(_ s: Sample) throws {
        try s.bundle("Applications/Primary.app", "net.sample.Shared")
        try s.bundle("Home/Applications/Secondary.app", "net.sample.Shared")
        try s.bundle("Applications/Vendor/Utilities/Subfolder/Editor.app", "io.vendor.Editor")
        try s.bundle("Applications/Primary.app/Contents/Helper.app", "net.sample.Helper")
        try s.bundle("Applications/Skipped.bundle/Nested.app", "io.sample.Inside")
        try s.bundle("Applications/.hidden/Invisible.app", "org.sample.Hidden")
        try s.bundle("Applications/A/B/C/D/TooDeep.app", "io.vendor.Deep")
        try s.bundle("Home/Desktop/Selected.app", "org.sample.Desktop")
        let installed = s.installed
        try check(installed.count == 3 && Set(installed.map(\.id)).count == 3)
        try check(installed.filter { $0.bundleID == "net.sample.Shared" }.count == 2)
        try check(Set(installed.map(\.name)) == ["Primary", "Secondary", "Editor"])
        try check(AppTarget.installed(home: s.home, applications: s.url("Home/Applications")).count == 1)
    }

    private static func remnants(_ s: Sample) throws {
        try s.bundle("Applications/Running.app", "org.sample.Installed")
        let library = "Home/Library/"
        let pref = library + "Preferences/"
        for key in ["ORG.SAMPLE.installed", "org.sample.Installed.Helper",
                    "com.apple.NewThing", "cn.local.UninstallHelper", "notValid", "io.example.Tool",
                    "group.io.example.Container", "org.example." + UUID().uuidString] {
            try s.file(pref + key + ".plist")
        }
        try s.file(pref + "net.sample.Wrong.txt")
        try s.file(pref + "ByHost/org.sample.NotTopLevel.plist")
        try s.directory(pref + "org.sample.Fake.plist")
        try s.directory(library + "Caches/io.example.tool")
        try s.directory(library + "Caches/org.sample.Installed")
        try s.directory(library + "Application Support/com.company.Product_Pro")
        try s.directory(library + "Application Support/org.foo.Unused.revenuecat")
        try s.directory(library + "Application Support/com.foo.UserData/deep/org.foo.Nested")
        try s.directory(library + "Saved Application State/org.test.State.savedState")
        try s.directory(library + "HTTPStorages/io.foo.Web")
        try s.file(library + "HTTPStorages/org.foo.Cloud.binarycookies")
        try s.directory(library + "HTTPStorages/org.foo.Bogus.binarycookies")
        try s.directory(library + "WebKit/net.tools.Browser")
        let targets = s.removed
        let ids = Set(targets.map(\.bundleID))
        try check(ids == ["io.example.Tool", "com.company.Product_Pro", "com.foo.UserData",
                          "org.test.State", "io.foo.Web", "org.foo.Cloud", "net.tools.Browser"])
        try check(ids.count == targets.count && targets.allSatisfy { $0.url == nil && $0.version == nil })
        try check(targets.first { $0.bundleID == "io.example.Tool" }?.name == "Tool")
    }

    private static func linksInLibrary(_ s: Sample) throws {
        try s.directory("Home/Library/Containers/io.example.Container")
        try s.directory("Home/Library/Group Containers/io.example.Shared")
        try s.directory("Home/Library/Application Scripts/io.example.Script")
        try s.directory("Elsewhere/io.example.Redirected")
        try s.link("Home/Library/Caches", "Elsewhere")
        try s.link("Home/Library/Application Support/io.example.Link", "Elsewhere")
        try s.file("Elsewhere/metadata")
        try s.link("Home/Library/Preferences/io.example.Fake.plist", "Elsewhere/metadata")
        try s.bundle("Alt/Target.app")
        try s.link("Home/Applications", "Alt")
        try check(s.installed.isEmpty && s.removed.isEmpty)
    }
}
