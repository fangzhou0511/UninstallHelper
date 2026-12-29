import SwiftUI
import AppKit

struct BatchReviewView: View {
    @ObservedObject var model: Model
    @State private var expanded: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: model.batchBackup ? "archivebox" : "trash")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(.red).frame(width: 43, height: 43)
                    .background(.red.opacity(0.09), in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text("核对卸载项目").font(.system(size: 20, weight: .bold))
                    Text("默认仅移除主程序。展开应用，勾选要一起移除的关联数据。")
                        .foregroundStyle(.secondary)
                }
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.batchPlans) { plan in
                        VStack(alignment: .leading, spacing: 0) {
                            if plan.id != model.batchPlans.first?.id { RowLine(inset: 14) }
                            appRow(plan)
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .groupedSurface()

            HStack(spacing: 13) {
                Picker("卸载方式", selection: $model.batchBackup) {
                    Text("移到废纸篓").tag(false)
                    Text("备份并清理").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 205)
                Text(model.batchBackup
                     ? "所选项目将移入本机备份，不进入废纸篓。"
                     : "直接移到废纸篓，不创建备份。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            footer
        }
        .padding(22)
        .frame(width: 650, height: 460)
    }

    private func included(_ plan: BatchPlan) -> Bool {
        plan.blocked == nil && model.batchIncluded.contains(plan.id)
    }

    private func selectedExtras(_ plan: BatchPlan) -> Int {
        guard included(plan), let ids = model.batchExtras[plan.id] else { return 0 }
        return plan.items.lazy.filter { $0.kind != .app && ids.contains($0.id) }.count
    }

    private var footer: some View {
        let selected = model.batchPlans.filter { included($0) }
        let count = selected.reduce(0) { $0 + selectedExtras($1) }
        return HStack(spacing: 10) {
            if selected.isEmpty {
                Text("未选择可卸载的应用").foregroundStyle(.secondary)
            } else {
                Text("将卸载 \(selected.count) 个应用").fontWeight(.semibold)
                Text(count == 0 ? "保留关联数据" : "另含 \(count) 项关联数据")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button("取消", action: model.cancelBatch)
                .toolButton().keyboardShortcut(.cancelAction)
            Button(model.batchBackup ? "备份并清理" : "移到废纸篓",
                   role: .destructive, action: model.confirmBatch)
                .buttonStyle(.borderedProminent).tint(.red)
                .disabled(selected.isEmpty)
        }
        .monospacedDigit().controlSize(.large)
    }

    @ViewBuilder
    private func appRow(_ plan: BatchPlan) -> some View {
        let extras = plan.items.filter { $0.kind != .app }
        let showDetails = expanded.contains(plan.id)
        let size = model.appSizes[plan.id] ?? plan.items.first { $0.kind == .app }?.bytes
        let canExpand = !extras.isEmpty || !plan.issues.isEmpty
        HStack(spacing: 10) {
            Toggle(plan.app.name, isOn: Binding(
                get: { included(plan) },
                set: { enabled in
                    guard plan.blocked == nil else { return }
                    if enabled { model.batchIncluded.insert(plan.id) }
                    else { model.batchIncluded.remove(plan.id) }
                }
            ))
            .toggleStyle(.checkbox).labelsHidden()
            .disabled(plan.blocked != nil)
            .accessibilityLabel("卸载" + plan.app.name)

            let summary = HStack(spacing: 10) {
                if let url = plan.app.url {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable().scaledToFit().frame(width: 36, height: 36)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: plan.app.name).font(.system(size: 14, weight: .semibold))
                    Text(verbatim: plan.app.url?.path ?? plan.app.bundleID)
                        .font(.caption).foregroundStyle(.secondary)
                }.lineLimit(1).truncationMode(.middle)
                    .help(plan.app.url?.path ?? plan.app.bundleID)
                Spacer(minLength: 3)
                if !plan.issues.isEmpty {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).accessibilityLabel("部分位置未能检查")
                }
                if plan.blocked != nil {
                    Text("已跳过").foregroundStyle(.secondary).fixedSize()
                } else if !extras.isEmpty {
                    let count = selectedExtras(plan)
                    Text("关联数据 \(count)/\(extras.count)")
                        .foregroundStyle(count > 0 ? Color.accentColor : .secondary).fixedSize()
                }
                Text(size.map(formattedSize) ?? "大小未知")
                    .fixedSize().frame(minWidth: 62, alignment: .trailing).foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(showDetails ? 90 : 0)).opacity(canExpand ? 1 : 0)
            }
            .font(.callout).monospacedDigit().frame(height: 58).contentShape(Rectangle())
            if canExpand {
                Button {
                    if showDetails { expanded.remove(plan.id) }
                    else { expanded.insert(plan.id) }
                } label: { summary }
                .buttonStyle(.plain)
                .help(showDetails ? "收起详情" : "展开查看关联数据和检查详情")
            } else {
                summary
            }
        }
        .padding(.horizontal, 15)

        if let reason = plan.blocked {
            Label(reason, systemImage: "exclamationmark.triangle.fill")
                .font(.callout).foregroundStyle(.primary, .orange)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 40).padding(.trailing, 16).padding(.bottom, 10)
        }

        if showDetails {
            VStack(alignment: .leading, spacing: 0) {
                if !plan.issues.isEmpty {
                    Label("以下位置未能检查", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.primary, .orange).padding(.top, 10)
                    Text(verbatim: plan.issues.joined(separator: "\n"))
                        .foregroundStyle(.secondary).textSelection(.enabled)
                        .padding(.vertical, 7)
                }
                if extras.contains(where: \.isContainer) {
                    Label("受保护容器可能包含文稿或账户数据，macOS 也可能拒绝移动。", systemImage: "lock.fill")
                        .foregroundStyle(.secondary).padding(.vertical, 9)
                }
                ForEach(extras) { item in
                    RowLine(inset: 0)
                    extraRow(plan, item)
                }
            }
            .font(.callout).padding(.leading, 40).padding(.trailing, 15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.025))
        }
    }

    private func extraRow(_ plan: BatchPlan, _ item: Item) -> some View {
        Toggle(isOn: Binding(
            get: { included(plan) && model.batchExtras[plan.id]?.contains(item.id) == true },
            set: { on in
                guard included(plan) else { return }
                model.setBatchExtra(plan, item: item, on: on)
            }
        )) {
            HStack(spacing: 8) {
                FileSymbol(folder: item.identity.directory)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: item.url.lastPathComponent).fontWeight(.medium)
                    Text(verbatim: item.display).font(.caption).foregroundStyle(.secondary)
                }.lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if item.isContainer {
                    Label("受保护", systemImage: "lock.fill").foregroundStyle(.secondary).fixedSize()
                } else if let bytes = model.relatedSizes[plan.id]?.byPath[item.id] ?? item.bytes {
                    Text(formattedSize(bytes)).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                }
            }
            .frame(height: 46).contentShape(Rectangle())
        }
        .toggleStyle(.checkbox).disabled(!included(plan))
        .help(item.url.path)
    }
}
