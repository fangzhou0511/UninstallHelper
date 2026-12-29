import Foundation

/// Synthetic metadata only. No scan or file access is needed.
@main struct FolderAdviceTests {
    private static func entry(_ path: String, _ kind: FileKind = .other, folder: Bool = false,
                              package: Bool = false, skipped: Int = 0) -> FolderEntry {
        FolderEntry(id: 0, parent: nil, url: URL(fileURLWithPath: "/Example/\(path)", isDirectory: folder),
                    children: [], isFolder: folder, isPackage: package, kind: kind, bytes: 0, allocated: 0,
                    files: folder ? 0 : 1, folders: 0, modified: nil, hidden: path.hasPrefix("."), skipped: skipped)
    }

    private static func check(_ text: String, _ fragment: String, limit: Int = 55) {
        precondition(!text.isEmpty && text.count <= limit, "Unexpected length: \(text)")
        precondition(fragment.isEmpty || text.contains(fragment), "Missing \(fragment): \(text)")
        precondition(!text.contains("放心删除") && !text.contains("可以直接删除"))
    }

    static func main() {
        let root = entry("Folder", folder: true)
        let partial = entry("Partial", folder: true, skipped: 1)
        func summary(_ children: [FolderEntry], _ counts: [FileKind: Int] = [:]) -> String {
            FolderAdvice.summary(root, children: children, counts: counts)
        }
        check(summary([]), "没有发现")
        check(FolderAdvice.summary(partial, children: [], counts: [:]), "无法确认")
        check(FolderAdvice.summary(partial, children: [], counts: [.document: 8]), "文稿")
        check(summary([entry("Empty", folder: true)]), "子项")
        check(summary([entry(".git", folder: true)], [.code: 24]), "Git")
        check(summary([entry("Package.swift")], [.code: 31]), "31")
        check(summary([entry("Demo.xcodeproj", folder: true)]), "项目")
        check(summary([entry("node_modules", folder: true)]), "依赖")
        check(summary([entry("Inventory.sqlite")], [.data: 1]), "数据库")
        check(summary([entry("options.plist")], [.data: 1]), "配置")
        check(summary([entry("Sample.APP", folder: true, package: true)]), "应用程序包")
        check(summary([entry("ABC.photoslibrary", folder: true, package: true)]), "图库")
        check(summary([entry("Info.plist"), entry("MacOS", folder: true)]), "应用程序包")
        check(summary([entry(".git"), entry(".env.production")]), "密钥")
        check(summary([entry("身份证副本.pdf", .document)]), "证件")
        let media = summary([entry("private-name", folder: true)], [.image: 43, .video: 12, .cache: 1])
        check(media, "43 张图片")
        check(media, "12 个视频")
        precondition(!media.contains("private-name"))
        for (path, expected) in [
            ("Library/Containers/com.example.app", "沙盒"), ("Library/Group Containers/ABC", "共享"),
            ("Library/Application Support/Example", "支持"), ("Library/CloudStorage/Drive", "同步"),
            ("Library/Application Support/MobileSync/Backup/1", "备份"),
            ("Library/Caches/com.example.app", "缓存"), ("Library/Keychains", "密钥"),
            ("A.photoslibrary", "图库"), ("A.app", "应用程序包"), ("App.app/Contents/Resources", "内部"),
            (".git/objects", "Git"), (".ssh", "密钥"), ("node_modules", "依赖")
        ] {
            let dir = entry(path, folder: true, skipped: 1)
            check(FolderAdvice.item(dir), expected, limit: 65)
            check(FolderAdvice.summary(dir, children: [], counts: [:]), expected)
        }
        for (file, expected) in [
            ("id_ed25519", "密钥"), ("backup.pem", "密钥"), (".env.local", "密钥"),
            ("catalog.sqlite-wal", "数据库"), ("cache.db", "数据库"), ("settings.plist", "设置"),
            ("Package.swift", "依赖"), ("install.pkg", "安装包"), ("File.dmg", "映像"),
            ("something.ips", "报告"), ("old.bak", "备份"), (".DS_Store", "访达"), (".unknown", "隐藏")
        ] {
            check(FolderAdvice.item(entry(file)), expected, limit: 65)
        }
        for kind in FileKind.allCases {
            check(FolderAdvice.item(entry("someFile", kind)), "", limit: 65)
            check(summary([], [kind: 12345]), "12345")
        }
        print("FolderAdvice tests passed")
    }
}
