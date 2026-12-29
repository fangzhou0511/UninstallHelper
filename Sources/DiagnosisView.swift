import SwiftUI
import AppKit

struct DiagnosisView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Heading(title: "清理诊断", subtitle: "本次打开期间的检查和清理问题，最多保留 60 条。退出后自动清空。")
                    if !model.diagnostics.isEmpty {
                        Button("清空记录") { model.diagnostics.removeAll() }.toolButton()
                            .help("只清除诊断记录，不改动磁盘上的文件")
                    }
                }.frame(maxWidth:800).padding(.horizontal,34).padding(.top,10).padding(.bottom, 9)
            ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if model.diagnostics.isEmpty {
                    HStack(spacing: 16) {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 33)).foregroundStyle(.green.gradient)
                        VStack(alignment:.leading, spacing: 5) {
                            Text("暂无需要处理的问题").font(.headline)
                            Text("运行中、文件被占用或访问被拒绝等问题会显示在这里。")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("检查应用") { model.navigate(.files) }.toolButton()
                    }.padding(19).groupedSurface()
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(model.diagnostics) { item in
                            entry(item)
                        }
                    }
                }
                VStack(alignment:.leading,spacing:10) {
                    SectionTitle("常见问题")
                    VStack(spacing: 0) {
                        suggestion("应用仍在运行", "保存工作后，在应用详情中点击“退出应用”。如果还有菜单栏助手，请从它的菜单正常退出。")
                        RowLine()
                        suggestion("系统拒绝访问文件", "先取消勾选受保护项目。需要核对时，在访达按 ⌘I 查看归属、锁定状态及共享与权限。")
                        RowLine()
                        suggestion("已卸载，设置里仍能看到名称", "应用的权限和后台登记可能独立保留。可在“系统设置”页打开对应面板核对。")
                        RowLine()
                        suggestion("可用空间未增加", "备份与废纸篓仍然占用磁盘空间。请先确认文件已不再需要，再自行处理。")
                    }.groupedSurface()
                }
            }.frame(maxWidth: 800, alignment:.leading).padding(.horizontal,34).padding(.top,10)
                .padding(.bottom, 25).frame(maxWidth:.infinity)
            }.scrollBounceBehavior(.basedOnSize)
        }
    }

    private func suggestion(_ title: String, _ text: String) -> some View {
        DisclosureGroup {
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal:false, vertical:true)
                .padding(.top, 6).frame(maxWidth:.infinity, alignment:.leading)
        } label: {
            Text(title).fontWeight(.medium)
        }.padding(.horizontal,18).padding(.vertical,14)
    }

    private func entry(_ item: DiagnosticEntry) -> some View {
        let lines = item.message.split(separator:"\n", maxSplits: 1)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(item.subject).font(.headline).lineLimit(1)
                Spacer()
                Text(item.date,style:.time).font(.callout).foregroundStyle(.secondary)
            }
            Text(verbatim: String(lines.first ?? "")).textSelection(.enabled)
            if lines.count > 1, let reason = lines[1].split(separator: "\n").first,
               reason.hasPrefix("macOS ") || reason.hasPrefix("系统") || reason.hasPrefix("所在磁盘") {
                Text(verbatim:String(reason)).font(.callout).textSelection(.enabled)
            }
            if let help = CleanupDiagnosis.advice(for:item.message) {
                Label(help, systemImage:"lightbulb").font(.callout).foregroundStyle(.secondary).lineSpacing(2)
            }
            if lines.count > 1 {
                DisclosureGroup("系统详情与路径") {
                    Text(verbatim: String(lines[1])).textSelection(.enabled)
                        .font(.system(size:12,design:.monospaced)).padding(.top, 4)
                        .frame(maxWidth:.infinity, alignment:.leading)
                }.font(.callout)
            }
            HStack(spacing: 10) {
                if let app = item.app {
                    Button("重新检查") {
                        if let url = app.url, !FileManager.default.fileExists(atPath:url.path) {
                            model.selectApp(AppTarget(name: app.name, bundleID: app.bundleID, url:nil, version:nil))
                        } else { model.selectApp(app) }
                    }.toolButton()
                    if let url = app.url {
                        Button("在访达中显示") { model.reveal(url) }.toolButton()
                    }
                }
                if let url = CleanupDiagnosis.settingsURL(for:item.message) {
                    Button("隐私与安全性") {
                        if !NSWorkspace.shared.open(url) { model.show("请打开系统设置", "选择“隐私与安全性”，核对应用访问权限。") }
                    }.toolButton()
                }
                Spacer()
                Button("已处理") { model.diagnostics.removeAll { $0.id == item.id } }.buttonStyle(.link)
                    .help("从列表移除此记录")
            }
        }.fixedSize(horizontal:false,vertical:true).padding(18).groupedSurface()
    }
}
