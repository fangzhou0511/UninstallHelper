import Foundation
import Darwin

struct Backup: Identifiable, Codable, Equatable {
    struct File: Codable, Equatable {
        let key: String
        let token: UUID
        let identity: Identity
    }
    let id: UUID
    let time: Date
    var files: [File]
    var traces: [Trace]
    // A missing target identifies the original Bartender-only backup format.
    var target: AppTarget? = nil
    var ownerName: String { target?.name ?? "Bartender 5" }
    var count: Int { files.count + traces.count }
    var summary: String {
        var parts: [String] = []
        if !files.isEmpty { parts.append("\(files.count) 项文件") }
        if !traces.isEmpty { parts.append("\(traces.count) 条历史记录") }
        return parts.joined(separator: "  ·  ")
    }
}

struct Outcome {
    var done = 0
    var errors: [String] = []

    // A single Finder error can cover multiple URLs. Report exactly the paths
    // that could not be verified without assigning the error to all of them.
    mutating func checkRecycling(_ urls: [URL], moved: [URL: URL], failure: Error?,
                                 unfinished: String, completed: String) {
        let confirmed = Set(moved.keys.map(\.path))
        var remaining: [URL] = []
        var checks: [String] = []
        for url in urls {
            do {
                if confirmed.contains(url.path), try metadata(url) == nil { done += 1 }
                else { remaining.append(url) }
            } catch {
                checks.append(CleanupDiagnosis.explain(error, url: url))
            }
        }
        if remaining.isEmpty && checks.isEmpty {
            if let failure { errors.append(completed + "\n" + CleanupDiagnosis.explain(failure)) }
            return
        }
        var details = [unfinished]
        if let failure {
            let only = remaining.count == 1 && checks.isEmpty ? remaining.first : nil
            details.append(CleanupDiagnosis.explain(failure, url: only))
        }
        let reported = Set(details.flatMap { $0.components(separatedBy: "\n") })
        details += remaining.map(\.path).filter { !reported.contains($0) }
        errors.append((details + checks).joined(separator: "\n"))
    }
}

struct Vault {
    let catalog: Catalog
    private let fm = FileManager.default
    var root: URL { catalog.home.appendingPathComponent("Library/Application Support/cn.local.UninstallHelper/Backups") }
    func folder(_ backup: Backup) -> URL { root.appendingPathComponent(backup.id.uuidString) }
    private func receipt(_ b: Backup) -> URL { folder(b).appendingPathComponent("Backup.json") }
    private func payload(_ f: Backup.File, _ b: Backup) -> URL { folder(b).appendingPathComponent(f.token.uuidString) }

    private func prepare(_ backup: Backup) throws {
        let base = root.deletingLastPathComponent()
        try requireDirectory(base.deletingLastPathComponent())
        for u in [base, root] {
            if try metadata(u) == nil {
                try fm.createDirectory(at: u, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            }
            try requireDirectory(u)
        }
        try fm.createDirectory(at: folder(backup), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try save(backup)
    }

    private func save(_ b: Backup) throws {
        let dir = folder(b)
        try requireDirectory(dir)
        if b.count == 0 {
            // Remove only our own manifest and an empty directory. Never recursively delete payloads.
            guard try Set(fm.contentsOfDirectory(atPath: dir.path)).isSubset(of: ["Backup.json", ".DS_Store"]) else {
                throw Problem("备份文件夹中存在额外文件，已保留。")
            }
            if unlink(receipt(b).path) != 0 && errno != ENOENT { throw POSIXError(.EIO) }
            _ = rmdir(dir.path)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(b).write(to: receipt(b), options: .atomic)
    }

    // Backups for different apps coexist. A receipt can select only the exact
    // catalog of its owner, never supply an arbitrary restore destination.
    private func owner(_ backup: Backup) throws -> Catalog {
        let original = Catalog(home: catalog.home, applications: catalog.applications,
                               live: catalog.live, target: backup.target)
        guard original.supportsBackup(),
              backup.target == nil || (backup.traces.isEmpty && !backup.files.isEmpty) else {
            throw Problem("备份的应用标识或还原范围无效。")
        }
        for file in backup.files { _ = try original.resolve(file.key) }
        return original
    }

    private func load(_ id: UUID) throws -> Backup {
        let dir = root.appendingPathComponent(id.uuidString)
        try requireDirectory(dir)
        let file = dir.appendingPathComponent("Backup.json")
        guard let info = try metadata(file), info.st_mode & S_IFMT == S_IFREG, info.st_size < 4_000_000 else {
            throw Problem("备份索引无效。")
        }
        let b = try JSONDecoder().decode(Backup.self, from: Data(contentsOf: file))
        guard b.id == id, Set(b.files.map(\.token)).count == b.files.count,
              Set(b.files.map(\.key)).count == b.files.count,
              Set(b.traces.map(\.id)).count == b.traces.count else { throw Problem("备份内容不一致。") }
        _ = try owner(b)
        return b
    }

    func history(onIssue: (String) -> Void = { _ in }) throws -> [Backup] {
        if try metadata(root) == nil { return [] }
        try requireDirectory(root)
        return try fm.contentsOfDirectory(atPath: root.path).compactMap { name -> Backup? in
            guard let id = UUID(uuidString: name) else { return nil }
            do {
                try requireDirectory(root.appendingPathComponent(name))
                guard try metadata(root.appendingPathComponent(name + "/Backup.json")) != nil else { return nil }
                return try load(id)
            } catch {
                onIssue(name + " · " + CleanupDiagnosis.explain(error))
                return nil
            }
        }.sorted { $0.time > $1.time }
    }

    private func move(_ src: URL, _ dest: URL) throws {
        try requireDirectory(dest.deletingLastPathComponent())
        if renamex_np(src.path, dest.path, UInt32(RENAME_EXCL)) != 0 {
            let code = errno
            // Preserve errno for the final diagnosis instead of guessing why the move failed.
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
    }

    private func isApplication(_ key: String, in context: Catalog) -> Bool {
        (try? context.resolve(key).1) == .app
    }

    private func validatedFiles(_ items: [Item], _ traces: [Trace]) throws -> [Item] {
        guard !items.isEmpty || !traces.isEmpty else { throw Problem("请先选择要清理的项目。") }
        guard catalog.target == nil || traces.isEmpty else { throw Problem("不能更改其他应用的系统记录。") }
        let fresh = catalog.scan()
        if let warning = fresh.warning { throw Problem(warning) }
        guard Set(items.map(\.id)).count == items.count, Set(traces.map(\.id)).count == traces.count,
              items.allSatisfy({ fresh.items.contains($0) }),
              traces.allSatisfy({ fresh.traces.contains($0) }) else {
            throw Problem("所选内容在扫描后发生了变化。请核对最新结果再试。")
        }
        let apps = fresh.items.filter { $0.kind == .app }
        guard apps.allSatisfy(items.contains) else { throw Problem("请勾选主程序一起移除，以免误清正在使用的配置。") }
        return apps + items.filter { $0.kind != .app }
    }

    // Both revealing and recycling use the exact same allowlist and fresh identity checks.
    func checkedContainers(_ items: [Item]) throws -> [URL] {
        guard !items.isEmpty, items.allSatisfy(\.isContainer) else {
            throw Problem("请选择此应用的受保护容器。")
        }
        let verified = try validatedFiles(items, [])
        return try verified.map { item in
            let (url, _) = try catalog.resolve(item.id)
            _ = try catalog.verify(url, key: item.id, against: item.identity)
            return url
        }
    }

    // A container can be protected against direct rename/unlink even after App Data
    // consent. Use the standard macOS workspace operation and verify each result.
    func trashWithFinder(_ items: [Item], recycle: ([URL]) async -> ([URL: URL], Error?)) async throws -> Outcome {
        let ordered = try validatedFiles(items, [])
        let ordinary = ordered.filter { !$0.isContainer }
        let protected = ordered.filter(\.isContainer)
        var report = ordinary.isEmpty ? Outcome() : try trashFiles(ordinary)
        guard !protected.isEmpty else { return report }
        if ordinary.contains(where: { $0.kind == .app }), report.done == 0 { return report }
        do {
            // Re-check after moving ordinary items. An app left in place blocks its containers.
            let urls = try checkedContainers(protected)
            let (moved, failure) = await recycle(urls)
            report.checkRecycling(urls, moved: moved, failure: failure,
                                  unfinished: "未能确认以下容器已移至废纸篓。",
                                  completed: "所选容器已移走，系统另有提示。")
        } catch {
            if report.done == 0 && report.errors.isEmpty { throw error }
            report.errors.append("容器未处理。\n" + CleanupDiagnosis.explain(error))
        }
        return report
    }

    // Use the system Trash directly. A failed move must never fall back to deletion.
    func trashFiles(_ items: [Item], sendToTrash: (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }) throws -> Outcome {
        let ordered = try validatedFiles(items, [])
        guard !ordered.contains(where: \.isContainer) else {
            throw Problem("受保护的容器需要通过访达处理。")
        }
        var report = Outcome()
        for item in ordered {
            do {
                let (url, _) = try catalog.resolve(item.id)
                _ = try catalog.verify(url, key: item.id, against: item.identity)
                try sendToTrash(url)
                guard try metadata(url) == nil else { throw Problem("无法确认移到废纸篓，已保留其余数据。") }
                report.done += 1
            } catch {
                let context = item.kind == .app ? "未能确认主程序已移至废纸篓，已暂停其余清理。\n" : ""
                report.errors.append(context + CleanupDiagnosis.explain(error, url: item.url))
                if item.kind == .app { break }
            }
        }
        return report
    }

    func clean(_ items: [Item], _ traces: [Trace]) throws -> Outcome {
        guard catalog.supportsBackup() else {
            throw Problem("自选位置的应用仅支持移到废纸篓。")
        }
        let ordered = try validatedFiles(items, traces)
        let plan = Backup(id: UUID(), time: Date(), files: ordered.map {
            Backup.File(key: $0.id, token: UUID(), identity: $0.identity)
        }, traces: traces, target: catalog.target)
        // The complete recovery plan must be durable before the first rename or preference edit.
        do { try prepare(plan) }
        catch { throw Problem("未能创建本机备份，尚未移动所选项目。\n" + CleanupDiagnosis.explain(error, url: root)) }
        var kept = plan, report = Outcome()
        kept.files = []
        kept.traces = []
        var stop = false
        for f in plan.files {
            if stop { break }
            do {
                let (url, _) = try catalog.resolve(f.key)
                _ = try catalog.verify(url, key: f.key, against: f.identity)
                try move(url, payload(f, plan))
                kept.files.append(f)
                report.done += 1
            } catch {
                stop = isApplication(f.key, in: catalog)
                let context = stop ? "主程序未能移入备份，已暂停其余清理。\n" : ""
                let url = ordered.first(where: { $0.id == f.key })?.url
                report.errors.append(context + CleanupDiagnosis.explain(error, url: url))
            }
        }
        if !stop {
            for trace in traces {
                do {
                    try trace.remove()
                    kept.traces.append(trace)
                    report.done += 1
                } catch {
                    // A rejected or failed verification can follow a write. Keep the rollback data if uncertain.
                    if !Trace.scan().contains(trace) { kept.traces.append(trace) }
                    report.errors.append(trace.title + " · " + CleanupDiagnosis.explain(error))
                }
            }
        }
        do { try save(kept) } catch { report.errors.append("未能更新备份索引。已保留初始恢复清单。\n" + CleanupDiagnosis.explain(error, url: receipt(kept))) }
        return report
    }

    func restore(_ b: Backup) throws -> Outcome {
        guard try load(b.id) == b else { throw Problem("备份已变化，请重新扫描。") }
        let catalog = try owner(b)
        let state = catalog.scan()
        if let warning = state.warning { throw Problem(warning) }
        for item in state.items where item.kind == .app {
            guard let own = b.files.first(where: { $0.key == item.id && $0.identity == item.identity }),
                  try metadata(payload(own, b)) == nil else {
                throw Problem("检测到其他安装的应用，已停止还原以避免覆盖。")
            }
        }
        var remaining = b, report = Outcome()
        remaining.files = []
        remaining.traces = []
        for f in b.files.sorted(by: { !isApplication($0.key, in: catalog) && isApplication($1.key, in: catalog) }) {
            do {
                let (dest, kind) = try catalog.resolve(f.key)
                if kind == .app && !report.errors.isEmpty {
                    throw Problem("等待其他文件恢复成功后再还原主程序。")
                }
                let src = payload(f, b)
                if try metadata(src) == nil, let info = try metadata(dest), Identity(info) == f.identity {
                    report.done += 1
                    continue
                }
                _ = try catalog.verify(src, key: f.key, against: f.identity)
                try move(src, dest)
                report.done += 1
            } catch {
                remaining.files.append(f)
                let destination = try? catalog.resolve(f.key).0
                report.errors.append(CleanupDiagnosis.explain(error, url: destination))
            }
        }
        // Keep the identity of a restored copy if a second copy is still outstanding.
        if remaining.files.contains(where: { isApplication($0.key, in: catalog) }) {
            remaining.files.append(contentsOf: b.files.filter { isApplication($0.key, in: catalog) && !remaining.files.contains($0) })
        }
        for trace in b.traces {
            do {
                if !Trace.scan().contains(trace) { try trace.restore() }
                report.done += 1
            } catch {
                remaining.traces.append(trace)
                report.errors.append(trace.title + " · " + CleanupDiagnosis.explain(error))
            }
        }
        do { try save(remaining) } catch { report.errors.append("未能更新备份索引。\n" + CleanupDiagnosis.explain(error, url: receipt(remaining))) }
        return report
    }

    func trash(_ b: Backup) throws {
        guard try load(b.id) == b else { throw Problem("备份已变化，请重新扫描。") }
        let catalog = try owner(b)
        let allowed = Set(b.files.map { $0.token.uuidString } + ["Backup.json", ".DS_Store"])
        guard try Set(fm.contentsOfDirectory(atPath: folder(b).path)).isSubset(of: allowed) else {
            throw Problem("备份中有额外文件，为避免误删，请先在访达中检查。")
        }
        for f in b.files {
            _ = try catalog.verify(payload(f, b), key: f.key, against: f.identity)
        }
        try fm.trashItem(at: folder(b), resultingItemURL: nil)
    }
}
