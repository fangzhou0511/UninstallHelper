import Foundation
import Darwin

/// Disk allocation and apparent length for the distinct regular files inside one app.
struct AppFootprint: Sendable, Equatable {
    let bytes: Int64
    let logical: Int64
    var revision: Int? = nil

    static func measure(_ url: URL) throws -> AppFootprint {
        var ledger = Ledger()
        return try ledger.measure(url)
    }

    /// Shared by related storage locations for one app. Each independent app
    /// measurement gets a fresh ledger. Commit inode changes only after success.
    struct Ledger {
        private var hardLinks = Set<Identity>()

        mutating func measure(_ url: URL, trackChanges: Bool = false) throws -> AppFootprint {
            try Task.checkCancellation()
            guard url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0) else {
                throw POSIXError(.EINVAL)
            }
            let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
            guard fd >= 0 else { throw error(errno) }
            var walker = Walker()
            walker.hardLinks = hardLinks
            if trackChanges { walker.changes = Hasher() }
            try walker.visitDirectory(fd, expected: nil)
            try Task.checkCancellation()
            hardLinks = walker.hardLinks
            return AppFootprint(bytes: walker.allocated, logical: walker.logical, revision: walker.changes?.finalize())
        }

        mutating func fileBytes(_ status: stat) throws -> Int64 {
            guard status.st_mode & S_IFMT == S_IFREG, status.st_blocks >= 0,
                  status.st_blocks <= Int64.max / 512 else { throw POSIXError(.EINVAL) }
            guard status.st_nlink <= 1 || hardLinks.insert(Identity(status)).inserted else { return 0 }
            return status.st_blocks * 512
        }
    }

    private struct Identity: Hashable {
        let device: dev_t
        let inode: ino_t

        init(_ status: stat) {
            device = status.st_dev
            inode = status.st_ino
        }
    }

    private static func error(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    private struct Walker {
        var allocated: Int64 = 0
        var logical: Int64 = 0
        private var device: dev_t?
        private var directories = Set<ino_t>()
        var hardLinks = Set<Identity>()
        var changes: Hasher?

        // Keep a process-local comparison of metadata for a pending review,
        // without reading file contents or retaining a full directory listing.
        mutating func record(_ status: stat) {
            changes?.combine(status.st_dev)
            changes?.combine(status.st_ino)
            changes?.combine(status.st_mode)
            changes?.combine(status.st_size)
            changes?.combine(status.st_mtimespec.tv_sec)
            changes?.combine(status.st_mtimespec.tv_nsec)
            changes?.combine(status.st_ctimespec.tv_sec)
            changes?.combine(status.st_ctimespec.tv_nsec)
        }

        // Takes ownership of fd. Only open directories, never the files being measured.
        // Descriptor-relative traversal also works for deeply nested bundle paths.
        mutating func visitDirectory(_ fd: Int32, expected: stat?) throws {
            guard let dir = fdopendir(fd) else {
                let code = errno
                close(fd)
                throw error(code)
            }
            defer { closedir(dir) }
            var before = stat()
            guard fstat(fd, &before) == 0 else { throw error(errno) }
            if let expected {
                guard expected.st_dev == before.st_dev, expected.st_ino == before.st_ino else {
                    throw POSIXError(.ESTALE)
                }
            } else {
                device = before.st_dev
            }
            guard before.st_dev == device, directories.insert(before.st_ino).inserted else { return }
            if changes != nil { record(before) }

            while true {
                try Task.checkCancellation()
                errno = 0
                guard let row = readdir(dir) else {
                    if errno != 0 { throw error(errno) }
                    break
                }
                let length = Int(row.pointee.d_namlen)
                if row.pointee.d_name.0 == 46 && (length == 1 || (length == 2 && row.pointee.d_name.1 == 46)) {
                    continue
                }
                // Keep the raw filesystem name. No per-file URL creation or encoding round-trip.
                try withUnsafePointer(to: &row.pointee.d_name) { pointer in
                    try pointer.withMemoryRebound(to: CChar.self, capacity: length + 1) { name in
                        try visit(name, in: fd)
                    }
                }
            }
            // A concurrent add/remove during enumeration can silently change its result.
            var after = stat()
            guard fstat(fd, &after) == 0 else { throw error(errno) }
            guard before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
                  before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else { throw POSIXError(.ESTALE) }
        }

        private mutating func visit(_ name: UnsafePointer<CChar>, in fd: Int32) throws {
            var status = stat()
            guard fstatat(fd, name, &status, AT_SYMLINK_NOFOLLOW) == 0 else { throw error(errno) }
            if changes != nil {
                guard status.st_dev == device else { throw POSIXError(.EXDEV) }
                changes?.combine(bytes: UnsafeRawBufferPointer(start:name, count:strlen(name)))
                record(status)
            }
            guard status.st_dev == device else { return }
            switch status.st_mode & S_IFMT {
            case S_IFDIR:
                let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                guard child >= 0 else { throw error(errno) }
                try visitDirectory(child, expected: status)
            case S_IFREG:
                guard status.st_nlink <= 1 || hardLinks.insert(Identity(status)).inserted else { return }
                // Darwin reports st_blocks in 512-byte units, including for sparse files.
                guard status.st_blocks >= 0, status.st_blocks <= (Int64.max - allocated) / 512,
                      status.st_size >= 0, status.st_size <= Int64.max - logical else {
                    throw POSIXError(.EOVERFLOW)
                }
                allocated += status.st_blocks * 512
                logical += status.st_size
            default:
                // Includes symbolic links (even broken ones), FIFOs, sockets and devices.
                break
            }
        }
    }
}
