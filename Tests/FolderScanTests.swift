import Foundation
import Darwin

// Run from the project directory after compiling Sources/FolderScan.swift and this file together.
private let fm = FileManager.default
private struct Failure: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}
private func check(_ test: @autoclosure () throws -> Bool, line: Int = #line) throws {
    if try !test() { throw Failure("FolderScanTests.swift:\(line)") }
}
private func reject(_ url: URL) throws {
    do { _ = try FolderScan.read(url) }
    catch {
        try check(!error.localizedDescription.isEmpty)
        return
    }
    throw Failure("Invalid root accepted: " + url.lastPathComponent)
}

private struct Sample {
    let path: URL
    init(_ base: URL) throws {
        path = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: path, withIntermediateDirectories: false)
    }
    func url(_ key: String) -> URL {
        precondition(!key.hasPrefix("/") && !key.contains(".."))
        return path.appendingPathComponent(key)
    }
    func directory(_ key: String) throws {
        try fm.createDirectory(at: url(key), withIntermediateDirectories: true)
    }
    func file(_ key: String, _ count: Int = 10) throws {
        let u = url(key)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 42, count: count).write(to: u, options: .withoutOverwriting)
    }
    func item(_ key: String, _ report: FolderReport) throws -> FolderEntry {
        guard let entry = report.entries.first(where: { $0.url.path == url(key).path }) else {
            throw Failure("Missing entry: " + key)
        }
        return entry
    }
}

private final class Counts: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int] = []
    func append(_ number: Int) { lock.withLock { values.append(number) } }
    var events: [Int] { lock.withLock { values } }
}

@main struct FolderScanTests {
    static func main() async throws {
        let project = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
        try check(fm.fileExists(atPath: project.appendingPathComponent("Sources/FolderScan.swift").path))
        let build = project.appendingPathComponent(".build", isDirectory: true)
        try check(build.resolvingSymlinksInPath().path == build.path)
        let base = build.appendingPathComponent("FolderTests-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: base) }
        let tests: [(String, (Sample) async throws -> Void)] = [
            ("empty and invalid roots", roots),
            ("hierarchy, hidden names and flags", tree),
            ("hard links, sparse and empty files", allocation),
            ("physical traversal and bounded diagnostics", links),
            ("permission-denied subtree", permissions),
            ("packages and file classification", packages),
            ("code, video and cache context", classification),
            ("progress and cancellation", progress)
        ]
        var failures = 0
        for (name, run) in tests {
            do {
                try await run(Sample(base))
                print("PASS", name)
            } catch {
                failures += 1
                print("FAIL", name, error)
            }
        }
        if failures > 0 { throw Failure("\(failures) tests failed") }
    }

    private static func roots(_ s: Sample) throws {
        let report = try FolderScan.read(s.path)
        try check(report.entries.count == 1 && report.issues.isEmpty)
        let root = report.entries[0]
        try check(root.id == 0 && root.parent == nil && root.isFolder && root.children.isEmpty)
        try check(root.files == 0 && root.folders == 0 && root.bytes == 0 && root.allocated == 0)
        try s.file("text.txt")
        try reject(s.url("text.txt"))
        try reject(s.url("missing"))
        try s.directory("directory")
        try fm.createSymbolicLink(at: s.url("shortcut"), withDestinationURL: s.url("directory"))
        try reject(URL(fileURLWithPath: s.url("shortcut").path + "/", isDirectory: true))
    }

    private static func tree(_ s: Sample) throws {
        try s.file("目录/.隐形/普通文件.png", 11)
        try s.file("目录/read me.txt", 7)
        try s.file("folder/data", 17)
        try s.file(".invisible", 3)
        try s.directory("empty")
        try check(chflags(s.url("folder").path, UInt32(UF_HIDDEN)) == 0)
        let report = try FolderScan.read(s.path)
        let root = report.entries[0]
        try check(root.files == 4 && root.folders == 4 && root.bytes == 38)
        try check(root.skipped == 0 && report.issues.isEmpty)
        try check(s.item("目录", report).folders == 1)
        try check(s.item("目录", report).bytes == 18)
        try check(s.item("目录/.隐形/普通文件.png", report).hidden)
        try check(s.item("folder/data", report).hidden)
        try check(s.item(".invisible", report).hidden)
        try check(!s.item("目录/read me.txt", report).hidden)
        for (i, item) in report.entries.enumerated() {
            try check(item.id == i && item.modified != nil)
            if !item.isFolder { try check(item.files == 1 && item.folders == 0 && item.children.isEmpty) }
            for child in item.children {
                try check(child > i && report.entries[child].parent == i)
            }
            if i > 0 { try check(item.parent.map { report.entries[$0].children.contains(i) } == true) }
        }
    }

    private static func allocation(_ s: Sample) throws {
        try s.file("a", 1024 * 128)
        try s.directory("other")
        try fm.linkItem(at: s.url("a"), to: s.url("other/hard"))
        try s.file("zero", 0)
        try s.file("sparse", 0)
        let handle = try FileHandle(forWritingTo: s.url("sparse"))
        try handle.truncate(atOffset: 64 * 1024 * 1024)
        try handle.close()
        var original = stat(), sparse = stat()
        try check(lstat(s.url("a").path, &original) == 0)
        try check(lstat(s.url("sparse").path, &sparse) == 0)
        let report = try FolderScan.read(s.path)
        let root = report.entries[0]
        try check(root.bytes == 2 * original.st_size + sparse.st_size)
        try check(root.allocated == 512 * (original.st_blocks + sparse.st_blocks))
        try check(root.files == 4 && root.folders == 1)
        try check(s.item("zero", report).allocated == 0)
        let a = try s.item("a", report), other = try s.item("other/hard", report)
        try check(a.bytes == other.bytes && a.allocated + other.allocated == 512 * original.st_blocks)
    }

    private static func links(_ s: Sample) throws {
        try s.file("outside/hidden", 100)
        try s.file("scan/inside/visible", 2)
        for n in 0..<44 {
            try fm.createSymbolicLink(at: s.url("scan/inside/link-\(n)"), withDestinationURL: s.url("outside"))
        }
        try fm.createSymbolicLink(at: s.url("scan/inside/back"), withDestinationURL: s.url("scan"))
        try fm.createSymbolicLink(at: s.url("scan/dangling"), withDestinationURL: s.url("missing"))
        try check(mkfifo(s.url("scan/pipe").path, 0o600) == 0)
        let report = try FolderScan.read(s.url("scan"))
        let root = report.entries[0]
        try check(root.bytes == 2 && root.files == 1 && root.folders == 1)
        try check(root.skipped == 47 && report.issues.count == 40)
        try check(s.item("scan/inside", report).skipped == 45)
    }

    private static func permissions(_ s: Sample) throws {
        guard geteuid() != 0 else { return }
        try s.file("private/secret")
        try s.file("visible", 3)
        let restricted = s.url("private")
        try check(chmod(restricted.path, 0) == 0)
        defer { _ = chmod(restricted.path, 0o700) }
        let report = try FolderScan.read(s.path)
        let root = report.entries[0]
        try check(root.files == 1 && root.bytes == 3 && root.skipped == 1)
        try check(report.issues.first?.contains("权限") == true)
        try reject(restricted)
    }

    private static func packages(_ s: Sample) throws {
        let samples: [String: FileKind] = [
            "Editor.app/Contents/Frameworks/Tool.framework/Tool.dylib": .software,
            "Editor.app/Contents/PlugIns/Tool.bundle/Info.plist": .data,
            "相册.photoslibrary/originals/a.HEIC": .image,
            "a.mov": .video, "a.FLAC": .audio, "a.pdf": .document, "a.zip": .archive,
            "a.swift": .code, "Library/Caches/app/document.json": .data, "unique.zzz": .other
        ]
        for file in samples.keys { try s.file(file) }
        let report = try FolderScan.read(s.path)
        for (name, kind) in samples { try check(s.item(name, report).kind == kind) }
        for name in ["Editor.app", "Editor.app/Contents/Frameworks/Tool.framework",
                     "Editor.app/Contents/PlugIns/Tool.bundle", "相册.photoslibrary"] {
            let package = try s.item(name, report)
            try check(package.isFolder && package.isPackage && !package.children.isEmpty)
        }
        try check(report.entries[0].files == samples.count)
    }

    private static func classification(_ s: Sample) throws {
        let expected: [String: FileKind] = [
            "project/tsconfig.json": .data, "project/entry.ts": .code, "project/src/main.mts": .code,
            "project/src/clip.m2ts": .video, "module/package.json": .data, "module/entry.mts": .code,
            "module/types.d.ts": .code, "file.mjs": .code, "file.cjs": .code, "server.cts": .code,
            "film/stream.m3u8": .video, "film/0001.ts": .video, "film/types.d.ts": .code,
            "BDMV/STREAM/video.mts": .video, "feature.ts": .code, "clip.m2ts": .video,
            "Library/Caches/app/thumbnail.jpg": .image, "Library/Caches/app/export.pdf": .document,
            "Library/Caches/app/report.docx": .document, "Library/Caches/app/afd56b": .cache,
            "Library/Caches/app/sub/item.unknown": .cache, "temp.tmp": .cache
        ]
        for key in expected.keys { try s.file(key) }
        let report = try FolderScan.read(s.path)
        for (key, kind) in expected { try check(s.item(key, report).kind == kind) }
        try check(report.entries[0].files == expected.count)
    }

    private static func progress(_ s: Sample) async throws {
        for i in 0..<800 { try s.file("files/\(i)", 1) }
        let samples = Counts()
        let report = try FolderScan.read(s.path) { samples.append($0) }
        try check(samples.events.last == report.entries.count)
        try check(samples.events == samples.events.sorted() && samples.events.count < 30)
        let task = Task.detached {
            try FolderScan.read(s.path) { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }
        do { _ = try await task.value; throw Failure("Cancelled scan returned a result") }
        catch is CancellationError {}
    }
}
