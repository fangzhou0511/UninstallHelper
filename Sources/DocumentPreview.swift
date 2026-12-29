import SwiftUI
import Quartz

struct DocumentPreview: View {
    @ObservedObject var browser: FolderBrowser

    var body: some View {
        VStack(spacing: 0) {
            if let entry = browser.document {
                HStack(spacing: 14) {
                    HStack(spacing: 5) {
                        step(-1)
                        step(1)
                    }
                    fileLabel(entry)
                    done
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 13)

                Divider()
                DocumentQuickLook(url: entry.url)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                Divider()

                actions(entry)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
            } else {
                ContentUnavailableView("无法预览文稿", systemImage: "doc.questionmark",
                                       description: Text("文件可能已移动，请重新分析文件夹。"))
                done.padding(.bottom, 20)
            }
        }
        .frame(minWidth: 620, idealWidth: 664, maxWidth: .infinity,
               minHeight: 308, idealHeight: 428, maxHeight: .infinity)
    }

    private var done: some View {
        Button("完成", action: browser.closeDocument)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.cancelAction)
            .help("关闭预览  Esc")
    }

    private func step(_ direction: Int) -> some View {
        let back = direction < 0
        return Button {
            browser.stepDocument(direction)
        } label: {
            Label(back ? "上一个文稿" : "下一个文稿", systemImage: back ? "chevron.left" : "chevron.right")
                .labelStyle(.iconOnly)
                .frame(width: 15)
        }
        .keyboardShortcut(back ? .leftArrow : .rightArrow, modifiers: .command)
        .disabled(!browser.canStepDocument(direction))
        .help(back ? "上一个文稿  ⌘←" : "下一个文稿  ⌘→")
    }

    private func fileLabel(_ entry: FolderEntry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: entry.url.lastPathComponent)
                .font(.system(size: 14, weight: .semibold))
            HStack(spacing: 6) {
                Text(formattedSize(entry.bytes))
                    .monospacedDigit().fixedSize()
                Text("·")
                Text(verbatim: entry.url.deletingLastPathComponent().path)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .lineLimit(1)
        .truncationMode(.middle)
        .help(entry.url.path)
    }

    private func actions(_ entry: FolderEntry) -> some View {
        let covered = browser.covering(entry.id)
        let inherited = covered != nil && covered != entry.id
        let openable = browser.canOpen(entry)
        return HStack(spacing: 10) {
            Toggle(inherited ? "上级文件夹已勾选" : "勾选此文件", isOn: Binding(
                get: { covered != nil },
                set: { browser.setPicked([entry.id], $0) }
            ))
            .toggleStyle(.checkbox)
            .disabled(inherited)
            .help(inherited ? "如需单独取消，请先取消勾选上级文件夹。" : "同步更改分析列表中的勾选状态")
            Spacer(minLength: 8)
            Button("在访达中显示") { browser.reveal(entry) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .help("在访达中显示  ⇧⌘R")
            Button { browser.openDocument(entry) } label: {
                Label("打开文稿", systemImage: "arrow.up.forward.app")
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(!openable)
            .help(openable ? "使用默认应用打开文稿  ⌘O" : "此类文件仅支持预览或在访达中显示")
        }
    }
}

/// Keep the same native view while the sheet is open so focus changes, checkbox
/// updates and returning from another app do not reset the page or zoom.
private struct DocumentQuickLook: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        guard let view = QLPreviewView(frame: .zero, style: .normal) else {
            let message = NSTextField(labelWithString: "系统预览不可用，请在访达中查看文稿。")
            message.alignment = .center
            message.textColor = .secondaryLabelColor
            return message
        }
        view.shouldCloseWithWindow = false
        view.autostarts = false
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? QLPreviewView, view.previewItem?.previewItemURL != url else { return }
        view.previewItem = url as NSURL
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        // Media dimensions are never the minimum size of the sheet.
        let size = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 664, height: 310))
        return CGSize(width: size.width.isFinite ? size.width : 664,
                      height: size.height.isFinite ? size.height : 310)
    }

    static func dismantleNSView(_ view: NSView, coordinator: ()) {
        (view as? QLPreviewView)?.close()
    }
}
