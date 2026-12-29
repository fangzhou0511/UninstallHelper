import Foundation

enum LibraryColumns: String, CaseIterable {
    case activity = "使用情况"
    case storage = "空间占用"
}

enum AppInactivity: String, CaseIterable {
    case all = "全部应用"
    case month = "30 天未打开"
    case quarter = "90 天未打开"
    case halfYear = "180 天未打开"
    case year = "365 天未打开"
    case missing = "无打开记录"

    private var days: Int {
        switch self {
        case .month: return 30
        case .quarter: return 90
        case .halfYear: return 180
        case .year: return 365
        case .all, .missing: return 0
        }
    }

    func filtered(_ apps: [AppTarget], usage: [String: AppActivity], runningIDs: Set<String>,
                  now: Date = Date(), calendar: Calendar = .current) -> [AppTarget] {
        guard self != .all else { return apps }
        let running = Set(runningIDs.map { $0.lowercased() })
        let cutoff = calendar.date(byAdding: .day, value: -days, to: now) ?? .distantPast
        return apps.filter { app in
            let opened = usage[app.id]?.lastOpened
            if self == .missing { return opened == nil }
            // Missing data and apps still running cannot establish inactivity.
            guard let opened, !running.contains(app.bundleID.lowercased()) else { return false }
            return opened <= cutoff
        }
    }
}

enum AppOrder: String, CaseIterable {
    case name, reverseName, largest, smallest
    case oldestOpen, latestOpen, fewestUses, mostUses, leastFrequent, mostFrequent

    var bySize: Bool { self == .largest || self == .smallest }
    var byName: Bool { self == .name || self == .reverseName }
    var byDate: Bool { self == .oldestOpen || self == .latestOpen }
    var byCount: Bool { self == .fewestUses || self == .mostUses }
    var byFrequency: Bool { self == .leastFrequent || self == .mostFrequent }
    var ascending: Bool {
        switch self {
        case .name, .smallest, .oldestOpen, .fewestUses, .leastFrequent: return true
        default: return false
        }
    }

    private func before<T: Comparable>(_ a: T?, _ b: T?) -> Bool? {
        switch (a, b) {
        case (let a?, let b?) where a != b: return ascending ? a < b : a > b
        case (_?, nil): return true
        case (nil, _?): return false
        default: return nil
        }
    }

    func sorted(_ apps: [AppTarget], sizes: [String: Int64], usage: [String: AppActivity] = [:]) -> [AppTarget] {
        apps.sorted { left, right in
            let decision: Bool?
            switch self {
            case .name, .reverseName: decision = nil
            case .largest, .smallest: decision = before(sizes[left.id], sizes[right.id])
            case .oldestOpen, .latestOpen:
                decision = before(usage[left.id]?.lastOpened, usage[right.id]?.lastOpened)
            case .fewestUses, .mostUses:
                decision = before(usage[left.id]?.count, usage[right.id]?.count)
            case .leastFrequent, .mostFrequent:
                let a = usage[left.id], b = usage[right.id]
                decision = before(a?.activeDays, b?.activeDays) ??
                    (a?.activeDays == nil ? nil : before(a?.lastOpened, b?.lastOpened))
            }
            if let decision { return decision }
            let order = left.name.localizedStandardCompare(right.name)
            if order == .orderedSame { return left.id < right.id }
            return self == .reverseName ? order == .orderedDescending : order == .orderedAscending
        }
    }
}

struct AppSpaceTotal: Equatable {
    var bytes: Int64 = 0
    var unknown = 0

    init(_ ids: Set<String>, sizes: [String: Int64]) {
        for id in ids {
            if let bytes = sizes[id] { self.bytes += min(Int64.max - self.bytes, max(0, bytes)) }
            else { unknown += 1 }
        }
    }
}

struct AppMeasurement: Sendable {
    let id: String
    let space: AppFootprint?

    // A bounded queue avoids opening every bundle at once. Coalesce UI updates
    // for lots of small apps, but publish the first measurement immediately.
    static func collect(_ apps: [AppTarget],
                        measure: @escaping @Sendable (URL) throws -> AppFootprint = { try AppFootprint.measure($0) },
                        deliver: @escaping @Sendable ([AppMeasurement]) async -> Void) async {
        await withTaskGroup(of: AppMeasurement.self) { group in
            var queue = apps.makeIterator()
            func enqueue(_ app: AppTarget) {
                group.addTask {
                    let space = app.url.flatMap { url in try? measure(url) }
                    return AppMeasurement(id: app.id, space: space)
                }
            }
            for _ in 0..<3 {
                if let app = queue.next(), !Task.isCancelled { enqueue(app) }
            }
            var recent = [AppMeasurement]()
            var last: ContinuousClock.Instant?
            while let result = await group.next() {
                if Task.isCancelled { group.cancelAll(); return }
                if let another = queue.next() { enqueue(another) }
                recent.append(result)
                if last.map({ ContinuousClock.now - $0 > .milliseconds(130) }) ?? true {
                    await deliver(recent)
                    recent.removeAll(keepingCapacity: true)
                    last = .now
                }
            }
            if !Task.isCancelled && !recent.isEmpty { await deliver(recent) }
        }
    }
}
