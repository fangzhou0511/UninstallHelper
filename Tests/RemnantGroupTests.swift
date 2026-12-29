import Foundation

// Synthetic records only. No use of defaults, files or installed applications.
private let uuid = "ABCD1234-1234-4321-BCDE-0123456789AB"
private let hover = "local.aiwatch.hover-" + uuid
private let lens = "local.lens.tests.t" + uuid.replacingOccurrences(of: "-", with: "")

private func app(_ id: String, installed: Bool = false) -> AppTarget {
    AppTarget(name: "Same display name", bundleID: id,
              url: installed ? URL(fileURLWithPath: "/Preview/App.app") : nil, version: nil)
}

private func pref(_ target: AppTarget) -> String { "Library/Preferences/" + target.bundleID + ".plist" }
private func host(_ target: AppTarget) -> String {
    "Library/Preferences/ByHost/" + target.bundleID + "." + uuid + ".plist"
}

private func proof(_ target: AppTarget, _ bytes: Int64 = 4096) -> RemnantEvidence {
    RemnantEvidence(locations: ["Preferences"], bytes: bytes, byPath: [pref(target): bytes])
}

private func check(_ test: @autoclosure () -> Bool, line: Int = #line) {
    if !test() { fatalError("RemnantGroupTests.swift:\(line)") }
}

@main struct RemnantGroupTests {
    static func main() {
        for key in [hover, lens, "local.demo.ShelfQA", "local.sample.ShelfSample"] {
            check(RemnantGroupKind.isTestIdentifier(key.uppercased()))
            check(RemnantGroupKind.isTestIdentifier(key.lowercased()))
            check(!RemnantGroupKind.isTestIdentifier("not." + key))
            check(!RemnantGroupKind.isTestIdentifier(key + ".other"))
        }
        for key in ["local..ShelfQA", "local.a.b.ShelfSample", "local.x.ShelfQA2", "local.demo.tests.unit",
                    "local.aiwatch.hover-" + uuid.replacingOccurrences(of: "-", with: ""),
                    hover + "1", "local.lens.tests.t" + uuid, lens.dropLast() + "g", lens + "F"] {
            check(!RemnantGroupKind.isTestIdentifier(key))
        }
        print("PASS exact local test ID formats and near misses")

        let a = app("org.demo.A"), b = app("org.demo.B"), c = app("org.demo.C")
        let t1 = app(hover), t2 = app(lens), t3 = app("local.demo.ShelfQA")
        let others = [app("org.demo.Large"), app("org.demo.NoEvidence"), app("org.demo.Partial")]
        let rows = [a, others[0], t1, others[1], b, t3, others[2], t2, c]
        var records = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, proof($0)) })
        records[others[0].id] = proof(others[0], 100_001)
        records[others[1].id] = nil
        records[others[2].id]?.incomplete = 1
        records[a.id] = proof(a, 100_000)
        records[b.id] = RemnantEvidence(locations: ["Preferences"], bytes: 500, caution: true,
                                        byPath: [pref(b): 300, host(b): 200])
        records[c.id] = RemnantEvidence(locations: ["Preferences/ByHost"], bytes: 0, byPath: [host(c): 0])
        let result = RemnantGroups(rows, evidence: records, enabled: true, query: "")
        check(result.standalone == others)
        check(result.visibleItems(expanded: []) == others)
        check(result.visibleItems(expanded: [.tests]) == [t1, t3, t2] + others)
        check(result.visibleItems(expanded: [.preferences]) == [a, b, c] + others)
        let visible = result.visibleItems(expanded: [.preferences, .tests])
        check(visible.count == rows.count && Set(visible.map(\.id)) == Set(rows.map(\.id)))
        var chosen: Set<String> = [a.id]
        chosen.formUnion(result.groups[0].ids)
        chosen.subtract(result.visibleItems(expanded: []).map(\.id))
        check(chosen == [a.id,t1.id,t2.id,t3.id])
        chosen.subtract(result.groups[0].ids)
        check(chosen == [a.id])
        print("PASS folded groups are excluded from header selection without losing checked IDs")
        check(result.groups.map(\.id) == [.tests, .preferences])
        check(result.groups[0].members == [t1,t3,t2] && result.groups[0].bytes == 12_288)
        check(result.groups[1].members == [a,b,c] && result.groups[1].bytes == 100_500)
        check(result.groups[0].ids == [t1.id,t2.id,t3.id])
        let expanded = result.standalone + result.groups.flatMap(\.members)
        check(expanded.map(\.id).sorted() == rows.map(\.id).sorted())
        print("PASS stable disjoint groups, size boundary and exact sums with ByHost")

        for (enabled, query, visible) in [(false, "", rows), (true, "demo", rows),
                                         (true, "", [a,t1,others[0]]), (true, "", [t3]), (true, "", [])] {
            let flat = RemnantGroups(visible, evidence: records, enabled: enabled, query: query)
            check(flat.standalone == visible && flat.groups.isEmpty)
        }
        let filtered = RemnantGroups([t2,c,a], evidence: records, enabled: true, query: "")
        check(filtered.standalone == [t2])
        check(filtered.groups.count == 1 && filtered.groups[0].members == [c,a])
        check(filtered.groups[0].ids == [a.id,c.id] && filtered.groups[0].bytes == 100_000)
        print("PASS search, disabled grouping, filtered membership and original singleton order")

        func excluded(_ target: AppTarget, _ item: RemnantEvidence) {
            let custom = RemnantGroups([target, b], evidence: [target.id: item, b.id: proof(b)],
                                        enabled: true, query: "")
            check(custom.groups.isEmpty && custom.standalone == [target,b])
        }
        for target in [app("org.demo.Installed", installed: true), app("com.apple.Test"), app("broken..id")] {
            excluded(target, proof(target))
        }
        let cache = "Library/Caches/" + a.bundleID
        excluded(a, proof(a, -1))
        excluded(a, RemnantEvidence(locations: [], bytes: 1, byPath: [pref(a): 1]))
        excluded(a, RemnantEvidence(locations: ["Preferences"], bytes: 0))
        excluded(a, RemnantEvidence(locations: ["Preferences","Caches"], bytes: 1, byPath: [pref(a): 1]))
        excluded(a, RemnantEvidence(locations: ["Preferences"], bytes: 1, byPath: [pref(a): 1, cache: 0]))
        excluded(a, RemnantEvidence(locations: ["Preferences"], bytes: 1, byPath: [pref(a): 0]))
        excluded(a, RemnantEvidence(locations: ["Preferences"], bytes: 1, byPath: [pref(a): -1, host(a): 2]))
        excluded(a, RemnantEvidence(locations: ["Preferences"], bytes: 1, byPath: [pref(a): Int64.max, host(a): 1]))
        for path in [pref(b), host(b), pref(a) + ".bak", "Library/Preferences/../Preferences/" + a.bundleID + ".plist",
                     host(a).replacingOccurrences(of: uuid, with: "not-a-uuid"), cache, "Library/WebKit/" + a.bundleID] {
            excluded(a, RemnantEvidence(locations: ["Preferences"], bytes: 1, byPath: [path: 1]))
        }
        print("PASS installed, malformed, mixed, incomplete and inconsistent records stay separate")
    }
}
