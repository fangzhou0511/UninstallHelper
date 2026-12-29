import Foundation
import Darwin

/// Explain a failed operation without probing protected files or requesting access.
/// Keep the system detail in the report and offer the next step separately in the UI.
enum CleanupDiagnosis {
    private enum Cause: String, CaseIterable {
        case cancelled = "操作已取消或未获确认。"
        case locked = "系统报告文件已锁定。"
        case busy = "文件或磁盘可能正被占用。"
        case readOnly = "所在磁盘只读或已写保护。"
        case space = "可用空间不足或已达到磁盘配额。"
        case volume = "源文件与目标位置不在同一卷，无法安全移动。"
        case conflict = "目标位置已有文件，未覆盖。"
        case changed = "文件已找不到，或路径在扫描后发生了变化。"
        case container = "macOS 拒绝访问受保护的应用容器。"
        case permission = "macOS 拒绝访问。可能与文件权限、锁定状态或系统保护有关。"
        case authorization = "系统未批准本次授权。"

        var advice: String {
            switch self {
            case .cancelled:
                return "先核对已经移走的项目。需要继续时，重新扫描并只选择剩余项目。"
            case .locked:
                return "在访达中选中该项，按 ⌘I 查看“已锁定”。仅在确认文件归自己管理时取消锁定。"
            case .busy:
                return "保存文稿，退出使用该文件的应用及其菜单栏助手，再重新扫描。"
            case .readOnly:
                return "在访达中查看磁盘信息。若应用来自安装镜像，请先推出镜像，再检查“应用程序”文件夹。"
            case .space:
                return "检查目标磁盘的可用空间和账户配额，留出空间后重试。"
            case .volume:
                return "重新核对源位置和备份位置。若只需卸载，可选择“移到废纸篓”。"
            case .conflict:
                return "在访达核对同名文件，确认要保留的版本，避免覆盖已有数据。"
            case .changed:
                return "重新扫描并核对路径、版本及文件名。如果文件已移走，无需重复处理。"
            case .container:
                return "可先取消勾选该容器。需要移除时，在访达核对其内容和归属，只选对应子文件夹。系统仍拒绝时请保留。"
            case .permission:
                return "在访达按 ⌘I 核对文件和上级文件夹的“共享与权限”及锁定状态。若系统要求授权，仅确认本次需要的访问。"
            case .authorization:
                return "核对系统授权提示。若设备受管理，请联系管理员确认允许的操作。"
            }
        }
    }

    private static func cause(_ error: NSError) -> Cause? {
        switch error.domain {
        case NSPOSIXErrorDomain:
            guard let code = Int32(exactly: error.code) else { return nil }
            switch code {
            case ECANCELED: return .cancelled
            case EBUSY, ETXTBSY, EWOULDBLOCK: return .busy
            case EROFS: return .readOnly
            case ENOSPC, EDQUOT: return .space
            case EXDEV: return .volume
            case EEXIST, ENOTEMPTY: return .conflict
            case ENOENT, ENOTDIR, ELOOP, ESTALE: return .changed
            case EPERM, EACCES: return .permission
            default: return nil
            }
        case NSCocoaErrorDomain:
            switch CocoaError.Code(rawValue: error.code) {
            case .userCancelled: return .cancelled
            case .fileLocking: return .busy
            case .fileWriteVolumeReadOnly: return .readOnly
            case .fileWriteOutOfSpace: return .space
            case .fileWriteFileExists: return .conflict
            case .fileNoSuchFile, .fileReadNoSuchFile: return .changed
            case .fileReadNoPermission, .fileWriteNoPermission: return .permission
            default: return nil
            }
        case NSOSStatusErrorDomain:
            // Finder's File Manager statuses and Authorization Services errors.
            switch error.code {
            case -128, -60006: return .cancelled
            case -60005: return .authorization
            case -45: return .locked
            case -47: return .busy
            case -44, -46: return .readOnly
            case -54: return .permission
            default: return nil
            }
        default: return nil
        }
    }

    static func explain(_ error: Error, url: URL? = nil) -> String {
        let original = error as NSError
        var chain: [NSError] = []
        var current: NSError? = original
        while let value = current, chain.count < 8, !chain.contains(where: { $0 === value }) {
            chain.append(value)
            current = value.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        let paths = chain.reversed().compactMap { detail -> String? in
            if let path = detail.userInfo[NSFilePathErrorKey] as? String, !path.isEmpty { return path }
            if let file = detail.userInfo[NSURLErrorKey] as? URL, file.isFileURL { return file.path }
            return nil
        }
        let path = paths.first ?? url?.path
        // Cocoa frequently wraps a specific failure in a generic permission error.
        let causes = chain.reversed().compactMap(cause)
        var reason = causes.first(where: { $0 != .permission }) ?? causes.first
        if error is CancellationError || causes.contains(.cancelled) { reason = .cancelled }
        if reason == .permission, let path,
           path.contains("/Library/Containers/") || path.contains("/Library/Group Containers/") {
            reason = .container
        }

        var lines = reason.map { [$0.rawValue] } ?? []
        let system = chain.count > 1 || [NSPOSIXErrorDomain, NSCocoaErrorDomain, NSOSStatusErrorDomain]
            .contains(original.domain)
        for detail in chain {
            let summary = detail.localizedDescription
            if !lines.contains(summary) { lines.append(summary) }
        }
        if system {
            lines.append(chain.map { "\($0.domain) \($0.code)" }.joined(separator: " → "))
        }
        // Retain both the failing path reported by macOS and the requested
        // item if they differ (for example, a file nested inside an app).
        for location in paths + [url?.path].compactMap({ $0 }) {
            if !lines.contains(where: { $0.contains(location) }) { lines.append(location) }
        }
        return lines.joined(separator: "\n")
    }

    /// One actionable suggestion per report, even when several files hit the same restriction.
    static func advice(for message: String) -> String? {
        if let match = Cause.allCases.first(where: { message.contains($0.rawValue) }) {
            return message.contains(match.advice) ? nil : match.advice
        }
        func has(_ words: String...) -> Bool { words.contains { message.contains($0) } }
        if has("共用数据", "共用标识", "另一份", "其他安装") {
            return "先确认要保留的应用副本。其他版本可能仍需使用同一份数据。"
        }
        if has("应用程序未能移走", "未能确认主程序", "主程序未能", "主程序未移走", "无法确认主程序") {
            return "在访达核对主程序的原位置和移入位置。若仍在原处，请退出应用和菜单栏助手后重新扫描。"
        }
        if has("发生变化", "发生了变化", "已更换", "已变化", "找不到", "不符", "文件缺失", "重新出现应用") {
            return Cause.changed.advice
        }
        if has("以下容器", "容器未处理", "受保护的容器", "受保护容器", "受保护的应用容器", "受保护的文件夹") { return Cause.container.advice }
        if has("未确认移至废纸篓", "无法确认移到废纸篓", "未能全部确认") {
            return "核对原位置与废纸篓，再重新扫描剩余项目。"
        }
        if has("已取消") { return Cause.cancelled.advice }
        if has("正在运行", "被占用") { return Cause.busy.advice }
        return nil
    }

    static func settingsURL(for message: String) -> URL? {
        guard message.contains(Cause.permission.rawValue) || message.contains(Cause.container.rawValue) else {
            return nil
        }
        return URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")
    }
}
