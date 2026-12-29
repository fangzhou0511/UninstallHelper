import Foundation
import Darwin

// Run from the project root. Fixtures and all targets stay inside .build.
private let fm = FileManager.default
private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}
private func check(_ test: @autoclosure () throws -> Bool, line: Int = #line) throws {
    if try !test() { throw Failure("AppFootprintTests.swift:\(line)") }
}

private func mustFail(_ target: URL, line: Int = #line) throws {
    do { _ = try AppFootprint.measure(target) }
    catch { return }
    throw Failure("Expected refusal at line \(line)")
}

private struct Fixture {
    let base: URL
    var app: URL { url("Sample.app") }

    init(_ root: URL) throws {
        base = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        try directory("Sample.app")
    }

    func url(_ key: String) -> URL {
        precondition(!key.hasPrefix("/") && !key.contains(".."))
        return base.appendingPathComponent(key)
    }
    func directory(_ key: String) throws {
        try fm.createDirectory(at: url(key), withIntermediateDirectories: true)
    }
    func file(_ key: String, _ size: Int) throws {
        let dest = url(key)
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 9, count: size).write(to: dest, options: .withoutOverwriting)
    }

    func link(_ key: String, to name: String) throws {
        try fm.createSymbolicLink(at: url(key), withDestinationURL: url(name))
    }

    // Use an independent list of expected files; intentionally exclude aliases.
    func expected(_ keys: [String]) throws -> AppFootprint {
        var physical: Int64 = 0, logical: Int64 = 0
        for key in keys {
            var info = stat()
            try check(lstat(url(key).path, &info) == 0)
            physical += info.st_blocks * 512
            logical += info.st_size
        }
        return AppFootprint(bytes: physical, logical: logical)
    }
}

@main struct AppFootprintTests {
    static func main() async throws {
        let project = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
        try check(fm.fileExists(atPath: project.appendingPathComponent("Sources/AppFootprint.swift").path))
        let build = project.appendingPathComponent(".build", isDirectory: true)
        try check(build.resolvingSymlinksInPath().path == build.path)
        let root = build.appendingPathComponent("FootprintTests-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let groups: [(String, (Fixture) async throws -> Void)] = [
            ("empty and invalid roots", roots),
            ("nested packages, Unicode, hidden files and unreadable contents", nested),
            ("physical traversal, external files, FIFO and links", physical),
            ("hard link deduplication and sparse allocation", allocation),
            ("permission-denied subtree never returns a partial size", denied),
            ("more than 4,000 items and concurrent measurements", large),
            ("cancellation", cancellation)
        ]
        var failures = 0
        for (title, test) in groups {
            do {
                try await test(Fixture(root))
                print("PASS", title)
            } catch {
                failures += 1
                print("FAIL", title, error)
            }
        }
        if failures > 0 { exit(1) }
    }

    private static func roots(_ f: Fixture) throws {
        try check(AppFootprint.measure(f.app) == AppFootprint(bytes: 0, logical: 0))
        try f.file("regular", 1024)
        try mustFail(f.url("regular"))
        try mustFail(f.url("missing.app"))
        try f.link("Alias.app", to: "Sample.app")
        try mustFail(f.url("Alias.app"))
        try f.directory("external/Target.app")
        try f.link("redirect", to: "external")
        try mustFail(f.url("redirect/Target.app"))
    }

    private static func nested(_ f: Fixture) throws {
        let keys = [
            "Sample.app/.hidden",
            "Sample.app/Contents/Resources/.assets/中文 图片.heic",
            "Sample.app/Contents/Frameworks/Example.framework/Versions/A/Example",
            "Sample.app/Contents/Helpers/Other.app/Contents/MacOS/Binary",
            "Sample.app/Contents/Info.plist",
            "Sample.app/Contents/empty"
        ]
        for (index, key) in keys.enumerated() { try f.file(key, index * 2_066) }
        let unreadable = f.url(keys[2])
        try check(chmod(unreadable.path, 0) == 0)
        defer { _ = chmod(unreadable.path, 0o600) }
        let result = try AppFootprint.measure(f.app)
        try check(result == f.expected(keys))
        try check(result.logical == 15 * 2_066)
    }

    private static func physical(_ f: Fixture) throws {
        try f.file("External/ignore", 65_536)
        try f.file("Sample.app/data", 133)
        try f.link("Sample.app/self", to: "Sample.app")
        try f.link("Sample.app/other", to: "External")
        try f.link("Sample.app/dangling", to: "missing")
        try f.link("Sample.app/alias", to: "Sample.app/data")
        try check(mkfifo(f.url("Sample.app/pipe").path, 0o600) == 0)
        try check(AppFootprint.measure(f.app) == f.expected(["Sample.app/data"]))
    }

    private static func allocation(_ f: Fixture) throws {
        try f.file("Sample.app/audio", 68_019)
        try f.directory("Sample.app/links")
        try fm.linkItem(at: f.url("Sample.app/audio"), to: f.url("Sample.app/links/a"))
        try fm.linkItem(at: f.url("Sample.app/audio"), to: f.url("Sample.app/links/b"))
        try f.file("Sample.app/sparse", 0)
        let handle = try FileHandle(forWritingTo: f.url("Sample.app/sparse"))
        try handle.truncate(atOffset: 128 * 1_024 * 1_024)
        try handle.close()
        let result = try AppFootprint.measure(f.app)
        try check(result == f.expected(["Sample.app/audio", "Sample.app/sparse"]))
        try check(result.logical == 128 * 1_024 * 1_024 + 68_019)
    }

    private static func denied(_ f: Fixture) throws {
        guard geteuid() != 0 else { return }
        try f.file("Sample.app/a", 12)
        try f.file("Sample.app/secret/data", 55)
        let unreadable = f.url("Sample.app/secret")
        try check(chmod(unreadable.path, 0) == 0)
        defer { _ = chmod(unreadable.path, 0o700) }
        try mustFail(f.app)
    }

    private static func large(_ f: Fixture) async throws {
        let keys = (0..<4_257).map { "Sample.app/item-\($0)" }
        let data = Data([1])
        for key in keys { try data.write(to: f.url(key), options: .withoutOverwriting) }
        let expected = try f.expected(keys)
        let one = Task.detached { try AppFootprint.measure(f.app) }
        let two = Task.detached { try AppFootprint.measure(f.app) }
        let first = try await one.value, second = try await two.value
        try check(first == expected && second == expected && expected.logical == 4_257)
    }

    private static func cancellation(_ f: Fixture) async throws {
        try f.file("Sample.app/a", 10)
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try AppFootprint.measure(f.app)
        }
        do { _ = try await task.value; throw Failure("Cancellation ignored") }
        catch is CancellationError {}
        try check(AppFootprint.measure(f.app).logical == 10)
    }
}
