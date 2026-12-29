import SwiftUI
import AppKit

struct ProgramIcon: View {
    let app: AppTarget
    var size: CGFloat = 36
    var body: some View {
        Group {
            if let url = app.url {
                #if RENDER
                if let i = PreviewData.apps.firstIndex(of: app) {
                    let icons = ["note.text","book.closed.fill","moon.stars.fill","paintpalette.fill","waveform","calendar","text.book.closed.fill","calendar.circle.fill"]
                    let tints: [Color] = [.yellow,.blue,.indigo,.pink,.purple,.orange,.teal,.red]
                    RowIcon(symbol: icons[i],tint:tints[i],size:size-2)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().scaledToFit()
                }
                #else
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().scaledToFit()
                #endif
            } else {
                Image(systemName: "app.dashed").font(.system(size: size * 0.74)).foregroundStyle(.secondary)
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

private struct Breakdown {
    let labels = ["主程序", "应用数据", "缓存与日志", "偏好设置"]
    let colors: [Color] = [.blue, .indigo, .teal, .orange]
    let amounts: [Int64]
    let total: Int64

    init(_ values: [Int64]) {
        amounts = values
        total = values.reduce(0,StorageLedger.add)
    }
    func fraction(_ value: Int64) -> Double { total == 0 ? 0 : Double(value) / Double(total) }
    func label(_ index: Int) -> String {
        let p = fraction(amounts[index]) * 100
        return p == 0 ? "0%" : p < 0.1 ? "<0.1%" : String(format: "%.1f%%", p)
    }
    @ViewBuilder func key(_ index: Int) -> some View {
        HStack(spacing: 8) {
            Circle().fill(colors[index]).frame(width: 9,height: 9)
            Text(labels[index])
        }
    }
}

private struct MeterRing: View {
    let parts: Breakdown
    let loading: Bool
    var body: some View {
        ZStack {
            Circle().stroke(.primary.opacity(0.045),lineWidth: 20)
            ForEach(0..<4, id:\.self) { i in
                let offset = parts.fraction(parts.amounts.prefix(i).reduce(0,StorageLedger.add))
                let part = parts.fraction(parts.amounts[i])
                let inset = part > 0.9999 ? 0 : min(0.002,part * 0.15)
                Circle().trim(from: offset+inset, to: max(offset+inset,offset+part-inset))
                    .stroke(parts.colors[i].gradient, style: StrokeStyle(lineWidth: 20, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
            }
            VStack(spacing: 5) {
                Text(formattedSize(parts.total)).font(.system(size: 24,weight: .semibold,design:.rounded))
                    .lineLimit(1).minimumScaleFactor(0.72).monospacedDigit()
                Text(loading ? "正在统计" : "已统计占用").font(.callout).foregroundStyle(.secondary)
            }.padding(.horizontal,16)
        }.frame(width: 160, height: 160).padding(12)
        .accessibilityElement(children: .combine)
    }
}

struct Overview: View {
    @ObservedObject var model: Model

    var body: some View {
        let book = model.ledger
        let parts = Breakdown([book.programs,book.data,book.cache,book.settings])
        let top = AppOrder.largest.sorted(model.apps.filter { book.totals[$0.id] != nil }, sizes: book.totals)
        let scanning = model.measuring || model.listing
        VStack(spacing: 0) {
                HStack(spacing: 14) {
                    Heading(title: "空间概览", subtitle: scanning ? "正在统计 \(model.apps.count) 个应用的主程序和关联数据…" : "已识别 \(model.apps.count) 个第三方应用 · 当前账户")
                    if scanning { ProgressView().controlSize(.small) }
                    Button { model.navigate(.files) } label: {
                        Label("管理应用", systemImage: "square.grid.2x2")
                    }.toolButton(primary: true).controlSize(.large)
                }.frame(maxWidth:820).padding(.horizontal,34).padding(.top,10).padding(.bottom, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 0) {
                    HStack(spacing: 38) {
                        MeterRing(parts: parts, loading: scanning)
                        VStack(spacing: 0) {
                            ForEach(0..<4, id:\.self) { i in
                                if i > 0 { Divider().opacity(0.65) }
                                HStack(spacing: 10) {
                                    parts.key(i)
                                    Spacer(minLength: 4)
                                    Text(parts.label(i)).foregroundStyle(.secondary).font(.callout)
                                    Text(formattedSize(parts.amounts[i])).fontWeight(.medium)
                                        .frame(minWidth: 90, alignment: .trailing)
                                }.monospacedDigit().frame(height: 43)
                            }
                        }
                    }.padding(.horizontal, 32).padding(.vertical, 18)
                    RowLine(inset: 20).padding(.trailing,20)
                    HStack(spacing: 7) {
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                        Text(coverage(book)).foregroundStyle(.secondary).font(.callout)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 2)
                        Button("查看可清理缓存") {
                            model.slimQuery = ""
                            model.navigate(.slim)
                        }.buttonStyle(.link)
                    }.padding(.vertical, 14).padding(.horizontal, 22)
                }.groupedSurface()
                HStack {
                    Text("占用最多的应用").font(.system(size: 15,weight: .semibold))
                    Spacer()
                    Button("查看全部") {
                        model.setLibraryColumns(.storage)
                        model.inactivity = .all
                        model.sizeColumn = .total
                        model.appOrder = .largest
                        model.appQuery = ""
                        model.navigate(.files)
                    }.buttonStyle(.link)
                }.padding(.horizontal, 3).padding(.top, 23).padding(.bottom,10)
                VStack(spacing: 0) {
                    if top.isEmpty {
                        Text(scanning ? "正在读取应用占用…" : "暂时没有可统计的应用")
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity,minHeight: 125)
                    } else {
                        ForEach(top.prefix(5)) { app in
                            if app.id != top.first?.id { RowLine(inset: 65) }
                            Button { model.selectApp(app) } label: {
                                leadingRow(app, book: book, maxBytes: book.totals[top[0].id] ?? 1)
                            }.buttonStyle(RowPress())
                        }
                    }
                }.groupedSurface()
                Text("统计按完整应用标识匹配。自定义目录、共享文件、系统 Cookies 目录及未获授权的数据未计入。")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4).padding(.top, 12)
            }.frame(maxWidth: 820).padding(.horizontal, 34).padding(.top, 7).padding(.bottom, 26)
                .frame(maxWidth: .infinity)
            }.scrollBounceBehavior(.basedOnSize)
        }
    }

    private func coverage(_ book: StorageLedger) -> String {
        if model.measuring { return "统计过程中仍可查看应用和管理文件。" }
        if book.missing > 0 {
            return "\(book.missing) 个应用未完整统计。点开应用可查看明细。"
        }
        return "按磁盘分配空间统计，实际可释放空间可能不同。"
    }

    private func leadingRow(_ app: AppTarget, book: StorageLedger, maxBytes: Int64) -> some View {
        let record = model.relatedSizes[app.id]
        let values = Breakdown([model.appSizes[app.id] ?? 0, record?.data ?? 0, record?.cache ?? 0, record?.settings ?? 0])
        return HStack(spacing: 13) {
            ProgramIcon(app: app, size: 34)
            Text(verbatim: app.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 3)
            GeometryReader { geo in
                HStack(spacing: 0) {
                    ForEach(0..<4, id: \.self) { i in
                        Rectangle().fill(values.colors[i]).frame(width: geo.size.width*Double(values.amounts[i])/Double(max(1,maxBytes)))
                    }
                }.clipShape(Capsule())
            }.frame(width: 205,height: 7)
                .background(.primary.opacity(0.055),in:Capsule())
                .help(values.labels.indices.map { values.labels[$0] + " " + formattedSize(values.amounts[$0]) }.joined(separator:"\n"))
            Text((book.partial.contains(app.id) ? "≥ " : "") + formattedSize(values.total))
                .fontWeight(.medium).monospacedDigit().frame(minWidth: 104,alignment: .trailing)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
        }.frame(height: 52).padding(.horizontal,17)
    }
}

struct UsageDetail: View {
    @ObservedObject var model: Model
    let app: AppTarget
    let data: AppStorage
    var body: some View {
        let parts = Breakdown([model.appSizes[app.id] ?? 0,data.data,data.cache,data.settings])
        VStack(alignment:.leading,spacing: 14) {
            HStack(spacing: 10) {
                ForEach(0..<4,id:\.self) { index in
                    VStack(alignment:.leading,spacing:6) {
                        parts.key(index).font(.callout).foregroundStyle(.secondary)
                        Text(index == 0 && model.appSizes[app.id] == nil ? "—" : formattedSize(parts.amounts[index]))
                            .font(.system(size: 16,weight: .semibold)).monospacedDigit()
                    }.frame(maxWidth: .infinity,alignment:.leading)
                }
                if data.cache > 0 {
                    Button("应用瘦身") {
                        model.slimQuery = app.bundleID
                        model.navigate(.slim)
                    }.toolButton()
                }
            }
            if data.protectedCount > 0 || data.incomplete > 0 {
                Divider()
                HStack(spacing: 7) {
                    Image(systemName: "lock.fill")
                    Text(data.protectedCount > 0 ? "受保护的容器未计入占用。" : "部分位置未能读取，统计结果可能偏小。")
                    Spacer()
                    if data.protectedCount > 0 {
                        Button(model.inspecting == app.id ? "统计中…" : "统计此容器…") { model.inspectContainer(app) }
                            .buttonStyle(.link).disabled(model.measuring || model.inspecting != nil)
                    }
                }.font(.callout).foregroundStyle(.secondary)
            }
        }.padding(17).groupedSurface()
    }
}

