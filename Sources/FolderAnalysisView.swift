import SwiftUI
import AppKit

private extension FileKind {
    var title: String {
        switch self {
        case .image: return "图片"
        case .video: return "视频"
        case .audio: return "音频"
        case .document: return "文稿"
        case .archive: return "压缩包"
        case .software: return "软件"
        case .code: return "代码"
        case .data: return "数据"
        case .cache: return "缓存"
        case .other: return "其他"
        }
    }
    var tint: Color {
        switch self {
        case .image: return .blue
        case .video: return .purple
        case .audio: return .pink
        case .document: return .teal
        case .archive: return .orange
        case .software: return .indigo
        case .code: return .green
        case .data: return .cyan
        case .cache: return .yellow
        case .other: return .gray
        }
    }
    var icon: String {
        switch self {
        case .image: return "photo"
        case .video: return "film"
        case .audio: return "music.note"
        case .document: return "doc.text"
        case .archive: return "doc.zipper"
        case .software: return "app.dashed"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .data: return "cylinder"
        case .cache: return "clock.arrow.circlepath"
        case .other: return "doc"
        }
    }
}

func formattedSize(_ value: Int64) -> String {
    value < 1000 ? "\(value) B" : ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
}
private func percent(_ size: Int64, _ total: Int64) -> String {
    guard total > 0, size > 0 else { return "0%" }
    let p = Double(size) / Double(total) * 100
    if p < 0.1 { return "<0.1%" }
    return String(format: p < 10 ? "%.1f%%" : "%.0f%%", p)
}
private func folderName(_ entry: FolderEntry) -> String {
    entry.url.path == "/" ? "启动磁盘" : entry.url.lastPathComponent
}

struct FolderAnalysisView: View {
    @ObservedObject var model: Model
    @ObservedObject var browser: FolderBrowser
    var body: some View {
        Group {
            if browser.processing {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.regular)
                    Text("正在分析 “\(browser.target?.lastPathComponent ?? "")”")
                        .font(.title3.bold()).lineLimit(1).truncationMode(.middle).frame(maxWidth: 440)
                    Text("已读取 \(browser.visited) 项").foregroundStyle(.secondary).monospacedDigit()
                    Button("取消分析", action: browser.forget).toolButton()
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !browser.atPicker, let report = browser.report, let part = browser.slice {
                VStack(spacing: 0) {
                    AnalysisResults(model: model, browser: browser, report: report, section: part)
                    FolderActionBar(browser: browser, report: report)
                }
            } else {
                VStack(spacing: 0) {
                    CleanArtwork(analysis: true).frame(width: 202, height: 144)
                    Text("分析文件夹").font(.system(size: 25, weight: .bold)).padding(.top, 14)
                    Text("把文件夹拖到这里，查看文件构成、占用空间和可能的用途。")
                        .font(.system(size: 14)).foregroundStyle(.secondary).padding(.top, 8)
                    Button("选择文件夹…", action: browser.choose)
                        .controlSize(.large).toolButton(primary: true).padding(.top, 24)
                    if browser.atPicker, let target = browser.target {
                        Button("继续查看 " + target.lastPathComponent) { model.travel(forward: true) }
                            .buttonStyle(.link).padding(.top, 12).lineLimit(1).truncationMode(.middle)
                    }
                    Label("本机分析，只有勾选并确认后才会移到废纸篓", systemImage: "lock.fill")
                        .font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 20)
                }.padding(.bottom, 44).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay(alignment: .topLeading) {
            if browser.atPicker || browser.report == nil {
                NavigationButtons(model: model, browser: browser)
                    .padding(.leading, 34).padding(.top, 12)
            }
        }
        .sheet(isPresented: Binding(get: { browser.document != nil }, set: { if !$0 { browser.closeDocument() } })) {
            DocumentPreview(browser: browser)
        }
        .alert("无法完成操作", isPresented: Binding(get: { browser.message != nil }, set: { if !$0 { browser.message = nil } })) {
            Button("好") { browser.message = nil }
        } message: { Text(browser.message ?? "") }
    }
}

private struct AnalysisResults: View {
    @ObservedObject var model: Model
    @ObservedObject var browser: FolderBrowser
    let report: FolderReport
    let section: FolderSlice
    @State private var showIssues = false
    @State private var details: FolderEntry?
    @State private var selected: Int?
    private var folder: FolderEntry { report.entries[section.index] }
    var body: some View {
        title.frame(maxWidth:820).padding(.horizontal,34).padding(.top,10).padding(.bottom,6).fixedSize(horizontal:false,vertical:true)
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Color.clear.frame(height: 0).id("header").padding(.bottom, -14)
                    if folder.skipped > 0 {
                        Button { showIssues = true } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                Text("有 \(folder.skipped) 处未计入，结果可能不完整")
                                Text("查看扫描详情").foregroundStyle(Color.accentColor)
                            }.font(.system(size: 12))
                        }.buttonStyle(.plain)
                    }
                    Composition(browser: browser, folder: folder, section: section)
                    controls
                    if browser.sorting {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 28)
                    } else if browser.rows.isEmpty {
                        Text(folder.children.isEmpty ? (folder.skipped > 0 ? "没有读取到可显示的项目" : "这个文件夹是空的") : "没有匹配的项目")
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 32)
                    } else {
                        if browser.kind != nil || browser.mode == .all || !browser.query.isEmpty {
                            FilteredSummary(stats: browser.breakdown)
                        }
                        rows
                    }
                    Text("分类和用途根据名称、格式及目录结构推断。文件大小与实际可释放空间可能不同。")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 4)
                }.frame(maxWidth: 820, alignment: .leading)
                    .padding(.horizontal, 34).padding(.top, 10).padding(.bottom, 26)
                    .frame(maxWidth: .infinity)
            }
            .onChange(of: browser.document?.id) { old, current in
                if let current {
                    selected = current
                } else if let old, let index = browser.rows.firstIndex(of: old) {
                    if index >= browser.pageSize { browser.pageSize = (index / 100 + 1) * 100 }
                    DispatchQueue.main.async { scroll.scrollTo(old) }
                }
            }
            .onChange(of: browser.revision) { _, _ in
                selected = nil
                scroll.scrollTo("header", anchor: .top)
            }
        }
        .sheet(isPresented: $showIssues) {
            VStack(alignment: .leading, spacing: 16) {
                Text("扫描详情").font(.title2.bold())
                Text("共 \(report.entries[0].skipped) 处跳过或中断，以下列出本次扫描的前 40 条。").foregroundStyle(.secondary)
                ScrollView {
                    Text(report.issues.joined(separator: "\n\n")).font(.callout)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.padding(14).groupedSurface()
                HStack { Spacer(); Button("完成") { showIssues = false }.keyboardShortcut(.defaultAction) }
            }.padding(24).frame(width: 550, height: 372)
        }
        .sheet(item: $details) { entry in
            EntryDetail(entry: entry, browser: browser)
        }
    }
    private var title: some View {
        HStack(spacing: 12) {
            NavigationButtons(model: model, browser: browser)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if let parent = folder.parent {
                        if section.trail.count > 2 {
                            Menu {
                                ForEach(section.trail.dropLast(2), id: \.self) { id in
                                    Button(folderName(report.entries[id])) { browser.enter(id) }
                                }
                            } label: { Image(systemName: "ellipsis").frame(width: 18) }
                                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("跳转到上级文件夹")
                            Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(.tertiary)
                        }
                        Button(folderName(report.entries[parent])) { browser.enter(parent) }
                            .buttonStyle(.plain).foregroundStyle(.secondary).font(.system(size: 14, weight: .medium))
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth: 135, alignment: .leading)
                            .help("返回上一级  ⌘↑\n" + report.entries[parent].url.path)
                            .keyboardShortcut(.upArrow, modifiers: .command)
                        Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(.tertiary)
                    }
                    Text(folderName(folder)).font(.system(size: 22, weight: .bold))
                        .lineLimit(1).truncationMode(.middle).help(folder.url.path).layoutPriority(1)
                }
                Text("\(folder.files) 个文件  ·  \(folder.folders) 个文件夹  ·  \(section.hiddenFiles) 个隐藏文件")
                    .foregroundStyle(.secondary).font(.system(size: 12)).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button("更换文件夹…", action: browser.choose).toolButton()
            Menu {
                if let parent = folder.parent {
                    Button("上一级文件夹") { browser.enter(parent) }
                }
                Button("显示简介") { details = folder }
                Button("在访达中显示") { browser.reveal(folder) }
                Button("重新分析", action: browser.refresh)
                Divider()
                Button("关闭分析结果", action: browser.forget)
            } label: { Image(systemName: "ellipsis.circle").font(.system(size: 17)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("更多操作")
        }
    }
    private var controls: some View {
        HStack(spacing: 9) {
            Picker("显示", selection: Binding(get: { browser.mode }, set: browser.setMode)) {
                ForEach(BrowseMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
            if let type = browser.kind {
                Button { browser.filter(type) } label: {
                    HStack(spacing: 4) {
                        Circle().fill(type.tint).frame(width: 7, height: 7)
                        Text(type.title)
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain).help("清除文件类型筛选")
            }
            Spacer(minLength: 2)
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索名称", text: $browser.query).textFieldStyle(.plain)
                if !browser.query.isEmpty {
                    Button { browser.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }.font(.system(size: 12)).padding(.horizontal, 9).frame(width: 145, height: 27)
                .background(.primary.opacity(0.06), in: Capsule()).help("在当前文件夹及其子目录中查找")
            Menu {
                Picker("排序依据", selection: Binding(get: { browser.sort }, set: browser.setSort)) {
                    ForEach(SortKey.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            } label: { Image(systemName: "arrow.up.arrow.down").font(.system(size: 14)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("排序方式 · \(browser.sort.rawValue)")
        }.padding(.horizontal, 2)
    }
    private var rows: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(browser.rows.prefix(browser.pageSize)), id: \.self) { id in
                let item = report.entries[id]
                if id != browser.rows.first { RowLine(inset: 81) }
                AnalysisRow(browser: browser, folder: folder, item: item, subtitle: subtitle(item),
                            focused: selected == id, showDetails: { details = item })
                    .id(id)
            }
            if browser.rows.count > browser.pageSize {
                RowLine()
                Button("显示更多 · 共 \(browser.rows.count) 项") { browser.pageSize += 100 }
                    .buttonStyle(.link).frame(maxWidth: .infinity).padding(12)
            }
        }.groupedSurface()
    }

    private func subtitle(_ item: FolderEntry) -> String {
        if item.parent != section.index {
            let path = item.url.deletingLastPathComponent().path
            return String(path.dropFirst(min(path.count, folder.url.path.count + 1)))
        }
        if item.isFolder {
            let kind = item.isPackage ? "软件包 · " : ""
            return "\(kind)\(item.files) 个文件 · \(item.folders) 个文件夹"
        }
        let ext = item.url.pathExtension.uppercased()
        let label = ext.isEmpty ? item.kind.title : "\(item.kind.title) · \(ext)"
        return label
    }
}

private struct FilteredSummary: View {
    let stats: FileBreakdown
    @ViewBuilder var body: some View {
        if stats.count > 0 {
            HStack(spacing: 12) {
                Text("\(stats.count) 个文件 · \(formattedSize(stats.bytes))").fontWeight(.medium)
                Spacer(minLength: 2)
                Image(systemName: "clock").foregroundStyle(.secondary)
                Text("近 30 天修改 \(stats.recentlyModified) 个")
                Divider().frame(height: 12)
                Text("超过一年未修改 \(stats.older) 个")
                InfoButton(title: "修改时间分布", detail: "统计全部匹配的普通文件，不重复计入所在文件夹。超过一年按 365 天计算。修改日期无法判定的有 \(stats.unknown) 个。修改时间与打开记录是不同指标，不能据此判断文件是否可以删除。")
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
            .lineLimit(1).monospacedDigit().padding(.horizontal, 5)
        }
    }
}

private struct AnalysisRow: View {
    @ObservedObject var browser: FolderBrowser
    let folder: FolderEntry
    let item: FolderEntry
    let subtitle: String
    let focused: Bool
    let showDetails: () -> Void

    private var action: String { item.isFolder ? "进入并分析文件夹" : "预览文件" }

    private func inspect() {
        if item.isFolder { browser.enter(item.id) }
        else { browser.quickLook(item) }
    }

    var body: some View {
        let parent = browser.covering(item.id)
        let inherited = parent != nil && parent != item.id
        let checked = parent != nil
        HStack(spacing: 9) {
            AnalysisCheck(name: "勾选" + folderName(item), all: checked,
                          some: checked || browser.partiallySelected(item.id)) {
                browser.setPicked([item.id], $0)
            }.disabled(inherited).padding(.leading, 15)
                .help(inherited ? "已随上级文件夹一起勾选" : "勾选或取消勾选")
            Button(action: inspect) {
                HStack(spacing: 10) {
                    if item.isFolder {
                        FileSymbol(folder: true)
                    } else {
                        Image(systemName: item.kind.icon).font(.system(size: 20))
                            .foregroundStyle(item.kind.tint).frame(width: 30)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(folderName(item)).font(.system(size: 13, weight: .medium))
                                .lineLimit(1).truncationMode(.middle)
                            if item.hidden { Image(systemName: "eye.slash").font(.system(size: 10)).foregroundStyle(.secondary) }
                            if item.skipped > 0 { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                        }
                        Text(verbatim: subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                        FileActivityLine(entry: item)
                    }
                    Spacer(minLength: 2)
                    sizeBar
                    if item.isFolder {
                        HStack(spacing: 4) {
                            Text("分析")
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        }.font(.system(size: 12)).foregroundStyle(Color.accentColor).frame(width: 46)
                    } else {
                        Image(systemName: "eye").foregroundStyle(.secondary).frame(width: 18)
                    }
                }.padding(.leading, 2).frame(height: 69)
            }.buttonStyle(RowPress()).help(action + "\n" + item.url.path)
                .accessibilityHint(action)
            if !item.isFolder && browser.canOpen(item) {
                Button { browser.openDocument(item) } label: {
                    Image(systemName: "arrow.up.forward.square").frame(width: 20, height: 25)
                }.buttonStyle(.borderless).help("用默认应用打开文稿").accessibilityLabel("打开文稿")
            }
            Button(action: showDetails) { Image(systemName: "info.circle").frame(width: 20, height: 25) }
                .buttonStyle(.borderless).help("查看可能用途和文件详情").accessibilityLabel("显示简介")
            Button { browser.reveal(item) } label: { Image(systemName: "magnifyingglass").frame(width: 20, height: 25) }
                .buttonStyle(.borderless).help("在访达中显示").accessibilityLabel("在访达中显示").padding(.trailing, 13)
        }
        .background(checked || focused ? Color.accentColor.opacity(checked ? 0.075 : 0.045) : Color.clear)
        .contextMenu {
            Button(action, action: inspect)
            if browser.canOpen(item) { Button("用默认应用打开") { browser.openDocument(item) } }
            if let id = item.parent, id != folder.id {
                Button("分析所在文件夹") { browser.enter(id) }
            }
            Button("显示简介", action: showDetails)
            Button("在访达中显示") { browser.reveal(item) }
            Button("拷贝路径") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.url.path, forType: .string)
            }
            Divider()
            Button(inherited ? "已随上级文件夹勾选" : (checked ? "取消勾选" : "勾选此项")) {
                browser.setPicked([item.id], !checked)
            }.disabled(inherited)
        }
    }

    private var sizeBar: some View {
        let value = browser.sort == .allocated ? item.allocated : item.bytes
        let total = browser.sort == .allocated ? folder.allocated : folder.bytes
        return VStack(alignment: .trailing, spacing: 4) {
            Text(formattedSize(value)).font(.system(size: 12, weight: .medium)).monospacedDigit()
            GeometryReader { rect in
                Capsule().fill(.primary.opacity(0.075))
                    .overlay(alignment: .leading) {
                        Capsule().fill(item.isFolder ? Color.accentColor : item.kind.tint)
                            .frame(width: rect.size.width * min(1, CGFloat(value) / CGFloat(max(total,1))))
                    }
            }.frame(width: 74, height: 4)
        }.frame(width: 74)
    }
}

private struct Composition: View {
    @ObservedObject var browser: FolderBrowser
    let folder: FolderEntry
    let section: FolderSlice
    @State private var hovered: FileKind?
    private var focused: FileKind? { hovered ?? browser.kind }
    private var total: Int64 { folder.bytes == 0 ? Int64(folder.files) : folder.bytes }
    private func share(_ part: TypeAmount) -> Double {
        Double(folder.bytes == 0 ? Int64(part.count) : part.bytes) / Double(max(1, total))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 22) {
                ring
                if section.types.isEmpty {
                    Text("未统计到普通文件").foregroundStyle(.secondary)
                    Spacer()
                } else {
                    GeometryReader { space in
                        let width = max(150, (space.size.width - 24) / 2)
                        LazyVGrid(columns: [GridItem(.fixed(width), spacing: 24), GridItem(.fixed(width))], spacing: 4) {
                            ForEach(section.types) { part in
                            Button { browser.filter(part.kind) } label: {
                                HStack(spacing: 6) {
                                    Circle().fill(part.kind.tint).frame(width: 9, height: 9)
                                    Text(part.kind.title).fontWeight(.medium)
                                    Text("\(part.count) 个").font(.system(size: 11)).foregroundStyle(.secondary).layoutPriority(-1)
                                    Spacer(minLength: 1)
                                    Text(formattedSize(part.bytes)).monospacedDigit()
                                    Text(folder.bytes == 0 ? percent(Int64(part.count), Int64(folder.files)) : percent(part.bytes, folder.bytes)).foregroundStyle(.secondary)
                                        .frame(width: 43, alignment: .trailing).monospacedDigit()
                                }.font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.86)
                                    .padding(.horizontal, 5).frame(width: width, height: 23)
                                    .background(focused == part.kind ? part.kind.tint.opacity(0.13) : .clear,
                                                in: RoundedRectangle(cornerRadius: 6))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .onHover { inside in hovered = inside ? part.kind : nil }
                                .help("筛选\(part.kind.title) · \(part.count) 个文件")
                            }
                        }
                    }.frame(maxWidth: .infinity).frame(height: CGFloat((section.types.count + 1) / 2) * 27 - 4)
                }
            }
            Divider().opacity(0.6)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "lightbulb").foregroundStyle(.secondary)
                Text(section.advice).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 5)
                InfoButton(title: "统计说明", detail: "文件总大小 \(formattedSize(folder.bytes))，磁盘占用估算为 \(formattedSize(folder.allocated))。按文件名累计大小，硬链接的磁盘占用只计一次。图表按大小分布，全部为零时按数量绘制。包含隐藏文件及软件包内文件。点击分类可筛选。")
            }
        }.padding(.horizontal, 18).padding(.vertical, 13).groupedSurface()
    }

    private var ring: some View {
        let active = section.types.first { $0.kind == focused }
        return ZStack {
            Circle().stroke(Color.primary.opacity(0.055), lineWidth: 12).frame(width: 99, height: 99)
            ForEach(Array(section.types.enumerated()), id: \.element.id) { index, part in
                let start = section.types.prefix(index).map(share).reduce(0, +)
                let value = share(part)
                let margin = value >= 1 ? 0 : min(0.0025, value * 0.075)
                if value > 0 {
                    Button { browser.filter(part.kind) } label: {
                        Circle().trim(from: min(1, start + margin), to: min(1, start + value - margin))
                            .stroke(part.kind.tint.gradient, style: StrokeStyle(lineWidth: focused == part.kind ? 15 : 12))
                            .rotationEffect(.degrees(-90))
                            .opacity(focused == nil || focused == part.kind ? 1 : 0.4)
                            .frame(width: 99, height: 99).padding(9)
                            .contentShape(RingHit(start: start, end: min(1, start + value)))
                    }.buttonStyle(.plain)
                        .accessibilityLabel(part.kind.title + "，" + formattedSize(part.bytes))
                        .help("筛选" + part.kind.title)
                }
            }
            Button {
                if let selected = browser.kind { browser.filter(selected) }
            } label: {
                VStack(spacing: 3) {
                    Text(formattedSize(active?.bytes ?? folder.bytes))
                        .font(.system(size: 16, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.68)
                    Text(active?.kind.title ?? "总大小").font(.system(size: 11)).foregroundStyle(.secondary)
                }.frame(width: 79, height: 79).contentShape(Circle())
            }.buttonStyle(.plain).help("点击圆心取消筛选")
        }.frame(width: 117, height: 117)
    }
}

private struct RingHit: Shape {
    let start: Double
    let end: Double
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let a = Angle.degrees(start * 360 - 90), b = Angle.degrees(end * 360 - 90)
        path.addArc(center: center, radius: rect.width/2, startAngle: a, endAngle: b, clockwise: false)
        path.addArc(center: center, radius: rect.width/2 - 18, startAngle: b, endAngle: a, clockwise: true)
        path.closeSubpath()
        return path
    }
}

private struct EntryDetail: View {
    let entry: FolderEntry
    @ObservedObject var browser: FolderBrowser
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                FileSymbol(folder: entry.isFolder)
                Text(folderName(entry)).font(.title3.bold()).lineLimit(1).truncationMode(.middle)
            }
            Text(FolderAdvice.item(entry)).fixedSize(horizontal: false, vertical: true).lineSpacing(3)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                field("路径", entry.url.path)
                field("类型", entry.isPackage ? "软件包" : (entry.isFolder ? "文件夹" : entry.kind.title))
                field("文件大小", formattedSize(entry.bytes))
                field("占用估算", formattedSize(entry.allocated))
                if entry.isFolder { field("包含", "\(entry.files) 个文件，\(entry.folders) 个文件夹") }
            }.font(.callout)
            Divider()
            FileActivityDetails(entry: entry)
            HStack {
                if entry.isFolder && entry.id != browser.slice?.index {
                    Button("进入分析") { dismiss(); browser.enter(entry.id) }
                }
                if browser.canOpen(entry) {
                    Button("打开文稿") { dismiss(); browser.openDocument(entry) }
                }
                Button("在访达中显示") { dismiss(); browser.reveal(entry) }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 540)
    }
    private func field(_ label: String, _ value: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).lineLimit(4).truncationMode(.middle).help(value)
        }
    }
}
