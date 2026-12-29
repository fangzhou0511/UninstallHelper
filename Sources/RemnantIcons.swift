import AppKit
import Darwin
import ImageIO
import UniformTypeIdentifiers

struct LocalAppBadge: Sendable {
    let name: String
    let png: Data?
}

/// Display metadata only. A badge is never evidence that a file can be removed.
enum RemnantIcons {
    static func lookup(_ ids: Set<String>, installed: [AppTarget], vault: Vault,
                       backups: [Backup]) throws -> [String: LocalAppBadge] {
        try Task.checkCancellation()
        let requested = Set(ids.filter(AppTarget.validID).map { $0.lowercased() })
        guard !requested.isEmpty else { return [:] }
        var result: [String: LocalAppBadge] = [:]
        func record(_ key: String, _ candidate: LocalAppBadge?) {
            guard let candidate, result[key] == nil || (result[key]?.png == nil && candidate.png != nil) else { return }
            result[key] = candidate
        }
        for app in installed {
            try Task.checkCancellation()
            let key = app.bundleID.lowercased()
            guard requested.contains(key), result[key]?.png == nil else { continue }
            record(key, badge(for: app))
        }

        // Never derive a payload path from a receipt's original file name.
        // Only UUIDs under the vault are opened, with the manifest and inode rechecked.
        for backup in backups.sorted(by: { $0.time > $1.time }) {
            try Task.checkCancellation()
            let id = backup.target?.bundleID ?? appID
            let key = id.lowercased()
            guard requested.contains(key), result[key]?.png == nil else { continue }
            let directory = vault.folder(backup)
            guard local(directory),
                  let receipt = bytes(directory.appendingPathComponent("Backup.json", isDirectory: false), limit: 4_000_000),
                  (try? JSONDecoder().decode(Backup.self, from: receipt)) == backup else { continue }
            let catalog = Catalog(home: vault.catalog.home, applications: vault.catalog.applications,
                                  live: false, target: backup.target, quick: true)
            guard catalog.supportsBackup() else { continue }
            for file in backup.files where file.identity.directory {
                try Task.checkCancellation()
                guard (try? catalog.resolve(file.key).1) == .app else { continue }
                let payload = directory.appendingPathComponent(file.token.uuidString, isDirectory: true)
                record(key, extract(payload, id: id, expected: backup.target, identity: file.identity))
                if result[key]?.png != nil { break }
            }
        }

        // Launch Services supplies candidates, never trusted metadata. A stale
        // registration, e.g. in Trash, must not yield an image or be opened.
        if vault.catalog.live {
            var queried = Set<String>()
            for id in ids where AppTarget.validID(id) {
                try Task.checkCancellation()
                let key = id.lowercased()
                guard result[key]?.png == nil, queried.insert(key).inserted else { continue }
                for url in NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id) {
                    try Task.checkCancellation()
                    record(key, extract(url, id: id))
                    if result[key]?.png != nil { break }
                }
            }
        }
        return result
    }

    static func badge(for app: AppTarget) -> LocalAppBadge? {
        guard let url = app.url, AppTarget.validID(app.bundleID) else { return nil }
        return extract(url, id: app.bundleID, expected: app)
    }

    // Inspect the local mount table without probing remote paths or automounts.
    private static func local(_ url: URL) -> Bool {
        guard url.isFileURL, url.host?.isEmpty != false, url.baseURL == nil else { return false }
        let path = url.path.lowercased() + "/"
        guard !path.hasPrefix("/net/"), !path.hasPrefix("/network/"),
              !["/.trash/", "/.trashes/", "/library/cloudstorage/", "/library/mobile documents/",
                "/library/preferences/", "/library/containers/", "/library/group containers/"]
            .contains(where: path.contains) else { return false }
        var table: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&table, MNT_NOWAIT)
        guard let table, count > 0 else { return false }
        defer { free(table) }
        for var mount in UnsafeBufferPointer(start: table, count: Int(count)) where mount.f_flags & UInt32(MNT_LOCAL) == 0 {
            let prefix = withUnsafeBytes(of: &mount.f_mntonname) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self).lowercased()
            }
            if !prefix.isEmpty, path.hasPrefix(prefix + "/") { return false }
        }
        return true
    }

    // Inspect the physical directory entry before opening it, in particular
    // before an open could materialize a cloud placeholder or block on a pipe.
    private static func openFile(_ url: URL, limit: Int) -> (Int32, Int)? {
        let parent = open(url.deletingLastPathComponent().path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY)
        guard parent >= 0 else { return nil }
        defer { close(parent) }
        var s = stat()
        let name = url.lastPathComponent
        guard fstatat(parent, name, &s, AT_SYMLINK_NOFOLLOW) == 0,
              s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1,
              s.st_flags & UInt32(SF_DATALESS) == 0, s.st_size > 0, s.st_size <= limit else { return nil }
        let fd = openat(parent, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        var actual = stat()
        guard fstat(fd, &actual) == 0, Identity(s) == Identity(actual),
              actual.st_size == s.st_size else { close(fd); return nil }
        return (fd, Int(s.st_size))
    }

    private static func bytes(_ url: URL, limit: Int) -> Data? {
        guard let (fd, count) = openFile(url, limit: limit) else { return nil }
        defer { close(fd) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? handle.read(upToCount: count + 1), data.count == count else { return nil }
        return data
    }

    private static func extract(_ url: URL, id: String, expected: AppTarget? = nil,
                                identity: Identity? = nil) -> LocalAppBadge? {
        let backup = identity != nil
        guard AppTarget.allowedPath(url, backup: backup), local(url) else { return nil }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_flags & UInt32(SF_DATALESS) == 0,
              identity == nil || identity == Identity(s) else { return nil }
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        guard let data = bytes(contents.appendingPathComponent("Info.plist", isDirectory: false), limit: 16 * 1024 * 1024),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let app = try? (backup ? AppTarget.readBackup(url) : AppTarget.read(url)),
              app.bundleID.lowercased() == id.lowercased(),
              info["CFBundleIdentifier"] as? String == app.bundleID,
              expected == nil || expected?.version == app.version else { return nil }
        if backup && expected == nil {
            guard app.bundleID == appID, app.version == "5" || app.version?.hasPrefix("5.") == true else { return nil }
        }
        let png = autoreleasepool { icon(info: info, url: url, backup: backup) }
        guard let current = try? metadata(url), Identity(current) == Identity(s) else { return nil }
        return LocalAppBadge(name: app.name, png: png)
    }

    private static func icon(info: [String: Any], url: URL, backup: Bool) -> Data? {
        let directory = url.appendingPathComponent("Contents/Resources", isDirectory: true)
        let nested = (info["CFBundleIcons"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any]
        let files = nested?["CFBundleIconFiles"] as? [String] ?? info["CFBundleIconFiles"] as? [String] ?? []
        let asset = info["CFBundleIconName"] as? String ?? nested?["CFBundleIconName"] as? String
        let names = [info["CFBundleIconFile"] as? String, asset].compactMap { $0 } + files.suffix(6).reversed()
        for name in names {
            guard !name.isEmpty, name.utf8.count <= 240, !name.hasPrefix("."),
                  !name.contains(where: { "/\\:".contains($0) || $0.isNewline }), !name.utf8.contains(0) else { return nil }
            let ext = (name as NSString).pathExtension.lowercased()
            let variants = ["icns","png"].contains(ext) ? [name] : [name + ".icns", name + ".png"]
            for file in variants {
                let resource = directory.appendingPathComponent(file, isDirectory: false)
                if let data = bytes(resource, limit: 16 * 1024 * 1024), let image = thumbnail(data) { return image }
            }
        }
        // Compiled asset catalogs need Icon Services. Do not fall back for a
        // broken explicit file, an extensionless backup or an unverified catalog.
        guard !backup, asset != nil, info["CFBundleIconFile"] == nil, files.isEmpty else { return nil }
        let catalog = directory.appendingPathComponent("Assets.car", isDirectory: false)
        guard let (fd, _) = openFile(catalog, limit: Int.max) else { return nil }
        defer { close(fd) }
        let resources = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard resources >= 0 else { return nil }
        defer { close(resources) }
        // A malformed/symlinked named resource must not be retried via Finder.
        var s = stat()
        for name in names {
            for candidate in [name, name + ".icns", name + ".png"] {
                guard fstatat(resources, candidate, &s, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else { return nil }
            }
        }
        let workspace = NSWorkspace.shared
        guard let candidate = render(workspace.icon(forFile: url.path)) else { return nil }
        for type in [UTType.applicationBundle, .application, .folder, .data] {
            if render(workspace.icon(for: type)) == candidate { return nil }
        }
        return candidate
    }

    private static func render(_ icon: NSImage) -> Data? {
        var rect = NSRect(x: 0, y: 0, width: side, height: side)
        guard let image = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        return png(image)
    }

    private static let side = 96
    private static func thumbnail(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              type == "com.apple.icns" || type == UTType.png.identifier else { return nil }
        var best: (Int, Int)?
        for index in 0..<min(32, CGImageSourceGetCount(source)) {
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let width = props[kCGImagePropertyPixelWidth] as? Int,
                  let height = props[kCGImagePropertyPixelHeight] as? Int,
                  width == height, (16...4096).contains(width) else { continue }
            let score = width >= side ? width - side : 4096 - width
            if score < (best?.1 ?? Int.max) { best = (index, score) }
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceThumbnailMaxPixelSize: side]
        guard let index = best?.0,
              let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { return nil }
        return png(image)
    }

    private static func png(_ image: CGImage) -> Data? {
        guard let bitmap = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side*4,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return nil }
        bitmap.interpolationQuality = .high
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let pixels = bitmap.data?.assumingMemoryBound(to: UInt8.self),
              stride(from: 3, to: side*side*4, by: 4).contains(where: { pixels[$0] > 32 }),
              let result = bitmap.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:])
    }
}
