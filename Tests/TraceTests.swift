#if TRACE_TESTS
import Foundation

// No code path in this build reaches CFPreferences.
final class TraceTestStore: @unchecked Sendable {
    static let store = TraceTestStore()
    var data: [String: Any] = [:]
    var writes = 0
    var beforeRead: (() -> Void)?
    var discardWrites = false

    static func read(_ domain: String, _ key: String, _ local: Bool) -> Any? {
        store.beforeRead?()
        return store.data["\(local).\(domain).\(key)"]
    }

    static func write(_ updated: Any?, _ domain: String, _ key: String, _ local: Bool) {
        store.writes += 1
        if !store.discardWrites {
            store.data["\(local).\(domain).\(key)"] = updated
        }
    }
}

@main struct TraceTests {
    static func mustFail(_ action: () throws -> Void) {
        do { try action(); fatalError("Expected conflict") } catch {}
    }

    static func main() throws {
        let store = TraceTestStore.store
        let app = "com.surteesstudios.Bartender"
        let plugin = app + ".BartenderQuickLookExtension"
        let path = "/Applications/Bartender 5.app/"
        let spotlight = "false.com.apple.corespotlightui.CSReceiverBundleIdentifierState"
        let quick = "false.com.apple.preferences.extensions.QuickLook.displayOrder"
        let storage = "true.com.apple.settings.storage.AppsSizer"
        let auth = "false.com.apple.universalaccessAuthWarning.3::"
        let other = app + "-setapp"
        let survivor: [String: Any] = [
            auth + other: true, auth + path + "Other": true,
            spotlight: [other: true], quick: ["abc", plugin + "X"],
            storage: ["EventID": 390, "ItemSizes": [path + "X": 1, "foo": 2]] as [String: Any]
        ]
        let initial: [String: Any] = [
            auth + other: true, auth + path + "Other": true,
            auth + app: false,
            auth + "/Applications/Bartender 5.app": true,
            auth + "/Applications/Bartender 5.app/Contents/MacOS/Bartender 5": false,
            auth + "/Applications/Bartender 4.app": true,
            auth + "/Applications/Bartender 4.app/Contents/MacOS/Bartender 4": true,
            spotlight: [other: true, app: true],
            quick: ["abc", plugin, plugin + "X"],
            storage: ["EventID": 390, "ItemSizes": [path + "X": 1, "foo": 2, path: 23793664]] as [String: Any]
        ]
        store.data = initial
        let items = Trace.scan()
        precondition(items.count == 8 && Set(items.map(\.id)).count == 8)
        let json = try JSONEncoder().encode(items)
        let records = try JSONDecoder().decode([Trace].self, from: json)
        precondition(items == records)
        precondition(!String(decoding: json, as: UTF8.self).contains(other))
        precondition(store.writes == 0)
        for item in items {
            try item.remove()
            mustFail { try item.remove() }
        }
        precondition(Trace.scan().isEmpty && store.writes == 8)
        precondition(NSDictionary(dictionary: survivor).isEqual(to: store.data))
        for item in records {
            try item.restore()
            mustFail { try item.restore() }
        }
        precondition(store.writes == 16 && Trace.scan() == items)
        precondition(NSDictionary(dictionary: initial).isEqual(to: store.data))

        let order = items.first { $0.id == "trace.quickLook" }!
        let size = items.first { $0.id == "trace.storage" }!
        let state = items.first { $0.id == "trace.spotlight" }!
        let flag = items.first { $0.id == "trace.bundleID" }!
        // Malformed shared structures and lookalike identifiers are never edited.
        store.data = [quick: [plugin, plugin], storage: ["ItemSizes": [path: true]],
                      spotlight: [app: 1], auth + app: "false"]
        precondition(Trace.scan().isEmpty)
        for item in [order, size, state, flag] {
            mustFail { try item.remove() }
            mustFail { try item.restore() }
        }
        store.data = [quick: [], storage: ["ItemSizes": [path: 1.5]], spotlight: ["foo": 1], auth + app: 0]
        precondition(Trace.scan().isEmpty)
        mustFail { try order.restore() }
        mustFail { try flag.restore() }
        // A different app may have been updated between scan and cleanup.
        store.data = [spotlight: ["new": false, app: true, other: false]]
        try state.remove()
        store.data[spotlight] = ["new": true, "extra": false]
        try state.restore()
        precondition(store.data[spotlight] as? [String: Bool] == ["new": true, "extra": false, app: true])

        // Second read catches changes even if only unrelated data changed.
        var reads = 0
        store.beforeRead = {
            reads += 1
            if reads == 2 { store.data[spotlight] = [app: true, "extra": true] }
        }
        let previous = store.writes
        mustFail { try state.remove() }
        precondition(store.writes == previous)
        store.beforeRead = nil
        store.discardWrites = true
        mustFail { try state.remove() }
        precondition(store.writes == previous + 1)
        for bad in [#"{"field":"userProvidedDomain","value":1}"#,
                    #"{"field":"storage","value":-1}"#,
                    #"{"field":"bundleID","value":9}"#,
                    #"{"field":"quickLook","value":-1}"#] {
            mustFail { _ = try JSONDecoder().decode(Trace.self, from: Data(bad.utf8)) }
        }
        print("Trace tests passed: 8 scoped references, backup, removal, restore, invalid types, conflicts and write verification.")
    }
}
#endif
