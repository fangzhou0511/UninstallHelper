import SwiftUI

struct RemnantReview: View {
    @ObservedObject var model: Model
    @State private var expanded: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "trash")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(.red).frame(width: 43, height: 43)
                    .background(.red.opacity(0.09), in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text("核对卸载残留").font(.system(size: 20, weight: .bold))
                    Text("标记反映已选文件的风险。展开应用可核对路径。")
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                let lowCount = model.checkedLowRisk.values.reduce(0) { $0 + $1.count }
                Button("仅保留低风险勾选") { model.restrictToLowRisk() }
                    .toolButton().disabled(lowCount == 0 || lowCount == model.residualCount)
                    .help("只保留已勾选的 \(lowCount) 个低风险项目，不会新增勾选。")
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.residualPlans) { plan in
                        VStack(alignment: .leading, spacing: 0) {
                            if plan.id != model.residualPlans.first?.id { RowLine(inset: 15) }
                            group(plan)
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .groupedSurface()

            Label("残留可能含文稿、账户和偏好设置。所选项目会移到废纸篓，不创建备份。",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.primary, .orange)
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack(spacing: 10) {
                Text("\(model.residualOwners) 个应用 · \(model.residualCount) 项").fontWeight(.semibold).monospacedDigit()
                let total = model.residualBytes
                if model.residualCount > 0 {
                    Text(total.unknown == model.residualCount ? "大小未知" : (total.unknown > 0 ? "至少 " : "") + formattedSize(total.bytes))
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                Button("取消", action: model.cancelBatch)
                    .toolButton().keyboardShortcut(.cancelAction)
                Button("移到废纸篓", role: .destructive, action: model.confirmResiduals)
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(model.residualCount == 0)
            }
            .controlSize(.large)
        }
        .padding(22)
        .frame(width: 660, height: 470)
    }

    @ViewBuilder
    private func group(_ plan: RemnantPlan) -> some View {
        let open = expanded.contains(plan.id)
        let all = Set(plan.items.map(\.id))
        let ordinary = plan.defaults.intersection(plan.items.lazy.filter { !$0.isContainer }.map(\.id))
        let picks = plan.blocked == nil ? (model.residualPicks[plan.id] ?? []).intersection(all) : []
        let canExpand = !plan.items.isEmpty || !plan.issues.isEmpty
        let info = model.owner(plan.app)
        let owner = info.advice(plan.app, plan.evidence)
        let choices = plan.items.filter { picks.contains($0.id) }.map { RemnantAdvice.item($0, owner: owner) }
        let assessment = choices.max { $0.risk.rawValue < $1.risk.rawValue } ?? owner
        HStack(spacing: 10) {
            // A checked group means it contributes at least one item. Clearing
            // also removes extras that were explicitly selected while expanded.
            Toggle(plan.app.name, isOn: Binding(
                get: { !picks.isEmpty },
                set: { on in
                    guard plan.blocked == nil, !on || !ordinary.isEmpty else { return }
                    model.pickResidual(plan, ids: on ? ordinary : all, on: on)
                }
            ))
            .toggleStyle(.checkbox).labelsHidden()
            .disabled(plan.blocked != nil || (ordinary.isEmpty && picks.isEmpty))
            .accessibilityLabel(picks.isEmpty ? "勾选\(plan.app.name)的常规项目" : "取消\(plan.app.name)全部勾选")
            .help(!picks.isEmpty ? "取消整组勾选" : (ordinary.isEmpty ? "展开后逐项勾选" : "仅勾选常规项目"))

            let summary = HStack(spacing: 10) {
                RemnantBadge(name: info, size: 32)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: plan.app.name).font(.system(size: 14, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Text(verbatim: plan.app.bundleID).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 2)
                if !plan.issues.isEmpty {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).accessibilityLabel("部分位置未能检查")
                }
                if plan.blocked != nil {
                    Text("已跳过").foregroundStyle(.secondary).fixedSize()
                } else if all.isEmpty {
                    Text("无可清理项目").foregroundStyle(.secondary).fixedSize()
                } else {
                    AdvicePill(advice: assessment)
                        .help((picks.isEmpty ? "整组" : "已选项目") + " · " + assessment.reason)
                    Text("已选 \(picks.count)/\(all.count)")
                        .foregroundStyle(picks.isEmpty ? Color.secondary : Color.accentColor)
                        .fixedSize().monospacedDigit()
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(open ? 90 : 0)).opacity(canExpand ? 1 : 0)
            }
            .font(.callout).padding(.vertical, 11).contentShape(Rectangle())
            if canExpand {
                Button {
                    if open { expanded.remove(plan.id) }
                    else { expanded.insert(plan.id) }
                } label: { summary }
                .buttonStyle(.plain).help(open ? "收起详情" : "展开核对文件和路径")
            } else {
                summary
            }
        }
        .padding(.horizontal, 15)

        if let reason = plan.blocked {
            Label(reason, systemImage: "exclamationmark.triangle.fill")
                .font(.callout).foregroundStyle(.primary, .orange)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 40).padding(.trailing, 15).padding(.bottom, 10)
        } else if ordinary.isEmpty && !all.isEmpty && !open {
            Text("请展开后逐项核对，默认不勾选。")
                .font(.callout).foregroundStyle(.secondary)
                .padding(.leading, 81).padding(.bottom, 10)
        }

        if open {
            VStack(alignment: .leading, spacing: 0) {
                Text(owner.reason).fixedSize(horizontal: false, vertical: true).padding(.top, 9)
                if !plan.issues.isEmpty {
                    Text(verbatim: plan.issues.joined(separator: "\n"))
                        .textSelection(.enabled).padding(.top, 9)
                }
                if plan.items.contains(where: \.isContainer) {
                    Label("受保护容器可能包含个人数据，macOS 也可能拒绝移动。", systemImage: "lock.fill")
                        .padding(.top, 9)
                }
            }
            .font(.callout).foregroundStyle(.secondary)
            .padding(.bottom, 8).padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.025))
            ForEach(plan.items) { item in
                RowLine(inset: 40)
                fileRow(item, plan: plan, selected: picks.contains(item.id), owner: owner)
                    .padding(.leading, 40).padding(.trailing, 13)
                    .background(.primary.opacity(0.025))
            }
        }
    }

    private func fileRow(_ item: Item, plan: RemnantPlan, selected: Bool, owner: RemnantAdvice) -> some View {
        HStack(spacing: 10) {
            Toggle(isOn: Binding(
                get: { selected },
                set: { on in
                    guard plan.blocked == nil else { return }
                    model.pickResidual(plan, ids: [item.id], on: on)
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
                        Image(systemName: "lock.fill").help("受保护容器")
                    }
                    AdvicePill(advice: RemnantAdvice.item(item, owner: owner))
                    if let bytes = item.bytes {
                        Text(formattedSize(bytes)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                    }
                }
                .contentShape(Rectangle())
            }
            .toggleStyle(.checkbox).disabled(plan.blocked != nil).help(item.url.path)
            Button { model.reveal(item.url) } label: {
                Image(systemName: "magnifyingglass").frame(width: 22, height: 24)
            }
            .buttonStyle(.borderless).help("在访达中显示")
            .accessibilityLabel("在访达中显示" + item.url.lastPathComponent)
        }
        .font(.callout).frame(height: 47)
    }
}
