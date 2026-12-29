import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct MainView: View {
    @ObservedObject var model: Model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragging = false

    private var isEmpty: Bool {
        guard model.ready else { return false }
        if model.page == .files && model.activeApp == nil { return false }
        switch model.page {
        case .files: return model.scan.items.isEmpty && model.scan.issues.isEmpty && !model.scan.incompatible
        case .backups: return model.snapshot.backups.isEmpty && model.snapshot.backupError == nil
        case .traces: return model.scan.traces.isEmpty && !model.scan.incompatible
        case .system, .analysis, .overview, .slim, .remnants, .diagnostics: return false
        }
    }

    private var hasActions: Bool {
        (model.page == .files && model.activeApp != nil && !model.scan.items.isEmpty) ||
        (model.page == .traces && !model.scan.traces.isEmpty)
    }

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(model: model)
            mainContent
                .padding(.top, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(WindowPaper(soft: model.page == .overview))
        .frame(minWidth: 924, minHeight: 572)
        .font(.system(size: 13))
        .disabled(model.busy != nil)
        .ignoresSafeArea()
    }

    @ViewBuilder private var detailHeading: some View {
        switch model.page {
        case .system:
            Heading(title: "系统设置", subtitle: model.activeApp == nil ? "打开对应的 macOS 设置，核对应用的登记与权限。" : "检查“\(model.appTitle)”的登录项与权限。")
        case .traces:
            Heading(title: "历史记录", subtitle: model.hasApp ? "请先移除主程序。" : "清理前请退出系统设置。部分缓存可能重新生成。")
        case .backups:
            Heading(title: "恢复备份", subtitle: "还原到原位置时，会跳过同名文件。")
        default: EmptyView()
        }
    }

    private var mainContent: some View {
        VStack(spacing: 0) {
            if model.page == .files, let app = model.activeApp {
                SelectedAppHeader(model: model, app: app)
            }
            if model.page == .overview {
                Overview(model: model)
            } else if model.page == .diagnostics {
                DiagnosisView(model: model)
            } else if model.page == .slim {
                SlimView(model: model)
            } else if model.page == .remnants {
                AppLibraryView(model: model)
            } else if model.page == .analysis {
                FolderAnalysisView(model: model, browser: model.browser)
            } else if model.page == .files && model.activeApp == nil {
                AppLibraryView(model: model)
            } else if !model.ready {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.small)
                    Text("正在检查“\(model.appTitle)”…").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if model.page != .files {
                    detailHeading.frame(maxWidth: 710, alignment:.leading)
                        .padding(.horizontal,36).padding(.top,10).padding(.bottom,8)
                }
                GeometryReader { proxy in
                    ScrollView {
                        if isEmpty {
                            Welcome(model: model, compact: proxy.size.height < 440)
                                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                        } else {
                            VStack(alignment: .leading, spacing: 18) {
                                if let warning = model.scan.warning, model.page != .backups {
                                    HintLine(message: warning, warning: true)
                                    if let next = CleanupDiagnosis.advice(for: warning) {
                                        Text(next).font(.callout).foregroundStyle(.secondary)
                                    }
                                    Button("查看清理诊断") { model.navigate(.diagnostics) }.buttonStyle(.link)
                                }
                                switch model.page {
                                case .analysis, .overview, .slim, .remnants, .diagnostics: EmptyView()
                                case .files: FileList(model: model)
                                case .system: SystemList(model: model)
                                case .traces: HistoryList(model: model)
                                case .backups: BackupList(model: model)
                                }
                            }
                            .frame(maxWidth: 710, alignment: .leading)
                            .padding(.horizontal, 36).padding(.top, 12).padding(.bottom, 24)
                            .frame(maxWidth: .infinity)
                        }
                    }.scrollBounceBehavior(.basedOnSize).id(model.page)
                }
                if hasActions { ActionBar(model: model) }
            }
        }
        .overlay(alignment: .bottom) {
            if model.ready, model.batchPhase == nil, let busy = model.busy {
                Text(busy).font(.callout).padding(.horizontal, 16).padding(.vertical, 9)
                    .frostedRail().padding(.bottom, hasActions ? 75 : 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .font(.system(size: 13))

        .overlay {
            if dragging {
                ZStack {
                    RoundedRectangle(cornerRadius: 24).fill(.regularMaterial)
                    RoundedRectangle(cornerRadius: 24).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [9,6]))
                    VStack(spacing: 12) {
                        CleanArtwork(analysis: true).frame(width: 155, height: 110)
                        Text(model.page == .analysis ? "松开以分析文件夹" : "松开以检查应用或分析文件夹").font(.title2.bold())
                    }
                }.padding(12).allowsHitTesting(false)
            }
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $dragging) { providers in
            guard model.busy == nil, model.batchPhase == nil, let first = providers.first else { return false }
            let analyzePackage = model.page == .analysis
            guard providers.count == 1 else {
                model.show("请一次拖入一个应用或文件夹", "你可以逐个核对应用资料和文件夹内容。")
                return true
            }
            first.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                let url = data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                Task { @MainActor in
                    guard model.busy == nil, model.batchPhase == nil else { return }
                    guard let url, url.isFileURL else {
                        model.show("无法读取路径", "请从访达拖入一个应用或文件夹。")
                        return
                    }
                    if url.pathExtension.lowercased() == "app" && !analyzePackage {
                        model.acceptApp(url)
                    } else {
                        model.analyze(url)
                    }
                }
            }
            return true
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: model.page)
    }
}

private struct SelectedAppHeader: View {
    @ObservedObject var model: Model
    let app: AppTarget

    var body: some View {
        HStack(spacing: 12) {
            NavigationButtons(model: model, browser: model.browser)
            if let url = app.url, model.hasApp {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable().scaledToFit().frame(width: 47, height: 47)
            } else if app.url == nil {
                RemnantBadge(name: model.owner(app), size: 43)
            } else {
                Image(systemName: "app.dashed").font(.system(size: 30))
                    .foregroundStyle(.secondary).frame(width: 42, height: 44)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: app.name).font(.system(size: 21, weight: .bold))
                    if model.hasApp, let version = app.version {
                        Text(verbatim: version).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Text(verbatim: app.bundleID).font(.system(size: 12)).foregroundStyle(.secondary)
                    .textSelection(.enabled).help(app.bundleID)
            }.lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            if !model.scan.running.isEmpty && model.hasApp {
                Button("退出应用", action: model.askToQuit).toolButton()
                    .help("请求正常退出，不会强制结束进程")
            }
            Button("更换应用…", action: model.chooseApp).toolButton()
        }
        .frame(maxWidth: 710).padding(.horizontal, 36).padding(.top, 7).padding(.bottom, 10)
    }
}

private struct Welcome: View {
    @ObservedObject var model: Model
    let compact: Bool

    private var title: String {
        switch model.page {
        case .files: return model.special ? "未发现残留文件" : "未找到匹配的文件"
        case .backups: return "暂无备份"
        case .traces: return "未发现历史记录"
        case .system, .analysis, .overview, .slim, .remnants, .diagnostics: return ""
        }
    }
    private var description: String {
        switch model.page {
        case .files: return model.special ? "已检查 Bartender 的应用程序和资料库目录。" : "已按“\(model.appTitle)”的应用标识核对当前用户资料库。未检查厂商共享目录。"
        case .backups: return "使用“备份并清理”后，可在这里查看和还原文件及历史记录。"
        case .traces: return "系统中没有找到匹配的 Bartender 历史记录。"
        case .system, .analysis, .overview, .slim, .remnants, .diagnostics: return ""
        }
    }
    private var loginStatus: String {
        switch model.registration {
        case .unchecked: return "登录项与权限"
        case .reading: return "正在检查…"
        case .found: return "有后台登记"
        case .absent: return "检查权限和登录项"
        case .unavailable: return "手动检查"
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            if model.page == .files {
                CleanArtwork().frame(width: compact ? 148 : 187, height: compact ? 106 : 133)
            } else {
                Image(systemName: model.page == .backups ? "archivebox.fill" : "clock.arrow.circlepath")
                    .font(.system(size: 52, weight: .regular))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color.accentColor.gradient)
                    .frame(width: 104, height: 104)
                    .background(.regularMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.4), lineWidth: 1.25))
                    .shadow(color: .blue.opacity(0.12), radius: 16, y: 8)
                    .padding(.bottom, 10)
            }

            Text(title).font(.system(size: 25, weight: .bold)).padding(.top, 12)
            Text(description).font(.system(size: 14)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).lineSpacing(3).padding(.top, 7)
                .frame(maxWidth: 376).fixedSize(horizontal: false, vertical: true)
            if model.page == .files {
                VStack(spacing: 0) {
                    next(.system, icon: "gearshape.fill", tint: .gray, text: loginStatus)
                    RowLine(inset: 56)
                    if model.special {
                        next(.traces, icon: "clock.fill", tint: .indigo,
                             text: model.scan.traces.isEmpty ? "未发现记录" : "\(model.scan.traces.count) 条记录")
                    } else {
                        next(.files, icon: "square.grid.2x2.fill", tint: .blue, text: "返回应用列表")
                    }
                }.groupedSurface().frame(maxWidth: 406).padding(.top, compact ? 24 : 36)
            } else {
                Button(model.page == .traces ? "检查系统设置" : "查看应用") {
                    model.navigate(model.page == .traces ? .system : .files)
                }.controlSize(.large).toolButton().padding(.top, 24)
            }
        }.padding(.horizontal, 30).padding(.top, 12).padding(.bottom, compact ? 22 : 52)
    }

    private func next(_ page: Page, icon: String, tint: Color, text: String) -> some View {
        Button { if page == .files { model.returnToLibrary() } else { model.navigate(page) } } label: {
            HStack(spacing: 12) {
                RowIcon(symbol: icon, tint: tint, size: 28)
                Text(page.rawValue).font(.system(size: 14, weight: .medium))
                Spacer()
                Text(text).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }.frame(height: 54).padding(.horizontal, 16)
        }.buttonStyle(RowPress())
    }
}

private struct ActionBar: View {
    @ObservedObject var model: Model
    var body: some View {
        let files = model.page == .files
        let values = files ? model.scan.items.map(\.id) : model.scan.traces.map(\.id)
        let selected = files ? model.picked.count : model.chosenTraces.count
        let lock = model.locked || (!files && model.hasApp)
        let enable = files ? model.canCleanFiles : !lock && selected > 0

        VStack(spacing: 0) {
            Divider().opacity(0.5)
            HStack(spacing: 12) {
                SelectionBox(title: "全选", ids: values, picked: files ? $model.picked : $model.chosenTraces, showTitle: true)
                    .disabled(lock)
                Text("已选 \(selected) 项" + (files && !model.chosen.isEmpty ? " · " + model.sizeLabel(model.chosen) : "")).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 4)
                if files {
                    if model.canBackUp {
                        Button("备份并清理…", action: model.cleanFiles)
                            .toolButton().disabled(!enable)
                    }
                    Button(model.hasApp ? "卸载到废纸篓…" : "直接清理…", action: model.trashSelectedFiles)
                        .help("将选中的项目移到废纸篓，不创建备份")
                        .toolButton(primary: true).disabled(!enable)
                } else {
                    Button("备份并清理…", action: model.cleanTraces).toolButton(primary: true).disabled(!enable)
                }
            }.controlSize(.large).frame(maxWidth: 710).padding(.horizontal, 36).frame(height: 66)
        }.background(.bar)
    }
}

private extension Kind {
    var art: (String, Color) {
        switch self {
        case .app: return ("app.dashed", .blue)
        case .settings: return ("slider.horizontal.3", .gray)
        case .cache: return ("externaldrive.fill", .orange)
        case .helper: return ("puzzlepiece.extension.fill", .indigo)
        case .group: return ("square.stack.3d.up.fill", .teal)
        case .report: return ("doc.text.fill", .blue)
        }
    }
}

private extension Model {
    func displayBytes(_ item: Item) -> Int64? {
        if item.kind == .app, let app = activeApp, item.url.path == app.url?.path {
            return appSizes[app.id] ?? item.bytes
        }
        if let app = activeApp, let known = relatedSizes[app.id]?.byPath[item.id] { return known }
        return item.bytes
    }

    func sizeLabel(_ items: [Item]) -> String {
        let sizes = items.compactMap(displayBytes)
        let amount = sizes.reduce(Int64(0)) { min(Int64.max - $1, $0) + $1 }
        guard !sizes.isEmpty else { return "大小未知" }
        return (sizes.count < items.count ? "至少 " : "") + formattedSize(amount)
    }
}

private struct FileList: View {
    @ObservedObject var model: Model
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    private var ordinary: [Item] { model.scan.items.filter { !$0.isContainer } }
    private var groups: [Kind] { Kind.allCases.filter { kind in ordinary.contains { $0.kind == kind } } }
    private var protectedOnly: Bool { ordinary.isEmpty && !model.containers.isEmpty }
    private var summary: String {
        let count = model.scan.items.count
        if count == 0 { return "部分位置无法检查" }
        if protectedOnly { return "发现 \(count) 个受保护的文件夹" }
        return "共 \(count) 项  ·  " + model.sizeLabel(model.scan.items)
    }

    var body: some View {
        HStack {
            Text(model.hasApp ? "卸载项目" : "关联文件").font(.system(size: 15, weight: .semibold))
            Text(summary).foregroundStyle(.secondary)
            Spacer()
            Button { model.navigate(.system) } label: {
                HStack(spacing: 5) {
                    Text(model.registration == .found ? "查看后台登记" : "登录项与权限")
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                }
            }.buttonStyle(.link).help("打开系统设置页，在那里可以选择是否检查后台登记")
        }
        if let app = model.activeApp, app.url == nil, !model.hasApp, !model.scan.incompatible {
            RemnantSummary(model: model, app: app)
        }
        if let app = model.activeApp, model.hasApp, let data = model.relatedSizes[app.id] {
            UsageDetail(model: model, app: app, data: data)
        }
        if !model.scan.incompatible {
            if model.hasApp {
                if !model.chosen.contains(where: { $0.kind == .app }) {
                    HintLine(message: "要卸载这款应用，请先勾选主程序。", warning: true)
                } else {
                    HintLine(message: model.canBackUp
                             ? "仅勾选主程序可保留个人设置。需要一起移除的数据，请逐项勾选。"
                             : "应用位于自选目录，仅支持移到废纸篓。请逐项勾选需要移除的数据。")
                }
            } else if !model.special && model.activeApp?.url != nil {
                HintLine(message: "其他应用或组件也可能使用这些数据，请核对后勾选。")
            }
        }
        if !groups.isEmpty {
            VStack(spacing: 0) {
                ForEach(groups) { kind in
                    if kind != groups.first { RowLine(inset: 94) }
                    fileGroup(kind)
                }
            }.groupedSurface()
        }
        if !model.containers.isEmpty { containerGroup }
        if !model.scan.issues.isEmpty {
            Button("有 \(model.scan.issues.count) 个位置未能检查，查看详情") {
                model.show("以下位置已跳过", model.scan.issues.joined(separator: "\n"), warning: true)
            }.buttonStyle(.link)
        }
    }

    private var containerGroup: some View {
        let items = model.containers
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                SelectionBox(title: "全部受保护的文件夹", ids: items.map(\.id), picked: $model.picked)
                    .disabled(model.locked)
                Image(systemName: "lock.fill").font(.system(size: 12)).foregroundStyle(.secondary)
                Text("受保护的文件夹").font(.system(size: 13, weight: .semibold))
                InfoButton(title: "应用容器", detail: "这些文件夹可能存放文稿、账户或扩展数据。即使允许访问，macOS 也可能拒绝移动。请保留上级 Containers 和 Group Containers 文件夹。")
                Spacer()
                Button { model.revealContainers() } label: {
                    Label("在访达中选中", systemImage: "folder").labelStyle(.titleAndIcon)
                }.toolButton().disabled(model.selectedContainers.isEmpty || model.locked || model.hasApp)
                    .help("在访达中选中已勾选的容器，不会移动文件")
            }.padding(.leading, 16).padding(.trailing, 2)
            VStack(spacing: 0) {
                ForEach(items) { item in
                    if item.id != items.first?.id { RowLine(inset: 94) }
                    line(item, container: true)
                }
            }.groupedSurface()
            HintLine(message: "如果 macOS 拒绝移动，请在访达中选中并核对文件夹，按 ⌘⌫ 移到废纸篓。切回后会自动复查。")
        }
    }

    @ViewBuilder private func fileGroup(_ kind: Kind) -> some View {
        let items = ordinary.filter { $0.kind == kind }
        let open = model.expanded.contains(kind)
        HStack(spacing: 12) {
            SelectionBox(title: kind.title, ids: items.map(\.id), picked: $model.picked).disabled(model.locked)
                .padding(.leading, 16)
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                    if open { model.expanded.remove(kind) } else { model.expanded.insert(kind) }
                }
            } label: {
                HStack(spacing: 12) {
                    RowIcon(symbol: kind.art.0, tint: kind.art.1, size: 30)
                    Text(kind.title).font(.system(size: 14, weight: .medium))
                    Text("\(items.count) 项").foregroundStyle(.secondary)
                    Spacer()
                    Text(model.sizeLabel(items)).monospacedDigit().foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary).rotationEffect(.degrees(open ? 90 : 0)).frame(width: 18)
                }.frame(height: 52).padding(.trailing, 16)
            }.buttonStyle(RowPress()).help(model.special ? kind.hint : "展开或收起" + kind.title)
        }
        if open {
            ForEach(items) { item in line(item, container: false).padding(.leading, 26).background(.primary.opacity(0.018)) }
        }
    }

    private func line(_ item: Item, container: Bool) -> some View {
        HStack(spacing: 12) {
            SelectionBox(title: item.display, ids: [item.id], picked: $model.picked).disabled(model.locked)
            if item.kind == .app {
                Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                    .resizable().scaledToFit().frame(width: 30, height: 30)
            } else { FileSymbol(folder: item.identity.directory) }
            VStack(alignment: .leading, spacing: 4) {
                Text(container ? item.containerTitle : item.url.lastPathComponent)
                    .font(.system(size: container ? 14 : 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text(item.display).font(.system(size: 12)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(item.display).textSelection(.enabled)
            }
            Spacer(minLength: 3)
            if let app = model.activeApp, app.url == nil, !model.hasApp {
                AdvicePill(advice: model.fileAdvice(item, for: app))
            }
            if model.displayBytes(item) != nil { Text(model.sizeLabel([item])).font(.callout).foregroundStyle(.secondary).monospacedDigit() }
            if item.identity.directory {
                Button { model.inspectFolder(item) } label: {
                    Image(systemName: "chart.pie").font(.system(size: 14)).frame(width: 22, height: 24)
                }.buttonStyle(.borderless).help("分析文件夹").accessibilityLabel("分析文件夹")
            }
            Button { model.reveal(item.url) } label: {
                Image(systemName: "magnifyingglass").font(.system(size: 14)).frame(width: 22, height: 24)
            }.buttonStyle(.borderless).help("在访达中显示").accessibilityLabel("在访达中显示\(item.url.lastPathComponent)")
        }.padding(.horizontal, 16).frame(height: container ? 64 : 55)
        .contextMenu {
            if item.identity.directory { Button("分析文件夹") { model.inspectFolder(item) } }
            Button("在访达中显示") { model.reveal(item.url) }
            Button("拷贝路径") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.url.path, forType: .string)
            }
        }
    }
}
