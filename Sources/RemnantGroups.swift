import Foundation

enum RemnantGroupKind: String, CaseIterable, Hashable {
    case tests, preferences

    /// Display hints only. These names do not confer permission to remove a file.
    static func isTestIdentifier(_ id: String) -> Bool {
        guard AppTarget.validID(id) else { return false }
        let key = id.lowercased()
        let hover = "local.aiwatch.hover-"
        if key.hasPrefix(hover) {
            let suffix = key.dropFirst(hover.count)
            return suffix.utf8.count == 36 && UUID(uuidString: String(suffix)) != nil
        }
        let lens = "local.lens.tests.t"
        if key.hasPrefix(lens) {
            let suffix = key.dropFirst(lens.count)
            return suffix.utf8.count == 32 && suffix.allSatisfy(\.isHexDigit)
        }
        let parts = key.split(separator: ".")
        return parts.count == 3 && parts[0] == "local" && (parts[2] == "shelfqa" || parts[2] == "shelfsample")
    }
}

struct RemnantGroup: Identifiable {
    let kind: RemnantGroupKind
    let members: [AppTarget]
    let bytes: Int64

    var id: RemnantGroupKind { kind }
    var ids: Set<String> { Set(members.map(\.id)) }
}

/// Partition only the visible rows, after search, filters and sorting. The
/// underlying targets, their selection keys and scan evidence stay unchanged.
struct RemnantGroups {
    let standalone: [AppTarget]
    let groups: [RemnantGroup]

    init(_ rows: [AppTarget], evidence: [String: RemnantEvidence], enabled: Bool, query: String) {
        guard enabled, query.isEmpty, rows.count > 1 else {
            standalone = rows
            groups = []
            return
        }

        var buckets = [RemnantGroupKind: [AppTarget]]()
        var totals = [RemnantGroupKind: Int64]()
        for row in rows {
            guard row.url == nil, AppTarget.validID(row.bundleID), let proof = evidence[row.id],
                  Self.onlySmallPreferences(proof, for: row.bundleID) else { continue }
            let kind: RemnantGroupKind = RemnantGroupKind.isTestIdentifier(row.bundleID) ? .tests : .preferences
            buckets[kind, default: []].append(row)
            totals[kind, default: 0] += proof.bytes
        }
        groups = RemnantGroupKind.allCases.compactMap { kind in
            guard let members = buckets[kind], members.count > 1, let bytes = totals[kind] else { return nil }
            return RemnantGroup(kind: kind, members: members, bytes: bytes)
        }
        let grouped = Set(groups.flatMap { $0.members.map(\.id) })
        standalone = rows.filter { !grouped.contains($0.id) }
    }

    /// Folded children can be selected explicitly from their group checkbox.
    /// A header click should only ever change rows the user can currently see.
    func visibleItems(expanded: Set<RemnantGroupKind>) -> [AppTarget] {
        guard !groups.isEmpty else { return standalone }
        return groups.filter { expanded.contains($0.kind) }.flatMap { $0.members } + standalone
    }

    private static func onlySmallPreferences(_ proof: RemnantEvidence, for id: String) -> Bool {
        guard proof.incomplete == 0, (0...100_000).contains(proof.bytes),
              !proof.byPath.isEmpty, !proof.locations.isEmpty,
              proof.locations.allSatisfy({ $0 == "Preferences" || $0 == "Preferences/ByHost" }) else {
            return false
        }
        let main = "Library/Preferences/" + id + ".plist"
        let host = "Library/Preferences/ByHost/" + id + "."
        var remaining = proof.bytes
        var hasHost = false
        for (path, bytes) in proof.byPath {
            guard bytes >= 0, bytes <= remaining else { return false }
            remaining -= bytes
            if path == main { continue }
            guard path.hasPrefix(host), path.hasSuffix(".plist") else { return false }
            let uuid = path.dropFirst(host.count).dropLast(6)
            guard uuid.utf8.count == 36, UUID(uuidString: String(uuid)) != nil else { return false }
            hasHost = true
        }
        // StorageScan reports both kinds as "Preferences" in the common case.
        guard hasHost || !proof.locations.contains("Preferences/ByHost"),
              proof.byPath[main] == nil || proof.locations.contains("Preferences") else { return false }
        return remaining == 0
    }
}
