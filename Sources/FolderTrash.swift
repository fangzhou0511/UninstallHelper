import Foundation
import Darwin

struct FolderTrashResult: Sendable {
    let moved: [Int]
    let failures: [Int: String]
}

enum FolderTrash {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
        static var stale: Failure { Failure("路径、文件或目录内容已变化，请重新分析。") }
        static var incomplete: Failure { Failure("目录中有未能检查的项目，请确认访问权限后重新分析。") }
    }

    /// Opening a folder does not require its descendants to be unchanged.
    static func validate(_ id: Int, in report: FolderReport) throws {
        let chain = try ancestry(id, report)
        try checkPath(chain, report, updates: [:])
    }

    static func move(_ ids: [Int], in report: FolderReport) -> FolderTrashResult {
        move(ids, in: report, home: FileManager.default.homeDirectoryForCurrentUser,
             application: Bundle.main.bundleURL) { url in
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
    }

    // Tests supply isolated locations and an in-sample rename in place of the real Trash.
    static func move(_ ids: [Int], in report: FolderReport, home: URL, application: URL,
                     sendToTrash: (URL) throws -> Void) -> FolderTrashResult {
        var moved: [Int] = [], failures: [Int: String] = [:]
        var seen = Set<Int>()
        let selected = Set(ids)
        let homePath = home.resolvingSymlinksInPath().path.lowercased()
        let appPath = application.resolvingSymlinksInPath().path.lowercased()
        // A rename may change ctime for all names of the same hard-linked inode.
        // Only accept the exact new metadata read from our still-open descriptor.
        var updates: [ino_t: FolderStamp] = [:]
        for id in ids where seen.insert(id).inserted {
            do {
                let chain = try ancestry(id, report)
                guard id != 0 else { throw Failure("不能移动当前分析的根目录。") }
                // Never fall back to moving individual descendants if a selected parent fails.
                if chain.dropLast().contains(where: selected.contains) { continue }
                let entry = report.entries[id]
                let path = entry.url.path.lowercased()
                guard !path.split(separator: "/").contains(where: { $0 == ".trash" || $0 == ".trashes" })
                else { throw Failure("不能移动废纸篓或其中的项目。") }
                guard path != homePath, !homePath.hasPrefix(path + "/") else {
                    throw Failure("不能移动用户主目录或其上级目录。")
                }
                guard path != appPath, !appPath.hasPrefix(path + "/"), !path.hasPrefix(appPath + "/") else {
                    throw Failure("不能移动卸载助手自身、内部文件或所在的上级目录。")
                }
                try checkPath(chain, report, updates: updates)
                if entry.isFolder { try checkTree(id, report, updates: updates) }
                // Recheck the complete selected path after the potentially long subtree walk.
                let fd = try descriptor(entry.url)
                defer { close(fd) }
                let before = try stamp(fd)
                try match(before, entry, updates)
                try checkPath(chain, report, updates: updates)
                try sendToTrash(entry.url)
                var status = stat()
                guard lstat(entry.url.path, &status) != 0 && errno == ENOENT else {
                    throw Failure("未能确认原位置已移除，请重新分析。")
                }
                if !entry.isFolder && before.links > 1, let after = try? stamp(fd),
                   before.sameObject(as: after), before.modified == after.modified,
                   before.size == after.size, after.links <= before.links {
                    updates[before.inode] = after
                }
                moved.append(id)
            } catch {
                failures[id] = error.localizedDescription
            }
        }
        return FolderTrashResult(moved: moved, failures: failures)
    }

    // Require each path to be an immediate child of the recorded directory. Parent indices
    // strictly decrease, preventing loops even in inconsistent in-memory reports.
    private static func ancestry(_ id: Int, _ report: FolderReport) throws -> [Int] {
        let entries = report.entries
        guard entries.indices.contains(id) else { throw Failure.stale }
        var chain: [Int] = [], index = id
        while true {
            let item = entries[index]
            guard item.id == index, item.url.isFileURL, item.url.path.hasPrefix("/"),
                  !item.url.path.utf8.contains(0), let identity = item.stamp,
                  identity.type == (item.isFolder ? S_IFDIR : S_IFREG) else { throw Failure.stale }
            chain.append(index)
            guard index != 0 else {
                guard item.parent == nil, item.isFolder,
                      !item.url.pathComponents.contains(where: { $0 == "." || $0 == ".." })
                else { throw Failure.stale }
                return chain.reversed()
            }
            guard let p = item.parent, p >= 0, p < index,
                  entries[p].isFolder, entries[p].stamp?.device == identity.device,
                  item.url.deletingLastPathComponent().path == entries[p].url.path,
                  validName(item.url.lastPathComponent) else { throw Failure.stale }
            index = p
        }
    }

    private static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
    }

    private static func descriptor(_ url: URL, directory: Bool = false) throws -> Int32 {
        let mode = directory ? O_RDONLY | O_DIRECTORY : O_EVTONLY
        let fd = open(url.path, mode | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw errno == EACCES || errno == EPERM ? Failure.incomplete : Failure.stale }
        return fd
    }

    private static func stamp(_ fd: Int32) throws -> FolderStamp {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Failure.stale }
        return FolderStamp(info)
    }

    private static func match(_ current: FolderStamp, _ entry: FolderEntry,
                              _ updates: [ino_t: FolderStamp]) throws {
        guard let expected = entry.stamp, expected.sameObject(as: current),
              expected.modified == current.modified, expected.size == current.size else { throw Failure.stale }
        let allowed = expected.links > 1 ? updates[expected.inode] ?? expected : expected
        guard current == allowed else { throw Failure.stale }
    }

    private static func checkPath(_ chain: [Int], _ report: FolderReport,
                                  updates: [ino_t: FolderStamp]) throws {
        for index in chain {
            let entry = report.entries[index]
            let fd = try descriptor(entry.url)
            defer { close(fd) }
            let current = try stamp(fd)
            if index == chain.last { try match(current, entry, updates) }
            // Moving a sibling necessarily changes the parent's mtime and ctime.
            else if entry.stamp?.sameObject(as: current) != true { throw Failure.stale }
        }
    }

    private static func checkTree(_ root: Int, _ report: FolderReport,
                                  updates: [ino_t: FolderStamp]) throws {
        var stack = [root], linkCount = 0
        while let index = stack.popLast() {
            let entry = report.entries[index]
            let fd = try descriptor(entry.url, directory: true)
            guard let dir = fdopendir(fd) else { close(fd); throw Failure.incomplete }
            defer { closedir(dir) }
            try match(stamp(fd), entry, updates)
            let links = report.symlinks[index] ?? [:]
            linkCount += links.count
            // Enumerate names only, and verify every expected object relative to this open
            // directory. Comparing the count also catches unreported or newly added names.
            var found = 0
            while true {
                errno = 0
                guard let raw = readdir(dir) else {
                    if errno != 0 { throw Failure.incomplete }
                    break
                }
                let record = raw.pointee
                if record.d_name.0 == 46 && (record.d_namlen == 1 ||
                    (record.d_namlen == 2 && record.d_name.1 == 46)) { continue }
                found += 1
            }
            guard found == entry.children.count + links.count else { throw Failure.stale }
            func childStamp(_ name: String) throws -> FolderStamp {
                var info = stat()
                guard validName(name), fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw Failure.stale }
                return FolderStamp(info)
            }
            for child in entry.children {
                guard child > index, report.entries.indices.contains(child) else { throw Failure.stale }
                let file = report.entries[child]
                guard file.parent == index, file.url.deletingLastPathComponent().path == entry.url.path,
                      file.stamp?.device == entry.stamp?.device else { throw Failure.stale }
                try match(childStamp(file.url.lastPathComponent), file, updates)
                if file.isFolder { stack.append(child) }
            }
            for (name, expected) in links {
                guard expected.type == S_IFLNK, try childStamp(name) == expected else { throw Failure.stale }
            }
            try match(stamp(fd), entry, updates)
        }
        guard linkCount == report.entries[root].skipped else { throw Failure.incomplete }
    }
}
