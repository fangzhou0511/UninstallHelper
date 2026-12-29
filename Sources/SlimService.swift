import AppKit
import Darwin

enum SlimKind: CaseIterable, Sendable {
    case cache, logs, logFile

    func key(_ id: String) -> String {
        switch self {
        case .cache: return "Library/Caches/" + id
        case .logs: return "Library/Logs/" + id
        case .logFile: return "Library/Logs/" + id + ".log"
        }
    }
    var title: String {
        switch self {
        case .cache: return "缓存"
        case .logs: return "日志目录"
        case .logFile: return "日志文件"
        }
    }
}

private struct SlimStamp: Equatable, Sendable {
    let identity: Identity
    let modified: Int, modifiedNanos: Int
    let changed: Int, changedNanos: Int

    init(_ s: stat) {
        identity = Identity(s)
        modified = s.st_mtimespec.tv_sec
        modifiedNanos = s.st_mtimespec.tv_nsec
        changed = s.st_ctimespec.tv_sec
        changedNanos = s.st_ctimespec.tv_nsec
    }
}

struct SlimEntry: Identifiable, Equatable, Sendable {
    let app: AppTarget
    let kind: SlimKind
    let url: URL
    let bytes: Int64
    let logical: Int64
    fileprivate let installed: Identity
    fileprivate let stamp: SlimStamp
    var id: String { kind.key(app.bundleID) }
    var display: String { "~/" + id }
}

struct SlimScan: Sendable {
    var entries = [SlimEntry]()
    var issues = [String]()
}

struct SlimReport: Sendable {
    var moved = [SlimEntry]()
    var problems = [String]()
}

struct SlimService: Sendable {
    private let home: URL
    private let applications: URL
    private let live: Bool

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         applications: URL = URL(fileURLWithPath: "/Applications"), live: Bool = true) {
        self.home = home
        self.applications = applications
        self.live = live
    }

    // Avoid Catalog.scan(): only these three locations are relevant here.
    // In particular, never enter application containers or cookie stores.
    private func catalog(_ app: AppTarget) -> Catalog {
        Catalog(home: home, applications: applications, live: live, target: app, quick: true)
    }

    private func verifyApp(_ app: AppTarget, catalog: Catalog) throws -> Identity {
        guard let url = app.url, catalog.supportsBackup() else {
            throw Problem("无法核对应用位置。请刷新已安装的应用列表。")
        }
        return try catalog.verify(url, key: url.path)
    }

    private func duplicate(_ app: AppTarget, among installed: [AppTarget]) -> Bool {
        if installed.contains(where: {
            $0.bundleID.caseInsensitiveCompare(app.bundleID) == .orderedSame && $0.url?.path != app.url?.path
        }) { return true }
        guard live else { return false }
        return NSWorkspace.shared.urlsForApplications(withBundleIdentifier: app.bundleID).contains { other in
            guard other.path != app.url?.path, let copy = try? AppTarget.read(other) else { return false }
            return copy.bundleID.caseInsensitiveCompare(app.bundleID) == .orderedSame
        }
    }

    private func running(_ app: AppTarget, ids: Set<String>) -> Bool {
        if ids.contains(where: { $0.caseInsensitiveCompare(app.bundleID) == .orderedSame }) { return true }
        guard live, let url = app.url else { return false }
        return NSWorkspace.shared.runningApplications.contains { process in
            process.bundleIdentifier?.caseInsensitiveCompare(app.bundleID) == .orderedSame ||
                process.executableURL?.path.hasPrefix(url.path + "/") == true
        }
    }

    private func entry(_ app: AppTarget, installed: Identity, kind: SlimKind, catalog: Catalog) throws -> SlimEntry? {
        let key = kind.key(app.bundleID)
        let (url, _) = try catalog.resolve(key)
        let parent = url.deletingLastPathComponent()
        guard let directory = try metadata(parent) else { return nil }
        try requireDirectory(parent)
        guard let info = try metadata(url) else { return nil }
        let stamp = SlimStamp(info)
        _ = try catalog.verify(url, key: key, against: stamp.identity)
        guard directory.st_dev == info.st_dev else { throw Problem("目标位于其他磁盘，已跳过。") }

        let bytes: Int64, logical: Int64
        if stamp.identity.directory {
            // Only the verified cache/log directory is measured. AppFootprint
            // walks descriptors, skips links and never reads file contents.
            let size = try AppFootprint.measure(url)
            bytes = size.bytes
            logical = size.logical
        } else {
            guard info.st_nlink == 1, info.st_blocks >= 0, info.st_blocks <= Int64.max / 512 else {
                throw Problem("日志文件存在多个硬链接或大小异常。")
            }
            bytes = info.st_blocks * 512
            logical = info.st_size
        }
        guard let after = try metadata(url), SlimStamp(after) == stamp else {
            throw Problem("统计时文件有变化，请退出应用后刷新。")
        }
        return SlimEntry(app: app, kind: kind, url: url, bytes: bytes, logical: logical,
                         installed: installed, stamp: stamp)
    }

    func scan(_ apps: [AppTarget], progress: @Sendable (Int) -> Void = { _ in }) throws -> SlimScan {
        var result = SlimScan()
        var seen = Set<String>()
        for (index, app) in apps.enumerated() {
            try Task.checkCancellation()
            defer { progress(index + 1) }
            guard app.url != nil, seen.insert(app.bundleID.lowercased()).inserted else { continue }
            let context = catalog(app)
            do {
                let identity = try verifyApp(app, catalog: context)
                if duplicate(app, among: apps) {
                    throw Problem("发现共用应用标识的多个安装副本，已跳过关联文件。")
                }
                for kind in SlimKind.allCases {
                    do {
                        guard let item = try entry(app, installed: identity, kind: kind, catalog: context),
                              item.logical > 0 || item.bytes > 0 else { continue }
                        result.entries.append(item)
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        result.issues.append(app.name + " · ~/" + kind.key(app.bundleID) + "\n" + Self.explain(error))
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { result.issues.append(app.name + " · " + Self.explain(error)) }
        }
        return result
    }

    private static func explain(_ error: Error) -> String {
        if let posix = error as? POSIXError {
            switch posix.code {
            case .EPERM, .EACCES: return "macOS 拒绝访问此位置，已跳过。"
            case .ESTALE, .ENOENT: return "文件夹在扫描期间发生变化，请退出相关应用后刷新。"
            case .ELOOP: return "路径包含符号链接，已跳过。"
            default: break
            }
        }
        return CleanupDiagnosis.explain(error)
    }

    // Rebuild every URL from the installed app and the closed SlimKind set.
    // App changes, active processes and copies appearing after review all veto a move.
    func clean(_ chosen: [SlimEntry], runningIDs: Set<String> = [],
               recycle: @Sendable ([URL]) async -> ([URL: URL], Error?)) async -> SlimReport {
        var result = SlimReport()
        guard !chosen.isEmpty else { return result }
        let installed = AppTarget.installed(home: home, applications: applications)
        var seen = Set<String>()
        let unique = chosen.filter { seen.insert($0.id.lowercased()).inserted }
        let groups = Dictionary(grouping: unique, by: \.app.id)
        for owner in groups.keys.sorted() {
            guard let items = groups[owner], let app = items.first?.app else { continue }
            let context = catalog(app)
            do {
                try Task.checkCancellation()
                guard installed.contains(where: { $0.id == app.id && $0.version == app.version }),
                      let original = items.first?.installed, try verifyApp(app, catalog: context) == original else {
                    throw Problem("应用已移动、更新或被替换，请刷新后重新选择。")
                }
                guard !duplicate(app, among: installed) else { throw Problem("出现共用数据的其他安装副本，已跳过。") }
                guard !running(app, ids: runningIDs) else { throw Problem("应用正在运行，请先退出再清理。") }
                var approved = [SlimEntry]()
                for selected in items {
                    do {
                        guard let current = try entry(app, installed: original, kind: selected.kind, catalog: context),
                              current == selected else { throw Problem("项目已移动或内容发生变化，请重新检查。") }
                        approved.append(current)
                    } catch is CancellationError { throw CancellationError() }
                    catch { result.problems.append(app.name + " · " + selected.display + "\n" + Self.explain(error)) }
                }
                guard !approved.isEmpty else { continue }
                try Task.checkCancellation()
                guard !running(app, ids: runningIDs), try verifyApp(app, catalog: context) == original else {
                    throw Problem("应用已启动或状态发生变化，已跳过。")
                }
                for file in approved {
                    _ = try context.verify(file.url, key: file.id, against: file.stamp.identity)
                    guard let info = try metadata(file.url), SlimStamp(info) == file.stamp else {
                        throw Problem(file.display + " 在确认前发生变化，已暂停此应用的清理。")
                    }
                }
                let (receipts, error) = await recycle(approved.map(\.url))
                let confirmed = Set(receipts.keys.map(\.path))
                for file in approved {
                    do {
                        guard confirmed.contains(file.url.path), try metadata(file.url) == nil else {
                            throw Problem("系统未确认移动，或原位置仍有文件。")
                        }
                        result.moved.append(file)
                    } catch { result.problems.append(app.name + " · " + file.display + "\n" + Self.explain(error)) }
                }
                if let error { result.problems.append(app.name + " · " + Self.explain(error)) }
            } catch is CancellationError {
                result.problems.append("操作已取消，未处理的文件已保留。")
                break
            } catch { result.problems.append(app.name + " · " + Self.explain(error)) }
        }
        return result
    }
}
