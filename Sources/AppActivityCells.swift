import SwiftUI

/// These are individual children of the library HStack, sharing the widths of its headers.
struct AppActivityCells: View {
    let record: AppActivity?
    let loading: Bool

    private var opened: some View {
        VStack(alignment: .trailing, spacing: 3) {
            if let date = record?.lastOpened {
                let calendar = Calendar.current
                let elapsed = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                                       to: calendar.startOfDay(for: .now)).day ?? 0
                let age = elapsed <= 0 ? "今天" : (elapsed == 1 ? "昨天" : "\(elapsed) 天前")
                let locale = Locale(identifier: "zh_CN")
                let full = date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute().locale(locale))
                Text(age).fontWeight(.medium)
                    .foregroundStyle(elapsed >= 90 ? Color(nsColor: .systemOrange) : Color.primary)
                Text(date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).locale(locale)))
                    .font(.caption).foregroundStyle(.secondary).help(full)
            } else {
                Text(loading ? "…" : "无记录").foregroundStyle(.secondary)
            }
        }
        .frame(width: 100, alignment: .trailing)
        .help(record?.lastOpened?.formatted(.dateTime.locale(Locale(identifier:"zh_CN")).year().month().day().hour().minute().second())
              ?? "没有可用的上次打开时间")
    }

    var body: some View {
        opened
        Group {
            if let uses = record?.count {
                Text(uses.formatted() + " 次")
            } else {
                Text(loading ? "…" : "—").foregroundStyle(.secondary)
            }
        }
        .frame(width: 72, alignment: .trailing)
        .help("系统记录的使用次数，可能不完整，统计区间不限于近 30 天")
        VStack(alignment: .trailing, spacing: 5) {
            if let days = record?.activeDays {
                Text("\(days) 天")
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.07)).frame(width: 54)
                    if days > 0 {
                        Capsule().fill(Color.teal).frame(width: 54 * CGFloat(min(days,30)) / 30)
                    }
                }.frame(height: 3)
            } else {
                Text(loading ? "…" : "—").foregroundStyle(.secondary)
            }
        }
        .frame(width: 82, alignment: .trailing)
        .help(record?.activeDays.map { "近 30 天有 \($0) 天记录到打开，同一天打开多次只计一天。" } ?? "没有可用的逐日使用记录")
    }
}
