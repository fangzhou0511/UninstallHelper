import Foundation
import Darwin

// In-memory inputs only. Explicit URLs and synthetic stat values avoid filesystem lookups.
private let sampleID = "org.example.Paper"
private let cache = "Library/Caches/" + sampleID
private let pref = "Library/Preferences/" + sampleID + ".plist"
private let support = "Library/Application Support/" + sampleID
private let log = "Library/Logs/" + sampleID + ".log"

private func check(_ condition: @autoclosure () -> Bool, line: Int = #line) throws {
    if !condition() { throw Problem("Assertion at RemnantRiskTests.swift:\(line)") }
}

private func app(_ id: String = sampleID, installed: Bool = false) -> AppTarget {
    let url = installed ? URL(fileURLWithPath: "/Synthetic/Applications/Paper.app", isDirectory: true) : nil
    return AppTarget(name: "Paper", bundleID: id, url: url, version: nil)
}

private func proof(_ keys: [String], caution: Bool = false, incomplete: Int = 0) -> RemnantEvidence {
    let locations = Set(keys.map { String($0.split(separator: "/")[1]) })
    let sizes = Dictionary(uniqueKeysWithValues: keys.map { ($0, Int64(4096)) })
    return RemnantEvidence(locations: locations.sorted(), bytes: Int64(keys.count * 4096),
                            incomplete: incomplete, caution: caution, byPath: sizes)
}

private func assess(_ evidence: RemnantEvidence?, _ target: AppTarget = app(),
                    known: Bool = true, component: Bool = false, shared: Bool = false) -> RemnantAdvice {
    RemnantAdvice.assess(target, evidence: evidence, recognized: known, component: component, shared: shared)
}

private func item(_ path: String, _ kind: Kind, folder: Bool = true,
                  size: Int64? = 4096, actualPath: String? = nil) -> Item {
    var status = stat()
    status.st_mode = mode_t(folder ? S_IFDIR : S_IFREG)
    let url = URL(fileURLWithPath: "/Synthetic/" + (actualPath ?? path), isDirectory: folder)
    return Item(id: path, url: url, kind: kind, identity: Identity(status), bytes: size)
}

@main struct RemnantRiskTests {
    static func main() throws {
        let groups: [(String, () throws -> Void)] = [
            ("titles and source-aware cache advice", cacheOnly),
            ("log file versus directory and wrong metadata", logs),
            ("preferences, ByHost and saved state", preferences),
            ("web, account, document and protected data", userData),
            ("mixed groups allow only verified individual cache", mixed),
            ("protected owners override per-file advice", protected),
            ("empty, incomplete, inconsistent and forged paths", incomplete)
        ]
        var failures = 0
        for (title, run) in groups {
            do {
                try run()
                print("PASS", title)
            } catch {
                failures += 1
                print("FAIL", title, error.localizedDescription)
            }
        }
        if failures > 0 { exit(1) }
    }

    private static func cacheOnly() throws {
        try check(RemnantRisk.low.title == "低风险")
        try check(Set(RemnantRisk.allCases.map(\.title)).count == 3)
        try check(RemnantRisk.allCases.allSatisfy { !$0.symbol.isEmpty })
        let good = assess(proof([cache]))
        try check(good.risk == .low && good.reason.contains("离线"))
        try check(RemnantAdvice.item(item(cache, .cache), owner: good).risk == .low)
        let unknown = assess(proof([cache]), known: false)
        try check(unknown.risk != .low)
        try check(RemnantAdvice.item(item(cache, .cache), owner: unknown).risk != .low)
        try check(RemnantAdvice.item(item(cache, .cache, folder: false), owner: good).risk != .low)
        try check(RemnantAdvice.item(item(cache, .settings), owner: good).risk != .low)
        try check(RemnantAdvice.item(item(cache, .cache, size: nil), owner: good).risk != .low)
    }

    private static func logs() throws {
        let advice = assess(proof([log]))
        try check(advice.risk == .low && advice.reason.contains("日志"))
        let file = item(log, .report, folder: false)
        try check(RemnantAdvice.item(file, owner: advice).risk == .low)
        try check(RemnantAdvice.item(file, owner: assess(proof([pref]))).risk == .low)
        try check(RemnantAdvice.item(item(log, .report), owner: advice).risk != .low)
        let directory = "Library/Logs/" + sampleID
        try check(assess(proof([directory])).risk != .low)
        try check(RemnantAdvice.item(item(directory, .report), owner: advice).risk != .low)
        try check(assess(proof([log]), known: false).risk != .low)
        try check(assess(proof([cache, log])).risk != .low)
    }

    private static func preferences() throws {
        let byHost = "Library/Preferences/ByHost/" + sampleID + ".01234567-ABCD-4000-8000-0123456789AB.plist"
        for path in [pref, byHost] {
            let owner = assess(proof([path]))
            try check(owner.risk == .review && owner.reason.contains("偏好"))
            try check(RemnantAdvice.item(item(path, .settings, folder: false), owner: owner).risk == .review)
        }
        let saved = "Library/Saved Application State/" + sampleID + ".savedState"
        let owner = assess(proof([saved]))
        try check(owner.risk == .review && owner.reason.contains("窗口"))
        try check(RemnantAdvice.item(item(saved, .settings), owner: owner).risk == .review)
        let combined = proof([cache, pref])
        try check(combined.strong && assess(combined).risk == .review)
    }

    private static func userData() throws {
        let paths: [(String, Kind, String)] = [
            (support, .settings, "文稿"),
            ("Library/WebKit/" + sampleID, .cache, "登录"),
            ("Library/HTTPStorages/" + sampleID, .cache, "登录"),
            ("Library/HTTPStorages/" + sampleID + ".binarycookies", .cache, "登录"),
            ("Library/Cookies/" + sampleID + ".binarycookies", .cache, "登录"),
            ("Library/Containers/" + sampleID, .settings, "容器"),
            ("Library/Application Scripts/" + sampleID, .settings, "脚本"),
            ("Library/Group Containers/TEAM." + sampleID, .group, "共享")
        ]
        for (path, kind, detail) in paths {
            let owner = assess(proof([path]))
            let advice = RemnantAdvice.item(item(path, kind, folder: !path.hasSuffix(".binarycookies")), owner: owner)
            try check(owner.risk == .keep && advice.risk == .keep && advice.reason.contains(detail))
        }
    }

    private static func mixed() throws {
        let evidence = proof([cache, support, pref])
        let mixed = assess(evidence)
        try check(evidence.strong && mixed.risk == .keep && mixed.reason.contains("单独"))
        let files = [item(cache, .cache), item(pref, .settings, folder: false), item(support, .settings),
                     item(log, .report, folder: false)]
        try check(mixed.lowRiskSubset([cache,pref,support], from: files) == [cache])
        try check(mixed.lowRiskSubset([pref,support], from: files).isEmpty)
        try check(mixed.lowRiskSubset([log,pref], from: files) == [log])
        try check(mixed.lowRiskSubset([], from: files).isEmpty)
        try check(assess(nil).lowRiskSubset([cache,log], from: files).isEmpty)
        try check(RemnantAdvice.item(item(cache, .cache), owner: mixed).risk == .low)
        try check(RemnantAdvice.item(item(pref, .settings, folder: false), owner: mixed).risk == .review)
        try check(RemnantAdvice.item(item(support, .settings), owner: mixed).risk == .keep)
        try check(RemnantAdvice.item(item(cache, .cache), owner: assess(proof([pref]))).risk != .low)
        try check(RemnantAdvice.item(item("Library/Containers/" + sampleID, .settings, size: nil), owner: mixed).risk == .keep)
    }

    private static func protected() throws {
        let ordinary = proof([cache])
        let owners = [
            assess(ordinary, shared: true), assess(ordinary, component: true),
            assess(ordinary, app(sampleID, installed: true)),
            assess(proof([cache], caution: true)), assess(proof([cache], incomplete: 1)),
            assess(proof([cache, support]), shared: true), assess(proof([cache, pref]), component: true)
        ]
        for owner in owners {
            try check(owner.risk == .keep)
            for file in [item(cache, .cache), item(log, .report, folder: false)] {
                try check(RemnantAdvice.item(file, owner: owner).risk == .keep)
            }
        }
        for id in ["com.apple.Sample", "cn.local.UninstallHelper", "group.com.example.Shared", "com.example.*"] {
            let advice = assess(proof(["Library/Caches/" + id]), app(id))
            try check(advice.risk == .keep)
        }
    }

    private static func incomplete() throws {
        try check(assess(nil).risk != .low)
        try check(assess(RemnantEvidence(locations: ["Caches"])).risk != .low)
        var unmatched = proof([cache])
        unmatched.locations.append("Application Support")
        try check(assess(unmatched).risk != .low)
        var negative = proof([cache])
        negative.byPath[cache] = -1
        try check(assess(negative).risk != .low)
        for path in [cache + ".Helper", cache + "/deep", "Library/Caches/../" + cache,
                     "Library/Caches/Paper", "Library/Unclassified/" + sampleID] {
            try check(assess(proof([path])).risk != .low)
            try check(RemnantAdvice.item(item(path, .cache), owner: assess(proof([cache]))).risk != .low)
        }
        let wrongURL = item(cache, .cache, actualPath: "Library/Containers/" + sampleID)
        try check(RemnantAdvice.item(wrongURL, owner: assess(proof([cache]))).risk != .low)
        let forged = RemnantAdvice(risk: .low, reason: "synthetic")
        try check(RemnantAdvice.item(item(cache, .cache), owner: forged).risk != .low)
    }
}
