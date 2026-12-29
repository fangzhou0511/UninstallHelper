import SwiftUI
import AppKit

@main
@MainActor
struct Launcher {
    static func main() {
        let app = NSApplication.shared
        let delegate = Delegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = Model()
    var window: NSWindow!
    private var navigationGestures: NavigationGestures?

    @objc private func chooseApp() {
        guard window.attachedSheet == nil else { return }
        model.chooseApp()
    }

    @objc private func chooseFolder() {
        guard model.busy == nil else { return }
        if let document = model.browser.document {
            model.browser.openDocument(document)
            return
        }
        guard window.attachedSheet == nil else { return }
        model.navigate(.analysis)
        model.browser.choose()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let primary = NSMenu()
        primary.addItem(withTitle: "关于卸载助手", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        primary.addItem(.separator())
        primary.addItem(withTitle: "隐藏卸载助手", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        primary.addItem(withTitle: "退出卸载助手", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = primary
        let fileMenu = NSMenu(title: "文件")
        let choose = fileMenu.addItem(withTitle: "选择卸载应用…", action: #selector(chooseApp), keyEquivalent: "o")
        choose.keyEquivalentModifierMask = [.command, .shift]
        choose.target = self
        fileMenu.addItem(withTitle: "分析文件夹…", action: #selector(chooseFolder), keyEquivalent: "o").target = self
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = fileMenu
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
        let windows = NSMenu(title: "窗口")
        windows.addItem(withTitle: "最小化", action: #selector(NSWindow.miniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "缩放", action: #selector(NSWindow.zoom(_:)), keyEquivalent: "")
        windows.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = windows
        NSApp.mainMenu = menu
        let size = NSSize(width: 1056, height: 696)
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
        window = win
        win.title = "卸载助手"
        win.isReleasedWhenClosed = false
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.delegate = self
        let minimum = NSSize(width: 924, height: 572)
        let hosting = NSHostingView(rootView: MainView(model: model))
        hosting.sizingOptions = [.minSize]
        hosting.frame = NSRect(origin: .zero, size: size)
        win.contentView = hosting
        win.contentMinSize = minimum
        win.center()
        #if RENDER
        if let file = NSImage(contentsOfFile: "Artwork/AppIcon.icns") { NSApp.applicationIconImage = file }
        let test = CommandLine.arguments.contains("--samples")
        win.appearance = NSAppearance(named: .aqua)
        model.apply(PreviewData.empty())
        model.apps = test ? PreviewData.apps : AppTarget.installed()
        model.runningIDs = test ? ["org.example.Notebook"] : Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        print("应用列表数量", model.apps.count)
        if test {
            let sizes: [Int64] = [76_884_553, 123_000_000, 1_834_000_000, 340_000_000,
                                  550_120_345, 103_883_871, 555_000_000, 23_000_000]
            model.appSizes = Dictionary(uniqueKeysWithValues: zip(model.apps.map(\.id), sizes))
        } else {
            model.measureApps(refresh: true, previous: [])
            let limit = Date().addingTimeInterval(30)
            while model.measuringApps && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        if test {
            model.disk = DiskSpace(total: 494408000000, free: 146230000000)
            for (index, app) in model.apps.enumerated() {
                let unit = Int64(index + 1) * 1_000_000
                model.relatedSizes[app.id] = AppStorage(cache: unit * 21, settings: unit * 2,
                                                      data: unit * 37, protectedCount: index == 2 ? 1 : 0)
            }
        }
        render(hosting, "概览")
        if test {
            model.page = .slim
            render(hosting, "瘦身预览")
        }
        model.page = .files
        render(hosting, "应用列表")
        if test {
            model.appOrder = .largest
            model.markedApps = [PreviewData.apps[2].id, PreviewData.apps[4].id]
            render(hosting, "批量卸载")
            model.batchPlans = [BatchPlan(app: PreviewData.apps[0], items: PreviewData.universal().scan.items,
                                          blocked: nil, issues: []),
                                BatchPlan(app: PreviewData.apps[2], items: [], blocked: nil, issues: []),
                                BatchPlan(app: PreviewData.apps[1], items: [], blocked: "请先退出正在运行的 Notebook，再重新扫描。", issues: [])]
            model.batchIncluded = Set(model.batchPlans.prefix(2).map(\.id))
            let preview = NSHostingView(rootView: BatchReviewView(model: model).background(Color(nsColor: .windowBackgroundColor)))
            preview.frame = NSRect(origin: .zero, size: preview.fittingSize)
            render(preview, "批量核对")
            win.appearance = NSAppearance(named: .darkAqua)
            render(hosting, "深色批量")
            win.appearance = NSAppearance(named: .aqua)
            model.markedApps = []
            model.batchPlans = []
            model.batchIncluded = []
        }
        model.activeApp = PreviewData.apps[0]
        model.expanded = Set(Kind.allCases)
        model.apply(PreviewData.universal())
        render(hosting, "通用卸载")
        model.page = .system
        render(hosting, "通用设置")
        model.expanded = []
        model.activeApp = .bartender
        let current = test ? PreviewData.empty() : Snapshot.read(model.vault)
        model.apply(current)
        if test { model.registrationCache = .loaded([appID]) }
        for page in [Page.files, .analysis, .system, .traces, .backups] {
            model.page = page
            win.appearance = NSAppearance(named: .aqua)
            render(hosting, page.rawValue)
        }
        if test { renderNavigationSample(hosting) }
        model.page = .analysis
        let example = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        model.browser.start(example)
        let deadline = Date().addingTimeInterval(15)
        while model.browser.processing && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        guard model.browser.report != nil else { print("无法生成分析预览", model.browser.message ?? ""); exit(1) }
        render(hosting, "分析预览")
        let browser = model.browser
        if let sources = browser.report?.entries.first(where: { $0.parent == 0 && $0.url.lastPathComponent == "Sources" }) {
            browser.enter(sources.id)
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            browser.setPicked(Array(browser.rows.prefix(2)), true)
            render(hosting, "子文件夹")
            let review = NSHostingView(rootView: FolderReview(browser: browser, report: browser.report!).background(Color(nsColor: .windowBackgroundColor)))
            review.frame = NSRect(origin: .zero, size: review.fittingSize)
            render(review, "清理确认")
            browser.enter(0)
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            render(hosting, "多层勾选")
            browser.clearSelection()
        }
        win.appearance = NSAppearance(named: .darkAqua)
        model.browser.setMode(.all)
        render(hosting, "所有文件预览")
        model.page = .files
        win.appearance = NSAppearance(named: .darkAqua)
        render(hosting, "深色")
        model.apply(PreviewData.protectedOnly())
        render(hosting, "受保护")
        win.appearance = NSAppearance(named: .aqua)
        render(hosting, "受保护浅色")
        model.apply(PreviewData.mixed())
        render(hosting, "混合文件")
        model.page = .traces
        render(hosting, "历史样本")
        model.page = .backups
        render(hosting, "备份样本")
        model.page = .files
        model.expanded.insert(.settings)
        win.setContentSize(minimum)
        hosting.frame = NSRect(origin: .zero, size: minimum)
        render(hosting, "展开预览")
        model.apply(PreviewData.empty())
        render(hosting, "小窗口")
        win.appearance = NSAppearance(named: .darkAqua)
        model.page = .system
        render(hosting, "小窗口设置")
        model.page = .analysis
        render(hosting, "小窗口分析")
        model.page = .files
        model.activeApp = nil
        render(hosting, "小窗口列表")
        model.page = .overview
        render(hosting, "小窗口概览")
        if test {
            model.recordIssues(["请先退出正在运行的 Notebook，再重新扫描。"], subject: "Notebook", app: PreviewData.apps[1])
            model.recordIssues(["未能读取应用的受保护容器。"], subject: "Paper Notes", app: PreviewData.apps[0])
            model.page = .diagnostics
            render(hosting, "诊断预览")
            model.showRemnants = true
            model.page = .remnants
            let samples = [("com.tencent.xinWeChat", ["Caches"]),
                           ("com.adobe.Photoshop", ["Preferences", "Caches"]),
                           ("com.openai.chat", ["Application Support", "HTTPStorages", "Caches"]),
                           ("com.google.Keystone.Agent", ["Preferences"]),
                           ("com.microsoft.teams", ["WebKit"]),
                           ("org.example.Unknown.Helper", ["Caches"])]
            model.remnants = []
            model.evidence = [:]
            model.residualPlans = []
            for (i, sample) in samples.enumerated() {
                let raw = AppTarget(name: sample.0, bundleID: sample.0, url: nil, version: nil)
                let info = RemnantNames.resolve(raw)
                let app = AppTarget(name: info.title, bundleID: raw.bundleID, url: nil, version: nil)
                model.remnants.append(app)
                model.remnantNames[app.id] = info
                var proof = RemnantEvidence(locations: sample.1, caution: i == 3)
                var items: [Item] = []
                for folder in sample.1 {
                    let plist = folder == "Preferences"
                    let key = "Library/" + folder + "/" + app.bundleID + (plist ? ".plist" : "")
                    let bytes = Int64(i+1) * (plist ? 3048 : 10244096)
                    proof.byPath[key] = bytes
                    proof.bytes += bytes
                    var data = stat()
                    data.st_mode = mode_t(plist ? S_IFREG : S_IFDIR)
                    let kind: Kind = plist || folder == "Application Support" ? .settings : .cache
                    items.append(Item(id: key, url: URL(fileURLWithPath: "/Preview/" + key),
                                      kind: kind, identity: Identity(data), bytes: bytes))
                }
                model.evidence[app.id] = proof
                let advice = info.advice(app,proof)
                let ids = Set(items.filter { RemnantAdvice.item($0,owner:advice).risk != .keep }.map(\.id))
                model.residualPlans.append(.preview(app: app, items: items, defaults: ids, evidence: proof))
                model.residualPicks[app.id] = ids
            }
            win.appearance = NSAppearance(named: .aqua)
            render(hosting, "小窗口残留")
            win.setContentSize(size)
            hosting.frame = NSRect(origin: .zero, size: size)
            render(hosting, "残留预览")
            model.markedRemnants = Set(model.remnants.prefix(2).map(\.id))
            render(hosting, "残留多选")
            win.appearance = NSAppearance(named:.darkAqua)
            render(hosting, "深色残留多选")
            model.markedRemnants = []
            win.appearance = NSAppearance(named: .aqua)
            model.riskFilter = .low
            render(hosting, "低风险筛选")
            model.riskFilter = nil
            let review = NSHostingView(rootView: RemnantReview(model: model).background(Color(nsColor: .windowBackgroundColor)))
            review.frame = NSRect(origin: .zero, size: review.fittingSize)
            render(review, "残留批量建议")
            precondition(model.checkedLowRisk.values.reduce(0) { $0 + $1.count } == 3)
            precondition(model.residualCount == 4)
            model.residualPicks = model.checkedLowRisk
            render(review, "仅低风险勾选")
            model.activeApp = model.remnants[2]
            model.page = .files
            model.apply(Snapshot(scan: Scan(items: model.residualPlans[2].items), backups: []))
            model.expanded = Set(Kind.allCases)
            render(hosting, "残留建议详情")

            model.page = .remnants
            model.activeApp = nil
            model.apply(PreviewData.empty())
            model.remnants = Array(model.remnants.prefix(4))
            let small = [
                "local.aiwatch.hover-00000000-0000-4000-8000-000000009B12",
                "local.lens.tests.t00000000000040008000000000008a2d",
                "local.preview.ShelfQA", "local.preview.ShelfSample",
                "com.tencent.qq", "org.mozilla.firefox", "org.videolan.vlc",
                "com.electron.lark", "com.google.Chrome", "com.appleton.Editor",
                "unity.DefaultCompany.PreviewGame"
            ]
            for id in small {
                let target = AppTarget(name: id, bundleID: id, url: nil, version: nil)
                let hint = RemnantNames.resolve(target)
                model.remnants.append(AppTarget(name: hint.title, bundleID: id, url: nil, version: nil))
                model.remnantNames[target.id] = hint
                model.evidence[target.id] = RemnantEvidence(locations: ["Preferences"], bytes: 4096,
                    byPath: ["Library/Preferences/" + id + ".plist": 4096])
            }
            render(hosting, "残留聚合")
            model.expandedRemnantGroups = [.tests]
            model.markedRemnants = [model.remnants[4].id, model.remnants[6].id]
            render(hosting, "展开测试偏好")
            model.appQuery = "AIWatch"
            render(hosting, "搜索折叠项")
            model.appQuery = ""
            model.expandedRemnantGroups = []
            win.appearance = NSAppearance(named: .darkAqua)
            win.setContentSize(minimum)
            hosting.frame = NSRect(origin: .zero, size: minimum)
            render(hosting, "小窗口聚合")
        }
        NSApp.terminate(nil)
        #else
        if CommandLine.arguments.contains("--analysis") { model.page = .analysis }
        else if CommandLine.arguments.contains("--remnants") {
            model.showRemnants = true
            model.page = .remnants
        }
        navigationGestures = NavigationGestures(window: win) { [weak self] forward in
            self?.model.travel(forward: forward) ?? false
        }
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        model.reload()
        #endif
    }

    func applicationDidBecomeActive(_ notification: Notification) { model.returnedFromFinder() }
    func windowShouldClose(_ sender: NSWindow) -> Bool { model.busy == nil }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model.busy == nil ? .terminateNow : .terminateCancel
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    #if RENDER
    private func renderNavigationSample(_ hosting: NSView) {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(".build")
            .appendingPathComponent("Activity-" + UUID().uuidString)
        let directory = root.appendingPathComponent("项目资料", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let files = ["交付/设计资源_v3.zip", "交付/设计资源_v2.zip", "历史版本/春季画册.tar.gz",
                     "历史版本/插画合集.zip", "交付/样稿.pdf", "历史版本/封面.png"]
        for (i,key) in files.enumerated() {
            let url = directory.appendingPathComponent(key)
            try! fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try! Data(repeating: 0, count: (files.count-i)*123456).write(to: url, options:.withoutOverwriting)
            try! fm.setAttributes([.modificationDate: Date().addingTimeInterval(-Double([2,50,417,550,7,60][i])*86400)],
                                  ofItemAtPath:url.path)
        }
        let browser = model.browser
        func settle() {
            let limit = Date().addingTimeInterval(6)
            while browser.processing || browser.sorting {
                precondition(Date() < limit)
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }
        model.page = .files
        model.analyze(directory)
        settle()
        precondition(browser.report != nil && model.page == .analysis)
        precondition(model.travel(forward:false) && model.page == .files && model.activeApp == .bartender)
        precondition(model.travel(forward:true) && model.page == .analysis)
        render(hosting,"分析返回")
        browser.filter(.archive)
        settle()
        precondition(browser.rows.count == 4 && browser.breakdown.recentlyModified == 1 && browser.breakdown.older == 2)
        render(hosting,"文件使用情况")
        browser.setPicked([browser.rows[0]], true)
        precondition(model.travel(forward:false))
        settle()
        precondition(browser.kind == nil && browser.selection.count == 1)
        precondition(model.travel(forward:true))
        settle()
        precondition(browser.kind == .archive && browser.selection.count == 1)
        print("PASS detail → analysis root → category back/forward, selection and date summaries")
        browser.forget()
    }

    func render(_ view: NSView, _ name: String) {
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.42))
        let bounds = view.bounds
        let scale = name == "应用列表" || name == "通用卸载" || name == "子文件夹" || name == "分析预览" || name == "残留文件" || name == "文件夹分析" ? 2 : 1
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width) * scale, pixelsHigh: Int(bounds.height) * scale,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { print("Invalid preview bounds", bounds); exit(2) }
        rep.size = bounds.size
        view.cacheDisplay(in: bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/" + name + ".png"))
    }
    #endif
}
