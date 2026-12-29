import Foundation

@main
enum AppUsageTests {
    private actor Readings {
        private(set) var items = [AppMeasurement]()
        func append(_ updates: [AppMeasurement]) {
            items.append(contentsOf: updates)
        }
    }

    static func main() async {
        func entry(_ name: String, _ folder: String = "Applications") -> AppTarget {
            AppTarget(name: name, bundleID: "org.sample." + name,
                      url: URL(fileURLWithPath: "/" + folder + "/" + name + ".app"), version: "1")
        }
        let a = entry("Alpha"), b = entry("Bravo"), c = entry("Cobalt"), d = entry("Delta")
        let copy = entry("Alpha", "Elsewhere")
        let apps = [b, d, a, c]
        let sizes: [String:Int64] = [a.id: 32, b.id: 81, c.id: 32]
        precondition(AppOrder.largest.sorted(apps, sizes: sizes) == [b, a, c, d])
        precondition(AppOrder.smallest.sorted(apps, sizes: sizes) == [a, c, b, d])
        precondition(AppOrder.name.sorted(apps, sizes: sizes) == [a, b, c, d])
        precondition(AppOrder.reverseName.sorted(apps, sizes: sizes) == [d, c, b, a])
        precondition(AppOrder.largest.sorted([copy, a], sizes: sizes) == [a, copy])
        precondition(AppOrder.smallest.sorted([a, copy], sizes: [copy.id: 0, a.id: 9]) == [copy, a])
        let partial = AppSpaceTotal([b.id, c.id, d.id, copy.id], sizes: sizes)
        precondition(partial.bytes == 113 && partial.unknown == 2)
        let saturated = AppSpaceTotal([a.id, b.id], sizes: [a.id: .max, b.id: 1])
        precondition(saturated.bytes == .max && saturated.unknown == 0)

        let readings = Readings()
        await AppMeasurement.collect(apps + [copy], measure: { url in
            if url == c.url { throw POSIXError(.EACCES) }
            return AppFootprint(bytes: 4096, logical: 3)
        }) { updates in
            await readings.append(updates)
        }
        let found = await readings.items
        precondition(found.count == 5 && Set(found.map(\.id)) == Set((apps + [copy]).map(\.id)))
        precondition(found.filter { $0.space == nil }.map(\.id) == [c.id])
        precondition(found.compactMap { $0.space?.bytes }.reduce(0,+) == 4 * 4096)
        print("应用列表测试通过（排序、未知大小、不同安装副本、选中项合计及后台统计容错）。")
    }
}
