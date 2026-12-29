import SwiftUI
import AppKit

private enum SlimFilter: String, CaseIterable {
    case all = "全部", cache = "缓存", logs = "日志"
    func includes(_ kind: SlimKind) -> Bool {
        self == .all || (self == .cache) == (kind == .cache)
    }
}

private enum SlimSort {
    case largest, smallest, name, reverseName
    var byName: Bool { self == .name || self == .reverseName }
    var ascending: Bool { self == .name || self == .smallest }
    func precedes(_ lhs: SlimEntry, _ rhs: SlimEntry) -> Bool {
        if !byName && lhs.bytes != rhs.bytes { return ascending ? lhs.bytes < rhs.bytes : lhs.bytes > rhs.bytes }
        let order = lhs.app.name.localizedStandardCompare(rhs.app.name)
        if order == .orderedSame { return lhs.id < rhs.id }
        return order == (self == .reverseName ? .orderedDescending : .orderedAscending)
    }
}

private extension Array where Element == SlimEntry {
    var occupied: Int64 { reduce(0) { Swift.min($0, Int64.max - $1.bytes) + $1.bytes } }
}

private enum SlimSheet: Identifiable {
    case review([SlimEntry]), details([String])
    var id: Int { if case .review = self { return 0 }; return 1 }
}

struct SlimView: View {
    @ObservedObject var model: Model
    @State private var scan = SlimScan()
    @State private var lastReport: SlimReport?
    @State private var selection = Set<String>()
    @State private var filter = SlimFilter.all
    @State private var order = SlimSort.largest
    @State private var sheet: SlimSheet?
    @State private var job: Task<Void, Never>?
    @State private var ticket = UUID()
    @State private var checking = true
    @State private var visited = 0
    @FocusState private var focused: Bool

    private var query: String { model.slimQuery.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var issues: [String] { (lastReport?.problems ?? []) + scan.issues }

    var body: some View {
        let active = Set(model.runningIDs.map { $0.lowercased() })
        let rows = scan.entries.filter {
            filter.includes($0.kind) && (query.isEmpty || $0.app.name.localizedStandardContains(query)
                                         || $0.app.bundleID.localizedStandardContains(query))
        }.sorted(by: order.precedes)
        let chosen = scan.entries.filter { selection.contains($0.id) && !active.contains($0.app.bundleID.lowercased()) }
        VStack(alignment: .leading, spacing: 0) {
            header
            controls(rows)
            if checking || model.listing {
                progress
            } else if rows.isEmpty {
                empty
            } else {
                table(rows, active: active)
            }
            if !checking && !model.listing {
                if lastReport != nil || !issues.isEmpty { results }
                footer(rows, chosen: chosen)
            }
        }
        .frame(maxWidth: 850, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 34).padding(.top, 10).padding(.bottom, 17)
        .frame(maxWidth: .infinity)
        .disabled(model.busy != nil)
        .onAppear { refresh() }
        .onChange(of: model.slimRefresh) { lastReport = nil; refresh() }
        .onChange(of: model.apps) { refresh() }
        .onChange(of: model.listing) { refresh() }
        .onChange(of: active) {
            selection.subtract(scan.entries.filter { active.contains($0.app.bundleID.lowercased()) }.map(\.id))
        }
        .onDisappear { ticket = UUID(); job?.cancel() }
        .sheet(item: $sheet) { choice in
            switch choice {
            case .review(let chosen): review(chosen)
            case .details(let notes): details(notes)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("应用瘦身").font(.system(size: 24, weight: .bold))
                Text("清理已安装应用的缓存和日志，保留主程序、文稿和设置。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if !checking && !model.listing {
                VStack(alignment: .trailing, spacing: 3) {
                    Text(formattedSize(scan.entries.occupied))
                        .font(.system(size: 21, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text("缓存和日志占用").font(.caption).foregroundStyle(.secondary)
                }.fixedSize()
            }
        }
    }

    private func controls(_ rows: [SlimEntry]) -> some View {
        HStack(spacing: 12) {
            Picker("文件类型", selection: $filter) {
                ForEach(SlimFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).frame(width: 200)
            if !checking && !model.listing {
                Text("\(rows.count) 项").font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            HStack(spacing: 7) {
                Button { focused = true } label: { Image(systemName: "magnifyingglass").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).keyboardShortcut("f", modifiers: .command)
                    .accessibilityLabel("搜索应用")
                TextField("搜索应用名称或标识", text: $model.slimQuery).textFieldStyle(.plain).focused($focused)
                    .onExitCommand { if model.slimQuery.isEmpty { focused = false } else { model.slimQuery = "" } }
                if !model.slimQuery.isEmpty {
                    Button { model.slimQuery = ""; focused = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 10).frame(width: 236, height: 29)
            .background(Color.primary.opacity(0.052), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(focused ? Color.accentColor : .primary.opacity(0.07)))
        }.padding(.top, 18).padding(.bottom, 12)
    }

    private var progress: some View {
        VStack(spacing: 11) {
            if model.listing || model.apps.isEmpty {
                ProgressView().controlSize(.small)
                Text("正在获取应用列表…")
            } else {
                ProgressView(value: Double(min(visited, model.apps.count)), total: Double(model.apps.count))
                    .progressViewStyle(.linear).frame(width: 236)
                Text("正在检查缓存和日志  \(visited) / \(model.apps.count)").monospacedDigit()
            }
        }.foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var empty: some View {
        let filtered = !query.isEmpty || filter != .all
        return VStack(spacing: 11) {
            Image(systemName: filtered ? "magnifyingglass" : "tray")
                .font(.system(size: 32)).foregroundStyle(.secondary)
            Text(filtered ? "没有匹配的缓存或日志" : "未找到可列出的缓存或日志").font(.title3.weight(.medium))
            Text("只检查名称与应用标识完全一致的缓存和日志，不读取受保护的应用容器。")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if filtered {
                Button("显示全部") { filter = .all; model.slimQuery = "" }
            } else {
                Button("重新扫描") { model.refreshPage() }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func table(_ rows: [SlimEntry], active: Set<String>) -> some View {
        let selectable = rows.filter { !active.contains($0.app.bundleID.lowercased()) }.map(\.id)
        let maximum = max(1, rows.map(\.bytes).max() ?? 0)
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                if selectable.isEmpty {
                    Toggle("", isOn: .constant(false)).toggleStyle(.checkbox).labelsHidden().disabled(true)
                } else {
                    SelectionBox(title: "全选当前可清理项目", ids: selectable, picked: $selection)
                        .help("仅勾选当前列表中未运行的应用项目")
                }
                heading("应用与位置", name: true)
                Spacer(minLength: 0)
                Text("类型").frame(width: 76)
                heading("磁盘占用", name: false).frame(width: 92, alignment: .trailing)
                Color.clear.frame(width: 22, height: 1)
            }
            .padding(.horizontal, 15).frame(height: 34).font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary).background(.primary.opacity(0.022))
            Divider().opacity(0.65)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { item in
                        if item.id != rows.first?.id { RowLine(inset: 88) }
                        row(item, running: active.contains(item.app.bundleID.lowercased()), maximum: maximum)
                    }
                }
            }.scrollBounceBehavior(.basedOnSize).id(filter).id(query).id(order)
        }.groupedSurface()
    }

    private func heading(_ label: String, name: Bool) -> some View {
        let current = order.byName == name
        return Button {
            if name { order = order == .name ? .reverseName : .name }
            else { order = order == .largest ? .smallest : .largest }
        } label: {
            HStack(spacing: 5) {
                Text(label)
                Image(systemName: current ? (order.ascending ? "chevron.up" : "chevron.down") : "arrow.up.arrow.down")
                    .font(.system(size: 10, weight: .semibold))
            }.foregroundStyle(current ? Color.accentColor : .secondary)
                .frame(height: 27).contentShape(Rectangle())
        }.buttonStyle(.plain).help("按\(label)排序，再次点按反转顺序")
    }

    private func row(_ item: SlimEntry, running: Bool, maximum: Int64) -> some View {
        let picked = selection.contains(item.id)
        let tint = item.kind == .cache ? Color.blue : Color.orange
        return HStack(spacing: 12) {
            SelectionBox(title: "选择\(item.app.name)的\(item.kind.title)", ids: [item.id], picked: $selection)
                .disabled(running).help(running ? "先退出应用再清理" : item.display)
            if let app = item.app.url {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().scaledToFit()
                    .frame(width: 34, height: 34).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(verbatim: item.app.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    if running {
                        HStack(spacing: 5) {
                            Circle().fill(.green).frame(width: 6, height: 6)
                            Text("运行中").font(.caption).foregroundStyle(.secondary)
                        }.fixedSize().help("退出此应用后即可选择")
                    }
                }
                Text(verbatim: item.display).font(.system(size: 12)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }.frame(maxWidth: .infinity, alignment: .leading).help(item.display)
            HStack(spacing: 5) {
                Image(systemName: item.kind == .cache ? "square.stack" : "doc.text").foregroundStyle(tint)
                Text(item.kind.title)
            }.foregroundStyle(.secondary).font(.callout).frame(width: 76)
            VStack(alignment: .trailing, spacing: 6) {
                Text(formattedSize(item.bytes)).font(.system(size: 13, weight: .medium)).monospacedDigit()
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.075))
                    Capsule().fill(tint.opacity(0.85)).frame(width: max(2, 75 * CGFloat(item.bytes) / CGFloat(maximum)))
                }.frame(width: 75, height: 3)
            }.frame(width: 92, alignment: .trailing)
            Button { model.reveal(item.url) } label: {
                Image(systemName: "folder").frame(width: 22, height: 26).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.secondary).help("在访达中显示").accessibilityLabel("在访达中显示")
        }
        .padding(.horizontal, 15).frame(height: 60)
        .background(picked ? Color.accentColor.opacity(0.08) : .clear)
        .contextMenu {
            Button("在访达中显示") { model.reveal(item.url) }
            Button(picked ? "取消选择" : "选择此项") {
                if picked { selection.remove(item.id) } else { selection.insert(item.id) }
            }.disabled(running)
        }
    }

    private var results: some View {
        HStack(spacing: 8) {
            Image(systemName: issues.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(issues.isEmpty ? Color.green : Color.orange)
            if let lastReport {
                Text("已移到废纸篓 \(lastReport.moved.count) 项")
            }
            if !issues.isEmpty {
                Button("查看 \(issues.count) 条提示") { sheet = .details(issues) }.buttonStyle(.link)
            }
            Spacer()
            if lastReport != nil {
                Button { lastReport = nil } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.plain).accessibilityLabel("关闭处理结果")
            }
        }.font(.callout).foregroundStyle(.secondary).padding(.top, 10)
    }

    private func footer(_ rows: [SlimEntry], chosen: [SlimEntry]) -> some View {
        let hidden = selection.subtracting(rows.map(\.id)).count
        return HStack(spacing: 10) {
            if chosen.isEmpty {
                Text("退出正在运行的应用后，即可勾选对应项目。").foregroundStyle(.secondary)
            } else {
                Text("已选 \(chosen.count) 项").fontWeight(.medium)
                Text(formattedSize(chosen.occupied)).foregroundStyle(.secondary)
                if hidden > 0 { Text("含列表外 \(hidden) 项").font(.callout).foregroundStyle(.secondary) }
                Button("清空选择") { selection.removeAll() }.buttonStyle(.link)
            }
            Spacer(minLength: 4)
            Button { sheet = .review(chosen) } label: {
                Label("移到废纸篓…", systemImage: "trash")
            }.toolButton(primary: true).controlSize(.large).disabled(chosen.isEmpty)
        }.padding(.top, 14)
    }

    private func review(_ chosen: [SlimEntry]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("将 \(chosen.count) 项移到废纸篓？").font(.title2.bold())
            Text("共占用 \(formattedSize(chosen.occupied))。缓存可能包含离线资源，清理后可能需要重新下载。日志可用于排查问题。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(chosen) { item in
                        HStack {
                            Text(verbatim: item.app.name + " · " + item.kind.title).fontWeight(.medium)
                            Spacer()
                            Text(formattedSize(item.bytes)).foregroundStyle(.secondary)
                        }
                        Text(verbatim: item.display).font(.callout).foregroundStyle(.secondary)
                            .textSelection(.enabled).padding(.top, -9)
                    }
                }.padding(14)
            }.frame(height: min(250, CGFloat(chosen.count * 63 + 20))).groupedSurface()
            Text("不创建备份，也不会清空废纸篓。").font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { sheet = nil }.keyboardShortcut(.cancelAction)
                Button("移到废纸篓", role: .destructive) { sheet = nil; clean(chosen) }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(model.busy != nil || model.listing || checking)
            }
        }.padding(24).frame(width: 500)
    }

    private func details(_ notes: [String]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("应用瘦身 · 处理详情").font(.title2.bold())
            ScrollView {
                Text(verbatim: notes.joined(separator: "\n\n")).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack { Spacer(); Button("完成") { sheet = nil }.keyboardShortcut(.defaultAction) }
        }.padding(24).frame(width: 510, height: 350)
    }

    private func refresh() {
        job?.cancel()
        ticket = UUID()
        selection.removeAll()
        checking = true
        visited = 0
        let session = ticket, apps = model.apps, service = model.slimService
        guard !model.listing else { return }
        let worker = Task.detached(priority: .utility) {
            try service.scan(apps) { index in
                if index % 8 == 0 || index == apps.count {
                    Task { @MainActor in if session == ticket && checking { visited = index } }
                }
            }
        }
        job = Task { @MainActor in
            do {
                let output = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                   onCancel: { worker.cancel() })
                guard !Task.isCancelled, session == ticket else { return }
                scan = output
                checking = false
            } catch is CancellationError {
            } catch {
                guard session == ticket else { return }
                scan = SlimScan(entries: [], issues: [error.localizedDescription])
                checking = false
            }
        }
    }

    private func clean(_ chosen: [SlimEntry]) {
        guard !chosen.isEmpty, model.busy == nil, !model.listing, !checking else { return }
        let active = model.runningIDs, service = model.slimService, recycle = model.batchRecycle
        model.busy = "正在核对并清理缓存和日志…"
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                await service.clean(chosen, runningIDs: active, recycle: recycle)
            }.value
            selection.removeAll()
            lastReport = result
            for message in result.problems {
                let matches = Set(chosen.filter { message.hasPrefix($0.app.name + " · ") }.map(\.app.id))
                let app = matches.count == 1 ? chosen.first { matches.contains($0.app.id) }?.app : nil
                model.recordIssues([message], subject: "应用瘦身", app: app)
            }
            model.busy = nil
            model.loadLibrary(remeasure: true)
        }
    }
}
