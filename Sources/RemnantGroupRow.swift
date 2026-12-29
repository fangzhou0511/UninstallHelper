import SwiftUI

struct RemnantGroupRow: View {
    @ObservedObject var model: Model
    let group: RemnantGroup
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var title: String { group.kind == .tests ? "本地测试" : "其他小型偏好" }
    private var open: Bool { model.expandedRemnantGroups.contains(group.kind) }

    private var subtitle: String {
        var names = [String]()
        for item in group.members {
            let label = model.owner(item).title.components(separatedBy: " · ")[0]
            if !names.contains(label) { names.append(label) }
            if names.count > 3 { break }
        }
        let preview = names.prefix(3).joined(separator: "、") + (names.count > 3 ? " 等" : "")
        return preview.isEmpty ? "单项不超过 100 KB" : preview
    }

    var body: some View {
        let ids = group.ids
        let selected = model.markedRemnants.intersection(ids)
        let count = group.members.count
        let action = open ? "收起" : "展开"
        HStack(spacing: 0) {
            AnalysisCheck(name: "勾选\(title)的全部 \(count) 项", all: selected == ids, some: !selected.isEmpty) { on in
                if on { model.markedRemnants.formUnion(ids) }
                else { model.markedRemnants.subtract(ids) }
            }
            .padding(.leading, 16)
            .help("只勾选或取消这组中的 \(count) 项，清理前仍需逐项核对")
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    if open { model.expandedRemnantGroups.remove(group.kind) }
                    else { model.expandedRemnantGroups.insert(group.kind) }
                }
            } label: {
                HStack(spacing: 12) {
                    RowIcon(symbol: group.kind == .tests ? "hammer.fill" : "slider.horizontal.3",
                            tint: group.kind == .tests ? .indigo : .blue, size: 34)
                        .frame(width: 36)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 7) {
                            Text(title).font(.system(size: 14, weight: .semibold))
                            Text("\(count) 项").font(.caption.weight(.medium))
                                .foregroundStyle(.secondary).monospacedDigit()
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(.primary.opacity(0.065), in: Capsule())
                        }
                        Text(verbatim: subtitle).font(.callout).foregroundStyle(.secondary)
                            .truncationMode(.tail)
                    }
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    if selected.isEmpty {
                        Text(open ? "逐项核对" : "展开核对")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text("已选 \(selected.count)/\(count)")
                            .font(.callout.weight(.medium)).monospacedDigit().foregroundStyle(Color.accentColor)
                    }
                    Text(formattedSize(group.bytes)).monospacedDigit().fontWeight(.medium)
                        .frame(width: 96, alignment: .trailing)
                    Image(systemName: "chevron.right").font(.caption.bold())
                        .foregroundStyle(.secondary).rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(.horizontal, 17).frame(height: 61)
            }
            .buttonStyle(RowPress())
            .help("\(action)\(title) · 每项不超过 100 KB，只在扫描中发现偏好文件。清理建议请展开查看。")
            .accessibilityValue(open ? "已展开" : "已收起")
        }
        .background(selected.isEmpty ? Color.primary.opacity(0.016) : Color.accentColor.opacity(0.08))
    }
}
