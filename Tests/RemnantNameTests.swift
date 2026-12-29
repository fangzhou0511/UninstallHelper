import AppKit
import Darwin

// All identity and evidence inputs are synthetic. Only read the project's own
// offline brand assets. Never query Launch Services, preferences or user apps.
private func check(_ value: @autoclosure () throws -> Bool, _ detail: String = "", line: Int = #line) throws {
    if try !value() { throw Problem("RemnantNameTests.swift:\(line) " + detail) }
}

private func app(_ id: String, name: String = "Preview") -> AppTarget {
    AppTarget(name: name, bundleID: id, url: nil, version: nil)
}

private func cache(_ target: AppTarget) -> RemnantEvidence {
    RemnantEvidence(locations: ["Caches"], bytes: 4096, byPath: ["Library/Caches/" + target.bundleID: 4096])
}

private func cacheItem(_ target: AppTarget) -> Item {
    let key = "Library/Caches/" + target.bundleID
    let url = URL(fileURLWithPath: "/Synthetic/Home/" + key, isDirectory: true)
    var info = stat()
    info.st_mode = mode_t(S_IFDIR)
    return Item(id: key, url: url, kind: .cache, identity: Identity(info), bytes: 4096)
}

private func protected(_ info: RemnantName, _ target: AppTarget, line: Int = #line) throws {
    let owner = info.advice(target, cache(target))
    try check(owner.risk != .low && !owner.hasLowRiskCache, target.bundleID, line: line)
    try check(RemnantAdvice.item(cacheItem(target), owner: owner).risk != .low, target.bundleID, line: line)
}

private func localBadge(_ name: String, _ red: UInt8) throws -> LocalAppBadge {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 32, bitsPerPixel: 32),
          let bytes = bitmap.bitmapData else { throw Problem("Synthetic bitmap unavailable") }
    for offset in stride(from: 0, to: 8 * 8 * 4, by: 4) {
        bytes[offset] = red
        bytes[offset + 1] = 12
        bytes[offset + 2] = 30
        bytes[offset + 3] = 255
    }
    guard let png = bitmap.representation(using: .png, properties: [:]),
          NSImage(data: png)?.isValid == true else { throw Problem("Synthetic icon unavailable") }
    return LocalAppBadge(name: name, png: png)
}

@main struct RemnantNameTests {
    static func main() throws {
        let tests: [(String, () throws -> Void)] = [
            ("Chinese titles and case-insensitive aliases", aliases),
            ("full identifier match versus lookalikes", exact),
            ("unconfirmed helpers and inferred titles", inferred),
            ("known extensions, shared and system components", components),
            ("local name, icon and search alias precedence", local),
            ("component and parent icon precedence", inherited),
            ("shared Adobe family keeps its protection with a local badge", adobe),
            ("identity is not permission to discard user data", risks),
            ("offline SVGs, color table and manifest", brands)
        ]
        var failures = 0
        for (title, run) in tests {
            do { try run(); print("PASS", title) }
            catch { failures += 1; print("FAIL", title, error.localizedDescription) }
        }
        if failures != 0 { exit(1) }
    }

    private static func aliases() throws {
        let examples: [(String, String)] = [
            ("COM.TENCENT.XinWEChat", "微信"), ("com.tencent.wechat", "微信"),
            ("com.electron.LARK", "飞书"), ("com.netease.163music", "网易云音乐"),
            ("com.eusoft.ting.fr", "每日法语听力"), ("COM.11BITSTUDIOS.FROSTPUNK", "冰汽时代"),
            ("com.surteesstudios.Bartender", "Bartender"), ("com.surteesstudios.Bartender-setapp", "Bartender"),
            ("com.microsoft.Teams", "Microsoft Teams"), ("com.microsoft.Teams2", "Microsoft Teams"),
            ("org.telegram.desktop", "Telegram"), ("ru.keepcoder.Telegram", "Telegram")
        ]
        for (key, title) in examples {
            let target = app(key)
            let before = target.id
            let info = RemnantNames.resolve(target)
            try check(info.recognized && !info.component && !info.shared, key)
            try check(info.title == title && !info.detail.isEmpty && !info.source.isEmpty, key)
            try check(info.advice(target, cache(target)).risk == .low, key)
            try check(target.id == before && target.bundleID == key)
        }
    }

    private static func exact() throws {
        let known = app("Com.OpenAI.Chat")
        let info = RemnantNames.resolve(known)
        try check(info.title == "ChatGPT" && info.brand == "openai" && info.recognized)
        // A case-folded display lookup must not retarget the actual cleanup key.
        try check(info.advice(known, cache(app("com.openai.chat"))).risk != .low)
        for key in ["com.openai.ChatBeta", "com.openai.chat.unrelated", "fake.com.openai.chat",
                    "org.vendor.xinWeChat", "com.tencent.wechat-copy", "com.tencent.wechat.backup",
                    "com.adobe.csxsOther.11", "org.other.spotify.client"] {
            let target = app(key, name: "ChatGPT")
            let result = RemnantNames.resolve(target)
            try check(!result.recognized && result.brand == nil && result.png == nil, key)
            try protected(result, target)
        }
    }

    private static func inferred() throws {
        let parent = try localBadge("自研工具", 50)
        for key in ["org.preview.Widget.Helper", "org.preview.Agent", "unity.defaultcompany.PreviewGame",
                    "local.photokit.tests.1234", "local.slate.Generated-12345678-AAAA-4444-8888-888888888888",
                    "com.openai.chat.UnknownModule", "org.unlisted.Unconfirmed"] {
            let target = app(key)
            let info = RemnantNames.resolve(target, badges: ["org.preview.widget": parent])
            try check(!info.recognized && info.component && !info.title.isEmpty, key)
            try check(info.brand == nil && info.png == nil, key)
            try protected(info, target)
        }
        let child = RemnantNames.resolve(app("org.preview.Widget.Helper"), badges: ["org.preview.widget": parent])
        try check(child.title.contains("自研工具") && child.shared)
        try check(RemnantNames.resolve(app("local.slate.tests.ABCD")).title.contains("测试"))
        let testIDs = ["local.aiwatch.hover-12345678-1234-1234-1234-123456789ABC": "AIWatch",
                       "local.lens.tests.t12345678123412341234123456789abc": "Lens",
                       "local.example.ShelfQA": "随手盒", "local.example.ShelfSample": "随手盒"]
        for (key, name) in testIDs {
            let target = app(key)
            let hint = RemnantNames.resolve(target)
            try check(hint.title.contains(name) && hint.detail.contains("测试"), key)
            try protected(hint, target)
        }
        let unity = RemnantNames.resolve(app("unity.defaultcompany.PreviewGame"))
        try check(unity.title.contains("Unity") && unity.detail.contains("存档"), "Unity project hint")
        for key in ["org.unknown.Helper", "org.example.Agent", "unity.defaultcompany.PreviewGame"] {
            let target = app(key)
            let match = RemnantNames.resolve(target, badges: [key.lowercased(): parent])
            try check(match.component && match.png == parent.png, key)
            try protected(match, target)
        }
    }

    private static func components() throws {
        let helperIDs = ["com.electron.lark.font_workaround", "com.openai.chat.StatsigService",
                         "com.macpaw.CleanMyMac4.HealthMonitor", "com.eltima.FolxAgent"]
        let sharedIDs = ["com.microsoft.office", "com.tencent.bugly", "com.google.Keystone.Agent",
                         "com.sogou.SogouPreference", "org.swift.swiftpm", "org.sparkle-project.Sparkle.Autoupdate"]
        for key in helperIDs + sharedIDs {
            let target = app(key)
            let info = RemnantNames.resolve(target)
            try check(info.recognized && info.component && info.shared == sharedIDs.contains(key), key)
            try protected(info, target)
        }
        let system = app("com.apple.preview")
        try protected(RemnantNames.resolve(system), system)
    }

    private static func local() throws {
        let local = try localBadge("微信工作版", 38)
        let target = app("Com.TenCent.XinWeChat")
        let info = RemnantNames.resolve(target, badges: ["com.tencent.xinwechat": local])
        try check(info.title == local.name && info.png == local.png && info.recognized)
        try check(info.keywords.contains("微信") && info.keywords.contains(local.name))
        try check(info.source.contains("本机"))
        let noIcon = RemnantNames.resolve(target, badges: [
            "com.tencent.xinwechat": LocalAppBadge(name: "公司聊天", png: nil)
        ])
        try check(noIcon.title == "公司聊天" && noIcon.png == nil && noIcon.brand == "wechat")
        let unknown = app("org.acme.PrivateTool")
        let match = RemnantNames.resolve(unknown, badges: ["org.acme.privatetool": local])
        try check(match.title == local.name && match.png == local.png && match.recognized && match.brand == nil)
        var caution = cache(unknown)
        caution.caution = true
        try check(match.advice(unknown, caution).risk == .keep)
    }

    private static func inherited() throws {
        let target = app("com.openai.chat.RemoteFeatureFlags")
        let parent = try localBadge("本机 ChatGPT", 77)
        let own = try localBadge("组件内置名", 211)
        try check(own.png != parent.png)
        let ids = RemnantNames.lookupIDs([target, target])
        try check(ids.contains(target.bundleID) && ids.contains("com.openai.chat"))
        let parentOnly = RemnantNames.resolve(target, badges: ["com.openai.chat": parent])
        try check(parentOnly.png == parent.png && parentOnly.component && parentOnly.title.contains("功能配置"))
        try protected(parentOnly, target)
        let local = RemnantNames.resolve(target, badges: ["com.openai.chat": parent, target.bundleID.lowercased(): own])
        try check(local.png == own.png && local.component && local.title == parentOnly.title)
        try check(local.keywords.contains(own.name))
        try protected(local, target)
        let shared = app("com.microsoft.office")
        let sharedMatch = RemnantNames.resolve(shared, badges: [shared.bundleID: own])
        try check(sharedMatch.png == own.png && sharedMatch.shared)
        try protected(sharedMatch, shared)
    }

    private static func adobe() throws {
        let target = app("com.adobe.CSXS.11")
        let expected = RemnantNames.resolve(target)
        try check(expected.component && expected.shared && expected.brand == "adobe")
        try protected(expected, target)
        let local = try localBadge("本机扩展", 128)
        let known = RemnantNames.resolve(target, badges: [target.bundleID.lowercased(): local])
        try check(known.component && known.shared && known.png == local.png, "Adobe CSXS lost role or icon")
        try protected(known, target)
    }

    private static func risks() throws {
        let target = app("com.tencent.qq")
        let info = RemnantNames.resolve(target)
        try check(info.advice(target, nil).risk != .low)
        let paths = ["Library/Caches/" + target.bundleID, "Library/Application Support/" + target.bundleID]
        let mixed = RemnantEvidence(locations: ["Caches", "Application Support"], bytes: 8192,
                                     byPath: [paths[0]: 4096, paths[1]: 4096])
        let owner = info.advice(target, mixed)
        try check(mixed.strong && owner.risk == .keep && owner.hasLowRiskCache)
        try check(RemnantAdvice.item(cacheItem(target), owner: owner).risk == .low)
        let preferences = RemnantEvidence(locations: ["Preferences", "Caches"], bytes: 8192,
            byPath: [paths[0]: 4096, "Library/Preferences/" + target.bundleID + ".plist": 4096])
        let review = info.advice(target, preferences)
        try check(review.risk == .review && review.hasLowRiskCache)
        let support = RemnantEvidence(locations: ["Application Support"], bytes: 4096, byPath: [paths[1]: 4096])
        try check(!info.advice(target, support).hasLowRiskCache)
        var incomplete = cache(target)
        incomplete.incomplete = 1
        try check(info.advice(target, incomplete).risk == .keep && !info.advice(target, incomplete).hasLowRiskCache)
        try check(info.advice(target, RemnantEvidence(locations: ["Caches"])).risk != .low)
    }

    private static func brands() throws {
        let project = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath()
        let folder = project.appendingPathComponent("Artwork/Brands", isDirectory: true)
        try requireDirectory(folder)
        func resource(_ file: String) throws -> URL {
            guard !file.contains("/"), !file.contains("..") else { throw Problem("Bad resource name") }
            let path = folder.appendingPathComponent(file, isDirectory: false)
            guard let status = try metadata(path), status.st_mode & S_IFMT == S_IFREG else {
                throw Problem("Missing or linked resource " + file)
            }
            return path
        }
        struct Sources: Decodable { struct Icon: Decodable { let hex: String }; let icons: [String: Icon] }
        let colors = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: resource("Colors.json")))
        let manifest = try JSONDecoder().decode(Sources.self, from: Data(contentsOf: resource("Sources.json")))
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let slugs = Set(files.filter { $0.hasSuffix(".svg") }.map { String($0.dropLast(4)) })
        try check(!slugs.isEmpty && slugs == Set(colors.keys) && slugs == Set(manifest.icons.keys))
        for key in slugs.sorted() {
            guard let color = colors[key], color.count == 6, UInt32(color, radix: 16) != nil,
                  manifest.icons[key]?.hex == color else { throw Problem("Missing or invalid tint for " + key) }
            let svg = try resource(key + ".svg")
            guard let image = NSImage(contentsOf: svg), image.isValid, image.size.width > 0, image.size.height > 0
            else { throw Problem("Cannot decode local SVG " + key) }
        }
        let pairs = ["com.tencent.WeChat": "wechat", "com.openai.chat": "openai",
                     "com.adobe.Photoshop": "adobephotoshop", "com.spotify.client": "spotify",
                     "com.google.chrome": "googlechrome", "com.netease.163music": "neteasecloudmusic",
                     "com.tencent.qq": "tencentqq", "com.unity3d.unityhub": "unity"]
        for (id, brand) in pairs {
            try check(RemnantNames.resolve(app(id)).brand == brand && slugs.contains(brand), id)
        }
        print("Verified", slugs.count, "project SVG files")
    }
}
