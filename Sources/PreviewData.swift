#if RENDER
import Darwin
import Foundation

/// Render-only fixtures. Even file type and identity are synthetic.
enum PreviewData {
    private static let items: [Item] = {
        let team = "8DD663WDX4." + appID
        let helpers = [appID + ".BartenderQuickLookExtension", appID + "StartAtLoginHelper",
                       "com.surteesstudios.HideMenuBarHelper"]
        var rows: [(String, Kind, Int64?)] = [
            ("Application Support/Bartender", .settings, 24_576),
            ("Preferences/" + appID + ".plist", .settings, 6_144),
            ("Caches/" + appID, .cache, 2_293_760),
            ("HTTPStorages/" + appID, .cache, 2_097_152),
            ("Application Scripts/" + team, .group, 0),
            ("Group Containers/" + team, .group, nil),
            ("Application Support/CrashReporter/Bartender 5_12345678-ABCD-4000-8000-123456789ABC.plist", .report, 512),
            ("Logs/DiagnosticReports/Bartender 5-2026-12-25-121500.ips", .report, 45_824)
        ]
        for helper in helpers {
            rows.append(("Application Scripts/" + helper, .helper, 0))
            rows.append(("Containers/" + helper, .helper, nil))
        }
        return rows.sorted { $0.0 < $1.0 }.enumerated().map { index, row in
            let id = "Library/" + row.0
            let directory = !id.hasSuffix(".plist") && !id.hasSuffix(".ips")
            var info = stat()
            info.st_ino = ino_t(index + 1)
            info.st_mode = mode_t(directory ? S_IFDIR : S_IFREG)
            let url = URL(fileURLWithPath: "/Preview/" + id, isDirectory: directory)
            return Item(id: id, url: url, kind: row.1, identity: Identity(info), bytes: row.2)
        }
    }()

    private static let traces: [Trace] = {
        let fields = ["app5", "executable5", "bundleID", "quickLook", "spotlight", "storage", "app4", "executable4"]
        return fields.map { field in
            let value = field == "storage" ? 24_000_000 : 1
            let json = #"{"field":"\#(field)","value":\#(value)}"#
            return try! JSONDecoder().decode(Trace.self, from: Data(json.utf8))
        }
    }()

    private static let backups: [Backup] = {
        let files = items.filter { !$0.isContainer }.map {
            Backup.File(key: $0.id, token: UUID(), identity: $0.identity)
        }
        let date = Date(timeIntervalSince1970: 1_798_365_600)
        return [
            Backup(id: UUID(), time: date, files: [], traces: Array(traces.prefix(6))),
            Backup(id: UUID(), time: date.addingTimeInterval(-3_600), files: files, traces: [])
        ]
    }()

    static let apps: [AppTarget] = ["Paper Notes", "Notebook", "星图", "画布", "音轨", "日程", "轻阅", "月历"].enumerated().map {
        let code = ["PaperNotes", "Notebook", "Map", "Canvas", "Audio", "Plan", "Reader", "Date"][$0.offset]
        return AppTarget(name: $0.element, bundleID: "org.example." + code,
                         url: URL(fileURLWithPath: "/Applications/" + $0.element + ".app", isDirectory: true), version: "2.4.1")
    }

    static func universal() -> Snapshot {
        let app = apps[0]
        let keys: [(String, Kind, Int64)] = [
            (app.url!.path, .app, 76_884_553),
            ("Library/Application Support/" + app.bundleID, .settings, 1_482_245),
            ("Library/Preferences/" + app.bundleID + ".plist", .settings, 2_345),
            ("Library/Caches/" + app.bundleID, .cache, 25_245_977)
        ]
        let values = keys.enumerated().map { index, row in
            var info = stat()
            info.st_ino = ino_t(index + 1)
            info.st_mode = mode_t(row.0.hasSuffix(".plist") ? S_IFREG : S_IFDIR)
            let url = row.1 == .app ? app.url! : URL(fileURLWithPath: "/Preview/" + row.0)
            return Item(id: row.0, url: url, kind: row.1, identity: Identity(info), bytes: row.2)
        }
        return Snapshot(scan: Scan(items: values), backups: [])
    }

    static func mixed() -> Snapshot {
        Snapshot(scan: Scan(items: items, traces: traces), backups: backups)
    }

    static func protectedOnly() -> Snapshot {
        let protected = items.filter { $0.isContainer && $0.kind == .helper }
        return Snapshot(scan: Scan(items: protected, traces: traces), backups: [])
    }

    static func empty() -> Snapshot {
        Snapshot(scan: Scan(), backups: [])
    }
}
#endif
