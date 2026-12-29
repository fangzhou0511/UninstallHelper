import Foundation
import Darwin

/// Synthetic NSError chains only. No shell, file access, or system settings.
@main
struct CleanupDiagnosisTests {
    static func main() {
        let file = URL(fileURLWithPath: "/Test/Applications/Demo.app")
        let container = URL(fileURLWithPath: "/Test/Library/Containers/org.example.demo")
        let group = URL(fileURLWithPath: "/Test/Library/Group Containers/org.example.demo")
        func posix(_ code: Int32) -> NSError {
            NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                    userInfo: [NSLocalizedDescriptionKey: "底层错误"])
        }
        func cocoa(_ code: CocoaError.Code, underlying: NSError? = nil, path: String? = nil) -> NSError {
            var info: [String: Any] = [NSLocalizedDescriptionKey: "文件操作错误"]
            if let path { info[NSFilePathErrorKey] = path }
            if let underlying { info[NSUnderlyingErrorKey] = underlying }
            return NSError(domain: NSCocoaErrorDomain, code: code.rawValue, userInfo: info)
        }
        func expect(_ error: Error, _ phrase: String, _ url: URL = file, privacy: Bool = false,
                    line: Int = #line) {
            let text = CleanupDiagnosis.explain(error, url: url)
            precondition(text.contains(phrase) && text.contains(url.path), "line \(line): \(text)")
            guard let hint = CleanupDiagnosis.advice(for: text) else { fatalError("line \(line): \(text)") }
            precondition(!hint.isEmpty && !hint.contains("完全磁盘") && !hint.contains("全盘"))
            precondition(CleanupDiagnosis.advice(for: text + "\n" + hint) == nil)
            precondition((CleanupDiagnosis.settingsURL(for: text) != nil) == privacy)
        }

        expect(cocoa(.fileWriteNoPermission), "可能", privacy: true)
        expect(cocoa(.fileWriteOutOfSpace), "空间不足")
        expect(cocoa(.fileReadNoSuchFile), "路径")
        expect(cocoa(.fileWriteVolumeReadOnly), "只读")
        expect(cocoa(.fileWriteFileExists), "未覆盖")
        expect(cocoa(.userCancelled, underlying: posix(EPERM)), "已取消")
        expect(CancellationError(), "已取消")
        expect(NSError(domain: NSOSStatusErrorDomain, code: -45), "已锁定")
        expect(NSError(domain: NSOSStatusErrorDomain, code: -60005), "未批准")
        expect(posix(EBUSY), "占用")
        expect(posix(EXDEV), "同一卷")
        expect(posix(EPERM), "受保护的应用容器", container, privacy: true)
        expect(posix(EACCES), "受保护的应用容器", group, privacy: true)
        expect(posix(EROFS), "只读", container)

        let wrapped = cocoa(.fileWriteNoPermission, underlying: cocoa(.fileWriteUnknown, underlying: posix(EROFS)))
        let detail = CleanupDiagnosis.explain(wrapped, url: file)
        precondition(detail.contains("只读") && !detail.contains("拒绝访问"))
        precondition(detail.contains("底层错误") && detail.contains("文件操作错误"))
        precondition(detail.contains(NSCocoaErrorDomain) && detail.contains("NSPOSIXErrorDomain \(EROFS)"))
        precondition(detail.components(separatedBy: "文件操作错误").count == 2)
        let withPath = cocoa(.fileReadNoPermission, underlying: posix(EPERM), path: container.path)
        let protected = CleanupDiagnosis.explain(withPath)
        precondition(protected.contains(container.path) && protected.contains("容器"))

        let unknown = NSError(domain: "test", code: Int(EPERM), userInfo: [NSLocalizedDescriptionKey: "未知故障"])
        let message = CleanupDiagnosis.explain(unknown, url: file)
        precondition(message.contains("未知故障") && !message.contains("拒绝访问"))
        precondition(CleanupDiagnosis.advice(for: message) == nil)
        precondition(CleanupDiagnosis.settingsURL(for: message) == nil)
        for phrase in ["主程序未能移至废纸篓", "所选内容在扫描后发生了变化", "发现另一份可能共用数据的应用", "正在运行", "未能确认以下容器已移走"] {
            precondition(CleanupDiagnosis.advice(for: phrase) != nil)
        }
        print("PASS cleanup diagnosis, nested errors, protected paths, cancellation, retry hints and settings")
    }
}
