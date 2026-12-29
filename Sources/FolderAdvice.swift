import Foundation

/// 只根据已有的路径、名称与分类推断用途，不再访问磁盘或打开文件。
enum FolderAdvice {
    private static let manifests: Set<String> = [
        "package.json", "package.swift", "cargo.toml", "go.mod", "pyproject.toml", "pom.xml",
        "build.gradle", "build.gradle.kts", "gemfile", "composer.json", "requirements.txt", "cmakelists.txt"
    ]
    private static let dependencies: Set<String> = ["node_modules", ".venv", "pods", "site-packages", ".pnpm"]
    private static let markers: Set<String> = [
        ".git", "head", "objects", "refs", "info.plist", "macos"
    ]
    private static let libraries: Set<String> = ["photoslibrary", "photolibrary", "aplibrary"]
    private static let credentials: Set<String> = [
        ".ssh", ".gnupg", ".aws", ".env", ".netrc", ".npmrc", "wallet.dat", "credentials",
        "credentials.json", "secrets.json", "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa",
        "authorized_keys", "passwords.csv", "passwords.txt", "login.keychain-db"
    ]
    private static let privateExtensions: Set<String> = [
        "keychain", "keychain-db", "kdbx", "kdb", "1pux", "p12", "pfx", "pem", "ppk", "keystore"
    ]

    private static func sensitive(_ name: String, _ ext: String) -> Bool {
        credentials.contains(name) || privateExtensions.contains(ext) || name.hasPrefix(".env.")
            || name.contains("密码") || name.contains("私钥") || name.contains("助记词")
    }

    private static func personalFile(_ name: String) -> Bool {
        name.contains("身份证") || name.contains("护照") || name.contains("银行卡") || name.contains("病历")
    }

    private static func package(_ ext: String) -> String? {
        if libraries.contains(ext) { return "照片图库可能保存原片、相册和编辑记录，请先在「照片」中核对。" }
        switch ext {
        case "app": return "应用程序包内含运行所需的程序和资源。请勿单独移除内部文件。"
        case "appex", "plugin", "bundle", "framework", "xpc", "kext":
            return "扩展或支持组件，单独移除可能影响相关功能。"
        case "xcodeproj", "xcworkspace", "playground":
            return "Xcode 工程或工作区，可能包含项目结构、编译配置和源代码。"
        case "logicx", "band", "fcpbundle", "imovielibrary":
            return "音视频工程可能包含原始素材和剪辑记录，请先在制作软件中核对。"
        case "pages", "numbers", "rtfd": return "可能是办公文稿，文字、表格或演示素材可能保存在其中。"
        case "key": return "可能是 Keynote 演示文稿或密钥，先核对来源并确认备份。"
        case "musiclibrary": return "音乐资料库可能保存播放列表和歌曲信息，建议先在「音乐」中核对。"
        case "sparsebundle", "pvm", "vmwarevm", "utm":
            return "磁盘映像或虚拟机可能保存一整套系统及个人文件，请先确认备份。"
        default: return nil
        }
    }

    private static func directory(_ entry: FolderEntry) -> String? {
        let name = entry.url.lastPathComponent.lowercased()
        let ext = entry.url.pathExtension.lowercased()
        let path = entry.url.path.lowercased() + "/"
        if personalFile(name) { return "名称提示可能涉及个人证件、财务或医疗资料，请确认备份。" }
        if path == "/system/" || path.hasPrefix("/system/library/") || path.hasPrefix("/usr/") {
            return "这里可能有系统或命令行工具的运行文件，建议保留。"
        }
        if path.contains("/library/mobile documents/") || path.contains("/library/cloudstorage/") {
            return "这里可能是云盘同步目录。删除可能同步到其他设备，请先核对云端副本。"
        }
        if path.contains("/mobilesync/backup/") || path.contains("/backups.backupdb/") {
            return "可能是设备备份。请确认设备和备份日期，避免丢失恢复所需的文件。"
        }
        if path.contains("/library/keychains/") || path.contains("/.ssh/") ||
            path.contains("/.gnupg/") || sensitive(name, ext) {
            return "可能保存密码、密钥或登录凭据。请先确认有可用的恢复方式。"
        }
        if path.contains("/library/group containers/") {
            return "可能是多个应用或扩展共享的容器，移除可能影响仍在使用的应用。"
        }
        if path.contains("/library/containers/") {
            return "应用沙盒容器可能保存文稿、账户和设置。卸载应用后这些数据也可能保留。"
        }
        // App identifiers may end in ".app" even when the directory is just a container.
        if path.contains("/library/caches/") {
            return "可能是应用缓存。移除后可能要重新下载资源，先确认是否有离线内容。"
        }
        if let detail = package(ext) { return detail }
        if path.contains(".app/contents/") || path.contains(".photoslibrary/") {
            return "位于应用包或照片图库内部，单独移除文件可能导致应用或图库无法打开。"
        }
        if path.contains("/.git/") {
            return "Git 版本记录可能包含尚未推送的提交、分支和暂存的修改。"
        }
        if dependencies.contains(name) {
            return "项目依赖目录。移除后可能需要重新安装依赖才能运行项目。"
        }
        switch name {
        case "caches", "cache", ".cache", "__pycache__", ".pytest_cache":
            return "看起来像缓存目录。部分内容能重新生成，也可能有需要重新下载的离线资源。"
        case "tmp", "temp": return "可能是临时工作目录。应用运行时可能仍在使用，或有未保存的内容。"
        case ".build", "deriveddata", "build", "dist":
            return "可能存放编译结果或发布文件，先确认源码和发布副本还在。"
        case "logs": return "多为运行记录和诊断信息。排查问题时可能需要，也可能涉及隐私。"
        case "preferences", ".config": return "可能存放应用偏好设置，移除后可能需要重新配置。"
        case "backups", "backup", "备份": return "可能是备份目录。删除前请核对原件和其他可用副本。"
        default: break
        }
        if path.contains("/library/application support/") {
            return "应用支持目录可能保存用户资料、数据库和离线内容，请先确认所属应用。"
        }
        if entry.isPackage { return "这是由应用作为整体打开的包，请先用对应应用核对内容。" }
        if entry.kind == .cache { return "可能是缓存或临时数据，先确认是否还有需要的离线内容。" }
        return nil
    }

    static func item(_ entry: FolderEntry) -> String {
        if entry.isFolder {
            let detail = directory(entry)
            if entry.skipped > 0 { return (detail ?? "") + "有项目未检查，请先核对。" }
            if let detail { return detail }
            if entry.files == 0 && entry.folders == 0 && entry.children.isEmpty { return "未发现子项。部分应用会保留空文件夹供以后使用。" }
            return "包含 \(entry.files) 个文件和 \(entry.folders) 个子文件夹，请展开查看用途。"
        }
        let name = entry.url.lastPathComponent.lowercased()
        let ext = entry.url.pathExtension.lowercased()
        if personalFile(name) { return "名称提示可能涉及个人证件、财务或医疗资料，请确认备份。" }
        if sensitive(name, ext) { return "可能含密码、密钥或访问凭据。请先确认备份和账户恢复方式。" }
        if let detail = package(ext) { return detail }
        if manifests.contains(name) { return "可能记录项目依赖和构建方式，移除后项目可能无法运行。" }
        if [".gitignore", ".gitattributes", ".git"].contains(name) { return "Git 版本管理配置，可能决定哪些文件会被提交或忽略。" }
        switch ext {
        case "sqlite", "sqlite3", "db", "db3", "realm", "sql":
            return "可能是数据库或导出文件，里面可能有聊天记录、文稿或业务数据。"
        case "db-wal", "db-shm", "sqlite-wal", "sqlite-shm", "sqlite-journal":
            return "数据库的配套文件，可能记录尚未写回的修改，请勿单独移除。"
        case "plist", "ini", "cfg", "toml", "yaml", "yml", "conf", "json":
            return "可能记录应用设置、账户信息或项目数据，建议先核对所属应用。"
        case "dmg", "iso", "sparseimage":
            return "磁盘映像可以装载为磁盘，可能是安装介质，也可能保存个人文件。"
        case "pkg", "mpkg": return "可能是软件安装包。移除安装包不会卸载已经安装的应用。"
        case "log", "crash", "ips": return "可能是运行日志或崩溃报告，可用于排查问题，也可能含个人信息。"
        case "bak", "backup": return "可能是备份副本，请先确认原件仍可打开。"
        default: break
        }
        if name == ".ds_store" { return "访达用它记录图标位置和文件夹的显示方式。" }
        if entry.isPackage { return "应用或文稿包，建议先用对应应用打开并核对。" }
        switch entry.kind {
        case .image: return "图片、照片或图形素材，可能是原片，也可能被文稿或应用引用。"
        case .video: return "视频或录屏文件，可能是剪辑素材或唯一的成片。"
        case .audio: return "音频文件，可能是音乐、个人录音或项目素材。"
        case .document: return "文稿可能含个人资料或工作成果，建议预览并确认有备份。"
        case .archive: return "压缩归档可能包含多个文件，请先查看内容并确认有其他副本。"
        case .software: return "程序或软件组件，移除可能影响相关应用的运行。"
        case .code: return "可能是源代码或脚本，请确认修改已保存到其他位置。"
        case .data: return "可能是应用保存的数据或配置，请先核对关联的应用。"
        case .cache: return "可能是缓存或临时数据，请确认相关应用已退出且没有未保存的内容。"
        case .other: return entry.hidden ? "隐藏项目可能供系统或应用使用，建议先核对来源。" : "仅凭名称和类型无法判断用途，建议先预览并核对来源。"
        }
    }

    static func summary(_ folder: FolderEntry, children: [FolderEntry], counts: [FileKind: Int]) -> String {
        let partial = folder.skipped > 0
        if let detail = directory(folder) { return detail }
        let total = counts.values.reduce(0, +)
        if children.isEmpty && total == 0 && folder.files == 0 && folder.folders == 0 {
            return partial ? "部分项目未能检查，无法确认文件夹是否为空。" : "没有发现文件或子文件夹。部分应用会保留空目录供以后使用。"
        }
        var names = Set<String>()
        var library = false, application = false, project = false, personal = false
        var hasDependencies = false, hasDatabase = false, hasSettings = false
        for child in children {
            let name = child.url.lastPathComponent.lowercased()
            let ext = name.lastIndex(of: ".").map { String(name[name.index(after: $0)...]) } ?? ""
            if markers.contains(name) { names.insert(name) }
            if manifests.contains(name) { project = true }
            if child.isFolder && dependencies.contains(name) { hasDependencies = true }
            switch ext {
            case "db", "db3", "sqlite", "sqlite3", "realm": hasDatabase = true
            case "plist", "ini", "cfg", "conf": hasSettings = true
            default: break
            }
            if libraries.contains(ext) { library = true }
            if ext == "app" { application = true }
            if ext == "xcodeproj" || ext == "xcworkspace" { project = true }
            if sensitive(name, ext) { return "发现疑似密码或密钥文件，请先确认账户恢复方式和安全备份。" }
            if personalFile(name) { personal = true }
        }
        if personal { return "文件名提示这里可能有个人证件、财务或医疗资料，请先确认备份。" }
        if library { return "包含照片图库，可能保留原片和编辑记录。请先在「照片」中核对。" }
        if application || (names.contains("info.plist") && names.contains("macos")) {
            return "发现应用程序包或其内部组件，移除可能导致应用无法运行。"
        }
        if names.contains(".git") || (names.contains("head") && names.contains("objects") && names.contains("refs")) {
            return "像是 Git 代码仓库，请先确认本地修改和未推送的提交有备份。"
        }
        if project {
            let code = counts[.code, default: 0]
            return "可能是开发项目，" + (code > 0 ? "含 \(code) 个代码文件。" : "") + "请先备份源码和配置。"
        }
        if hasDependencies {
            return "包含项目依赖，可能还保留本地代码。先核对项目是否还在使用。"
        }
        if hasDatabase { return "发现疑似数据库，可能保存账户或业务记录。请先确认所属应用和备份。" }
        if hasSettings && counts[.data, default: 0] * 2 >= total {
            return "看起来主要是应用设置或配置文件。移除后可能需要重新配置。"
        }
        let types: [(FileKind, String)] = [
            (.document, "份文稿"), (.image, "张图片"), (.video, "个视频"), (.audio, "段音频"),
            (.archive, "个归档文件"), (.software, "个软件文件"), (.code, "个代码文件"),
            (.data, "个数据文件"), (.cache, "个缓存文件"), (.other, "个未分类文件")
        ]
        let top = types.filter { counts[$0.0, default: 0] > 0 }
            .sorted { counts[$0.0, default: 0] > counts[$1.0, default: 0] }.prefix(2)
        guard let main = top.first?.0 else {
            return partial ? "部分项目未检查，暂时无法判断内容。" : "有子项，但没有可用的文件分类。请展开子文件夹核对。"
        }
        let list = top.map { "\(counts[$0.0, default: 0]) \($0.1)" }.joined(separator: "、")
        let tip: String
        switch main {
        case .image, .video: tip = "可能有个人原片或创作素材，请确认备份。"
        case .audio: tip = "可能有个人录音或音乐素材，请确认备份。"
        case .document: tip = "可能有个人或工作文稿，请确认备份。"
        case .archive: tip = "可能有打包备份，请先检查压缩包内容。"
        case .software: tip = "请区分安装包与仍在使用的组件。"
        case .code: tip = "请先确认源码和脚本已备份。"
        case .data: tip = "可能含数据库或应用配置，请先核对来源。"
        case .cache: tip = "可能有离线内容，请先核对是否仍需使用。"
        case .other: tip = "仅凭类型难以判断用途，建议展开核对。"
        }
        return "含 " + list + "。" + tip
    }
}
