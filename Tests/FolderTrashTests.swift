import Foundation
import Darwin

// All moves use the injected rename closure below. No production Trash call in these tests.
private let fm = FileManager.default
private struct CheckError: Error, CustomStringConvertible {
    var description: String
    init(_ text: String) { description = text }
}

private func check(_ value: @autoclosure () throws -> Bool, line: Int = #line) throws {
    if try !value() { throw CheckError("Assertion at FolderTrashTests.swift:\(line)") }
}

private final class Fixture {
    let path: URL
    var root: URL { url("scan") }
    var sink: URL { url("FakeTrash") }
    var home: URL { url("scan/account") }
    var app: URL { url("scan/tools/Test.app") }
    var refused = Set<String>()
    var attempts = [String]()

    init(_ base: URL) throws {
        path = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: path, withIntermediateDirectories: false)
        try directory("scan")
        try directory("FakeTrash")
    }
    func url(_ name: String) -> URL {
        precondition(!name.hasPrefix("/") && !name.contains(".."))
        return path.appendingPathComponent(name)
    }
    func directory(_ name: String) throws {
        try fm.createDirectory(at: url(name), withIntermediateDirectories: true)
    }
    func file(_ name: String, _ text: String = "original") throws {
        let target = url(name)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: target, options: .withoutOverwriting)
    }
    func rename(_ source: String, _ destination: String) throws {
        try fm.moveItem(at: url(source), to: url(destination))
    }
    func link(_ at: String, to target: String) throws {
        try fm.createSymbolicLink(at: url(at), withDestinationURL: url(target))
    }
    func read(_ name: String) throws -> String {
        try String(contentsOf: url(name), encoding: .utf8)
    }
    func scan() throws -> FolderReport { try FolderScan.read(root) }
    func id(_ name: String, _ report: FolderReport) throws -> Int {
        let target = url("scan/" + name)
        guard let entry = report.entries.first(where: { $0.url.path == target.path }) else {
            throw CheckError("Missing test entry " + name)
        }
        return entry.id
    }
    func move(_ ids: [Int], _ report: FolderReport, pretend: Bool = false) -> FolderTrashResult {
        FolderTrash.move(ids, in: report, home: home, application: app, sendToTrash: { file in
            precondition(file.path.hasPrefix(self.root.path + "/") && file.path == file.resolvingSymlinksInPath().path)
            self.attempts.append(file.path)
            if self.refused.contains(file.lastPathComponent) { throw POSIXError(.EPERM) }
            if !pretend {
                try fm.moveItem(at: file, to: self.sink.appendingPathComponent(file.lastPathComponent))
            }
        })
    }
    func reject(_ id: Int, _ report: FolderReport, preview: Bool = true) throws {
        let count = attempts.count
        let result = move([id], report)
        try check(result.failures[id]?.isEmpty == false && result.moved.isEmpty && attempts.count == count)
        if preview {
            do { try FolderTrash.validate(id, in: report) } catch { return }
            throw CheckError("Unexpected successful validation")
        }
    }
}

@main struct FolderTrashTests {
    static func main() throws {
        let project = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
        try check(fm.fileExists(atPath: project.appendingPathComponent("Sources/FolderTrash.swift").path))
        let build = project.appendingPathComponent(".build", isDirectory: true)
        try check(build.resolvingSymlinksInPath().path == build.path)
        let base = build.appendingPathComponent("FolderTrashTests-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: base) }
        let tests: [(String, (Fixture) throws -> Void)] = [
            ("root, invalid IDs and synthetic entry", bounds),
            ("siblings, duplicates, false success and partial failure", siblings),
            ("hard links and changed alias", hardLinks),
            ("file content change and same-name replacement", changed),
            ("replaced ancestors, root and redirected paths", ancestors),
            ("selected ancestor with internal links", tree),
            ("added, lost and altered descendants", changesInTree),
            ("skipped or unreadable descendants", skipped),
            ("home, app and Trash protection", protection)
        ]
        var failed = 0
        for (name, test) in tests {
            do {
                try test(Fixture(base))
                print("PASS", name)
            } catch {
                failed += 1
                print("FAIL", name, error)
            }
        }
        if failed > 0 { exit(1) }
    }

    private static func bounds(_ f: Fixture) throws {
        try f.file("scan/file")
        let report = try f.scan()
        try FolderTrash.validate(0, in: report)
        try f.reject(0, report, preview: false)
        try f.reject(-1, report)
        try f.reject(report.entries.count, report)
        var entries = report.entries
        entries[1].stamp = nil
        try f.reject(1, FolderReport(entries: entries, issues: []))
        try check(f.move([], report).moved.isEmpty)
        try check(f.attempts.isEmpty)
    }

    private static func siblings(_ f: Fixture) throws {
        for name in ["first", "second", "third", "stay"] { try f.file("scan/same/" + name) }
        let report = try f.scan()
        let first = try f.id("same/first", report), second = try f.id("same/second", report)
        let third = try f.id("same/third", report), stay = try f.id("same/stay", report)
        try f.file("scan/same/unrelated")
        f.refused = ["second"]
        let result = f.move([first, second, third, first], report)
        try check(result.moved == [first, third] && result.failures.count == 1 && result.failures[second] != nil)
        try check(f.attempts.count == 3)
        try check(f.read("scan/same/second") == "original")
        try check(f.read("scan/same/unrelated") == "original")
        try check(f.read("FakeTrash/third") == "original")
        try FolderTrash.validate(stay, in: report)
        let falseSuccess = f.move([stay], report, pretend: true)
        try check(falseSuccess.moved.isEmpty && falseSuccess.failures[stay] != nil)
        try check(f.read("scan/same/stay") == "original")
    }

    private static func hardLinks(_ f: Fixture) throws {
        try f.file("scan/one")
        try f.directory("scan/folder")
        try fm.linkItem(at: f.url("scan/one"), to: f.url("scan/two"))
        try fm.linkItem(at: f.url("scan/one"), to: f.url("scan/folder/three"))
        let report = try f.scan()
        let ids = try ["one", "two", "folder"].map { try f.id($0, report) }
        let result = f.move(ids, report)
        try check(result.moved == ids && result.failures.isEmpty)
        try check(f.read("FakeTrash/folder/three") == "original")
        try f.file("scan/name")
        try fm.linkItem(at: f.url("scan/name"), to: f.url("scan/alias"))
        let next = try f.scan()
        try Data("modified".utf8).write(to: f.url("scan/alias"))
        try f.reject(f.id("name", next), next)
    }

    private static func changed(_ f: Fixture) throws {
        try f.file("scan/same")
        try f.file("scan/replaced")
        try f.file("scan/link")
        try f.file("outside")
        let report = try f.scan()
        try Data("modified".utf8).write(to: f.url("scan/same"))
        try f.rename("scan/replaced", "old")
        try f.file("scan/replaced")
        try f.rename("scan/link", "held")
        try f.link("scan/link", to: "outside")
        for name in ["same", "replaced", "link"] { try f.reject(f.id(name, report), report) }
        try check(f.read("outside") == "original")
    }

    private static func ancestors(_ f: Fixture) throws {
        try f.file("scan/top/sub/data")
        let a = try f.scan()
        try f.rename("scan/top", "other")
        try f.directory("scan/top")
        try f.rename("other/sub", "scan/top/sub")
        try f.reject(f.id("top/sub/data", a), a)
        let b = try f.scan()
        try f.rename("scan", "old-root")
        try f.directory("scan")
        try f.rename("old-root/top", "scan/top")
        try f.reject(f.id("top/sub/data", b), b)
        let c = try f.scan()
        try f.rename("scan/top", "outside")
        try f.link("scan/top", to: "outside")
        try f.reject(f.id("top/sub/data", c), c)
        try check(f.read("outside/sub/data") == "original")
    }

    private static func tree(_ f: Fixture) throws {
        try f.file("scan/文件夹/sub/leaf")
        try f.file("outside")
        try f.link("scan/文件夹/sub/alias", to: "outside")
        try f.link("scan/文件夹/broken", to: "missing")
        try f.link("scan/文件夹/cycle", to: "scan")
        let report = try f.scan()
        let root = try f.id("文件夹", report), child = try f.id("文件夹/sub/leaf", report)
        try FolderTrash.validate(root, in: report)
        let result = f.move([child, root, child], report)
        try check(result.failures.isEmpty && result.moved == [root] && f.attempts.count == 1)
        try check(f.read("FakeTrash/文件夹/sub/leaf") == "original")
        try check(f.read("outside") == "original")
        try check(fm.destinationOfSymbolicLink(atPath: f.url("FakeTrash/文件夹/sub/alias").path) == f.url("outside").path)
    }

    private static func changesInTree(_ f: Fixture) throws {
        for name in ["added", "lost", "edited", "swapped", "link"] {
            try f.file("scan/" + name + "/inner/file")
        }
        try f.link("scan/link/inner/alias", to: "scan/added")
        let report = try f.scan()
        try f.file("scan/added/inner/new")
        try f.rename("scan/lost/inner/file", "kept")
        try Data("modified".utf8).write(to: f.url("scan/edited/inner/file"))
        try f.rename("scan/swapped/inner/file", "other")
        try f.file("scan/swapped/inner/file")
        try f.rename("scan/link/inner/alias", "other-link")
        try f.link("scan/link/inner/alias", to: "scan/lost")
        for name in ["added", "lost", "edited", "swapped", "link"] {
            try f.reject(f.id(name, report), report, preview: false)
        }
        let parent = try f.id("added", report), child = try f.id("added/inner/file", report)
        let result = f.move([child, parent], report)
        try check(result.moved.isEmpty && result.failures[parent] != nil && f.attempts.isEmpty)
    }

    private static func skipped(_ f: Fixture) throws {
        try f.file("scan/dir/leaf")
        try check(mkfifo(f.url("scan/dir/pipe").path, 0o600) == 0)
        let report = try f.scan()
        try f.reject(f.id("dir", report), report, preview: false)
        let file = try f.id("dir/leaf", report)
        try check(f.move([file], report).moved == [file])
        if geteuid() != 0 {
            try f.file("scan/private/denied/secret")
            let restricted = f.url("scan/private/denied")
            try check(chmod(restricted.path, 0) == 0)
            defer { _ = chmod(restricted.path, 0o700) }
            let next = try f.scan()
            try f.reject(f.id("private", next), next, preview: false)
        }
    }

    private static func protection(_ f: Fixture) throws {
        try f.file("scan/account/normal")
        try f.file("scan/account/.Trash/file")
        try f.file("scan/.Trashes/501/item")
        try f.file("scan/tools/Test.app/Contents/tool")
        try f.file("scan/tools/elsewhere")
        let report = try f.scan()
        for name in ["account", "account/.Trash", "account/.Trash/file", ".Trashes", ".Trashes/501/item",
                     "tools", "tools/Test.app", "tools/Test.app/Contents/tool"] {
            let id = try f.id(name, report)
            try FolderTrash.validate(id, in: report)
            try f.reject(id, report, preview: false)
        }
        let allowed = try ["tools/elsewhere", "account/normal"].map { try f.id($0, report) }
        try check(f.move(allowed, report).moved == allowed)
    }
}
