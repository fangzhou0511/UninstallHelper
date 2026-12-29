import Foundation

enum UsageColumn: String, CaseIterable {
    case program = "主程序"
    case related = "关联数据"
    case total = "总占用"
}

enum EvidenceFilter: String, CaseIterable {
    case all = "全部"
    case strong = "多处匹配"
    case review = "单处或存疑"
}

enum HintOrder: String, CaseIterable {
    case risk = "清理建议"
    case strength = "匹配程度"
    case size = "占用空间"
    case name = "名称"
}

struct DiskSpace: Sendable {
    let total: Int64
    let free: Int64
    static func read(at home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Self? {
        guard let values = try? home.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let capacity = values.volumeTotalCapacity, capacity > 0, let bytes = values.volumeAvailableCapacity else { return nil }
        return Self(total: Int64(capacity), free: Int64(max(0,min(capacity,bytes))))
    }
}

struct StorageLedger {
    var programs: Int64 = 0
    var cache: Int64 = 0
    var settings: Int64 = 0
    var data: Int64 = 0
    var totals: [String: Int64] = [:]
    var shared = Set<String>()
    var partial = Set<String>()
    var hidden = 0
    var missing: Int { partial.union(unmeasured).count }
    var unmeasured = Set<String>()
    var total: Int64 { [programs, cache, settings, data].reduce(0, Self.add) }

    static func add(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        lhs + min(Int64.max - lhs, max(0, rhs))
    }
    init(_ apps: [AppTarget], sizes: [String: Int64], related: [String:AppStorage]) {
        let copies = Dictionary(grouping: apps, by: { $0.bundleID.lowercased() })
        for app in apps {
            if let bytes = sizes[app.id] { programs = Self.add(programs,bytes) }
            else { unmeasured.insert(app.id) }
            if copies[app.bundleID.lowercased(), default: []].count > 1 {
                shared.insert(app.id)
                partial.insert(app.id)
                totals[app.id] = sizes[app.id]
                continue
            }
            guard let info = related[app.id] else { continue }
            cache = Self.add(cache,info.cache)
            settings = Self.add(settings,info.settings)
            data = Self.add(data,info.data)
            if info.protectedCount > 0 || info.incomplete > 0 { partial.insert(app.id) }
            hidden += info.protectedCount
            if let size = sizes[app.id] { totals[app.id] = Self.add(size,info.related) }
        }
    }
}

struct DiagnosticEntry: Identifiable {
    let id = UUID()
    let date = Date()
    let subject: String
    let message: String
    var app: AppTarget?
}
