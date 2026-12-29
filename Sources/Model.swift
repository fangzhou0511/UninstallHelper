import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension AppTarget {
    static let bartender = AppTarget(name: "Bartender 5", bundleID: appID, url: nil, version: nil)
    var usesBartenderCatalog: Bool {
        guard bundleID == appID else { return false }
        guard let url else { return true }
        let known = ["/Applications/Bartender 5.app",
                     FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Bartender 5.app").path]
        return known.contains(url.path) && (version == "5" || version?.hasPrefix("5.") == true)
    }
}


enum Page: String, CaseIterable {
    case overview = "空间概览"
    case files = "应用卸载"
    case slim = "应用瘦身"
    case remnants = "卸载残留"
    case diagnostics = "清理诊断"
    case analysis = "文件夹分析"
    case system = "系统设置"
    case traces = "历史记录"
    case backups = "恢复备份"

    var symbol: String {
        switch self {
        case .overview: return "chart.pie.fill"
        case .slim: return "sparkles"
        case .remnants: return "doc.text.magnifyingglass"
        case .diagnostics: return "stethoscope"
        case .files: return "square.grid.2x2.fill"
        case .analysis: return "chart.pie"
        case .system: return "gearshape"
        case .traces: return "clock"
        case .backups: return "archivebox"
        }
    }
}

enum Panel: String, CaseIterable, Identifiable {
    case login = "登录项与扩展"
    case menu = "菜单栏"
    case access = "辅助功能"
    case screen = "录屏与系统录音"
    case input = "输入监控"
    case notifications = "通知"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .login: return "person.crop.circle"
        case .menu: return "menubar.rectangle"
        case .access: return "accessibility"
        case .screen: return "record.circle"
        case .input: return "keyboard"
        case .notifications: return "bell"
        }
    }
    var url: String {
        let privacy = "com.apple.preference.security?Privacy_"
        switch self {
        case .login: return "com.apple.LoginItems-Settings.extension"
        case .menu: return "com.apple.ControlCenter-Settings.extension"
        case .access: return privacy + "Accessibility"
        case .screen: return privacy + "ScreenCapture"
        case .input: return privacy + "ListenEvent"
        case .notifications: return "com.apple.Notifications-Settings.extension"
        }
    }
    var path: String {
        switch self {
        case .login: return "通用 → 登录项与扩展"
        case .menu, .notifications: return rawValue
        default: return "隐私与安全性 → " + rawValue
        }
    }
    var hint: String {
        switch self {
        case .login: return "在“登录时打开”中选中它，点减号。后台项目可关闭。"
        case .menu: return "在“允许在菜单栏显示”中关闭对应应用。"
        case .access, .screen, .input: return "选中对应应用，若有减号可以点按移除。"
        case .notifications: return "若仍有条目，请关闭“允许通知”。"
        }
    }
}

extension Trace {
    var legacy: Bool { id == "trace.app4" || id == "trace.executable4" }
}

struct Snapshot {
    var scan: Scan
    var backups: [Backup]
    var backupError: String?
    static func read(_ vault: Vault, files: Bool = true) -> Snapshot {
        let scan = files ? vault.catalog.scan() : Scan()
        do {
            var issues: [String] = []
            let backups = try vault.history { issues.append($0) }
            return Snapshot(scan: scan, backups: backups, backupError: issues.isEmpty ? nil : issues.joined(separator: "\n"))
        }
        catch { return Snapshot(scan: scan, backups: [], backupError: error.localizedDescription) }
    }
}

@MainActor
final class Model: ObservableObject {
    @Published var activeApp: AppTarget?
    @Published var apps: [AppTarget] = []
    @Published var remnants: [AppTarget] = []
    @Published var runningIDs = Set<String>()
    @Published var appQuery = ""
    @Published var showRemnants = false
    @Published var listing = false
    private var libraryTicket = UUID()

    // The library uses stable installation IDs (bundle identifier plus path).
    // Selections remain attached to the same copy across searches and sorts.
    @Published var appOrder = AppOrder.oldestOpen
    @Published var libraryColumns = LibraryColumns.activity
    @Published var inactivity = AppInactivity.all
    @Published var appActivity = [String: AppActivity]()
    @Published private(set) var readingActivity = false
    private var activityTask: Task<Void, Never>?
    private var activityTicket = UUID()

    func setLibraryColumns(_ columns: LibraryColumns) {
        guard columns != libraryColumns else { return }
        libraryColumns = columns
        sizeColumn = .total
        appOrder = columns == .activity ? .oldestOpen : .largest
    }

    func orderApps(_ items: [AppTarget]) -> [AppTarget] {
        displayedOrder.sorted(items, sizes: displayedOrder.bySize ? sortValues : [:], usage: appActivity)
    }

    func refreshActivity() {
        guard page == .files, !showRemnants, activeApp == nil, !listing, !apps.isEmpty,
              batchPhase == nil, busy == nil else { return }
        activityTask?.cancel()
        let targets = apps, ticket = UUID()
        activityTicket = ticket
        readingActivity = true
        activityTask = Task.detached(priority: .utility) { [weak self] in
            let values = (try? AppActivity.collect(targets)) ?? [:]
            guard !Task.isCancelled else { return }
            await self?.acceptActivity(values, ticket: ticket)
        }
    }

    private func acceptActivity(_ values: [String: AppActivity], ticket: UUID) {
        guard activityTicket == ticket else { return }
        if appActivity != values { appActivity = values }
        readingActivity = false
        activityTask = nil
    }
    @Published var sizeColumn: UsageColumn = .total
    @Published var slimRefresh = UUID()
    @Published var slimQuery = ""
    @Published var relatedSizes = [String: AppStorage]()
    @Published var measuringData = false
    @Published var inspecting: String?
    @Published var disk: DiskSpace?
    @Published var diagnostics: [DiagnosticEntry] = []
    @Published var evidence = [String: RemnantEvidence]()
    @Published var scanningHints = false
    @Published var hintFilter = EvidenceFilter.all
    @Published var hintOrder = HintOrder.risk
    @Published var riskFilter: RemnantRisk?
    @Published var expandedRemnantGroups = Set<RemnantGroupKind>()
    @Published var remnantNames = [String:RemnantName]()
    private var sessionBadges = [String:LocalAppBadge]()

    func owner(_ app:AppTarget) -> RemnantName {
        remnantNames[app.id] ?? RemnantNames.resolve(app,badges:sessionBadges)
    }
    func advice(_ app:AppTarget) -> RemnantAdvice {
        owner(app).advice(app,evidence[app.id])
    }
    func fileAdvice(_ item: Item, for app:AppTarget) -> RemnantAdvice {
        guard !scan.incompatible, !hasApp else {
            return RemnantAdvice(risk:.keep,reason:"可能仍有程序在使用这些文件。")
        }
        return RemnantAdvice.item(item,owner:advice(app))
    }
    private func remember(_ badges:[String:LocalAppBadge]) {
        for (key, value) in badges where value.png != nil || sessionBadges[key] == nil {
            sessionBadges[key] = value
        }
    }
    private var dataTask: Task<Void, Never>?
    private var hintTask: Task<Void, Never>?
    private var containerTask: Task<Void, Never>?
    var measuring: Bool { measuringApps || measuringData }
    var ledger: StorageLedger { StorageLedger(apps, sizes: appSizes, related: relatedSizes) }
    var sortValues: [String:Int64] {
        switch sizeColumn {
        case .total: return ledger.totals
        case .program: return appSizes
        case .related: return relatedSizes.mapValues(\.related)
        }
    }
    var displayedOrder: AppOrder { measuring && appOrder.bySize ? .name : appOrder }
    func recordIssues(_ messages: [String], subject: String, app: AppTarget? = nil) {
        for message in messages where !message.isEmpty {
            diagnostics.removeAll { $0.subject == subject && $0.message == message }
            diagnostics.insert(DiagnosticEntry(subject: subject, message: message, app: app), at: 0)
        }
        diagnostics = Array(diagnostics.prefix(60))
    }

    private func measureRelated(_ targets: [AppTarget]) {
        let ticket = sizeTicket
        let groups = Dictionary(grouping: targets, by: { $0.bundleID.lowercased() })
        let unique = targets.filter { groups[$0.bundleID.lowercased()]?.count == 1 }
        relatedSizes = [:]
        measuringData = !unique.isEmpty
        dataTask = Task.detached(priority: .utility) { [weak self] in
            var values = [String:AppStorage]()
            var last = ContinuousClock.now
            for app in unique {
                if Task.isCancelled { return }
                values[app.id] = (try? StorageScan.measure(app)) ?? AppStorage(incomplete: 1)
                if ContinuousClock.now - last > .milliseconds(150) {
                    await self?.receiveData(values, ticket: ticket, done: false)
                    last = .now
                }
            }
            if !Task.isCancelled { await self?.receiveData(values, ticket: ticket, done: true) }
        }
    }
    private func receiveData(_ values: [String:AppStorage], ticket: UUID, done: Bool) {
        guard sizeTicket == ticket else { return }
        relatedSizes = values
        if done { measuringData = false; dataTask = nil }
    }

    func inspectContainer(_ app: AppTarget) {
        guard inspecting == nil, !measuring, busy == nil, apps.contains(app),
              relatedSizes[app.id]?.protectedCount ?? 0 > 0,
              confirm("统计“\(app.name)”的受保护容器？",
                      "只读取这个应用容器内的目录和文件大小。macOS 可能询问是否允许访问其他应用的数据。取消会保留当前结果。", "继续统计") else { return }
        let ticket = sizeTicket
        inspecting = app.id
        containerTask = Task { [weak self] in
            let worker = Task.detached(priority: .utility) { try StorageScan.measure(app, includeContainers: true) }
            let result = await withTaskCancellationHandler(operation: { await worker.result }, onCancel: { worker.cancel() })
            guard let self, ticket == self.sizeTicket, !Task.isCancelled else { return }
            self.inspecting = nil
            self.containerTask = nil
            if case .success(let data) = result, data.incomplete == 0, data.protectedCount == 0 {
                self.relatedSizes[app.id] = data
            } else {
                let message = "未能完整读取“\(app.name)”的受保护数据。已保留上次的统计结果，可在访达中核对。"
                self.recordIssues([message], subject: app.name, app: app)
                self.show("未能完整统计",message,warning:true)
            }
        }
    }

    private func measureEvidence(_ targets: [AppTarget], installed: [AppTarget], backups:[Backup], ticket: UUID) {
        scanningHints = true
        let storage = vault
        hintTask = Task.detached(priority: .utility) { [weak self] in
            let records = try? StorageScan.evidence(targets, installed:installed)
            if Task.isCancelled { return }
            let visible = targets.filter { records?[$0.id] != nil || $0.bundleID == appID }
            let ids = RemnantNames.lookupIDs(visible)
            let badges = (try? RemnantIcons.lookup(ids,installed:installed,vault:storage,backups:backups)) ?? [:]
            if Task.isCancelled { return }
            await self?.finishEvidence(visible,records,local:badges,ticket:ticket)
        }
    }
    private func finishEvidence(_ targets:[AppTarget], _ records:[String:RemnantEvidence]?,
                                local:[String:LocalAppBadge], ticket:UUID) {
        guard ticket == libraryTicket else { return }
        var known = sessionBadges
        for (key,badge) in local where badge.png != nil || known[key] == nil { known[key] = badge }
        var names = [String:RemnantName]()
        let localized = targets.map { app in
            let info = RemnantNames.resolve(app,badges:known)
            names[app.id] = info
            return AppTarget(name:info.title,bundleID:app.bundleID,url:nil,version:nil)
        }
        remnantNames = names
        evidence = records ?? [:]
        remnants = localized
        markedRemnants.formIntersection(evidence.keys)
        scanningHints = false
        hintTask = nil
        if records == nil { recordIssues(["未能完成残留扫描，请重新扫描。"], subject: "卸载残留") }
    }

    @Published var appSizes: [String: Int64] = [:]
    @Published var unavailableSizes = Set<String>()
    @Published var measuringApps = false
    @Published var markedApps = Set<String>()
    private var sizeTask: Task<Void, Never>?
    private var sizeTicket = UUID()
    var sizeProgress: Int { appSizes.count + unavailableSizes.count }

    private func stopMeasuring() {
        activityTicket = UUID()
        activityTask?.cancel()
        activityTask = nil
        readingActivity = false
        sizeTicket = UUID()
        dataTask?.cancel()
        containerTask?.cancel()
        inspecting = nil
        measuringData = false
        sizeTask?.cancel()
        sizeTask = nil
        measuringApps = false
    }

    func measureApps(refresh: Bool, previous: [AppTarget]) {
        stopMeasuring()
        let unchanged = Set(apps.filter { previous.contains($0) }.map(\.id))
        markedApps.formIntersection(unchanged)
        appActivity = appActivity.filter { unchanged.contains($0.key) }
        appSizes = refresh ? [:] : appSizes.filter { unchanged.contains($0.key) }
        unavailableSizes = []
        let shared = ledger.shared
        let needsData = apps.contains { relatedSizes[$0.id] == nil && !shared.contains($0.id) }
        if !showRemnants && (refresh || previous != apps || needsData) { measureRelated(apps) }
        let pending = apps.filter { appSizes[$0.id] == nil }
        guard !pending.isEmpty && !showRemnants else { return }
        measuringApps = true
        let ticket = sizeTicket
        sizeTask = Task.detached(priority: .utility) { [weak self] in
            await AppMeasurement.collect(pending) { [weak self] records in
                await self?.acceptSizes(records, ticket: ticket)
            }
            await self?.finishSizes(ticket)
        }
    }

    private func acceptSizes(_ records: [AppMeasurement], ticket: UUID) {
        guard sizeTicket == ticket else { return }
        var sizes = appSizes, missing = unavailableSizes
        for record in records {
            if let space = record.space { sizes[record.id] = space.bytes }
            else { missing.insert(record.id) }
        }
        if appSizes != sizes { appSizes = sizes }
        if unavailableSizes != missing { unavailableSizes = missing }
    }

    private func finishSizes(_ ticket: UUID) {
        guard sizeTicket == ticket else { return }
        measuringApps = false
        sizeTask = nil
    }

    enum BatchPhase { case checking, review, running, done }
    @Published var batchPhase: BatchPhase?
    @Published var batchPlans: [BatchPlan] = []
    @Published var batchIncluded = Set<String>()
    @Published var batchExtras: [String: Set<String>] = [:]
    @Published var batchBackup = false
    @Published var batchProgress = 0
    @Published var batchCurrent = ""
    @Published var batchReport: BatchReport?
    private var batchTask: Task<Void, Never>?
    private var batchTicket = UUID()
    private let batchService: BatchUninstall
    let slimService: SlimService
    let batchRecycle: @Sendable ([URL]) async -> ([URL: URL], Error?)

    @Published var markedRemnants = Set<String>()
    @Published var residualPlans = [RemnantPlan]()
    @Published var residualPicks = [String:Set<String>]()
    @Published private(set) var residualBatch = false
    @Published private(set) var residualMoved = 0
    private let remnantService: RemnantBatch

    var residualCount: Int { residualPicks.values.reduce(0) { $0 + $1.count } }
    var residualOwners: Int { residualPicks.values.filter { !$0.isEmpty }.count }
    var residualBytes: AppSpaceTotal {
        let items = residualPlans.flatMap { plan in
            plan.items.filter { residualPicks[plan.id]?.contains($0.id) == true }
        }
        var sizes = [String:Int64]()
        for item in items { sizes[item.id] = item.bytes }
        return AppSpaceTotal(Set(items.map(\.id)), sizes:sizes)
    }
    var batchCount: Int {
        if residualBatch { return batchPhase == .checking ? markedRemnants.count : residualOwners }
        return batchPhase == .checking ? markedApps.count : batchIncluded.count
    }

    // Remnant selection never shares keys, the backup preference or the
    // execution path for the installed-application uninstaller.
    func beginResiduals() {
        guard page == .remnants, activeApp == nil, showRemnants, !listing, !scanningHints,
              batchPhase == nil, busy == nil, !markedRemnants.isEmpty else { return }
        let targets = remnants.filter { markedRemnants.contains($0.id) && evidence[$0.id] != nil && $0.url == nil }
        guard !targets.isEmpty, targets.count == markedRemnants.count else { loadLibrary(); return }
        batchTicket = UUID()
        let ticket = batchTicket, service = remnantService
        batchBackup = false
        batchReport = nil
        batchProgress = 1
        batchCurrent = targets[0].name
        residualBatch = true
        residualMoved = 0
        batchPhase = .checking
        batchTask = Task.detached(priority:.userInitiated) { [weak self] in
            do {
                let plans = try service.prepare(targets) { [weak self] index, name in
                    Task { @MainActor [weak self] in
                        self?.batchUpdate(index,name,ticket:ticket,phase:.checking)
                    }
                }
                try Task.checkCancellation()
                await self?.presentResiduals(plans,ticket:ticket)
            } catch is CancellationError { return }
            catch { await self?.failedResidualCheck(CleanupDiagnosis.explain(error),ticket:ticket) }
        }
    }

    private func failedResidualCheck(_ error:String, ticket:UUID) {
        guard batchTicket == ticket, batchPhase == .checking, residualBatch else { return }
        recordIssues([error],subject:"卸载残留")
        batchReport = BatchReport(completed:[],problems:[error])
        batchTask = nil
        batchPhase = .done
    }

    private func presentResiduals(_ plans:[RemnantPlan], ticket:UUID) {
        guard batchTicket == ticket, batchPhase == .checking, residualBatch else { return }
        residualPlans = plans.map { plan in
            var copy = plan
            // Only preselect files already measured for the row the user chose.
            let shown = evidence[plan.id]
            let advice = owner(plan.app).advice(plan.app,plan.evidence)
            copy.defaults = plan.defaults.filter { key in
                guard let item = plan.items.first(where: { $0.id == key }),
                      RemnantAdvice.item(item,owner:advice).risk != .keep else { return false }
                return shown?.caution == false && shown?.byPath[key] == plan.evidence.byPath[key]
                    && shown?.revisions[key] == plan.evidence.revisions[key]
            }
            return copy
        }
        residualPicks = [:]
        for plan in residualPlans {
            if let reason = plan.blocked { recordIssues([reason],subject:plan.app.name,app:plan.app) }
            else { residualPicks[plan.id] = plan.defaults }
            recordIssues(plan.issues,subject:plan.app.name,app:plan.app)
        }
        batchPhase = .review
        batchTask = nil
    }

    func pickResidual(_ plan: RemnantPlan, ids:Set<String>, on:Bool) {
        guard residualBatch, batchPhase == .review, let current = residualPlans.first(where:{ $0.id == plan.id }),
              current.blocked == nil, ids.isSubset(of:Set(current.items.map(\.id))) else { return }
        if on { residualPicks[plan.id,default:[]].formUnion(ids) }
        else { residualPicks[plan.id,default:[]].subtract(ids) }
    }

    var checkedLowRisk: [String:Set<String>] {
        var result: [String:Set<String>] = [:]
        for plan in residualPlans where plan.blocked == nil {
            guard let checked = residualPicks[plan.id], !checked.isEmpty else { continue }
            let info = owner(plan.app).advice(plan.app, plan.evidence)
            let subset = info.lowRiskSubset(checked, from: plan.items)
            if !subset.isEmpty { result[plan.id] = subset }
        }
        return result
    }

    func restrictToLowRisk() {
        guard residualBatch, batchPhase == .review, busy == nil else { return }
        let reduced = checkedLowRisk
        guard !reduced.isEmpty else { return }
        residualPicks = reduced
    }

    func confirmResiduals() {
        guard residualBatch, page == .remnants, showRemnants, batchPhase == .review,
              activeApp == nil, busy == nil, residualCount > 0 else { return }
        let picks = residualPicks.filter { !$0.value.isEmpty }
        let plans = residualPlans.filter { picks[$0.id] != nil }
        guard plans.count == picks.count, let first = plans.first,
              plans.allSatisfy({ $0.blocked == nil && markedRemnants.contains($0.id) && remnants.contains($0.app) }) else { return }
        let ticket = batchTicket, service = remnantService, recycle = batchRecycle
        busy = "正在清理卸载残留…"
        batchCurrent = first.app.name
        batchProgress = 1
        batchPhase = .running
        batchTask = Task.detached(priority:.userInitiated) { [weak self] in
            let result = await service.run(plans,picks:picks,recycle:recycle) { [weak self] index,name in
                Task { @MainActor [weak self] in
                    self?.batchUpdate(index,name,ticket:ticket,phase:.running)
                }
            }
            await self?.finishResiduals(result,ticket:ticket)
        }
    }

    private func finishResiduals(_ result:RemnantReport,ticket:UUID) {
        guard batchTicket == ticket, batchPhase == .running, residualBatch else { return }
        for message in result.problems {
            let plan = residualPlans.first { message.hasPrefix($0.app.name + " · " + $0.app.bundleID + "\n") }
            recordIssues([message],subject:"卸载残留",app:plan?.app)
        }
        markedRemnants.removeAll()
        residualMoved = result.moved
        batchReport = BatchReport(completed:result.completed, problems:result.problems)
        busy = nil
        batchTask = nil
        batchPhase = .done
    }

    func beginBatch() {
        guard activeApp == nil, page == .files, !listing, !showRemnants,
              batchPhase == nil, busy == nil, !markedApps.isEmpty else { return }
        let targets = orderApps(apps.filter { markedApps.contains($0.id) })
        guard !targets.isEmpty, targets.count == markedApps.count else { loadLibrary(); return }
        batchTicket = UUID()
        let ticket = batchTicket, service = batchService
        batchReport = nil
        batchProgress = 0
        batchCurrent = targets[0].name
        batchPhase = .checking
        batchTask = Task.detached(priority: .userInitiated) { [weak self] in
            var result = [BatchPlan]()
            var badges = [String:LocalAppBadge]()
            for (offset, target) in targets.enumerated() {
                if Task.isCancelled { return }
                await self?.batchUpdate(offset + 1, target.name, ticket: ticket, phase: .checking)
                result.append(service.prepare(target))
                badges[target.bundleID.lowercased()] = RemnantIcons.badge(for:target)
            }
            if Task.isCancelled { return }
            await self?.presentBatch(result, badges:badges, ticket: ticket)
        }
    }

    private func batchUpdate(_ index: Int, _ title: String, ticket: UUID, phase: BatchPhase) {
        guard batchTicket == ticket, batchPhase == phase else { return }
        batchCurrent = title
        batchProgress = index
    }

    private func presentBatch(_ plans: [BatchPlan], badges:[String:LocalAppBadge], ticket: UUID) {
        guard batchTicket == ticket, batchPhase == .checking else { return }
        remember(badges)
        for plan in plans {
            if let blocked = plan.blocked { recordIssues([blocked], subject: plan.app.name, app: plan.app) }
            recordIssues(plan.issues, subject: plan.app.name, app: plan.app)
        }
        batchPlans = plans
        batchIncluded = Set(plans.filter { $0.blocked == nil }.map(\.id))
        batchExtras = [:]
        batchBackup = false
        batchPhase = .review
        batchTask = nil
    }

    func setBatchExtra(_ plan: BatchPlan, item: Item, on: Bool) {
        guard batchPhase == .review, batchIncluded.contains(plan.id), plan.blocked == nil,
              item.kind != .app, plan.items.contains(item) else { return }
        if on { batchExtras[plan.id, default: []].insert(item.id) }
        else { batchExtras[plan.id]?.remove(item.id) }
    }

    func cancelBatch() {
        guard let phase = batchPhase, phase != .running else { return }
        batchTicket = UUID()
        batchTask?.cancel()
        batchTask = nil
        batchPhase = nil
        residualPlans = []
        residualPicks = [:]
        residualBatch = false
        residualMoved = 0
        batchPlans = []
        batchIncluded = []
        batchExtras = [:]
        batchReport = nil
        if phase == .done { loadLibrary(remeasure: true) }
    }

    func confirmBatch() {
        guard !residualBatch, batchPhase == .review, activeApp == nil, busy == nil else { return }
        let plans = batchPlans.filter { batchIncluded.contains($0.id) && $0.blocked == nil }
        guard !plans.isEmpty, plans.count == batchIncluded.count,
              plans.allSatisfy({ markedApps.contains($0.id) && apps.contains($0.app) }) else { return }
        let backup = batchBackup, extras = batchExtras.filter { batchIncluded.contains($0.key) }
        let ticket = batchTicket, service = batchService, recycle = batchRecycle
        stopMeasuring()
        busy = "正在批量卸载…"
        batchCurrent = plans[0].app.name
        batchProgress = 1
        batchPhase = .running
        batchTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = await service.run(plans, extras: extras, backup: backup, recycle: recycle) { [weak self] index, name in
                Task { @MainActor [weak self] in
                    self?.batchUpdate(index, name, ticket: ticket, phase: .running)
                }
            }
            await self?.finishBatch(result, ticket: ticket)
        }
    }

    private func finishBatch(_ result: BatchReport, ticket: UUID) {
        guard batchTicket == ticket, batchPhase == .running else { return }
        markedApps = batchIncluded.subtracting(result.completed)
        for message in result.problems {
            let matches = batchPlans.filter { message.hasPrefix($0.app.name + " · ") }
            recordIssues([message], subject: "批量卸载", app: matches.count == 1 ? matches[0].app : nil)
        }
        batchReport = result
        busy = nil
        batchTask = nil
        batchPhase = .done
    }

    var special: Bool { activeApp?.usesBartenderCatalog == true }
    var appTitle: String { activeApp?.name ?? "应用" }
    var vault: Vault { Vault(catalog: Catalog(target: special ? nil : activeApp)) }
    var canBackUp: Bool { activeApp != nil && vault.catalog.supportsBackup() }

    var selectedPage: Page { page == .files && showRemnants ? .remnants : page }

    struct Route: Equatable {
        let page: Page
        let app: AppTarget?
        let remnants: Bool

        var title: String {
            if page == .files, let app { return app.name + " 详情" }
            return page.rawValue
        }
    }
    private var route: Route { Route(page: page, app: activeApp, remnants: showRemnants) }
    @Published private var previousPages = [Route]()
    @Published private var nextPages = [Route]()
    private var replayingPage = false

    private func recordPage() {
        guard !replayingPage else { return }
        if previousPages.last != route { previousPages.append(route) }
        if previousPages.count > 50 { previousPages.removeFirst() }
        nextPages.removeAll()
    }

    var backTitle: String? {
        if page == .analysis, let name = browser.backLabel { return name }
        if let last = previousPages.last { return "返回" + last.title }
        if page == .files && activeApp != nil { return "返回应用列表" }
        if page == .analysis && browser.report != nil && !browser.atPicker { return "返回选择文件夹" }
        return nil
    }

    var forwardTitle: String? {
        if page == .analysis && browser.canGoForward { return "前往下一视图" }
        return nextPages.last.map { "前往" + $0.title }
    }

    @discardableResult
    func travel(forward: Bool) -> Bool {
        guard busy == nil, batchPhase == nil, !browser.moving, !browser.reviewing,
              browser.document == nil, browser.message == nil else { return false }
        if page == .analysis {
            if browser.processing {
                guard !forward else { return false }
                browser.forget()
                return true
            }
            if browser.moveHistory(forward: forward) { return true }
        }
        let origin = route
        guard let destination = forward ? nextPages.popLast() : previousPages.popLast() else {
            if !forward && page == .files && activeApp != nil { returnToLibrary(); return true }
            if !forward && page == .analysis && browser.report != nil && !browser.atPicker {
                browser.forget()
                return true
            }
            return false
        }
        replayingPage = true
        defer { replayingPage = false }
        if forward { previousPages.append(origin) } else { nextPages.append(origin) }
        if let app = destination.app {
            if app != activeApp {
                // Only restore a detail view if the target still exists and passes validation.
                if let url = app.url, (try? AppTarget.read(url)) != app {
                    navigate(.files)
                    return true
                }
                selectApp(app)
            }
            page = destination.page
        } else {
            if activeApp != nil || destination.remnants != showRemnants {
                navigate(destination.remnants ? .remnants : .files)
            }
            navigate(destination.page)
        }
        return true
    }

    func navigate(_ dest: Page) {
        guard busy == nil, batchPhase == nil, browser.document == nil, !browser.reviewing else { return }
        if dest != page || (dest == .files && activeApp != nil) { recordPage() }
        if dest == .files || dest == .remnants || dest == .overview || dest == .slim {
            let hints = dest == .remnants
            let needsReload = activeApp != nil || hints != showRemnants || !ready
            if hints != showRemnants {
                appQuery = ""
                hintFilter = .all
                riskFilter = nil
                expandedRemnantGroups.removeAll()
                markedRemnants.removeAll()
            }
            showRemnants = hints
            if activeApp != nil {
                activeApp = nil
                resetOK = false
                awaitingFinder = false
                expanded = []
                apply(Snapshot(scan: Scan(), backups: snapshot.backups, backupError: snapshot.backupError))
            }
            page = dest
            if needsReload { loadLibrary() }
            else if dest == .files { refreshActivity() }
        } else { page = dest }
    }
    func refreshPage() {
        switch page {
        case .files where activeApp?.url != nil:
            measureApps(refresh: true, previous: apps)
            reload()
        case .analysis: browser.refresh()
        case .slim: slimRefresh = UUID(); loadLibrary(remeasure: true)
        case .diagnostics:
            if let app = diagnostics.first?.app { selectApp(app) }
            else { navigate(.files); loadLibrary(remeasure: true) }
        default: reload()
        }
    }
    func setRemnants(_ value: Bool) {
        navigate(value ? .remnants : .files)
    }

    func loadLibrary(remeasure: Bool = false) {
        guard activeApp == nil, busy == nil, batchPhase == nil else { return }
        hintTask?.cancel()
        scanningHints = false
        disk = DiskSpace.read()
        let hints = showRemnants
        let ticket = UUID()
        libraryTicket = ticket
        listing = true
        runningIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let v = vault
        Task {
            let (installed, candidates, snapshot) = await Task.detached(priority: .userInitiated) {
                let installed = AppTarget.installed()
                var candidates = hints ? AppTarget.remnants(excluding: installed) : []
                if hints && !installed.contains(where: { $0.bundleID == appID }) {
                    // The original specialist can also find historical references
                    // after all the ordinary preference files have gone.
                    let hasFiles = candidates.contains { $0.bundleID == appID }
                    if hasFiles || !Trace.scan().isEmpty {
                        candidates.removeAll { $0.bundleID == appID }
                        candidates.insert(.bartender, at: 0)
                    }
                }
                return (installed, candidates, Snapshot.read(v, files: false))
            }.value
            guard ticket == libraryTicket, activeApp == nil else { return }
            let previous = apps
            apps = installed
            measureApps(refresh: remeasure, previous: previous)
            remnants = candidates
            evidence = [:]
            if hints { measureEvidence(candidates, installed: installed, backups:snapshot.backups,ticket: ticket) }
            listing = false
            if busy == nil { apply(snapshot) }
            refreshActivity()
        }
    }

    func returnToLibrary() {
        navigate(showRemnants ? .remnants : .files)
    }

    func chooseApp() {
        guard busy == nil, batchPhase == nil, browser.document == nil, !browser.reviewing else { return }
        let picker = NSOpenPanel()
        picker.title = "选择要卸载的应用"
        picker.prompt = "检查应用"
        picker.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        picker.allowedContentTypes = [.applicationBundle]
        picker.canChooseFiles = true
        picker.canChooseDirectories = false
        picker.canCreateDirectories = false
        picker.treatsFilePackagesAsDirectories = false
        picker.resolvesAliases = false
        if picker.runModal() == .OK, let url = picker.url { acceptApp(url) }
    }

    func acceptApp(_ url: URL) {
        guard busy == nil else { return }
        do { selectApp(try AppTarget.read(url)) }
        catch { show("无法选择此应用", error.localizedDescription, warning: true) }
    }

    func findByID(_ value: String) {
        let id = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AppTarget.validID(id) else {
            show("无法识别应用标识", "请核对完整的 Bundle ID，例如 com.example.Editor。")
            return
        }
        if let installed = apps.first(where: { $0.bundleID.caseInsensitiveCompare(id) == .orderedSame }) {
            selectApp(installed)
        } else {
            selectApp(AppTarget(name: String(id.split(separator: ".").last ?? ""), bundleID: id, url: nil, version: nil))
        }
    }

    func selectApp(_ app: AppTarget) {
        guard busy == nil, batchPhase == nil, AppTarget.validID(app.bundleID) else { return }
        if let url = app.url {
            do {
                let current = try AppTarget.read(url)
                guard current.bundleID == app.bundleID && current.version == app.version else {
                    throw Problem("应用已更新或被替换，请刷新列表后再选择。")
                }
            } catch {
                show("请重新选择应用", error.localizedDescription, warning: true)
                if activeApp == nil { loadLibrary() }
                return
            }
        }
        if page != .files || activeApp != app { recordPage() }
        libraryTicket = UUID()
        listing = false
        hintTask?.cancel()
        scanningHints = false
        showRemnants = app.url == nil
        if app.url == nil {
            let info = owner(app)
            remnantNames[app.id] = info
            activeApp = app.bundleID == appID ? .bartender : AppTarget(name:info.title,bundleID:app.bundleID,url:nil,version:nil)
        } else { activeApp = app }
        awaitingFinder = false
        resetOK = false
        picked = []
        chosenTraces = []
        expanded = Set(Kind.allCases)
        snapshot.scan = Scan()
        page = .files
        ready = false
        reload()
    }

    func askToQuit() {
        guard let app = activeApp, let path = app.url?.path, busy == nil else { return }
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID)
            .filter { $0.bundleURL?.resolvingSymlinksInPath().path == path && $0.processIdentifier != getpid() }
        guard !instances.isEmpty else {
            show("请检查后台进程", "主程序已退出或路径发生变化。如果还有辅助进程，请先退出它们，再重新扫描。")
            reload()
            return
        }
        let requests = instances.map { $0.terminate() }
        guard requests.allSatisfy({ $0 }) else {
            show("请手动退出应用", "请保存文稿并退出“\(appTitle)”，然后点重新扫描。")
            return
        }
        Task {
            for _ in 0..<30 {
                if instances.allSatisfy(\.isTerminated) { break }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            if activeApp == app && busy == nil { reload() }
        }
    }
    let browser = FolderBrowser()

    init(batchService: BatchUninstall = BatchUninstall(), slimService: SlimService = SlimService(),
         remnantService: RemnantBatch = RemnantBatch(),
         batchRecycle: @escaping @Sendable ([URL]) async -> ([URL: URL], Error?) = { urls in await Model.recycle(urls) }) {
        self.remnantService = remnantService
        self.slimService = slimService
        self.batchService = batchService
        self.batchRecycle = batchRecycle
        browser.onBranch = { [weak self] in
            if self?.nextPages.isEmpty == false { self?.nextPages.removeAll() }
        }
        browser.onMoving = { [weak self] moving in
            self?.busy = moving ? "正在核对并移到废纸篓…" : nil
            if !moving {
                if self?.activeApp == nil { self?.loadLibrary(remeasure: true) }
                else { self?.reload() }
            }
        }
    }

    func inspectFolder(_ item: Item) {
        guard item.identity.directory, busy == nil else { return }
        if item.isContainer {
            let panel = NSAlert()
            panel.messageText = "分析受保护的文件夹？"
            panel.informativeText = "需要读取所选目录下的文件名与大小。macOS 可能提示访问其他应用的数据，可随时取消。"
            panel.addButton(withTitle: "取消")
            panel.addButton(withTitle: "继续分析")
            guard panel.runModal() == .alertSecondButtonReturn else { return }
        }
        do {
            _ = try vault.catalog.verify(item.url, key: item.id, against: item.identity)
            analyze(item.url)
        } catch { show("请重新扫描", error.localizedDescription, warning: true) }
    }
    func analyze(_ url: URL) {
        guard busy == nil, batchPhase == nil, browser.document == nil, !browser.reviewing else { return }
        let fromPicker = page == .analysis
        navigate(.analysis)
        browser.start(url, fromPicker: fromPicker)
    }

    @Published var page = Page.overview
    @Published var snapshot = Snapshot(scan: Scan(), backups: [])
    @Published var picked: Set<String> = []
    @Published var chosenTraces: Set<String> = []
    @Published var expanded: Set<Kind> = []
    @Published var busy: String?
    @Published var registrationCache = RegistrationCache.unchecked
    var registration: Registration { registrationCache.status(for: activeApp?.bundleID) }
    @Published var resetOK = false
    @Published var ready = false
    private var awaitingFinder = false
    var scan: Scan { snapshot.scan }
    var hasApp: Bool { scan.items.contains { $0.kind == .app } }
    var chosen: [Item] { scan.items.filter { picked.contains($0.id) } }
    var containers: [Item] { scan.items.filter(\.isContainer) }
    var selectedContainers: [Item] { chosen.filter(\.isContainer) }
    var traces: [Trace] { scan.traces.filter { chosenTraces.contains($0.id) } }
    var locked: Bool { busy != nil || scan.incompatible || !ready }
    var canCleanFiles: Bool {
        activeApp != nil && !locked && !picked.isEmpty && scan.items.allSatisfy { $0.kind != .app || picked.contains($0.id) }
    }
    func change(_ ids: Set<String>, traces: Bool = false) {
        var selected = traces ? chosenTraces : picked
        if ids.isSubset(of: selected) { selected.subtract(ids) } else { selected.formUnion(ids) }
        if traces { chosenTraces = selected } else { picked = selected }
    }
    func count(_ p: Page) -> Int {
        switch p {
        case .files: return scan.items.count
        case .analysis, .slim, .overview: return 0
        case .remnants: return remnants.count
        case .diagnostics: return diagnostics.count
        case .system: return 0
        case .traces: return scan.traces.count
        case .backups: return snapshot.backups.count
        }
    }
    func reload() {
        guard busy == nil else { return }
        if activeApp == nil { loadLibrary(remeasure: true); return }
        busy = "正在扫描…"
        let v = vault, target = activeApp
        Task {
            let (value,badge) = await Task.detached(priority: .userInitiated) {
                (Snapshot.read(v), target.flatMap { RemnantIcons.badge(for:$0) })
            }.value
            if let badge,let target { remember([target.bundleID.lowercased():badge]) }
            apply(value)
        }
    }
    func revealContainers() {
        let selection = selectedContainers
        guard !locked && !hasApp && !selection.isEmpty else { return }
        do {
            let urls = try vault.checkedContainers(selection)
            awaitingFinder = true
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        } catch { show("无法选中容器", CleanupDiagnosis.explain(error), warning: true) }
    }

    func returnedFromFinder() {
        if activeApp == nil {
            runningIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            refreshActivity()
        }
        guard awaitingFinder, busy == nil else { return }
        awaitingFinder = false
        let selection = picked
        let traces = chosenTraces
        let v = vault
        busy = "正在核对容器…"
        Task {
            let snapshot = await Task.detached(priority: .userInitiated) { Snapshot.read(v) }.value
            apply(snapshot)
            picked = snapshot.scan.incompatible ? [] : selection.intersection(snapshot.scan.items.map(\.id))
            chosenTraces = traces.intersection(snapshot.scan.traces.map(\.id))
        }
    }

    static func recycle(_ urls: [URL]) async -> ([URL: URL], Error?) {
        await withCheckedContinuation { continuation in
            NSWorkspace.shared.recycle(urls) { moved, failure in
                continuation.resume(returning: (moved, failure))
            }
        }
    }

    // Only the dedicated button in SystemList may trigger a macOS prompt.
    // Switching apps simply looks up the new bundle ID in the session result.
    func checkRegistration(refresh: Bool) {
        guard page == .system, busy == nil, batchPhase == nil,
              registrationCache.begin(refresh: refresh) else { return }
        Task {
            registrationCache = await Task.detached(priority: .utility) { RegistrationCache.read() }.value
        }
    }
    func apply(_ snapshot: Snapshot) {
        self.snapshot = snapshot
        if let app = activeApp {
            recordIssues(snapshot.scan.issues, subject: app.name, app: app)
            if let warning = snapshot.scan.warning { recordIssues([warning], subject: app.name, app: app) }
        }
        // Only the exact program selected in the application list is preselected.
        // Residual data and other copies always require a separate decision.
        if let url = activeApp?.url, !snapshot.scan.incompatible {
            picked = Set(snapshot.scan.items.filter { $0.kind == .app && $0.url.path == url.path }.map(\.id))
        } else { picked = [] }
        chosenTraces = []
        ready = true
        busy = nil
    }
    func show(_ title: String, _ text: String, warning: Bool = false, next: Page? = nil) {
        let alert = NSAlert()
        alert.alertStyle = warning ? .warning : .informational
        alert.messageText = title
        let help = warning ? CleanupDiagnosis.advice(for: text) : nil
        alert.informativeText = String(text.prefix(1400)) + (help.map { "\n\n" + $0 } ?? "")
        alert.addButton(withTitle: "好")
        if let next { alert.addButton(withTitle: "查看" + next.rawValue) }
        if alert.runModal() == .alertSecondButtonReturn, let next { navigate(next) }
    }
    private func confirm(_ title: String, _ text: String, _ button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.alertStyle = .warning
        alert.addButton(withTitle: "取消").keyEquivalent = "\r"
        alert.addButton(withTitle: button).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func perform(_ status: String, title: @escaping (Int) -> String, note: String,
                         next: Page? = nil, permission: Bool = false, partialNext: Page? = .backups,
                         _ action: @escaping @Sendable (Vault) async throws -> Outcome) {
        guard busy == nil else { return }
        busy = status
        let previousSelection = picked
        let hasTarget = activeApp != nil
        libraryTicket = UUID()
        listing = false
        let v = vault
        Task {
            let (result, snapshot) = await Task.detached(priority: .userInitiated) {
                let report: Result<Outcome, Error>
                do { report = .success(try await action(v)) } catch { report = .failure(error) }
                return (report, Snapshot.read(v, files: hasTarget))
            }.value
            apply(snapshot)
            if page == .files {
                picked = scan.incompatible ? [] : previousSelection.intersection(scan.items.map(\.id))
            }
            if !hasTarget { loadLibrary(remeasure:true) }
            switch result {
            case .success(let report):
                if report.done > 0 {
                    stopMeasuring()
                    relatedSizes = [:]
                }
                if permission { resetOK = true }
                if report.errors.isEmpty {
                    show(title(report.done), note, next: next)
                } else {
                    recordIssues(report.errors, subject: activeApp?.name ?? status, app: activeApp)
                    show("成功处理 \(report.done) 项，部分操作未完成", report.errors.joined(separator: "\n\n"), warning: true, next: partialNext ?? .diagnostics)
                }
            case .failure(let error):
                let message = CleanupDiagnosis.explain(error)
                recordIssues([message], subject: activeApp?.name ?? status, app: activeApp)
                show("操作未完成", message, warning: true, next: .diagnostics)
            }
        }
    }

    private func selectionNote(_ files: [Item]) -> String {
        let paths = files.prefix(6).map(\.display).joined(separator: "\n")
        let more = files.count > 6 ? "\n另有 \(files.count - 6) 项，详见勾选列表。" : ""
        let caution = files.contains { $0.kind != .app }
            ? "\n\n所选数据可能包含账户、文稿和偏好设置，请确认没有其他版本在使用。" : ""
        return "“\(appTitle)” · \(activeApp?.bundleID ?? "")\n\(paths)\(more)\(caution)\n\n"
    }

    func trashSelectedFiles() {
        let files = chosen
        var extra = selectionNote(files)
        if !selectedContainers.isEmpty {
            extra += "其中 \(selectedContainers.count) 项是受保护容器。将交给 macOS 处理，系统可能请求确认。也可以取消后点“在访达中选中”手动操作。\n\n"
        }
        guard canCleanFiles, confirm("将选中的 \(files.count) 项移至废纸篓？",
            extra + "不会创建备份或清空废纸篓。系统权限和历史记录不受影响。",
            "移至废纸篓") else { return }
        perform("正在移至废纸篓…", title: { "已将 \($0) 项移至废纸篓" },
                note: "未创建备份。可在废纸篓中查看已移走的文件。权限和登录项可在“系统设置”中单独处理。",
                next: .system, partialNext: nil) { vault in
            try await vault.trashWithFinder(files) { urls in await Model.recycle(urls) }
        }
    }

    func cleanFiles() {
        let files = chosen
        var extra = selectionNote(files)
        if !selectedContainers.isEmpty {
            extra += "所选容器受系统保护，备份可能请求访问其他 App 数据，或被拒绝。若不希望请求权限，可取消后在访达中选中这些容器。\n\n"
        }
        guard canBackUp, canCleanFiles, confirm("清理选中的 \(files.count) 项文件？",
            extra + "所选内容将移到本机备份区，可在“恢复备份”中还原。系统权限和历史记录保持不变。",
            "备份并清理") else { return }
        perform("正在备份并清理…", title: { "已移走 \($0) 项文件" },
                note: "已保存本地备份。可在“系统设置”里继续处理残留权限和登录项，再到“恢复备份”中还原或移走备份。",
                next: .system) { try $0.clean(files, []) }
    }
    func cleanTraces() {
        let values = traces
        let legacy = values.contains(where: \.legacy) ? "\n\n所选内容包括 Bartender 4 的旧记录。" : ""
        guard special, !locked, !hasApp, !values.isEmpty, confirm("清理 \(values.count) 条系统历史记录？",
            "请先退出“系统设置”。只备份和移除所选的 Bartender 记录。macOS 可能重新生成缓存。隐私授权和后台登记将保留。" + legacy,
            "备份并清理") else { return }
        perform("正在处理历史记录…", title: { "已清理 \($0) 条记录" }, note: "备份已保存，可在“恢复备份”中还原。", next: .backups) {
            try $0.clean([], values)
        }
    }
    func reset() {
        guard special, !locked, !hasApp, confirm("重置 Bartender 的全部隐私权限？",
            "只重置当前账户下 \(appID) 的隐私决定，包括辅助功能和录屏。使用此标识的旧版本也会受影响。此操作无法撤销，重装后需要重新授权。\n\n此操作不会移除登录项或菜单栏记录。",
            "重置权限") else { return }
        resetOK = false
        perform("正在重置 Bartender 权限…", title: { _ in "系统已接受权限重置" },
                note: "请退出并重新打开“系统设置”，检查辅助功能和录屏等列表。如果仍能看到该行，请按页面提示手动移除。",
                permission: true) { _ in try resetPrivacy(); return Outcome() }
    }

    func restore(_ b: Backup) {
        guard busy == nil, confirm("还原“\(b.ownerName)”的备份？", b.summary + " 将恢复到原位置。同名冲突会跳过，未还原的内容继续保留在备份中。", "还原") else { return }
        perform("正在恢复…", title: { "已还原 \($0) 项" }, note: "已重新扫描原位置。隐私权限需要另外授权。") { try $0.restore(b) }
    }
    func trash(_ b: Backup) {
        guard confirm("将“\(b.ownerName)”的备份移至废纸篓？", b.summary + " 将不再出现在恢复列表中。不会清空废纸篓。", "移至废纸篓") else { return }
        perform("正在移动备份…", title: { _ in "备份已移至废纸篓" }, note: "清空废纸篓后，这份备份将无法恢复。") {
            try $0.trash(b)
            return Outcome()
        }
    }
    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    func open(_ panel: Panel) {
        if let u = URL(string: "x-apple.systempreferences:" + panel.url), NSWorkspace.shared.open(u) { return }
        show("请手动打开系统设置", "系统设置 → " + panel.path)
    }
    func revealTrash() {
        guard let u = URL(string: "trash://"), NSWorkspace.shared.open(u) else {
            show("请打开废纸篓", "点按程序坞中的废纸篓，查找移走的应用和文件。")
            return
        }
    }
}
