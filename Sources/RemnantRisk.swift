import Foundation

enum RemnantRisk: Int, CaseIterable, Sendable {
    case low, review, keep

    var title: String {
        switch self {
        case .low: return "低风险"
        case .review: return "需确认"
        case .keep: return "建议保留"
        }
    }

    var symbol: String {
        switch self {
        case .low: return "checkmark.circle.fill"
        case .review: return "exclamationmark.circle.fill"
        case .keep: return "shield.fill"
        }
    }
}

/// Advisory only. This layer never looks up additional paths or changes the selection.
struct RemnantAdvice: Sendable {
    let risk: RemnantRisk
    let reason: String

    // A mixed group can contain individually removable cache files. Only an
    // evaluated, unprotected owner can pass its identity down to those rows.
    private struct Scope: Sendable {
        let bundle: String
        let verified: Set<String>
        let recognized: Bool
    }
    private var scope: Scope?

    var hasLowRiskCache: Bool {
        guard let scope, scope.recognized else { return false }
        return scope.verified.contains("Library/Caches/" + scope.bundle)
    }

    init(risk: RemnantRisk, reason: String) {
        self.risk = risk
        self.reason = reason
    }

    private static func keep(_ reason: String) -> Self { Self(risk: .keep, reason: reason) }
    private static func review(_ reason: String) -> Self { Self(risk: .review, reason: reason) }
    private static let unverified = keep("无法核对文件归属，请先检查路径和内容。")

    static func assess(_ app: AppTarget, evidence: RemnantEvidence?, recognized: Bool,
                       component: Bool, shared: Bool) -> RemnantAdvice {
        let id = app.bundleID
        guard AppTarget.validID(id) else { return keep("系统或受保护的应用标识，或标识无效，请保留。") }
        guard app.url == nil else { return keep("应用仍有安装位置，这些文件可能还在使用。") }
        if shared || id.lowercased().hasPrefix("group.") {
            return keep("多个应用或版本可能共用这些文件，清理会影响其他副本。")
        }
        if component || evidence?.caution == true {
            return keep("可能是扩展或辅助组件，其他应用可能仍在使用。")
        }
        guard let evidence else { return unverified }
        guard evidence.incomplete == 0, evidence.byPath.values.allSatisfy({ $0 >= 0 }) else {
            return keep("部分位置未能完整读取，请核对权限后重新扫描。")
        }
        // Matching multiple locations confirms neither their contents nor their value.
        // Only assess files represented in the checked path map.
        let paths = Set(evidence.byPath.keys)
        let contents = Set(paths.map { Content($0, bundle: id) })
        guard !contents.isEmpty, !contents.contains(.unknown) else { return unverified }
        let checked = Set(paths.compactMap { $0.split(separator: "/").dropFirst().first.map(String.init) })
        guard evidence.locations.allSatisfy({ checked.contains($0 == "Preferences/ByHost" ? "Preferences" : $0) })
        else { return keep("有位置尚未逐项核对，请展开查看后再决定。") }
        if contents.contains(.shared) { return Content.shared.advice(recognized: false) }

        let summary: Self
        if contents == [.cache, .log] {
            summary = review("请分别核对离线缓存和排查故障需要的日志。")
        } else if let priority = Content.allCases.first(where: contents.contains) {
            let main = priority.advice(recognized: recognized)
            let hint = contents.count > 1 && contents.contains(.cache) && recognized
                ? "可单独勾选缓存。" : ""
            summary = Self(risk: main.risk, reason: main.reason + hint)
        } else { return unverified }
        var result = summary
        result.scope = Scope(bundle: id, verified: paths, recognized: recognized)
        return result
    }

    /// Never re-select a file that the user unchecked, even if it is low risk.
    func lowRiskSubset(_ selected: Set<String>, from items: [Item]) -> Set<String> {
        Set(items.compactMap { file -> String? in
            guard selected.contains(file.id), Self.item(file, owner: self).risk == .low else { return nil }
            return file.id
        })
    }

    static func item(_ item: Item, owner: RemnantAdvice) -> RemnantAdvice {
        guard let scope = owner.scope else { return owner.risk == .low ? unverified : owner }
        guard item.url.isFileURL, item.url.path.hasSuffix("/" + item.id),
              !item.url.pathComponents.contains("..") else { return unverified }
        if item.kind == .group { return Content.shared.advice(recognized: false) }
        if item.kind == .helper || item.kind == .app {
            return keep("应用或辅助组件可能仍需使用，请先核对归属。")
        }
        let content = Content(item.id, bundle: scope.bundle)
        // Network stores are also .cache in the catalog. Never classify from Kind alone.
        if content == .cache || content == .log {
            guard let size = item.bytes, size >= 0 else {
                return keep("文件未能完整统计，请重新扫描后核对。")
            }
            if content == .cache {
                guard scope.verified.contains(item.id), item.kind == .cache, item.identity.directory else {
                    return unverified
                }
            } else {
                // A log is an optional review row outside the initial discovery scan.
                guard item.kind == .report, !item.identity.directory else { return unverified }
            }
        }
        return content.advice(recognized: scope.recognized)
    }

    // Order expresses which consequence to highlight for a mixed selection.
    private enum Content: CaseIterable {
        case shared, container, support, network, scripts, settings, state, logs, cache, log, unknown

        init(_ path: String, bundle id: String) {
            switch path {
            case "Library/Caches/" + id: self = .cache
            case "Library/Logs/" + id + ".log": self = .log
            case "Library/Logs/" + id: self = .logs
            case "Library/Containers/" + id: self = .container
            case "Library/Application Support/" + id: self = .support
            case "Library/Application Scripts/" + id: self = .scripts
            case "Library/Preferences/" + id + ".plist": self = .settings
            case "Library/Saved Application State/" + id + ".savedState": self = .state
            case "Library/WebKit/" + id, "Library/HTTPStorages/" + id,
                 "Library/HTTPStorages/" + id + ".binarycookies",
                 "Library/Cookies/" + id + ".binarycookies": self = .network
            default:
                let prefix = "Library/Preferences/ByHost/" + id + "."
                if path.hasPrefix("Library/Group Containers/") { self = .shared }
                else if path.hasPrefix(prefix), path.hasSuffix(".plist"),
                        UUID(uuidString: String(path.dropFirst(prefix.count).dropLast(6))) != nil { self = .settings }
                else { self = .unknown }
            }
        }

        func advice(recognized: Bool) -> RemnantAdvice {
            switch self {
            case .cache:
                guard recognized else { return .review("尚未确认缓存来源，请先核对归属和离线内容。") }
                return RemnantAdvice(risk: .low, reason: "可能丢失离线缓存，使用时需重新下载。")
            case .log:
                guard recognized else { return .review("尚未确认日志来源，请先核对用途。") }
                return RemnantAdvice(risk: .low, reason: "移除会丢失这份日志，排查故障时请保留。")
            case .logs: return .review("日志目录可能含多份诊断记录，请先核对。")
            case .settings: return .review("重装后可能丢失偏好设置和自定义快捷键。")
            case .state: return .review("清理后可能无法恢复上次打开的窗口和工作状态。")
            case .support: return .keep("应用支持目录可能保存文稿或数据库，请先备份。")
            case .network: return .keep("可能丢失登录状态、网站设置或离线资料。")
            case .container: return .keep("容器可能保存账户、文稿和设置，请先备份。")
            case .scripts: return .keep("可能含自定义脚本，移除会影响自动化操作。")
            case .shared: return .keep("共享容器可能保存多个应用的数据，请保留。")
            case .unknown: return .unverified
            }
        }
    }
}
