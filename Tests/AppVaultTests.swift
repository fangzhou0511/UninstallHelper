import Foundation

// All launches, Finder calls, the real Trash and actual preferences stay out of these tests.
private let fm = FileManager.default
private func expect(_ condition: @autoclosure () throws -> Bool, line: Int = #line) throws {
    if try !condition() { throw Problem("AppVaultTests.swift failed at \(line)") }
}
private func reject(_ action: () throws -> Void, line: Int = #line) throws {
    do { try action() } catch { return }
    throw Problem("Unexpectedly accepted data at \(line)")
}

@main struct AppVaultTests {
    static func main() throws {
        let build = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
            .appendingPathComponent(".build", isDirectory: true)
        try requireDirectory(build)
        let root = build.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let home = root.appendingPathComponent("Home")
        let apps = root.appendingPathComponent("Applications")
        let sink = root.appendingPathComponent("SimulatedTrash")
        for dir in [home.appendingPathComponent("Library/Application Support"), apps, sink] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        func write(_ file: URL, _ data: Data) throws {
            precondition(file.path.hasPrefix(root.path + "/"))
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .withoutOverwriting)
        }
        func sample(_ url: URL, _ id: String) throws -> AppTarget {
            let plist = ["CFBundlePackageType": "APPL", "CFBundleIdentifier": id, "CFBundleShortVersionString": "1.0"]
            try write(url.appendingPathComponent("Contents/Info.plist"),
                      PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
            let data = Data(id.utf8)
            try write(home.appendingPathComponent("Library/Preferences/" + id + ".plist"), data)
            try write(home.appendingPathComponent("Library/Application Support/" + id + "/Document.txt"), data)
            return try AppTarget.read(url)
        }
        func vault(_ target: AppTarget?) -> Vault {
            Vault(catalog: Catalog(home: home, applications: apps, live: false, target: target))
        }
        let a = try sample(apps.appendingPathComponent("Alpha.APP"), "org.sample.app")
        let b = try sample(apps.appendingPathComponent("Beta.app"), "org.sample.app.pro")
        let first = vault(a), second = vault(b), legacy = vault(nil)
        let one = first.catalog.scan().items
        let two = second.catalog.scan().items
        try expect(one.count == 3 && two.count == 3)
        try reject { _ = try first.clean(two, []) }
        try reject { _ = try first.clean(one.filter { $0.kind != .app }, []) }
        try expect(try first.clean(one, []).done == 3)
        try expect(two.allSatisfy { fm.fileExists(atPath: $0.url.path) })
        let receipt = try legacy.history().first!
        try expect(receipt.target == a && receipt.ownerName == a.name)
        try expect(try second.history() == [receipt])
        try expect(try second.restore(receipt).done == 3)
        try expect(try first.history().isEmpty)
        try expect(first.catalog.scan().items == one)
        print("PASS app-scoped backup and restore across owners, .APP and .app identifiers")

        let applicationOnly = one.filter { $0.kind == .app }
        try expect(try first.trashFiles(applicationOnly) { url in
            precondition(url.path == a.url?.path)
            try fm.moveItem(at: url, to: sink.appendingPathComponent(url.lastPathComponent))
        }.done == 1)
        let orphan = vault(AppTarget(name: a.name, bundleID: a.bundleID, url: nil, version: nil))
        let leftover = orphan.catalog.scan()
        try expect(!leftover.incompatible && leftover.items.count == 2)
        try expect(try first.history().isEmpty)
        try expect(try orphan.clean(leftover.items, []).done == 2)
        let backup = try legacy.history().first!
        try expect(backup.target?.url == nil && backup.target?.bundleID == a.bundleID)
        try expect(try legacy.restore(backup).done == 2)
        try expect(two.allSatisfy { fm.fileExists(atPath: $0.url.path) })
        print("PASS app-only removal leaves settings intact, exact orphan cleanup and restore")

        let other = try sample(root.appendingPathComponent("Outside.app"), "org.sample.misc")
        let custom = vault(other)
        try reject { _ = try custom.clean(custom.catalog.scan().items, []) }
        try expect(try second.clean(two, []).done == 3)
        let original = try second.history().first!
        let manifest = second.folder(original).appendingPathComponent("Backup.json")
        var tampered = original
        tampered.target = other
        try JSONEncoder().encode(tampered).write(to: manifest, options: .atomic)
        try expect(try legacy.history().isEmpty)
        try reject { _ = try second.restore(tampered) }
        tampered.target = a
        try JSONEncoder().encode(tampered).write(to: manifest, options: .atomic)
        try reject { _ = try legacy.restore(tampered) }
        try JSONEncoder().encode(original).write(to: manifest, options: .atomic)
        try expect(try legacy.restore(original).done == 3)
        print("PASS custom app backup refusal and tampered cross-app receipt rejection")
    }
}
