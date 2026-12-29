import SwiftUI
import AppKit

// A pair of bindings gives the native checkbox its partial-selection state.
// The setter is idempotent, including when AppKit updates both bindings.
struct AnalysisCheck: View {
    let name: String
    let all: Bool
    let some: Bool
    var showTitle = false
    let change: (Bool) -> Void

    var body: some View {
        let sources = [Binding(get: { all }, set: change), Binding(get: { some }, set: change)]
        let toggle = Toggle(sources: sources, isOn: \.self) { Text(name) }
            .toggleStyle(.checkbox).controlSize(.regular)
        if showTitle { toggle } else { toggle.labelsHidden().accessibilityLabel(name) }
    }
}

struct FolderActionBar: View {
    @ObservedObject var browser: FolderBrowser
    let report: FolderReport
    @State private var showingErrors = false

    var body: some View {
        let visible = Array(browser.rows.prefix(browser.pageSize))
        let limited = visible.count < browser.rows.count
        let selected = browser.selection.count
        let independent = visible.filter { id in browser.covering(id).map { $0 == id } ?? true }
        let count = independent.filter { browser.selection.contains($0) }.count
        let inherited = browser.slice.flatMap { browser.covering($0.index) }
        VStack(spacing: 0) {
            Divider().opacity(0.5)
            HStack(spacing: 14) {
                if let ancestor = inherited {
                    Button { browser.setPicked([ancestor], false) } label: {
                        Label("取消勾选“\(report.entries[ancestor].url.lastPathComponent)”", systemImage: "checkmark.square.fill")
                            .lineLimit(1).truncationMode(.middle)
                    }.buttonStyle(.link).help("整个文件夹已勾选，取消后可以单独选择里面的文件")
                } else {
                    AnalysisCheck(name: limited ? "全选前 \(visible.count) 项" : "全选列表",
                                  all: count > 0 && count == independent.count, some: count > 0, showTitle: true) {
                        browser.setPicked(independent, $0)
                    }.disabled(independent.isEmpty || browser.sorting)
                        .help("仅勾选当前已列出的项目。选中文件夹会包含它的所有内容。")
                }
                if let result = browser.outcome, selected == 0 {
                    if result.failures.isEmpty {
                        Label("已移到废纸篓 \(result.moved.count) 项", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.secondary, .green)
                        Button("查看废纸篓") {
                            if let url = URL(string: "trash://"), !NSWorkspace.shared.open(url) {
                                browser.message = "请从程序坞打开废纸篓。"
                            }
                        }.buttonStyle(.link)
                    } else {
                        Button { showingErrors = true } label: {
                            Label("已移动 \(result.moved.count) 项，\(result.failures.count) 项未移动", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.primary, .orange)
                        }.buttonStyle(.link)
                        Button("查看原因") { showingErrors = true }.buttonStyle(.link)
                    }
                } else if selected > 0 {
                    Text("已选 \(selected) 项 · \(formattedSize(browser.pickedBytes))")
                        .monospacedDigit().foregroundStyle(.secondary)
                        .help("包括在其他目录和筛选结果中勾选的项目，父子项目只计一次")
                    Button("清空选择", action: browser.clearSelection).buttonStyle(.link)
                } else {
                    Text("勾选后可直接移到废纸篓，不备份").foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button {
                    browser.reviewing = true
                } label: {
                    Label("移到废纸篓…", systemImage: "trash")
                }
                .controlSize(.large).toolButton(primary: true).fixedSize()
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(selected == 0 || browser.sorting || browser.moving)
                .help("先核对已选项目，再移到废纸篓  ⌘⌫")
            }.lineLimit(1).frame(maxWidth: 820).padding(.horizontal, 34).frame(height: 60)
        }.background(.bar)
        .sheet(isPresented: $browser.reviewing) {
            FolderReview(browser: browser, report: report)
        }
        .sheet(isPresented: $showingErrors) {
            VStack(alignment: .leading, spacing: 12) {
                Text("\(browser.failedItems.count) 项未移到废纸篓").font(.title2.bold())
                Text("请核对以下项目。工具不会尝试永久删除。").foregroundStyle(.secondary)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(browser.failedItems.indices, id: \.self) { index in
                            Text(verbatim: browser.failedItems[index]).textSelection(.enabled)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }.groupedSurface()
                HStack { Spacer(); Button("完成") { showingErrors = false }.keyboardShortcut(.defaultAction) }
            }.padding(24).frame(width: 540, height: 350)
        }
    }
}

struct FolderReview: View {
    @ObservedObject var browser: FolderBrowser
    let report: FolderReport

    var body: some View {
        let ids = Array(browser.selection)
        let folders = ids.lazy.filter { report.entries[$0].isFolder }.count
        let hasSkipped = ids.contains { report.entries[$0].skipped > 0 }
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "trash").font(.system(size: 23, weight: .medium))
                    .foregroundStyle(.red).frame(width: 44, height: 44)
                    .background(.red.opacity(0.09), in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text("移到废纸篓？").font(.system(size: 20, weight: .bold))
                    Text("\(ids.count - folders) 个文件、\(folders) 个文件夹，共 \(formattedSize(browser.pickedBytes))")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Text(folders > 0
                 ? "勾选的文件夹会连同隐藏内容一起移走。请核对路径，此操作不创建备份。"
                 : "请核对所有已选文件的路径。移到废纸篓后不会创建备份。")
                .fixedSize(horizontal: false, vertical: true)
            if hasSkipped {
                Label("链接只移动链接本身。含有无法核对内容的文件夹将跳过。", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(ids, id: \.self) { id in
                        let item = report.entries[id]
                        if id != ids.first { RowLine(inset: 53) }
                        HStack(spacing: 10) {
                            FileSymbol(folder: item.isFolder)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: item.url.lastPathComponent).fontWeight(.medium)
                                Text(verbatim: item.url.deletingLastPathComponent().path)
                                    .font(.caption).foregroundStyle(.secondary)
                            }.lineLimit(1).truncationMode(.middle).help(item.url.path)
                            Spacer(minLength: 4)
                            Text(formattedSize(item.bytes)).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                            Button {
                                browser.setPicked([id], false)
                                if browser.selection.isEmpty { browser.reviewing = false }
                            } label: { Image(systemName: "minus.circle").frame(width: 22, height: 22) }
                                .buttonStyle(.borderless).help("取消勾选").accessibilityLabel("取消勾选" + item.url.lastPathComponent)
                        }.padding(.horizontal, 13).frame(height: 50)
                    }
                }
            }.frame(height: min(205, CGFloat(max(1, ids.count)) * 51)).groupedSurface()
            HStack {
                Spacer()
                Button("取消") { browser.reviewing = false }.keyboardShortcut(.cancelAction)
                Button("移到废纸篓", role: .destructive, action: browser.trashSelection)
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(ids.isEmpty || browser.moving)
            }.controlSize(.large).padding(.top, 3)
        }.padding(24).frame(width: 550)
    }
}
