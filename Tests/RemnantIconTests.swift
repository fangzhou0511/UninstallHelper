import AppKit

// All URLs refer to a single, private synthetic fixture. live:false disables
// Launch Services lookups. No Finder, preferences, real Trash or installed app.
@main struct RemnantIconTests {
    private static func check(_ value: @autoclosure () throws -> Bool, line: Int = #line) throws {
        if try !value() { throw Problem("RemnantIconTests.swift failed at line \(line)") }
    }

    static func main() throws {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
            .appendingPathComponent(".build", isDirectory: true)
        try requireDirectory(base)
        let root = base.appendingPathComponent("IconFixtures-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let home = root.appendingPathComponent("Home")
        let apps = root.appendingPathComponent("Applications")
        try fm.createDirectory(at: home.appendingPathComponent("Library/Application Support"),
                               withIntermediateDirectories: true)
        func write(_ url: URL, _ data: Data) throws {
            precondition(url.path.hasPrefix(root.path + "/"))
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .withoutOverwriting)
        }
        func bitmap(transparent: Bool = false) -> Data {
            let c = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 512,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            if !transparent {
                c.setFillColor(CGColor(red: 0.07, green: 0.28, blue: 0.93, alpha: 1))
                c.fillEllipse(in: CGRect(x: 4, y: 4, width: 120, height: 120))
            }
            return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
        }
        func icns(_ png: Data) -> Data {
            func size(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) } }
            return Data("icns".utf8) + size(png.count+16) + Data("ic07".utf8) + size(png.count+8) + png
        }
        func sample(_ name: String, declared: String = "Logo", bytes: Data? = nil,
                    file: String = "Logo.icns", base: URL? = nil) throws -> AppTarget {
            let url = (base ?? apps).appendingPathComponent(name + ".app", isDirectory: true)
            let id = "org.synthetic." + name
            let info = ["CFBundlePackageType":"APPL", "CFBundleIdentifier":id, "CFBundleDisplayName":"示例" + name,
                        "CFBundleShortVersionString":"1.0", "CFBundleIconFile":declared]
            try write(url.appendingPathComponent("Contents/Info.plist"),
                      PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0))
            if let bytes { try write(url.appendingPathComponent("Contents/Resources/" + file), bytes) }
            return AppTarget(name: "untrusted", bundleID: id, url: url, version: "1.0")
        }
        func vault(_ app: AppTarget? = nil) -> Vault {
            Vault(catalog: Catalog(home: home, applications: apps, live: false, target: app))
        }
        let png = bitmap()
        let alpha = try sample("Alpha", bytes: icns(png))
        let beta = try sample("Beta", declared: "Icon.png", bytes: png, file: "Icon.png")
        let empty = try sample("Missing")
        let hidden = try sample("Hidden", declared: "Icon.png", bytes: bitmap(transparent: true), file: "Icon.png")
        let found = try RemnantIcons.lookup(["ORG.SYNTHETIC.ALPHA", beta.bundleID, "org.synthetic.Alpha.helper",
                                              "com.apple.Test", empty.bundleID, hidden.bundleID],
                                           installed: [alpha,beta,empty,hidden], vault: vault(), backups: [])
        try check(found.count == 4)
        for app in [alpha, beta] {
            guard let badge = found[app.bundleID.lowercased()], let data = badge.png,
                  let bitmap = NSBitmapImageRep(data: data) else { throw Problem("Missing icon for " + app.bundleID) }
            try check(badge.name == "示例" + app.url!.deletingPathExtension().lastPathComponent)
            try check(bitmap.pixelsWide == 96 && bitmap.pixelsHigh == 96)
            try check(data.count < 100_000)
        }
        try check(found["org.synthetic.missing"]?.name == "示例Missing" && found["org.synthetic.missing"]?.png == nil)
        try check(found["org.synthetic.hidden"]?.png == nil)
        print("PASS exact IDs, verified app names, ICNS and PNG thumbnails, missing and transparent icons")

        let copied = AppTarget(name: "wrong", bundleID: beta.bundleID, url: alpha.url, version: "1.0")
        try check(RemnantIcons.badge(for: copied) == nil)
        let changed = AppTarget(name: "wrong", bundleID: alpha.bundleID, url: alpha.url, version: "2.0")
        try check(RemnantIcons.badge(for: changed) == nil)
        let trash = try sample("Discarded", bytes: icns(png), base: home.appendingPathComponent(".Trash"))
        try check(RemnantIcons.badge(for: trash) == nil)
        let bad = try sample("Relative", declared: "../Other.png")
        try write(bad.url!.appendingPathComponent("Contents/Other.png"), png)
        try check(RemnantIcons.badge(for: bad)?.png == nil)
        let linked = try sample("Linked")
        let link = linked.url!.appendingPathComponent("Contents/Resources/Logo.icns")
        try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: alpha.url!.appendingPathComponent("Contents/Resources/Logo.icns"))
        try check(RemnantIcons.badge(for: linked)?.png == nil)
        let redirect = try sample("Redirect")
        try fm.createSymbolicLink(at: redirect.url!.appendingPathComponent("Contents/Resources"),
                                  withDestinationURL: alpha.url!.appendingPathComponent("Contents/Resources"))
        try check(RemnantIcons.badge(for: redirect)?.png == nil)
        let alias = apps.appendingPathComponent("Alias.app")
        try fm.createSymbolicLink(at: alias, withDestinationURL: alpha.url!)
        let linkedApp = AppTarget(name: "Alias", bundleID: alpha.bundleID, url: alias, version: alpha.version)
        try check(RemnantIcons.badge(for: linkedApp) == nil)
        let badInfo = apps.appendingPathComponent("Unsafe.app")
        try fm.createDirectory(at: badInfo.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: badInfo.appendingPathComponent("Contents/Info.plist"),
                                  withDestinationURL: alpha.url!.appendingPathComponent("Contents/Info.plist"))
        let invalid = AppTarget(name: "Unsafe", bundleID: alpha.bundleID, url: badInfo, version: alpha.version)
        try check(RemnantIcons.badge(for: invalid) == nil)
        print("PASS ID and version mismatches, simulated Trash, traversal, metadata, file and directory symlinks")

        let store = vault(alpha)
        let plan = store.catalog.scan().items
        try check(plan.count == 1 && plan.first?.kind == .app)
        try check(try store.clean(plan, []).done == 1)
        let backup = try store.history().first!
        let payload = store.folder(backup).appendingPathComponent(backup.files[0].token.uuidString)
        try check(payload.pathExtension.isEmpty && RemnantIcons.badge(for: alpha) == nil)
        func lookup(_ b: Backup) throws -> LocalAppBadge? {
            try RemnantIcons.lookup([alpha.bundleID], installed: [], vault: vault(), backups: [b])["org.synthetic.alpha"]
        }
        try check(try lookup(backup)?.png != nil)
        var forged = backup
        forged.target = AppTarget(name: "tampered", bundleID: alpha.bundleID, url: alpha.url, version: alpha.version)
        try check(try lookup(forged) == nil)
        try fm.moveItem(at: payload, to: root.appendingPathComponent("Original"))
        try fm.copyItem(at: root.appendingPathComponent("Original"), to: payload)
        try check(try lookup(backup) == nil)
        print("PASS verified extensionless backup, changed manifest and substituted payload refusal")
    }
}
