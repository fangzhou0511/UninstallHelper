import Foundation

// Synthetic inputs only. These tests never query Spotlight or running apps.
@main struct AppActivityTests {
    static func main() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 18, hour: 13))!
        let today = calendar.startOfDay(for: now)
        let first = calendar.date(byAdding: .day, value: -29, to: today)!
        let before = first.addingTimeInterval(-1)
        let midday = first.addingTimeInterval(12 * 3600)
        let last = now.addingTimeInterval(-1000)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        func parse(_ metadata: [String: Any], launch: Date? = nil) -> AppActivity {
            AppActivity(attributes: metadata, launch: launch, now: now, calendar: calendar)
        }
        let dateKey = "kMDItemLastUsedDate", timesKey = "kMDItemUseCount", daysKey = "kMDItemUsedDates"
        let sample: [String: Any] = [
            dateKey: last, timesKey: NSNumber(value: 14), daysKey: [today, first, yesterday, today, midday, before]
        ]
        precondition(today.timeIntervalSince(first) != 29 * 86400)
        precondition(parse(sample) == AppActivity(lastOpened: last, count: 14, activeDays: 3))
        precondition(parse([daysKey: [before]]) == AppActivity(activeDays: 0))
        precondition(parse([daysKey: [first]]).activeDays == 1)
        precondition(parse([daysKey: [before], dateKey: last]).activeDays == 1)
        let month = (0...45).map { calendar.date(byAdding: .day, value: -$0, to: today)! }
        precondition(parse([daysKey: month]).activeDays == 30)
        print("PASS app activity counts distinct local days and a 30-day calendar window across DST")

        precondition(parse([:]) == AppActivity())
        precondition(parse([timesKey: 4]) == AppActivity(count: 4))
        precondition(parse([dateKey: yesterday]) == AppActivity(lastOpened: yesterday))
        precondition(parse(["kMDItemFSContentChangeDate": now, "kMDItemLastAccessDate": now]) == AppActivity())
        for bad in [0, -1, 2.5, true, NSNull(), "7", NSNumber(value: Double.nan),
                    NSNumber(value: Double.infinity), NSNumber(value: UInt64.max)] as [Any] {
            precondition(parse([timesKey: bad]).count == nil)
        }
        for bad in [[Date](), [today, .distantFuture], [Date(timeIntervalSince1970: -1)],
                    [today, "invalid"] as [Any], NSNull()] as [Any] {
            precondition(parse([daysKey: bad, timesKey: 3]) == AppActivity(count: 3))
        }
        precondition(parse([dateKey: Date.distantFuture], launch: .distantFuture) == AppActivity())
        precondition(parse(sample, launch: yesterday).lastOpened == last)
        precondition(parse(sample, launch: now).lastOpened == now)
        precondition(parse([daysKey: [yesterday]], launch: now) == AppActivity(lastOpened: now, activeDays: 2))
        print("PASS absent, invalid and future data stay unknown and launch dates never invent counts")

        func copy(_ path: String?) -> AppTarget {
            AppTarget(name: "Demo", bundleID: "org.example.Demo",
                      url: path.map { URL(fileURLWithPath: $0, isDirectory: true) }, version: "1.0")
        }
        let a = copy("/Applications/Demo.app"), b = copy("/Applications/Another/Demo.app")
        let c = copy("/Applications/Extra/Demo.app"), d = copy("/Applications/Old/Demo.app")
        let apps = [a,b,c,d,copy(nil),copy("/Applications/Other.app/Demo.app")]
        var calls = 0
        let readings = try AppActivity.collect(apps, now: now, launches: [a.id: now]) { url in
            calls += 1
            if url == b.url { return [dateKey: last, timesKey: 1] }
            if url == c.url { return ["kMDItemCFBundleIdentifier": "org.example.Other", timesKey: 22] }
            return [:]
        }
        precondition(calls == 4 && readings.count == 4)
        precondition(readings[a.id] == AppActivity(lastOpened: now))
        precondition(readings[b.id] == AppActivity(lastOpened: last, count: 1))
        precondition(readings[c.id] == AppActivity() && readings[d.id] == AppActivity())
        print("PASS app activity per bundle path, invalid targets, stale IDs and missing metadata")

        let cancellation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try AppActivity.collect(apps, now: now, launches: [:]) { _ in
                fatalError("Cancelled scan attempted a lookup")
            }
        }
        do {
            _ = try await cancellation.value
            fatalError("Cancelled scan returned a result")
        } catch is CancellationError {}
        print("PASS cancelled app activity scans stop before lookup")
    }
}
