import Foundation

struct BatchPlan: Identifiable, Sendable {
    let app: AppTarget
    let items: [Item]
    let blocked: String?
    let issues: [String]
    var id: String { app.id }
}

struct BatchReport: Sendable {
    let completed: [String]
    let problems: [String]
}

struct BatchUninstall: Sendable {
    private let home: URL
    private let applications: URL
    private let live: Bool

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         applications: URL = URL(fileURLWithPath: "/Applications"), live: Bool = true) {
        self.home = home
        self.applications = applications
        self.live = live
    }

    private func catalog(for app: AppTarget) -> Catalog {
        Catalog(home: home, applications: applications, live: live, target: app, quick: true)
    }

    private static let unsupported = "仅支持“应用程序”或个人“应用程序”文件夹内可核验的独立应用。"
    private static let changed = "主程序或所选关联文件发生变化，请重新扫描后再试。"

    func prepare(_ app: AppTarget) -> BatchPlan {
        let catalog = catalog(for: app)
        guard let url = app.url, catalog.supportsBackup() else {
            return BatchPlan(app: app, items: [], blocked: Self.unsupported, issues: [])
        }
        let scan = catalog.scan()
        let present = scan.items.contains { $0.kind == .app && $0.id == url.path }
        return BatchPlan(app: app, items: scan.items,
                         blocked: scan.warning ?? (present ? nil : "未找到主程序，请刷新应用列表。"),
                         issues: scan.issues)
    }

    // Turn UI choices into a closed set before any mutation. An unknown or
    // stale key invalidates this one app instead of silently changing the plan.
    private func selected(_ plan: BatchPlan, keys: Set<String>) -> BatchPlan {
        let catalog = catalog(for: plan.app)
        func block(_ reason: String) -> BatchPlan {
            BatchPlan(app: plan.app, items: [], blocked: reason, issues: plan.issues)
        }
        if let blocked = plan.blocked { return block(blocked) }
        guard let url = plan.app.url, catalog.supportsBackup() else { return block(Self.unsupported) }
        let apps = plan.items.filter { $0.kind == .app }
        guard apps.count == 1, let main = apps.first, main.id == url.path, !keys.contains(main.id) else {
            return block(Self.changed)
        }
        let chosen = [main] + plan.items.filter { keys.contains($0.id) }
        guard chosen.count == keys.count + 1, Set(chosen.map(\.id)).count == chosen.count else {
            return block(Self.changed)
        }
        for item in chosen {
            guard let (expected, kind) = try? catalog.resolve(item.id), kind == item.kind,
                  expected.path == item.url.path else { return block(Self.changed) }
        }
        return BatchPlan(app: plan.app, items: chosen, blocked: nil, issues: plan.issues)
    }

    // Reject both sides of a collision up front. Check paths and filesystem
    // identities as hard links can give the same file two different names.
    private func conflicts(_ requests: [BatchPlan]) -> Set<String> {
        var owners: [String: String] = [:]
        var conflicts = Set<String>()
        func claim(_ token: String, by id: String) {
            if let first = owners[token] {
                conflicts.insert(first)
                conflicts.insert(id)
            } else { owners[token] = id }
        }
        for plan in requests where plan.blocked == nil {
            claim("bundle:" + plan.app.bundleID.lowercased(), by: plan.id)
            for item in plan.items {
                claim(item.url.path.lowercased(), by: plan.id)
                claim("file:\(item.identity.device):\(item.identity.inode)", by: plan.id)
            }
        }
        for plan in requests where plan.blocked == nil {
            for item in plan.items {
                var parent = item.url.deletingLastPathComponent()
                while parent.path.count > 1 {
                    if let other = owners[parent.path.lowercased()] {
                        conflicts.insert(other)
                        conflicts.insert(plan.id)
                    }
                    parent.deleteLastPathComponent()
                }
            }
        }
        return conflicts
    }

    func run(_ plans: [BatchPlan], extras: [String: Set<String>], backup: Bool,
             recycle: @escaping @Sendable ([URL]) async -> ([URL: URL], Error?),
             progress: @escaping @Sendable (Int, String) -> Void) async -> BatchReport {
        var seen = Set<String>()
        let requests = plans.filter { seen.insert($0.id).inserted }.map {
            selected($0, keys: extras[$0.id, default: []])
        }
        let collisions = conflicts(requests)
        var completed: [String] = [], problems: [String] = []
        for (index, plan) in requests.enumerated() {
            if Task.isCancelled {
                problems.append("操作已取消，尚未开始的应用已保留。")
                break
            }
            progress(index + 1, plan.app.name)
            let prefix = plan.app.name + " · "
            if let reason = plan.blocked { problems.append(prefix + reason); continue }
            if collisions.contains(plan.id) {
                problems.append(prefix + "与其他选择共用标识或文件，已跳过。")
                continue
            }
            let catalog = catalog(for: plan.app)
            do {
                guard let main = plan.items.first, catalog.supportsBackup() else { throw Problem(Self.unsupported) }
                if backup {
                    // Vault re-scans all selected items, writes a receipt and moves
                    // the app first. A failed main move stops this app's extras.
                    let result = try Vault(catalog: catalog).clean(plan.items, [])
                    problems += result.errors.map { prefix + $0 }
                    guard result.done > 0, try metadata(main.url) == nil else {
                        if result.errors.isEmpty { throw Problem("无法确认主程序已移入备份。") }
                        continue
                    }
                    completed.append(plan.id)
                    continue
                }

                // Require both a Finder receipt and absence at the source. Never
                // try to delete a file ourselves if the system refuses a move.
                try recheck(catalog, items: plan.items, main: main, removed: false)
                let (moved, error) = await recycle([main.url])
                guard moved.keys.contains(where: { $0.path == main.url.path }), try metadata(main.url) == nil else {
                    let detail = error.map { CleanupDiagnosis.explain($0, url: main.url) } ?? main.url.path
                    throw Problem("未能确认主程序已移至废纸篓，关联文件已保留。\n" + detail)
                }
                completed.append(plan.id)
                if let error {
                    problems.append(prefix + "主程序已移走，系统另有提示。\n" + CleanupDiagnosis.explain(error, url: main.url))
                }
                let related = Array(plan.items.dropFirst())
                guard !related.isEmpty else { continue }
                do {
                    try Task.checkCancellation()
                    try recheck(catalog, items: related, main: main, removed: true)
                    let (receipts, failure) = await recycle(related.map(\.url))
                    var report = Outcome()
                    report.checkRecycling(related.map(\.url), moved: receipts, failure: failure,
                                          unfinished: "主程序已移走，以下关联文件未确认移至废纸篓。",
                                          completed: "关联文件已移走，系统另有提示。")
                    problems += report.errors.map { prefix + $0 }
                } catch {
                    problems.append(prefix + "主程序已移走，关联文件未能全部确认。\n" + CleanupDiagnosis.explain(error))
                }
            } catch {
                problems.append(prefix + CleanupDiagnosis.explain(error, url: plan.app.url))
            }
        }
        return BatchReport(completed: completed, problems: problems)
    }

    private func recheck(_ catalog: Catalog, items: [Item], main: Item, removed: Bool) throws {
        let fresh = catalog.scan()
        if let warning = fresh.warning { throw Problem(warning) }
        if removed, try metadata(main.url) != nil {
            throw Problem("原位置重新出现应用，为避免影响新安装，已保留关联文件。")
        }
        for item in items {
            guard fresh.items.contains(item) else { throw Problem(Self.changed + "\n" + item.url.path) }
            do { _ = try catalog.verify(item.url, key: item.id, against: item.identity) }
            catch { throw Problem(CleanupDiagnosis.explain(error, url: item.url)) }
        }
    }
}
