import SwiftUI
import AppKit

struct AppLibraryView: View {
    @ObservedObject var model: Model
    @FocusState private var searching: Bool
    @SwiftUI.AppStorage("groupSmallRemnantPreferences") private var groupPreferences = true

    private var query: String { model.appQuery.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func matching(_ apps: [AppTarget], _ text: String) -> [AppTarget] {
        guard !text.isEmpty else { return apps }
        return apps.filter { item in
            item.name.localizedStandardContains(text) ||
            (item.url == nil && (model.owner(item).detail.localizedStandardContains(text)
                                  || model.owner(item).keywords.localizedStandardContains(text))) ||
            item.bundleID.localizedStandardContains(text) ||
            item.url?.deletingPathExtension().lastPathComponent.localizedStandardContains(text) == true
        }
    }

    private func filteredHints(_ apps: [AppTarget]) -> [AppTarget] {
        let ranking = Dictionary(uniqueKeysWithValues:apps.map { ($0.id,model.advice($0).risk) })
        return apps.filter { app in
            if let risk = model.riskFilter, ranking[app.id] != risk { return false }
            let strong = model.evidence[app.id]?.strong == true
            return model.hintFilter == .all || strong == (model.hintFilter == .strong)
        }.sorted { left,right in
            let a = model.evidence[left.id] ?? RemnantEvidence()
            let b = model.evidence[right.id] ?? RemnantEvidence()
            if model.hintOrder == .risk, let l = ranking[left.id], let r = ranking[right.id], l != r {
                return l.rawValue < r.rawValue
            }
            if model.hintOrder == .strength {
                if a.strong != b.strong { return a.strong }
                if a.caution != b.caution { return !a.caution }
                if a.locations.count != b.locations.count { return a.locations.count > b.locations.count }
            }
            if model.hintOrder != .name && a.bytes != b.bytes { return a.bytes > b.bytes }
            let nameOrder = left.name.localizedStandardCompare(right.name)
            return nameOrder == .orderedSame ? left.id < right.id : nameOrder == .orderedAscending
        }
    }

    var body: some View {
        let matches = matching(model.showRemnants ? model.remnants : model.apps, query)
        let results = model.showRemnants ? filteredHints(matches) :
            model.orderApps(model.inactivity.filtered(matches, usage: model.appActivity, runningIDs: model.runningIDs))
        let layout = RemnantGroups(results, evidence: model.evidence,
                                    enabled: model.showRemnants && groupPreferences, query: query)
        let visible = layout.visibleItems(expanded: model.expandedRemnantGroups)
        VStack(alignment: .leading, spacing: 0) {
            header
            HStack(spacing: 12) {
                if model.showRemnants {
                    Picker("清理建议",selection:$model.riskFilter) {
                        Text("全部").tag(nil as RemnantRisk?)
                        ForEach(RemnantRisk.allCases,id:\.self) { risk in
                            Text(risk.title).tag(Optional(risk))
                        }
                    }.pickerStyle(.segmented).labelsHidden().frame(width:282)
                    Menu {
                        Toggle("合并小型偏好（≤ 100 KB）", isOn: $groupPreferences)
                        Divider()
                        Picker("排序",selection:$model.hintOrder) {
                            ForEach(HintOrder.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                        }
                        Divider()
                        Picker("匹配程度",selection:$model.hintFilter) {
                            ForEach(EvidenceFilter.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                        }
                    } label: {
                        Image(systemName:model.hintFilter == .all ? "arrow.up.arrow.down" : "line.3.horizontal.decrease.circle.fill")
                            .foregroundStyle(model.hintFilter == .all ? Color.secondary : Color.accentColor)
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("分组、排序和匹配程度筛选")
                } else {
                    activityControls
                }
                if !model.listing && !model.scanningHints {
                    Text("\(results.count) 项").font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
                if !model.showRemnants && (model.readingActivity || model.measuring) {
                    ProgressView().controlSize(.mini).help(model.readingActivity ? "正在读取使用记录" : "正在统计占用空间")
                }
                Spacer(minLength: 4)
                searchField
            }
            .padding(.top, 19).padding(.bottom, 12)

            if model.listing || model.scanningHints {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text(model.showRemnants ? "正在交叉核对应用、组件和资料库目录…" : "正在查找已安装的应用…")
                        .foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if results.isEmpty && !model.showRemnants && model.readingActivity && matches.count > 0 {
                Text("正在读取使用记录…").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if results.isEmpty {
                emptyResults.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                rows(layout, visible: visible).id(model.showRemnants).id(query)
            }
            if !model.showRemnants && !model.listing { selectionBar(results) }
            if model.showRemnants && !model.scanningHints && !model.listing {
                remnantBar(visible)
            }
        }
        .frame(maxWidth: 820, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 34).padding(.top, 9).padding(.bottom, 18)
        .frame(maxWidth: .infinity)
        .sheet(isPresented: Binding(get: { model.batchPhase != nil }, set: { if !$0 { model.cancelBatch() } })) {
            BatchSheet(model: model)
        }
    }

    private func remnantBar(_ results:[AppTarget]) -> some View {
        let ids = model.markedRemnants
        let hidden = ids.subtracting(results.map(\.id)).count
        let total = AppSpaceTotal(ids, sizes:model.evidence.mapValues(\.bytes))
        let partial = ids.contains { (model.evidence[$0]?.incomplete ?? 1) > 0 }
        return HStack(spacing: 11) {
            if ids.isEmpty {
                InfoButton(title: "清理建议", detail: "绿色表示已核对的常规缓存或单份日志，清理后可能要重新下载。橙色提醒先确认个人偏好等数据。灰色表示建议保留，可能包含文稿、登录状态或共享组件。多处匹配只表示发现了多个相关目录。")
                Text("全选跳过折叠项。批量清理不创建备份。").foregroundStyle(.secondary)
            } else {
                Text("已选 \(ids.count) 项").fontWeight(.medium)
                Text((partial ? "≥ " : "") + formattedSize(total.bytes)).foregroundStyle(.secondary)
                    .help("所选应用的已识别残留大小，最终以确认页的文件勾选为准")
                if hidden > 0 {
                    Text("含未显示的 \(hidden) 项").foregroundStyle(.secondary).font(.callout)
                }
                Button("清空选择") { model.markedRemnants.removeAll() }.buttonStyle(.link)
            }
            Spacer(minLength: 4)
            if ids.isEmpty { Button("按标识查找…") { searchID() }.toolButton() }
            Button(action:model.beginResiduals) {
                Label(ids.count > 1 ? "批量清理…" : "清理所选…", systemImage:"trash")
            }.controlSize(.large).toolButton(primary:true).disabled(ids.isEmpty)
                .help("核对勾选的残留后直接移到废纸篓，不创建备份")
        }.monospacedDigit().lineLimit(1).padding(.horizontal,4).padding(.top,14)
    }

    private func remnantColumns(_ results:[AppTarget]) -> some View {
        let ids = Set(results.filter { model.evidence[$0.id] != nil }.map(\.id))
        let chosen = ids.intersection(model.markedRemnants)
        return HStack(spacing: 12) {
            AnalysisCheck(name:"全选当前残留", all:!ids.isEmpty && chosen == ids, some:!chosen.isEmpty) { on in
                if on { model.markedRemnants.formUnion(ids) }
                else { model.markedRemnants.subtract(ids) }
            }.disabled(ids.isEmpty).help("只选择或取消已显示的项目，折叠的分组不受影响")
            Text("软件名称与标识")
            Spacer(minLength: 5)
            Text("清理建议").frame(width:107,alignment:.trailing)
            Text("已识别占用").frame(width: 96,alignment:.trailing)
            Color.clear.frame(width:8)
        }.font(.system(size:12,weight:.medium)).foregroundStyle(.secondary)
            .padding(.horizontal,16).frame(height:34).background(.primary.opacity(0.022))
    }

    private func searchID() {
        let alert = NSAlert()
        alert.messageText = "按完整应用标识查找"
        alert.informativeText = "输入 Bundle ID，检查与它精确匹配的文件。"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 306, height: 24))
        field.placeholderString = "org.example.Editor"
        field.stringValue = query
        alert.accessoryView = field
        alert.addButton(withTitle: "查找")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn { model.findByID(field.stringValue) }
    }

    @ViewBuilder private var activityControls: some View {
        Picker("显示内容", selection: Binding(get: { model.libraryColumns }, set: model.setLibraryColumns)) {
            ForEach(LibraryColumns.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented).labelsHidden().frame(width: 169)
        Menu {
            Picker("按上次打开筛选", selection: $model.inactivity) {
                ForEach(AppInactivity.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
        } label: {
            Label(model.inactivity.rawValue, systemImage: model.inactivity == .all ?
                  "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                .foregroundStyle(model.inactivity == .all ? Color.primary : Color.accentColor)
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("筛选久未打开的应用。正在运行或缺少打开日期的应用不计入闲置结果。")
    }

    private var header: some View {
        HStack(spacing: 18) {
            if model.showRemnants {
                Heading(title: "卸载残留", subtitle: "绿色标注低风险项目。点软件名称可核对文件用途和清理影响。")
            } else {
                Heading(title: "应用卸载", subtitle: model.libraryColumns == .activity
                        ? "点列名排序。使用频率按近 30 天有打开记录的天数计算。"
                        : "勾选应用可一起卸载。点名称查看占用明细和关联文件。")
                Button(action: model.chooseApp) {
                    Label("选择应用…", systemImage: "folder")
                }.toolButton(primary: true).controlSize(.large)
                    .help("从访达选择一个 .app 应用")
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Button { searching = true } label: {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel("搜索应用").help("搜索应用  ⌘F")
            TextField(model.showRemnants ? "搜索软件、用途或标识" : "搜索名称或 Bundle ID", text: $model.appQuery)
                .textFieldStyle(.plain).focused($searching)
                .onExitCommand {
                    if model.appQuery.isEmpty { searching = false } else { model.appQuery = "" }
                }
            if !model.appQuery.isEmpty {
                Button {
                    model.appQuery = ""
                    searching = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 10).frame(width: 225, height: 29)
        .background(Color.primary.opacity(0.052), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9)
            .strokeBorder(searching ? Color.accentColor.opacity(0.8) : Color.primary.opacity(0.07),
                          lineWidth: searching ? 1.5 : 0.75))
    }

    private func rows(_ layout: RemnantGroups, visible: [AppTarget]) -> some View {
        let running = Set(model.runningIDs.map { $0.lowercased() })
        let installed = !model.showRemnants
        let book = model.ledger
        let maxBytes = book.totals.values.max() ?? 0
        return VStack(spacing: 0) {
            if installed { columns(visible) } else { remnantColumns(visible) }
            Divider().opacity(0.6)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(layout.groups) { group in
                        if group.id != layout.groups.first?.id { RowLine(inset: 94) }
                        RemnantGroupRow(model: model, group: group)
                        if model.expandedRemnantGroups.contains(group.kind) {
                            ForEach(group.members) { item in
                                VStack(spacing: 0) {
                                    RowLine(inset: 112)
                                    libraryRow(item, running: running, book: book, maxBytes: maxBytes)
                                        .padding(.leading, 24)
                                }.background(Color.primary.opacity(0.025))
                            }
                        }
                    }
                    ForEach(layout.standalone) { item in
                        VStack(spacing: 0) {
                            if item.id != layout.standalone.first?.id { RowLine(inset: installed ? 94 : 86) }
                            else if !layout.groups.isEmpty { Divider().opacity(0.6) }
                            libraryRow(item, running: running, book: book, maxBytes: maxBytes)
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .id(model.appOrder).id(model.sizeColumn).id(model.hintFilter).id(model.hintOrder)
            .id(model.riskFilter).id(groupPreferences).id(model.libraryColumns).id(model.inactivity)
        }.groupedSurface()
    }

    private func libraryRow(_ item: AppTarget, running: Set<String>, book: StorageLedger, maxBytes: Int64) -> some View {
        let installed = !model.showRemnants
        let picked = installed ? model.markedApps.contains(item.id) : model.markedRemnants.contains(item.id)
        return HStack(spacing: 0) {
            if installed {
                SelectionBox(title: "选择" + item.name, ids: [item.id], picked: $model.markedApps)
                    .padding(.leading, 16).help("勾选后可一起卸载")
            } else {
                SelectionBox(title: "选择残留 " + item.name,ids:[item.id],picked:$model.markedRemnants)
                    .padding(.leading,16)
                    .disabled(model.evidence[item.id] == nil)
                    .help(model.evidence[item.id] == nil ? "仅有历史线索，请点名称单独查看" : "勾选后可一起清理残留")
            }
            Button { model.selectApp(item) } label: {
                if installed {
                    LibraryAppRow(item: item, running: running.contains(item.bundleID.lowercased()),
                                  columns: model.libraryColumns, usage: model.appActivity[item.id],
                                  loadingUsage: model.readingActivity && model.appActivity[item.id] == nil,
                                  program: model.appSizes[item.id], info: model.relatedSizes[item.id],
                                  total: book.totals[item.id], maximum: maxBytes,
                                  shared: book.shared.contains(item.id), measuring: model.measuring)
                } else {
                    RemnantRow(item:item, info:model.owner(item), evidence: model.evidence[item.id] ?? RemnantEvidence(), advice:model.advice(item))
                }
            }
            .buttonStyle(RowPress())
            .help(item.url?.path ?? (model.advice(item).reason + "\n" + model.owner(item).source + " · " + item.bundleID))
            .contextMenu {
                Button("检查关联文件") { model.selectApp(item) }
                if let url = item.url {
                    Button(picked ? "取消勾选" : "加入批量卸载") {
                        if picked { model.markedApps.remove(item.id) }
                        else { model.markedApps.insert(item.id) }
                    }
                    Button("在访达中显示") { model.reveal(url) }
                } else if model.evidence[item.id] != nil {
                    Button(picked ? "取消勾选" : "加入批量清理") {
                        if picked { model.markedRemnants.remove(item.id) }
                        else { model.markedRemnants.insert(item.id) }
                    }
                }
            }
        }
        .background(picked ? Color.accentColor.opacity(0.08) : .clear)
    }

    private func columns(_ apps: [AppTarget]) -> some View {
        let ids = Set(apps.map(\.id))
        let selected = ids.intersection(model.markedApps)
        let order = model.appOrder
        return HStack(spacing: 12) {
            AnalysisCheck(name: "全选当前列表", all: selected == ids, some: !selected.isEmpty) { on in
                if on { model.markedApps.formUnion(ids) } else { model.markedApps.subtract(ids) }
            }.help("只选择或取消当前搜索结果中的应用")
            Button {
                model.appOrder = order == .name ? .reverseName : .name
            } label: {
                sortLabel("名称", active: order.byName, ascending: order.ascending)
            }.buttonStyle(.plain).help("按应用名称排序")
            Spacer(minLength: 0)
            if model.libraryColumns == .activity {
                activityHeader("上次打开", width: 100, ascending: .oldestOpen, descending: .latestOpen,
                               hint: "按打开日期从早到晚排列，无记录的应用排在最后")
                activityHeader("使用次数", width: 72, ascending: .fewestUses, descending: .mostUses,
                               hint: "按系统记录的使用计数从少到多排列，不限于最近 30 天")
                activityHeader("使用频率", width: 82, ascending: .leastFrequent, descending: .mostFrequent,
                               hint: "按近 30 天活跃天数从少到多排列，同一天多次打开只计一天")
            }
            ForEach(model.libraryColumns == .activity ? [UsageColumn.total] : UsageColumn.allCases, id: \.self) { column in
                let active = order.bySize && model.sizeColumn == column
                Button {
                    model.appOrder = active && order == .largest ? .smallest : .largest
                    model.sizeColumn = column
                } label: {
                    sortLabel(column.rawValue, active: active, ascending: order.ascending)
                        .frame(width: column == .total ? (model.libraryColumns == .activity ? 91 : 105) : 86, alignment: .trailing)
                }.buttonStyle(.plain)
                    .help("按\(column.rawValue)排序，再点一次反转顺序。无法统计的应用排在最后。")
            }
            Color.clear.frame(width: 8)
        }
        .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        .padding(.horizontal, 16).frame(height: 34)
        .background(.primary.opacity(0.022))
    }

    private func activityHeader(_ title: String, width: CGFloat, ascending: AppOrder,
                                descending: AppOrder, hint: String) -> some View {
        let order = model.appOrder
        return Button {
            model.appOrder = order == ascending ? descending : ascending
        } label: {
            sortLabel(title, active: order == ascending || order == descending, ascending: order.ascending)
                .frame(width: width, alignment: .trailing)
        }.buttonStyle(.plain).help(hint + "，再点一次反向排列。")
    }

    private func sortLabel(_ label: String, active: Bool, ascending: Bool) -> some View {
        HStack(spacing: 5) {
            Text(label)
            Image(systemName: active ? (ascending ? "chevron.up" : "chevron.down") : "arrow.up.arrow.down")
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(active ? Color.accentColor : Color.secondary)
        .frame(height: 28).contentShape(Rectangle())
        .accessibilityValue(active ? (ascending ? "升序" : "降序") : "未排序")
    }

    private func selectionBar(_ results: [AppTarget]) -> some View {
        let count = model.markedApps.count
        let hidden = model.markedApps.subtracting(results.map(\.id)).count
        let total = AppSpaceTotal(model.markedApps, sizes: model.appSizes)
        return HStack(spacing: 12) {
            if count == 0 {
                if model.libraryColumns == .activity {
                    InfoButton(title: "使用记录", detail: "上次打开取自本机 Spotlight 索引，也会参考当前副本的启动时间。使用次数是系统提供的计数，可能不完整。使用频率统计今天及此前 29 天有打开记录的天数，0 天表示可用记录都在此时段之前。缺少记录的应用排在最后，横线表示该项未知。总占用包括主程序和已识别的关联数据。")
                    Text("无记录不代表没用过。勾选应用可批量卸载。").foregroundStyle(.secondary)
                } else {
                    Image(systemName: "internaldrive").foregroundStyle(.secondary)
                    Text("总占用包含已识别的关联数据。≥ 表示部分位置未计入。").foregroundStyle(.secondary)
                }
            } else {
                Text("已选 \(count) 个应用").fontWeight(.medium)
                if total.unknown == 0 {
                    Text("主程序 " + formattedSize(total.bytes)).foregroundStyle(.secondary)
                } else if total.unknown < count {
                    Text("主程序至少 " + formattedSize(total.bytes)).foregroundStyle(.secondary)
                } else {
                    Text(model.measuringApps ? "正在统计…" : "大小未知").foregroundStyle(.secondary)
                }
                if hidden > 0 {
                    Text("含未显示的 \(hidden) 项").foregroundStyle(.secondary).font(.callout)
                }
                Button("清空选择") { model.markedApps.removeAll() }.buttonStyle(.link)
            }
            Spacer(minLength: 4)
            Button(action: model.beginBatch) {
                Label(count == 1 ? "卸载所选…" : "批量卸载…", systemImage: "trash")
            }
            .controlSize(.large).toolButton(primary: true)
            .disabled(count == 0 || model.listing)
            .help("核对勾选的应用和关联数据，确认后再卸载")
        }
        .lineLimit(1).monospacedDigit()
        .padding(.horizontal, 4).padding(.top, 14)
    }

    private var emptyResults: some View {
        let text = query
        let other = model.showRemnants ? model.apps : model.remnants
        let known = other.contains { $0.bundleID.caseInsensitiveCompare(text) == .orderedSame }
        let exactLookup = !text.isEmpty && !known && AppTarget.validID(text)
        return VStack(spacing: 9) {
            Image(systemName: text.isEmpty ? "square.grid.2x2" : "magnifyingglass")
                .font(.system(size: 32, weight: .medium)).foregroundStyle(.tertiary).padding(.bottom, 5)
            let activityFilter = !model.showRemnants && model.inactivity != .all
            Text(activityFilter ? "没有符合筛选条件的应用" : (text.isEmpty ? (model.showRemnants ? "当前筛选下没有残留线索" : "未找到已安装的应用") : "没有匹配的应用"))
                .font(.title3.bold())
            if activityFilter {
                if model.inactivity != .missing {
                    Text("缺少打开日期或正在运行的应用不计入闲置结果。").foregroundStyle(.secondary)
                }
                Button("清除筛选") { model.inactivity = .all }.toolButton()
            } else if model.showRemnants && (model.riskFilter != nil || model.hintFilter != .all) {
                Button("清除筛选") { model.riskFilter = nil; model.hintFilter = .all }
            } else if exactLookup {
                Text("仅按完整的 Bundle ID 精确核对已删应用的关联文件。")
                    .foregroundStyle(.secondary)
                Button("按此标识查找") { model.findByID(text) }
                    .toolButton(primary: true).padding(.top, 6)
            } else if !text.isEmpty && (known || !model.showRemnants || !matching(other, text).isEmpty) {
                Button(model.showRemnants ? "在已安装应用中查找" : "在卸载残留中查找") {
                    model.setRemnants(!model.showRemnants)
                    model.appQuery = text
                }
                .toolButton().padding(.top, 5)
            } else {
                Text(model.showRemnants ? "可以输入完整的 Bundle ID 精确查找。" : "请手动选择应用，或将 .app 拖入窗口。")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct LibraryAppRow: View {
    let item: AppTarget
    let running: Bool
    let columns: LibraryColumns
    let usage: AppActivity?
    let loadingUsage: Bool
    let program: Int64?
    let info: AppStorage?
    let total: Int64?
    let maximum: Int64
    let shared: Bool
    let measuring: Bool
    private var partial: Bool { shared || (info?.protectedCount ?? 0) + (info?.incomplete ?? 0) > 0 }
    private var detail: String {
        if shared { return "发现相同标识的多个副本，未重复计入关联数据。" }
        guard let info else { return "未能统计关联数据" }
        let lines = ["应用数据  " + formattedSize(info.data), "缓存与日志  " + formattedSize(info.cache),
                     "偏好设置  " + formattedSize(info.settings)]
        return lines.joined(separator: "\n") + (partial ? "\n部分受保护或不可读的目录未计入。" : "")
    }
    var body: some View {
        HStack(spacing: 12) {
            ProgramIcon(app: item, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: item.name).font(.system(size: 14, weight:.semibold)).layoutPriority(1)
                    if running { Circle().fill(.green).frame(width: 7,height: 7).help("运行中").accessibilityLabel("运行中") }
                    if let version = item.version { Text(verbatim: version).font(.caption).foregroundStyle(.secondary) }
                }
                Text(verbatim: item.bundleID).font(.system(size: 12)).foregroundStyle(.secondary)
            }.lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if columns == .activity {
                AppActivityCells(record: usage, loading: loadingUsage)
            } else {
                Text(program.map(formattedSize) ?? (measuring ? "…" : "未知"))
                    .frame(width: 86, alignment: .trailing).foregroundStyle(.secondary)
                Text(shared ? "共享" : info.map { partial && $0.related == 0 ? "未计入" : (partial ? "≥ " : "") + formattedSize($0.related) } ?? (measuring ? "…" : "未知"))
                    .frame(width: 86, alignment: .trailing).foregroundStyle(.secondary).help(detail)
            }
            VStack(alignment: .trailing, spacing: 5) {
                if let total {
                    Text((partial ? "≥ " : "") + formattedSize(total)).fontWeight(.semibold)
                    ZStack(alignment: .leading) {
                        Capsule().fill(.primary.opacity(0.07))
                        Capsule().fill(Color.accentColor.opacity(0.85))
                            .frame(width: max(1, 74 * CGFloat(total) / CGFloat(max(1, maximum))))
                    }.frame(width: 74, height: 3)
                } else {
                    Text(measuring ? "统计中…" : "大小未知").font(.callout).foregroundStyle(.secondary)
                }
            }.frame(width: columns == .activity ? 91 : 105,alignment:.trailing).help(detail)
            Image(systemName:"chevron.right").font(.system(size:12,weight:.semibold))
                .foregroundStyle(.tertiary).frame(width:8)
        }.monospacedDigit().lineLimit(1)
            .padding(.horizontal, 16).frame(height: 59)
    }
}

private struct RemnantRow: View {
    let item: AppTarget
    let info: RemnantName
    let evidence: RemnantEvidence
    let advice: RemnantAdvice
    var body: some View {
        let kinds = evidence.locations.map { name in
            ["Application Support":"应用数据", "Preferences":"偏好", "Preferences/ByHost":"本机偏好", "Caches":"缓存", "HTTPStorages":"网络存储", "WebKit":"网页数据", "Saved Application State":"保存状态"][name] ?? name
        }
        let origin = kinds.isEmpty ? "历史记录" : kinds.prefix(2).joined(separator:" · ") + (kinds.count > 2 ? " 等" : "")
        return HStack(spacing: 12) {
            RemnantBadge(name:info)
            VStack(alignment:.leading,spacing:4) {
                HStack(alignment:.firstTextBaseline,spacing:7) {
                    Text(verbatim:info.title).font(.system(size:14, weight:.semibold)).layoutPriority(1)
                    Text(info.detail).font(.caption).foregroundStyle(.secondary)
                }
                Text(verbatim:item.bundleID).font(.callout).foregroundStyle(.secondary)
            }.lineLimit(1).truncationMode(.middle).frame(maxWidth:.infinity,alignment:.leading)
            VStack(alignment:.trailing,spacing:3) {
                AdvicePill(advice:advice)
                Text(advice.risk != .low && advice.hasLowRiskCache ? "含低风险缓存" : origin).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help(kinds.joined(separator:" · ") + (evidence.strong ? "（多处匹配）" : ""))
            }.frame(width:125,alignment:.trailing)
            Text(evidence.locations.isEmpty ? "—" : (evidence.incomplete > 0 ? "≥ " : "") + formattedSize(evidence.bytes))
                .monospacedDigit().frame(width:96, alignment:.trailing)
            Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
        }.padding(.horizontal,17).frame(height: 66)
    }
}

private struct BatchSheet: View {
    @ObservedObject var model: Model
    var body: some View {
        Group {
            switch model.batchPhase {
            case .checking, .running:
                let checking = model.batchPhase == .checking
                VStack(spacing: 14) {
                    Text(checking ? (model.residualBatch ? "正在核对卸载残留" : "正在核对应用和关联文件") : (model.batchBackup ? "正在备份并清理" : "正在移到废纸篓"))
                        .font(.title3.bold())
                    ProgressView(value: Double(max(0, model.batchProgress - 1)), total: Double(max(1,model.batchCount)))
                        .progressViewStyle(.linear)
                    Text("\(model.batchProgress) / \(model.batchCount)  ·  \(model.batchCurrent)")
                        .lineLimit(1).truncationMode(.middle).monospacedDigit().foregroundStyle(.secondary)
                    if checking {
                        Button("取消", action: model.cancelBatch).keyboardShortcut(.cancelAction)
                    }
                }.padding(32).frame(width: 460, height: 200)
            case .review:
                if model.residualBatch { RemnantReview(model: model) }
                else { BatchReviewView(model: model) }
            case .done:
                if let report = model.batchReport { results(report) }
            case nil:
                EmptyView()
            }
        }.interactiveDismissDisabled(model.batchPhase == .running)
    }

    private func results(_ report: BatchReport) -> some View {
        let completed = Set(report.completed)
        let success = report.problems.isEmpty
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 34)).foregroundStyle(success ? Color.green : .orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.residualBatch ? "已将 \(model.residualMoved) 项残留移到废纸篓" : "已卸载 \(completed.count) 个应用")
                        .font(.title2.bold())
                    Text(success
                         ? (model.batchBackup ? "可在“恢复备份”中按应用分别还原。" : "所选项目已移到废纸篓，未创建备份。")
                         : "部分操作未完成，请核对下方的处理结果。")
                        .foregroundStyle(.secondary)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(report.problems.indices, id: \.self) { index in
                        Label {
                            VStack(alignment:.leading,spacing:4) {
                                Text(verbatim: report.problems[index]).textSelection(.enabled)
                                if let advice = CleanupDiagnosis.advice(for: report.problems[index]) {
                                    Text(advice).font(.callout).foregroundStyle(.secondary)
                                }
                            }.fixedSize(horizontal: false, vertical: true)
                        } icon: { Image(systemName: "exclamationmark.circle").foregroundStyle(.orange) }
                    }
                    ForEach(model.residualPlans.filter { completed.contains($0.id) }) { plan in
                        Label {
                            Text(verbatim: plan.app.name + " · " + plan.app.bundleID)
                        } icon: { Image(systemName:"checkmark").foregroundStyle(.green) }
                    }
                    ForEach(model.batchPlans.filter { completed.contains($0.id) }) { plan in
                        Label {
                            Text(verbatim: plan.app.name)
                        } icon: { Image(systemName: "checkmark").foregroundStyle(.green) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(15)
            }.groupedSurface().frame(maxHeight: 235)
            HStack {
                if !completed.isEmpty || model.residualMoved > 0 {
                    if model.batchBackup {
                        Button("查看备份") { model.cancelBatch(); model.navigate(.backups) }
                    } else {
                        Button("查看废纸篓", action: model.revealTrash)
                    }
                }
                Spacer()
                if !report.problems.isEmpty {
                    Button("清理诊断") { model.cancelBatch(); model.navigate(.diagnostics) }
                }
                Button("完成", action: model.cancelBatch)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }.controlSize(.large)
        }.padding(24).frame(width: 535, height: 370)
    }
}
