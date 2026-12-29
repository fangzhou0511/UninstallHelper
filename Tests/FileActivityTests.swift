import Foundation
import Darwin

private func check(_ condition: Bool, line: Int = #line) {
    if !condition { fatalError("FileActivityTests.swift:\(line)") }
}

private func target(_ url: URL) throws -> ActivityTarget {
    var value = stat()
    guard lstat(url.path, &value) == 0 else { throw POSIXError(.ENOENT) }
    return ActivityTarget(url: url, stamp: FolderStamp(value))
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int = 0
    func read() -> FileActivity {
        lock.withLock {
            value += 1
            return FileActivity(count: value)
        }
    }
}

@main struct FileActivityTests {
    static func main() async throws {
        let date = Date(timeIntervalSince1970: 1_771_231_243)
        let empty = FileActivity()
        let valid = FileActivity(attributes: ["kMDItemLastUsedDate": date, "kMDItemUseCount": 6])
        check(valid == FileActivity(lastOpened: date, count: 6))
        check(FileActivity(attributes: ["kMDItemLastUsedDate": date]) == FileActivity(lastOpened: date))
        check(FileActivity(attributes: ["kMDItemUseCount": 3]) == FileActivity(count: 3))
        check(FileActivity(attributes: ["kMDItemFSContentChangeDate": date, "kMDItemLastAccessDate": date]) == empty)
        for bad in [0, -1, true, 2.5, NSNull(), "23"] as [Any] {
            check(FileActivity(attributes: ["kMDItemUseCount": bad, "kMDItemLastUsedDate": bad]) == empty)
        }
        check(FileActivity.creation(nil) == nil)
        print("PASS only Spotlight open dates and valid optional usage counts are presented")

        let fm = FileManager.default
        // Foundation may shorten /private/var to the /var symlink on macOS.
        guard let root = realpath(fm.temporaryDirectory.path, nil) else { throw POSIXError(.ENOENT) }
        defer { free(root) }
        let base = URL(fileURLWithPath: String(cString: root), isDirectory: true)
            .appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: base) }
        let real = base.appendingPathComponent("actual")
        let child = real.appendingPathComponent("sample.txt")
        let sibling = real.appendingPathComponent("other.txt")
        try fm.createDirectory(at: real, withIntermediateDirectories: false)
        try Data("File activity".utf8).write(to: child)
        try Data("Other".utf8).write(to: sibling)
        let item = try target(child)
        let other = try target(sibling)
        check(FileActivity.creation(item.stamp) != nil)
        let reads = Counter()
        let store = FileActivityStore(limit: 1) { _ in reads.read() }
        check(await store.activity(item).count == 1)
        check(await store.activity(item).count == 1)
        check(await store.activity(item, refresh: true).count == 2)
        check(await store.activity(other).count == 3)
        check(await store.activity(item).count == 4)
        print("PASS creation timestamp, bounded cache and explicit refresh")

        let link = base.appendingPathComponent("link-to-dir")
        let direct = base.appendingPathComponent("link-to-file")
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        try fm.createSymbolicLink(at: direct, withDestinationURL: child)
        let symlink = ActivityTarget(url: direct, stamp: item.stamp)
        let redirected = ActivityTarget(url: link.appendingPathComponent("sample.txt"), stamp: item.stamp)
        check(await store.activity(symlink) == empty)
        check(await store.activity(redirected) == empty)
        check(await store.activity(ActivityTarget(url: child, stamp: nil)) == empty)
        try Data("Changed size".utf8).write(to: child)
        check(await store.activity(item) == empty)
        check(await store.activity(try target(child)).count == 5)
        let race = FileActivityStore { url in
            try? FileManager.default.removeItem(at: url)
            return valid
        }
        check(await race.activity(other) == empty)
        print("PASS links, stale identities and concurrent replacements never supply usage metadata")
    }
}
