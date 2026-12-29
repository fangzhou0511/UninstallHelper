import SwiftUI

private extension Panel {
    var art: (String, Color) {
        switch self {
        case .login: return ("person.crop.circle", .gray)
        case .menu: return ("menubar.rectangle", .blue)
        case .access: return ("accessibility", .blue)
        case .screen: return ("record.circle", .red)
        case .input: return ("keyboard", .indigo)
        case .notifications: return ("bell.fill", .pink)
        }
    }
    var instruction: String {
        switch self {
        case .login: return "选中对应应用后点减号，后台项目可关闭。"
        case .menu: return "在“允许在菜单栏显示”中关闭。"
        case .notifications: return "在对应应用中关闭“允许通知”。"
        default: return "选中对应应用，点减号移除。"
        }
    }
}

struct SystemList: View {
    @ObservedObject var model: Model
    private var loginStatus: String {
        switch model.registration {
        case .unchecked: return "未检查"
        case .reading: return "检查中…"
        case .found: return "有后台登记"
        case .absent: return "未匹配到登记"
        case .unavailable: return "需手动核对"
        }
    }

    @ViewBuilder private var registrationControl: some View {
        let caption: String = switch model.registrationCache {
        case .unchecked: "可选，macOS 可能要求输入密码"
        case .reading: "正在检查后台登记…"
        case .loaded: "已检查，本次打开期间可复用结果"
        case .unavailable: "未能读取，可在登录项中手动核对"
        }
        let title: String = switch model.registrationCache {
        case .unchecked, .reading: "检查后台登记"
        case .loaded: "刷新后台登记"
        case .unavailable: "重新检查"
        }
        let refresh = model.registrationCache != .unchecked
        if model.registrationCache == .reading { ProgressView().controlSize(.small) }
        Text(caption).font(.callout).foregroundStyle(.secondary)
        Button(title) { model.checkRegistration(refresh: refresh) }
            .toolButton()
            .disabled(model.registrationCache == .reading || model.busy != nil)
            .help("调用 macOS 的 sfltool 检查当前账户，系统可能再次要求密码。仅在本次运行期间保留应用标识，不保存密码。")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("启动与显示") { registrationControl }
            rows([.login, .menu, .notifications])
        }
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("隐私权限") {
                if model.special {
                    if model.resetOK { Text("已提交重置").foregroundStyle(.secondary) }
                    Button("重置权限…", action: model.reset)
                        .toolButton().disabled(model.locked || model.hasApp)
                }
            }
            rows([.access, .screen, .input])
            if model.special {
                HintLine(message: model.hasApp ? "请先移除主程序。" : "重置只影响 Bartender，无法撤销。")
            } else {
                HintLine(message: "卸载程序不会更改系统权限。请在系统设置里核对对应应用。")
            }
        }
        HStack(spacing: 9) {
            Text("仍然看到应用名称？").font(.system(size: 13, weight: .medium))
            InfoButton(title: "系统保留的名称", detail: "后台登记不代表程序仍在运行。只有开关的项目关闭后仍可能保留名称。处理完权限后，可在废纸篓确认是否仍有原程序。重新打开系统设置，必要时重启 Mac。")
            Spacer()
            Button("查看废纸篓", action: model.revealTrash).buttonStyle(.link)
        }.padding(.horizontal, 4)
    }

    private func rows(_ panels: [Panel]) -> some View {
        VStack(spacing: 0) {
            ForEach(panels) { panel in
                if panel != panels.first { RowLine(inset: 58) }
                Button { model.open(panel) } label: {
                    HStack(spacing: 12) {
                        RowIcon(symbol: panel.art.0, tint: panel.art.1)
                        Text(panel.rawValue).font(.system(size: 13.5, weight: .medium)).fixedSize()
                        if panel == .login && model.activeApp != nil {
                            Text(loginStatus).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Text(panel.instruction).font(.system(size: 12)).foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                        Image(systemName: "arrow.up.right").foregroundStyle(.secondary).font(.system(size: 12, weight: .medium))
                    }.padding(.horizontal, 16).frame(minHeight: 49)
                }.buttonStyle(RowPress()).help("系统设置 → " + panel.path + "\n" + panel.hint)
            }
        }.groupedSurface()
    }
}

private extension Trace {
    var displayTitle: String {
        switch id {
        case "trace.app5", "trace.app4": return "辅助功能提示"
        case "trace.executable5", "trace.executable4": return "辅助功能提示"
        case "trace.bundleID": return "辅助功能提示"
        default: return title
        }
    }
    var source: String {
        switch id {
        case "trace.app5", "trace.app4": return "应用路径"
        case "trace.executable5", "trace.executable4": return "可执行文件"
        case "trace.bundleID": return "应用标识"
        case "trace.quickLook": return "快速查看"
        case "trace.spotlight": return "聚焦"
        default: return "储存空间"
        }
    }
    var art: (String, Color) {
        switch id {
        case "trace.quickLook": return ("eye.fill", .indigo)
        case "trace.spotlight": return ("magnifyingglass", .cyan)
        case "trace.storage": return ("internaldrive.fill", .gray)
        default: return ("accessibility", .blue)
        }
    }
}

struct HistoryList: View {
    @ObservedObject var model: Model
    var body: some View {
        let current = model.scan.traces.filter { !$0.legacy }
        let older = model.scan.traces.filter(\.legacy)
        if !current.isEmpty { section(current, title: "Bartender 5 及共用记录", currentOnly: !older.isEmpty) }
        if !older.isEmpty { section(older, title: "Bartender 4 · 旧版", currentOnly: false) }
    }
    private func section(_ records: [Trace], title: String, currentOnly: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionTitle(title) {
                if currentOnly {
                    Button("仅选这一组") { model.chosenTraces = Set(records.map(\.id)) }
                        .buttonStyle(.link).disabled(model.locked || model.hasApp)
                }
            }
            VStack(spacing: 0) {
                ForEach(records) { entry in
                    if entry.id != records.first?.id { RowLine(inset: 79) }
                    HStack(spacing: 11) {
                        SelectionBox(title: entry.title, ids: [entry.id], picked: $model.chosenTraces)
                            .disabled(model.locked || model.hasApp)
                        Button { model.change([entry.id], traces: true) } label: {
                            HStack(spacing: 11) {
                                RowIcon(symbol: entry.art.0, tint: entry.art.1, size: 23)
                                Text(entry.displayTitle)
                                Spacer()
                                Text(entry.source).font(.system(size: 12)).foregroundStyle(.secondary)
                            }.frame(height: 39)
                        }.buttonStyle(RowPress()).help(entry.detail).disabled(model.locked || model.hasApp)
                        InfoButton(title: entry.title, detail: entry.detail)
                    }.padding(.horizontal, 16)
                }
            }.groupedSurface()
        }
    }
}

struct BackupList: View {
    @ObservedObject var model: Model
    var body: some View {
        if let problem = model.snapshot.backupError {
            HintLine(message: "无法读取部分备份。\n" + problem, warning: true)
        }
        if !model.snapshot.backups.isEmpty {
            VStack(spacing: 0) {
                ForEach(model.snapshot.backups) { backup in
                    if backup.id != model.snapshot.backups.first?.id { RowLine(inset: 78) }
                    BackupRow(model: model, backup: backup)
                }
            }.groupedSurface()
        }
        Button("在访达中显示备份位置") { model.reveal(model.vault.root) }.buttonStyle(.link)
        HintLine(message: "备份保存在这台 Mac 上，仍占用磁盘空间。直接清理的文件和已重置的权限无法在这里还原。")
    }
}

private struct BackupRow: View {
    @ObservedObject var model: Model
    let backup: Backup
    @State private var details = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Button { details.toggle() } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                            .rotationEffect(.degrees(details ? 90 : 0)).foregroundStyle(.secondary)
                        RowIcon(symbol: "archivebox.fill", tint: .orange, size: 33)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: backup.ownerName).font(.system(size: 14, weight: .medium)).lineLimit(1)
                                .help(backup.target?.bundleID ?? appID)
                            HStack(spacing: 9) {
                                Text(backup.time, format: .dateTime.year().month().day().hour().minute().second().locale(Locale(identifier: "zh_CN")))
                                Text(backup.summary)
                            }.font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                    }.frame(height: 69)
                }.buttonStyle(RowPress()).help("查看备份内容")
                Button { model.trash(backup) } label: {
                    Image(systemName: "trash").frame(width: 20, height: 24)
                }.buttonStyle(.borderless).help("将备份移至废纸篓…").accessibilityLabel("将备份移至废纸篓")
                Button("还原…") { model.restore(backup) }.toolButton().disabled(model.busy != nil)
            }
            if details {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(backup.files, id: \.token) { file in
                        Text(file.key.hasPrefix("/") ? file.key : "~/" + file.key)
                    }
                    ForEach(backup.traces) { trace in Text(trace.title) }
                }.font(.system(size: 12)).textSelection(.enabled).foregroundStyle(.secondary)
                    .padding(.leading, 68).padding(.bottom, 16)
            }
        }.padding(.horizontal, 16)
    }
}
