import AppKit
import CoreServices
import Darwin

/// Observations about one installed copy. Missing Spotlight attributes stay
/// unknown. None of these fields are used to determine what may be uninstalled.
struct AppActivity: Equatable, Sendable {
    let lastOpened: Date?
    let count: Int?
    let activeDays: Int?

    init(lastOpened: Date? = nil, count: Int? = nil, activeDays: Int? = nil) {
        self.lastOpened = lastOpened
        self.count = count
        self.activeDays = activeDays
    }

    init(attributes: [String: Any], launch: Date? = nil, now: Date, calendar: Calendar = .current) {
        func valid(_ date: Date) -> Bool {
            date.timeIntervalSince1970.isFinite && date.timeIntervalSince1970 > 0 && date <= now
        }
        // The daily index contains date buckets, not exact timestamps. Never
        // present midnight as an observed launch, or infer launches from mtime.
        let indexed = attributes[kMDItemLastUsedDate as String] as? Date
        lastOpened = [indexed, launch].compactMap { $0 }.filter(valid).max()
        if let number = attributes["kMDItemUseCount"] as? NSNumber,
           CFGetTypeID(number) != CFBooleanGetTypeID(),
           let integer = Int(exactly: number), integer > 0 {
            count = integer
        } else {
            count = nil
        }

        // Include today and the preceding 29 local dates, even over a DST
        // transition. Only a usable history can establish zero recent days.
        guard let days = attributes["kMDItemUsedDates"] as? [Date], !days.isEmpty,
              days.allSatisfy(valid),
              let start = calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: now)) else {
            activeDays = nil
            return
        }
        var recent = Set(days.lazy.filter { $0 >= start }.map { calendar.startOfDay(for: $0) })
        // The daily index can lag a newly recorded use or an observed launch.
        for case let date? in [indexed, launch] where valid(date) && date >= start {
            recent.insert(calendar.startOfDay(for: date))
        }
        activeDays = recent.count
    }

    // Call off the main thread. Match running instances by path and identifier,
    // so two installations with the same bundle ID keep independent histories.
    static func collect(_ apps: [AppTarget], now: Date = Date()) throws -> [String: AppActivity] {
        try Task.checkCancellation()
        guard !apps.isEmpty else { return [:] }
        let ids = Set(apps.map(\.id))
        var launches = [String: Date]()
        for process in NSWorkspace.shared.runningApplications {
            guard let url = process.bundleURL, let bundleID = process.bundleIdentifier else { continue }
            let id = bundleID + "|" + url.path
            guard ids.contains(id), let date = process.launchDate, date <= now else { continue }
            launches[id] = max(launches[id] ?? .distantPast, date)
        }
        return try collect(apps, now: now, launches: launches, read: spotlight)
    }

    static func collect(_ apps: [AppTarget], now: Date, launches: [String: Date],
                        read: (URL) -> [String: Any]) throws -> [String: AppActivity] {
        var results = [String: AppActivity]()
        let calendar = Calendar.current
        for app in apps {
            try Task.checkCancellation()
            guard let url = app.url, AppTarget.validID(app.bundleID),
                  AppTarget.allowedPath(url, backup: false) else { continue }
            results[app.id] = autoreleasepool {
                var attributes = read(url)
                if let identifier = attributes["kMDItemCFBundleIdentifier"] as? String,
                   identifier.caseInsensitiveCompare(app.bundleID) != .orderedSame {
                    attributes.removeAll()
                }
                return AppActivity(attributes: attributes, launch: launches[app.id], now: now, calendar: calendar)
            }
        }
        try Task.checkCancellation()
        return results
    }

    private static func spotlight(_ url: URL) -> [String: Any] {
        var before = stat(), after = stat()
        guard fstatat(AT_FDCWD, url.path, &before, AT_SYMLINK_NOFOLLOW_ANY) == 0,
              before.st_mode & S_IFMT == S_IFDIR, before.st_flags & UInt32(SF_DATALESS) == 0,
              let item = MDItemCreateWithURL(nil, url as CFURL) else { return [:] }
        let keys = [kMDItemLastUsedDate as String, "kMDItemUseCount", "kMDItemUsedDates", "kMDItemCFBundleIdentifier"]
        let result = MDItemCopyAttributes(item, keys as CFArray) as? [String: Any]
        guard fstatat(AT_FDCWD, url.path, &after, AT_SYMLINK_NOFOLLOW_ANY) == 0,
              before.st_dev == after.st_dev, before.st_ino == after.st_ino, before.st_gen == after.st_gen else { return [:] }
        return result ?? [:]
    }
}
