import SwiftUI
import CoreServices
import Darwin

/// Neither a file's access time nor its modification date proves a person opened it.
/// Spotlight may provide one, both, or neither of these independent observations.
struct FileActivity: Equatable, Sendable {
    let lastOpened: Date?
    let count: Int?

    init(lastOpened: Date? = nil, count: Int? = nil) {
        self.lastOpened = lastOpened
        self.count = count
    }

    init(attributes: [String: Any]) {
        let date = attributes[kMDItemLastUsedDate as String] as? Date
        lastOpened = date.flatMap { $0.timeIntervalSince1970.isFinite && $0.timeIntervalSince1970 > 0 ? $0 : nil }
        // This optional index attribute is not present on all volumes or file types.
        if let number = attributes["kMDItemUseCount"] as? NSNumber,
           CFGetTypeID(number) != CFBooleanGetTypeID(),
           let value = Int(exactly: number), value > 0 {
            count = value
        } else {
            count = nil
        }
    }

    static func lookup(_ url: URL) -> FileActivity {
        guard let item = MDItemCreateWithURL(nil, url as CFURL) else { return FileActivity() }
        let keys = [kMDItemLastUsedDate as String, "kMDItemUseCount"]
        let attributes = MDItemCopyAttributes(item, keys as CFArray) as? [String: Any]
        return FileActivity(attributes: attributes ?? [:])
    }

    static func creation(_ stamp: FolderStamp?) -> Date? {
        guard let born = stamp?.born, born > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(born) / 1e9)
    }
}

struct ActivityTarget: Equatable, Sendable {
    let url: URL
    let stamp: FolderStamp?

    fileprivate var matchesScan: Bool {
        guard let stamp, url.isFileURL, url.host?.isEmpty != false, url.baseURL == nil,
              stamp.type == S_IFREG || stamp.type == S_IFDIR,
              url.path.hasPrefix("/"), !url.path.utf8.contains(0),
              !url.pathComponents.contains("..") else { return false }
        var status = stat()
        return fstatat(AT_FDCWD, url.path, &status, AT_SYMLINK_NOFOLLOW_ANY) == 0 &&
            status.st_flags & UInt32(SF_DATALESS) == 0 && FolderStamp(status) == stamp
    }
}

/// Only the on-screen rows and the inspector request metadata. Serialize the
/// work off the main actor and bound both positive and negative cached results.
actor FileActivityStore {
    static let shared = FileActivityStore()
    private struct Record {
        let stamp: FolderStamp?
        let activity: FileActivity
        let expires: ContinuousClock.Instant
    }
    private var cache: [URL: Record] = [:]
    private let read: @Sendable (URL) -> FileActivity
    private let limit: Int

    init(limit: Int = 256, read: @escaping @Sendable (URL) -> FileActivity = { FileActivity.lookup($0) }) {
        self.limit = max(1, limit)
        self.read = read
    }

    func activity(_ target: ActivityTarget, refresh: Bool = false) -> FileActivity {
        guard !Task.isCancelled, target.matchesScan else { return FileActivity() }
        if !refresh, let cached = cache[target.url], cached.stamp == target.stamp, cached.expires > .now {
            return cached.activity
        }
        let value = read(target.url)
        guard !Task.isCancelled, target.matchesScan else { return FileActivity() }
        if cache.count >= limit, cache[target.url] == nil, let oldest = cache.min(by: { $0.value.expires < $1.value.expires }) {
            cache.removeValue(forKey: oldest.key)
        }
        cache[target.url] = Record(stamp: target.stamp, activity: value, expires: .now + .seconds(20))
        return value
    }
}

private struct ActivityReading<Content: View>: View {
    let entry: FolderEntry
    var refresh = false
    @ViewBuilder let content: (FileActivity?) -> Content
    @State private var result: (ActivityTarget, FileActivity)?

    var body: some View {
        let target = ActivityTarget(url: entry.url, stamp: entry.stamp)
        content(result?.0 == target ? result?.1 : nil)
            .task(id: target) {
                #if RENDER
                let value = entry.id.isMultiple(of: 3) ? FileActivity() :
                    FileActivity(lastOpened: entry.modified?.addingTimeInterval(3600), count: entry.id % 9 + 1)
                #else
                if !refresh {
                    // SwiftUI cancels the task for rows scrolled away in the meantime.
                    do { try await Task.sleep(for: .milliseconds(70)) } catch { return }
                }
                let value = await FileActivityStore.shared.activity(target, refresh: refresh)
                #endif
                guard !Task.isCancelled else { return }
                result = (target, value)
            }
    }
}

private enum ActivityText {
    static func date(_ value: Date?, compact: Bool = false) -> String {
        guard let value else { return "无记录" }
        let style = Date.FormatStyle.dateTime.locale(Locale(identifier: "zh_CN")).year().month(.twoDigits).day(.twoDigits)
        return value.formatted(compact ? style : style.hour().minute())
    }
    static let note = "打开时间和使用计数来自本机 Spotlight 索引，可能不完整。无记录不代表从未使用。"
}

struct FileActivityLine: View {
    let entry: FolderEntry
    var body: some View {
        ActivityReading(entry: entry) { activity in
            let modified = "修改 " + ActivityText.date(entry.modified, compact: true)
            let opened = activity?.lastOpened.map { "上次打开 " + ActivityText.date($0, compact: true) }
                ?? (activity == nil ? "查询中…" : "无打开记录")
            let count = activity?.count.map { "使用计数 \($0)" }
            let text = [modified, opened, count].compactMap { $0 }.joined(separator: "  ·  ")
            Text(text).lineLimit(1).truncationMode(.tail)
                .font(.system(size: 11.5)).foregroundStyle(.secondary).monospacedDigit()
                .accessibilityLabel(text)
                .help(text + "\n" + ActivityText.note)
        }
    }
}

struct FileActivityDetails: View {
    let entry: FolderEntry
    var body: some View {
        ActivityReading(entry: entry, refresh: true) { activity in
            VStack(alignment: .leading, spacing: 8) {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                    GridRow {
                        field("创建时间", ActivityText.date(FileActivity.creation(entry.stamp)))
                        field("上次修改", ActivityText.date(entry.modified))
                    }
                    GridRow {
                        field("上次打开", activity == nil ? "查询中…" : ActivityText.date(activity?.lastOpened))
                        field("使用计数", activity?.count.map { String($0) } ?? (activity == nil ? "查询中…" : "无记录"))
                    }
                }
                Text(ActivityText.note).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func field(_ key: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(key).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).monospacedDigit()
        }.font(.callout).lineLimit(1).minimumScaleFactor(0.9)
    }
}
