import Foundation
import CoreFoundation

/// One optional historical reference. The backup stores only a closed identifier and
/// a flag, index or byte count. A decoded record can never supply a domain or path.
struct Trace: Codable, Identifiable, Equatable, Sendable {
    private static let bundle = "com.surteesstudios.Bartender"
    private static let plugin = bundle + ".BartenderQuickLookExtension"
    private static let appPath = "/Applications/Bartender 5.app/"

    private enum Field: String, Codable, CaseIterable, Sendable {
        case app5, executable5, bundleID, quickLook, spotlight, storage, app4, executable4

        var domain: String {
            switch self {
            case .quickLook: return "com.apple.preferences.extensions.QuickLook"
            case .spotlight: return "com.apple.corespotlightui"
            case .storage: return "com.apple.settings.storage"
            default: return "com.apple.universalaccessAuthWarning"
            }
        }

        var key: String {
            switch self {
            case .app5: return "3::/Applications/Bartender 5.app"
            case .executable5: return "3::/Applications/Bartender 5.app/Contents/MacOS/Bartender 5"
            case .app4: return "3::/Applications/Bartender 4.app"
            case .executable4: return "3::/Applications/Bartender 4.app/Contents/MacOS/Bartender 4"
            case .bundleID: return "3::" + Trace.bundle
            case .quickLook: return "displayOrder"
            case .spotlight: return "CSReceiverBundleIdentifierState"
            case .storage: return "AppsSizer"
            }
        }

        var host: CFString {
            self == .storage ? kCFPreferencesCurrentHost : kCFPreferencesAnyHost
        }
    }

    private let field: Field
    private let value: Int64

    var id: String { "trace." + field.rawValue }
    var title: String {
        switch field {
        case .app5: return "辅助功能提示 · Bartender 5"
        case .executable5: return "辅助功能提示 · 5 版主程序"
        case .app4: return "辅助功能提示 · Bartender 4"
        case .executable4: return "辅助功能提示 · 4 版主程序"
        case .bundleID: return "辅助功能提示 · 应用标识"
        case .quickLook: return "快速查看扩展顺序"
        case .spotlight: return "聚焦应用状态"
        case .storage: return "储存空间统计缓存"
        }
    }
    var detail: String {
        switch field {
        case .quickLook: return field.key + " → " + Self.plugin
        case .spotlight: return field.key + " → " + Self.bundle
        case .storage: return "AppsSizer.ItemSizes → " + Self.appPath
        default: return field.key
        }
    }

    private enum Failure: LocalizedError {
        case conflict, inaccessible, verify
        var errorDescription: String? {
            switch self {
            case .conflict: return "记录已变化或与现有值冲突，已跳过。请重新扫描。"
            case .inaccessible: return "系统不允许读取或更新此设置。请关闭系统设置后重试。"
            case .verify: return "无法确认系统是否已保存更改。请保留备份并重新扫描。"
            }
        }
    }

    private init(field: Field, value: Int64) {
        self.field = field
        self.value = value
    }

    private enum CodingKeys: CodingKey { case field, value }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let field = try container.decode(Field.self, forKey: .field)
        let value = try container.decode(Int64.self, forKey: .value)
        let valid: Bool
        switch field {
        case .quickLook: valid = (0..<100_000).contains(value)
        case .storage: valid = value >= 0
        default: valid = value == 0 || value == 1
        }
        guard valid else {
            throw DecodingError.dataCorruptedError(forKey: .value, in: container, debugDescription: "历史记录备份无效。")
        }
        self.init(field: field, value: value)
    }

    // Keep booleans distinct from numeric 0 and 1. Skip unexpected property-list types.
    private static func flag(_ object: Any?) -> Int64? {
        guard let n = object as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.int64Value
    }

    private static func snapshot(_ field: Field, _ raw: Any?) -> Trace? {
        let value: Int64?
        switch field {
        case .quickLook:
            guard let order = raw as? [String], let i = order.firstIndex(of: plugin),
                  i < 100_000, i == order.lastIndex(of: plugin) else { return nil }
            value = Int64(i)
        case .spotlight:
            value = flag((raw as? [String: Any])?[bundle])
        case .storage:
            guard let root = raw as? [String: Any], let items = root["ItemSizes"] as? [String: Any],
                  let bytes = items[appPath] as? NSNumber,
                  CFGetTypeID(bytes) == CFNumberGetTypeID(), !CFNumberIsFloatType(bytes),
                  bytes.int64Value >= 0 else { return nil }
            value = bytes.int64Value
        default: value = flag(raw)
        }
        return value.map { Trace(field: field, value: $0) }
    }

    static func scan() -> [Trace] {
        Field.allCases.compactMap { field in
            guard let raw = try? read(field) else { return nil }
            return snapshot(field, raw)
        }
    }

    func remove() throws { try change(restoring: false) }
    func restore() throws { try change(restoring: true) }

    // Merge into the latest collection. Never restore another application's data
    // from a backup and never recreate a missing shared collection.
    private func change(restoring: Bool) throws {
        let old = try Self.read(field)
        if !restoring, Self.snapshot(field, old) != self { throw Failure.conflict }
        let updated: Any?
        switch field {
        case .quickLook:
            guard var order = old as? [String] else { throw Failure.conflict }
            if restoring {
                guard !order.contains(Self.plugin), value <= order.count else { throw Failure.conflict }
                order.insert(Self.plugin, at: Int(value))
            } else {
                order.remove(at: Int(value))
            }
            updated = order
        case .spotlight:
            guard var states = old as? [String: Any],
                  !restoring || states[Self.bundle] == nil else { throw Failure.conflict }
            states[Self.bundle] = restoring ? NSNumber(value: value != 0) : nil
            updated = states
        case .storage:
            guard var root = old as? [String: Any], var items = root["ItemSizes"] as? [String: Any],
                  !restoring || items[Self.appPath] == nil else { throw Failure.conflict }
            items[Self.appPath] = restoring ? NSNumber(value: value) : nil
            root["ItemSizes"] = items
            updated = root
        default:
            guard !restoring || old == nil else { throw Failure.conflict }
            updated = restoring ? NSNumber(value: value != 0) : nil
        }

        // CFPreferences has no atomic compare-and-set. Narrow the race by checking
        // the complete shared key immediately before writing, then verify the result.
        guard Self.equal(old, try Self.read(field)) else { throw Failure.conflict }
        try Self.write(updated, field)
        guard Self.equal(updated, try Self.read(field)) else { throw Failure.verify }
    }

    private static func equal(_ a: Any?, _ b: Any?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return CFEqual(a as CFTypeRef, b as CFTypeRef)
    }

    #if TRACE_TESTS
    private static func read(_ field: Field) throws -> Any? {
        TraceTestStore.read(field.domain, field.key, field == .storage)
    }
    private static func write(_ updated: Any?, _ field: Field) throws {
        TraceTestStore.write(updated, field.domain, field.key, field == .storage)
    }
    #else
    private static func read(_ field: Field) throws -> Any? {
        let domain = field.domain as CFString
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, field.host) else {
            throw Failure.inaccessible
        }
        return CFPreferencesCopyValue(field.key as CFString, domain, kCFPreferencesCurrentUser, field.host)
    }
    private static func write(_ updated: Any?, _ field: Field) throws {
        let domain = field.domain as CFString
        CFPreferencesSetValue(field.key as CFString, updated as CFPropertyList?,
                              domain, kCFPreferencesCurrentUser, field.host)
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, field.host) else {
            throw Failure.verify
        }
    }
    #endif
}
