import Foundation
import Darwin

enum FileKind: String, CaseIterable, Sendable {
    case image, video, audio, document, archive, software, code, data, cache, other
}

// Retained only in memory. File size and nanosecond timestamps are independent
// of the logical sizes shown in the browser, which are rolled up for folders.
struct FolderStamp: Sendable, Equatable {
    let device: dev_t
    let inode: ino_t
    let generation: UInt32
    let type: mode_t
    let born, modified, changed: Int64
    let size: off_t
    let links: nlink_t

    init(_ value: stat) {
        func nanos(_ time: timespec) -> Int64 {
            Int64(time.tv_sec) &* 1_000_000_000 &+ Int64(time.tv_nsec)
        }
        device = value.st_dev
        inode = value.st_ino
        generation = value.st_gen
        type = value.st_mode & S_IFMT
        born = nanos(value.st_birthtimespec)
        modified = nanos(value.st_mtimespec)
        changed = nanos(value.st_ctimespec)
        size = value.st_size
        links = value.st_nlink
    }

    func sameObject(as value: FolderStamp) -> Bool {
        device == value.device && inode == value.inode && generation == value.generation
            && type == value.type && born == value.born
    }
}

struct FolderEntry: Identifiable, Sendable {
    let id: Int
    let parent: Int?
    let url: URL
    var children: [Int]
    let isFolder: Bool
    let isPackage: Bool
    let kind: FileKind
    var bytes: Int64
    var allocated: Int64
    var files: Int
    var folders: Int
    let modified: Date?
    let hidden: Bool
    var skipped: Int
    var stamp: FolderStamp? = nil
}

struct FolderReport: Sendable {
    let entries: [FolderEntry]
    let issues: [String]
    // Links stay out of the displayed tree. Their own identities are needed to
    // distinguish a safe directory rename from a partially unreadable subtree.
    var symlinks: [Int: [String: FolderStamp]] = [:]
}

private struct ScanFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum FolderScan {
    static func read(_ root: URL, progress: @Sendable (Int) -> Void = { _ in }) throws -> FolderReport {
        try Task.checkCancellation()
        guard root.isFileURL, root.path.hasPrefix("/"), !root.path.utf8.contains(0) else {
            throw ScanFailure("请先选择本机文件夹。")
        }
        // Strip trailing slashes so a link passed as a directory is still a link to FTS.
        var path = root.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        var storage = path.utf8CString
        return try storage.withUnsafeMutableBufferPointer { bytes in
            let options = FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR
            guard let tree = fts_open([bytes.baseAddress, nil], options, nil) else {
                throw ScanFailure("无法打开文件夹，" + reason(errno))
            }
            defer { fts_close(tree) }
            return try walk(tree, progress: progress)
        }
    }

    private static func reason(_ code: Int32) -> String {
        switch code {
        case EPERM, EACCES: return "没有访问权限"
        case ENOENT, ENOTDIR: return "文件夹不存在或已移动"
        case ELOOP: return "遇到循环链接"
        case ENAMETOOLONG: return "路径过长"
        case ENXIO, ENODEV: return "设备已断开"
        case EIO: return "设备读取错误"
        default: return "无法读取元数据（错误码 \(code)）"
        }
    }

    private static func walk(_ tree: UnsafeMutablePointer<FTS>, progress: @Sendable (Int) -> Void) throws -> FolderReport {
        let limit = 300_000
        var entries: [FolderEntry] = []
        var issues: [String] = []
        var device: dev_t?
        var links = Set<ino_t>()
        var symlinks: [Int: [String: FolderStamp]] = [:]
        var projects = Set<Int>()
        var streams = Set<Int>()
        var ambiguous: [Int] = []
        var lastUpdate = DispatchTime.now().uptimeNanoseconds
        var visits = 0

        func skip(_ index: Int, _ path: UnsafePointer<CChar>, _ reason: String) {
            entries[index].skipped += 1
            if issues.count < 40 { issues.append(reason + " · " + String(cString: path)) }
        }

        while true {
            try Task.checkCancellation()
            errno = 0
            guard let record = fts_read(tree) else {
                let error = errno
                if error != 0 {
                    if entries.isEmpty { throw ScanFailure("无法扫描文件夹，" + reason(error)) }
                    entries[0].skipped += 1
                    issues.insert("扫描中断，仅显示已读取的内容。" + reason(error), at: 0)
                }
                break
            }
            let node = record.pointee
            if node.fts_info == FTS_DP { continue }
            visits += 1
            if visits % 64 == 0 {
                let now = DispatchTime.now().uptimeNanoseconds
                if now - lastUpdate >= 100_000_000 {
                    progress(entries.count)
                    lastUpdate = now
                }
            }
            // FTS keeps fts_number for the caller throughout a directory's lifetime.
            // Store index + 1 so zero still means the node hasn't been recorded.
            let root = node.fts_level == 0
            let parent = root ? nil : node.fts_parent.pointee.fts_number - 1
            if let parent, !entries.indices.contains(parent) { throw ScanFailure("目录层级意外变化，请重新扫描。") }
            let folder = node.fts_info == FTS_D
            if !folder && node.fts_info != FTS_F {
                let why: String
                switch Int32(node.fts_info) {
                case FTS_SL, FTS_SLNONE: why = "未跟随符号链接"
                case FTS_DC: why = "跳过循环目录"
                case FTS_ERR, FTS_NS, FTS_DNR: why = reason(node.fts_errno)
                default: why = "已跳过特殊文件"
                }
                guard let parent else { throw ScanFailure("请选择可访问的普通文件夹，" + why + "。") }
                if (node.fts_info == FTS_SL || node.fts_info == FTS_SLNONE),
                   let info = node.fts_statp?.pointee, info.st_mode & S_IFMT == S_IFLNK {
                    let path = URL(fileURLWithFileSystemRepresentation: node.fts_path, isDirectory: false, relativeTo: nil)
                    symlinks[parent, default: [:]][path.lastPathComponent] = FolderStamp(info)
                }
                // FTS can report DNR after announcing a directory in preorder.
                let current = node.fts_number - 1
                skip(entries.indices.contains(current) ? current : parent, node.fts_path, why)
                continue
            }
            if root && !folder { throw ScanFailure("请选择文件夹，不能选择单个文件。") }
            guard let status = node.fts_statp?.pointee else { throw ScanFailure("无法读取文件夹元数据。") }
            if root { device = status.st_dev }
            if let parent, status.st_dev != device {
                skip(parent, node.fts_path, "未跨入其他卷")
                continue
            }
            if entries.count >= limit {
                entries[parent ?? 0].skipped += 1
                issues.insert("已达到 \(limit) 项上限，仅显示部分结果。请单独扫描较小的子目录。", at: 0)
                break
            }
            let index = entries.count
            let url = URL(fileURLWithFileSystemRepresentation: node.fts_path, isDirectory: folder, relativeTo: nil)
            let name = url.lastPathComponent.lowercased()
            let ext = name.lastIndex(of: ".").map { String(name[name.index(after: $0)...]) } ?? ""
            if folder {
                if name == "bdmv" || name == "video_ts" || name == "avchd" { streams.insert(index) }
            } else if let parent {
                switch name {
                case "tsconfig.json", "package.json": projects.insert(parent)
                default:
                    if ext == "m3u8" { streams.insert(parent) }
                    if ext == "ts" || ext == "mts" { ambiguous.append(index) }
                }
            }
            let package = folder && packages.contains(ext)
            let hidden = name.hasPrefix(".") || status.st_flags & UInt32(UF_HIDDEN) != 0
                || (parent.map { entries[$0].hidden } ?? false)
            let kind = classify(name, ext, folder, package, status.st_mode, parent.map { entries[$0].kind })
            let size = folder ? 0 : max(0, status.st_size)
            var allocation: Int64 = 0
            // st_blocks is expressed in 512-byte units, independent of the device's block size.
            // A single volume is scanned, so an inode alone identifies hard links within the walk.
            if size > 0 && (status.st_nlink <= 1 || links.insert(status.st_ino).inserted) {
                allocation = min(Int64.max / 512, max(0, status.st_blocks)) * 512
            }
            let time = status.st_mtimespec
            let modified = Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
            if folder { record.pointee.fts_number = index + 1 }
            if let parent { entries[parent].children.append(index) }
            entries.append(FolderEntry(id: index, parent: parent, url: url, children: [],
                                       isFolder: folder, isPackage: package, kind: kind,
                                       bytes: size, allocated: allocation, files: folder ? 0 : 1,
                                       folders: 0, modified: modified, hidden: hidden, skipped: 0, stamp: FolderStamp(status)))
        }

        guard !entries.isEmpty else { throw ScanFailure("未能打开所选文件夹。") }
        // Project markers can arrive after their source files. Reuse this walk's metadata
        // without probing sibling paths, loading manifests, or opening media streams.
        for (n, index) in ambiguous.enumerated() {
            if n % 512 == 0 { try Task.checkCancellation() }
            let file = entries[index]
            let name = file.url.lastPathComponent.lowercased()
            var folder = file.parent
            var kind = file.kind
            while let current = folder {
                if projects.contains(current) { kind = .code; break }
                if streams.contains(current) { kind = .video }
                folder = entries[current].parent
            }
            if name.hasSuffix(".d.ts") || name.hasSuffix(".d.mts") { kind = .code }
            if file.kind != kind {
                entries[index] = FolderEntry(id: file.id, parent: file.parent, url: file.url,
                                             children: [], isFolder: false, isPackage: false, kind: kind,
                                             bytes: file.bytes, allocated: file.allocated, files: 1,
                                             folders: 0, modified: file.modified, hidden: file.hidden, skipped: 0, stamp: file.stamp)
            }
        }
        // Bottom-up reduction also accounts for open ancestor directories if the walk stopped early.
        for index in entries.indices.reversed() where index > 0 {
            if index % 512 == 0 { try Task.checkCancellation() }
            let child = entries[index]
            guard let parent = child.parent else { continue }
            entries[parent].bytes = min(Int64.max - child.bytes, entries[parent].bytes) + child.bytes
            entries[parent].allocated = min(Int64.max - child.allocated, entries[parent].allocated) + child.allocated
            entries[parent].files += child.files
            entries[parent].folders += child.folders + (child.isFolder ? 1 : 0)
            entries[parent].skipped += child.skipped
        }
        try Task.checkCancellation()
        progress(entries.count)
        try Task.checkCancellation()
        return FolderReport(entries: entries, issues: Array(issues.prefix(40)), symlinks: symlinks)
    }

    private static let packages: Set<String> = [
        "app", "framework", "appex", "bundle", "plugin", "kext", "xpc", "prefpane", "qlgenerator",
        "component", "vst", "vst3", "pkg", "mpkg", "saver", "wdgt", "photoslibrary", "photolibrary",
        "musiclibrary", "imovielibrary", "fcpbundle", "logicx", "band", "pages", "numbers", "key",
        "rtfd", "playground", "xcodeproj", "xcworkspace", "xcassets", "xcframework", "xcarchive",
        "dsym", "xctest", "mlmodelc", "mlpackage", "sparsebundle", "vmwarevm", "pvm", "utm"
    ]
    private static let caches: Set<String> = [
        "caches", "cache", ".cache", "gpucache", "code cache", "cachestorage", "__pycache__",
        ".pytest_cache", ".mypy_cache", "modulecache.noindex", "deriveddata", "webcache", "mediacache"
    ]
    private static let byExtension: [String: FileKind] = {
        let kinds: [(FileKind, String)] = [
            (.image, "jpg jpeg jpe jfif heic heif avif png apng gif webp bmp tiff tif svg svgz ico icns psd ai eps raw cr2 cr3 nef raf arw dng orf rw2 jp2 jxl exr sketch"),
            (.video, "mov mp4 m4v mkv avi webm mpg mpeg wmv flv m2ts mts m3u8 3gp 3g2 ogv vob rmvb mxf prores imovielibrary fcpbundle"),
            (.audio, "mp3 m4a m4b aac wav wave flac aiff aif aifc caf ogg opus amr wma alac mid midi m4r logicx band musiclibrary"),
            (.document, "pdf doc docx xls xlsx ppt pptx pages numbers key rtfd rtf txt md markdown csv tsv odt ods odp epub mobi azw azw3 tex eml msg webloc webarchive"),
            (.archive, "zip zipx 7z rar tar tgz gz gzip bz bz2 tbz tbz2 xz txz zst lz4 lzma cab cpio xar sit sitx iso sparsebundle sparseimage"),
            (.software, "app appex framework bundle plugin kext xpc prefpane qlgenerator component vst vst3 saver wdgt dmg pkg mpkg ipa ipsw apk exe dll dylib so bin jar wasm xctest xcframework"),
            (.code, "swift m mm h hpp c cc cpp cxx cs rs go java kt kts py rb php js jsx cjs mjs ts tsx cts vue html htm css scss less sql sh bash zsh fish pl lua r scala dart toml yaml yml xcodeproj xcworkspace playground xcassets"),
            (.data, "db db3 sqlite sqlite3 sqlite-wal sqlite-shm mdb realm plist json jsonl xml dat data parquet feather pkl safetensors gguf npy npz h5 log ips crash spin hang photoslibrary photolibrary xcarchive dsym mlmodelc mlpackage vmwarevm pvm utm"),
            (.cache, "cache tmp temp swp part crdownload download pyc")
        ]
        var map: [String: FileKind] = [:]
        for (kind, list) in kinds {
            for ext in list.split(separator: " ") { map[String(ext)] = kind }
        }
        return map
    }()

    private static func classify(_ name: String, _ ext: String, _ folder: Bool, _ package: Bool,
                                 _ mode: mode_t, _ parent: FileKind?) -> FileKind {
        if folder && !package { return parent == .cache || caches.contains(name) ? .cache : .other }
        if name == "makefile" || name == "dockerfile" || name == "cmakelists.txt" { return .code }
        if let kind = byExtension[ext] { return kind }
        if !folder && mode & 0o111 != 0 { return .software }
        return parent == .cache ? .cache : .other
    }
}
