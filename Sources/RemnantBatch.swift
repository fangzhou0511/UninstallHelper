import Foundation
import Darwin

struct RemnantPlan: Identifiable, Sendable {
    let app: AppTarget
    var id: String { app.id }
    let items: [Item]
    var defaults: Set<String>
    let blocked: String?
    let issues: [String]
    let evidence: RemnantEvidence
    fileprivate var stamps: [String: RemnantStamp] = [:]
}

#if RENDER
extension RemnantPlan {
    static func preview(app: AppTarget, items: [Item], defaults: Set<String>, evidence: RemnantEvidence) -> Self {
        Self(app: app, items: items, defaults: defaults, blocked: nil, issues: [], evidence: evidence)
    }
}
#endif

private struct RemnantStamp: Sendable, Equatable {
    let identity: Identity
    var revision: Int?
    let size: Int64
    let modified: Int, modifiedNanos: Int
    let changed: Int, changedNanos: Int

    init(_ s: stat) {
        identity = Identity(s)
        size = s.st_size
        modified = s.st_mtimespec.tv_sec
        modifiedNanos = s.st_mtimespec.tv_nsec
        changed = s.st_ctimespec.tv_sec
        changedNanos = s.st_ctimespec.tv_nsec
    }
}

struct RemnantReport: Sendable {
    var moved = 0
    var completed: [String] = []
    var problems: [String] = []
}

struct RemnantBatch: Sendable {
    var home: URL = FileManager.default.homeDirectoryForCurrentUser
    var applications: URL = URL(fileURLWithPath:"/Applications")
    var live = true
    var runningIDs: @Sendable () -> Set<String> = { [] }

    private static let stale = "残留文件或应用状态已变化，请重新扫描后核对。"

    private func catalog(_ app: AppTarget) -> Catalog {
        // Use only the generic, identifier-based locations, including for Bartender.
        // Shared groups, historical records, login services and apps are never a batch target.
        Catalog(home: home, applications: applications, live: live, target: app, quick: true)
    }

    func prepare(_ targets: [AppTarget],
                 progress: @Sendable (Int,String) -> Void = { _,_ in }) throws -> [RemnantPlan] {
        try Task.checkCancellation()
        var seen = Set<String>()
        let unique = targets.filter { seen.insert($0.id).inserted }
        let installed = AppTarget.installed(home: home, applications: applications)
        let evidence = try StorageScan.evidence(unique, installed: installed, home: home, live: live)
        let running = runningIDs().map { $0.lowercased() }
        var plans = [RemnantPlan]()
        for (index, app) in unique.enumerated() {
            try Task.checkCancellation()
            progress(index+1,app.name)
            let proof = evidence[app.id] ?? RemnantEvidence()
            func skip(_ reason: String) -> RemnantPlan {
                RemnantPlan(app: app, items: [], defaults: [], blocked:reason, issues:[], evidence:proof)
            }
            let id = app.bundleID.lowercased()
            guard app.url == nil, AppTarget.validID(app.bundleID) else {
                plans.append(skip("仅能处理已卸载应用的残留文件。")); continue
            }
            guard !running.contains(where:{ id == $0 || id.hasPrefix($0 + ".") || $0.hasPrefix(id + ".") }) else {
                plans.append(skip("应用或相关组件正在运行。")); continue
            }
            guard evidence[app.id] != nil else {
                plans.append(skip("未找到可核对的残留，或应用及其组件仍在使用。请重新扫描。")); continue
            }
            let context = catalog(app)
            let scan = context.scan()
            if let warning = scan.warning { plans.append(skip(warning)); continue }
            if id == appID.lowercased() {
                let legacy = Catalog(home:home, applications:applications, live:live, quick:true).scan()
                guard !legacy.incompatible && !legacy.items.contains(where: { $0.kind == .app }) else {
                    plans.append(skip("仍有 Bartender 安装副本或组件正在使用这些文件。")); continue
                }
            }
            var items = [Item](), issues = scan.issues
            var defaults = Set<String>(), stamps = [String:RemnantStamp]()
            for original in scan.items {
                try Task.checkCancellation()
                var item = original
                do {
                    guard item.kind != .app && item.kind != .group && item.kind != .helper,
                          item.id.hasPrefix("Library/"), !item.id.hasPrefix("Library/Group Containers/"),
                          let info = try metadata(item.url), Identity(info) == item.identity else { throw Problem(Self.stale) }
                    guard let parent = try metadata(item.url.deletingLastPathComponent()),parent.st_dev == info.st_dev else {
                        throw Problem("项目位于其他磁盘，已保留。")
                    }
                    var stamp = RemnantStamp(info)
                    stamp.revision = proof.revisions[item.id]
                    if !item.identity.directory && info.st_nlink > 1 {
                        throw Problem("发现指向同一文件的多个硬链接，已保留。")
                    }
                    if let measured = proof.byPath[item.id] {
                        item = Item(id:item.id,url:item.url,kind:item.kind,identity:item.identity,bytes:measured,ownerName:item.ownerName)
                        if !proof.caution && !item.isContainer { defaults.insert(item.id) }
                    } else if !item.isContainer {
                        // The list does not include ancillary logs or scripts. They
                        // may be added explicitly in review, never selected silently.
                        guard item.id.hasPrefix("Library/Logs/") || item.id.hasPrefix("Library/Application Scripts/") else {
                            throw Problem("该位置未能完整统计，已保留。")
                        }
                        var ledger = AppFootprint.Ledger()
                        let bytes: Int64
                        if item.identity.directory {
                            let size = try ledger.measure(item.url,trackChanges:true)
                            bytes = size.bytes
                            stamp.revision = size.revision
                        } else { bytes = try ledger.fileBytes(info) }
                        item = Item(id:item.id,url:item.url,kind:item.kind,identity:item.identity,bytes:bytes,ownerName:item.ownerName)
                    }
                    stamps[item.id] = stamp
                    items.append(item)
                } catch is CancellationError { throw CancellationError() }
                catch { issues.append(item.display + " · " + CleanupDiagnosis.explain(error)) }
            }
            let blocked = items.isEmpty ? "没有可安全处理的文件，请打开详情核对。" : nil
            plans.append(RemnantPlan(app:app,items:items,defaults:defaults,blocked:blocked,issues:issues,
                                      evidence:proof,stamps:stamps))
        }
        return plans
    }

    private func collisions(_ plans: [RemnantPlan], picks: [String:Set<String>]) -> Set<String> {
        var owners = [String:String](), conflicts = Set<String>()
        func register(_ key:String, owner:String) {
            if let first = owners[key] { conflicts.insert(first); conflicts.insert(owner) }
            else { owners[key] = owner }
        }
        for plan in plans {
            register("owner:" + plan.app.bundleID.lowercased(), owner:plan.id)
            for item in plan.items where picks[plan.id]?.contains(item.id) == true {
                register(item.url.path.lowercased(), owner:plan.id)
                register("node:\(item.identity.device):\(item.identity.inode)",owner:plan.id)
            }
        }
        return conflicts
    }

    func run(_ plans: [RemnantPlan], picks: [String:Set<String>],
             recycle: @escaping @Sendable ([URL]) async -> ([URL:URL], Error?),
             progress: @escaping @Sendable (Int, String) -> Void) async -> RemnantReport {
        var result = RemnantReport()
        let selected = plans.filter { !(picks[$0.id] ?? []).isEmpty }
        let conflicts = collisions(selected, picks:picks)
        for (index, plan) in selected.enumerated() {
            progress(index+1,plan.app.name)
            let prefix = plan.app.name + " · " + plan.app.bundleID + "\n"
            do {
                try Task.checkCancellation()
                if let blocked = plan.blocked { throw Problem(blocked) }
                guard !conflicts.contains(plan.id) else { throw Problem("多个选择共用标识或文件，已跳过。") }
                let keys = picks[plan.id] ?? []
                let chosen = plan.items.filter { keys.contains($0.id) }
                guard !keys.isEmpty, Set(chosen.map(\.id)) == keys, chosen.count == keys.count else { throw Problem(Self.stale) }
                // Re-evaluate ownership per application, after any earlier system
                // prompt. A new installation or extension invalidates this group.
                guard let fresh = try prepare([plan.app]).first else { throw Problem(Self.stale) }
                if let warning = fresh.blocked { throw Problem(warning) }
                guard plan.evidence.caution == fresh.evidence.caution else { throw Problem(Self.stale) }
                let context = catalog(plan.app)
                let urls = try chosen.map { item -> URL in
                    let (url,kind) = try context.resolve(item.id)
                    guard kind != .app, item.kind == kind, item.url.path == url.path,
                          fresh.items.contains(item), let expected = plan.stamps[item.id],
                          fresh.stamps[item.id] == expected else { throw Problem(item.display + " · " + Self.stale) }
                    _ = try context.verify(url, key:item.id, against:item.identity)
                    guard let info = try metadata(url) else { throw Problem(Self.stale) }
                    var current = RemnantStamp(info)
                    current.revision = expected.revision
                    guard current == expected else { throw Problem(Self.stale) }
                    return url
                }
                try Task.checkCancellation()
                let (moved, failure) = await recycle(urls)
                var outcome = Outcome()
                outcome.checkRecycling(urls, moved:moved, failure:failure,
                                       unfinished:"以下项目未确认移到废纸篓，已停止处理这些路径。",
                                       completed:"已移到废纸篓，系统另有提示。")
                result.moved += outcome.done
                if outcome.done == urls.count { result.completed.append(plan.id) }
                result.problems += outcome.errors.map { prefix + $0 }
            } catch is CancellationError {
                result.problems.append("已取消，尚未开始的项目已保留。")
                break
            } catch { result.problems.append(prefix + CleanupDiagnosis.explain(error)) }
        }
        return result
    }
}
