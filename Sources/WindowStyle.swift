import SwiftUI
import AppKit
import UniformTypeIdentifiers

// Keep controls native so keyboard focus, system accents and reduced transparency
// follow macOS. The same layout also runs on Sonoma and Sequoia.
extension View {
    @ViewBuilder
    func frostedRail() -> some View {
        background {
            ZStack {
                if #available(macOS 26.0, *) {
                    Capsule().fill(.clear).glassEffect(.regular, in: .capsule)
                } else {
                    Capsule().fill(.regularMaterial)
                }
                Capsule().fill(Color.primary.opacity(0.052))
                Capsule().strokeBorder(Color.primary.opacity(0.045), lineWidth: 0.75)
            }
        }
    }

    @ViewBuilder
    func toolButton(primary: Bool = false) -> some View {
        if primary { self.buttonStyle(.borderedProminent) } else { self.buttonStyle(.bordered) }
    }

    func groupedSurface() -> some View {
        modifier(GroupedSurface())
    }
}

private struct GroupedSurface: ViewModifier {
    @Environment(\.colorScheme) var scheme
    @Environment(\.colorSchemeContrast) var contrast
    func body(content: Content) -> some View {
        let edge = RoundedRectangle(cornerRadius: 17, style: .continuous)
        let light = scheme == .light
        content
            .background(light ? Color.white.opacity(0.88) : Color.white.opacity(0.064))
            .clipShape(edge)
            .overlay(edge.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.3 : 0.075), lineWidth: 0.75))
            .shadow(color: .black.opacity(light ? 0.028 : 0.06), radius: 5, y: 2)
    }
}

struct WindowPaper: View {
    let soft: Bool
    @Environment(\.colorScheme) var scheme
    @Environment(\.accessibilityReduceTransparency) var opaque
    var body: some View {
        let dark = scheme == .dark
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            if !opaque {
                (dark ? Color(white: 0.11) : Color(white: 0.975)).opacity(0.7)
                if soft {
                    RadialGradient(colors: [Color.cyan.opacity(dark ? 0.075 : 0.095), .clear],
                                   center: UnitPoint(x: 0.32, y: 0.27), startRadius: 0, endRadius: 335)
                    RadialGradient(colors: [Color.indigo.opacity(dark ? 0.105 : 0.068), .clear],
                                   center: UnitPoint(x: 0.70, y: 0.32), startRadius: 0, endRadius: 320)
                }
            }
        }.ignoresSafeArea()
    }
}

struct NavigationButtons: View {
    @ObservedObject var model: Model
    @ObservedObject var browser: FolderBrowser
    var compact = false
    var body: some View {
        HStack(spacing: compact ? 1 : 4) {
            direction(false, title: model.backTitle)
            direction(true, title: model.forwardTitle)
        }
    }
    private func direction(_ forward: Bool, title: String?) -> some View {
        let name = title ?? (forward ? "前进" : "返回")
        return Button { model.travel(forward: forward) } label: {
            Image(systemName: forward ? "chevron.right" : "chevron.left")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: compact ? 24 : 28, height: 27)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .background(Color.primary.opacity(compact ? 0 : 0.05), in: RoundedRectangle(cornerRadius: 8))
        .disabled(title == nil || browser.moving || browser.reviewing || browser.document != nil)
        .keyboardShortcut(forward ? "]" : "[", modifiers: .command)
        .accessibilityLabel(name)
        .help(name + (forward ? "  ⌘]" : "  ⌘["))
    }
}

struct Sidebar: View {
    @ObservedObject var model: Model
    @Environment(\.accessibilityReduceTransparency) var opaque
    @State private var hovered: Page?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer(minLength: 0)
                if (model.page != .files || model.activeApp == nil) && model.page != .analysis {
                    NavigationButtons(model: model, browser: model.browser, compact: true)
                }
                Button(action: model.refreshPage) {
                    Image(systemName: "arrow.clockwise").font(.system(size: 14, weight: .medium))
                        .frame(width: 28, height: 27).contentShape(Rectangle())
                }.buttonStyle(.borderless)
                    .keyboardShortcut("r", modifiers: .command)
                    .accessibilityLabel("重新扫描").help("重新扫描  ⌘R")
            }.padding(.trailing, 6).frame(height: 48)
            row(.overview, .blue, 5)
            group("应用管理")
            row(.files, .indigo, 1)
            row(.slim, .teal, 6)
            row(.remnants, .orange, 7)
            group("实用工具")
            row(.analysis, .blue, 2)
            row(.backups, .brown, 4)
            row(.diagnostics, .pink, 8)
            row(.system, .gray, 3)
            if model.special { row(.traces, .indigo, 9) }
            Spacer(minLength: 8)
            if let disk = model.disk {
                VStack(alignment: .leading, spacing: 8) {
                    Label("本机储存空间", systemImage: "internaldrive")
                        .font(.system(size: 12, weight: .medium))
                    GeometryReader { geo in
                        Capsule().fill(.primary.opacity(0.09))
                        Capsule().fill(Color.accentColor.gradient)
                            .frame(width: geo.size.width * (1 - Double(disk.free)/Double(disk.total)))
                    }.frame(height: 6)
                    Text("可用 \(formattedSize(disk.free)) / \(formattedSize(disk.total))")
                        .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.88)
                }.padding(.horizontal, 11).padding(.bottom, 22)
                    .help("主目录所在磁盘的可用空间和总容量。废纸篓中的文件仍占用空间。")
            }
        }.padding(.horizontal, 11).frame(width: 197)
        .background {
            if opaque { Color(nsColor: .windowBackgroundColor) }
            else {
                Rectangle().fill(.regularMaterial)
                    .overlay(Color.primary.opacity(0.018))
            }
        }
        .overlay(alignment: .trailing) { Divider().opacity(0.62) }
    }
    private func group(_ name: String) -> some View {
        Text(name).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.leading, 11).padding(.top, 21).padding(.bottom, 6)
    }
    private func row(_ page: Page, _ tint: Color, _ shortcut: Int) -> some View {
        let active = model.selectedPage == page
        return Button {
            model.navigate(page)
        } label: {
            HStack(spacing: 10) {
                RowIcon(symbol: page.symbol, tint: tint, size: 22)
                Text(page.rawValue).font(.system(size: 13.5, weight: active ? .semibold : .regular))
                Spacer(minLength: 0)
                if page == .diagnostics && !model.diagnostics.isEmpty {
                    Text("\(model.diagnostics.count)").font(.caption.bold()).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.primary.opacity(0.08), in: Capsule())
                }
            }.padding(.horizontal, 10).frame(height: 36)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(active ? Color.accentColor.opacity(0.145) : Color.primary.opacity(hovered == page ? 0.052 : 0))
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.vertical, 1)
            .onHover { inside in hovered = inside ? page : nil }
            .keyboardShortcut(KeyEquivalent(Character(String(shortcut))), modifiers: .command)
            .help(page.rawValue + "  ⌘\(shortcut)")
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}

// Native mixed-state checkboxes let VoiceOver announce partial selection.
struct SelectionBox: View {
    let title: String
    let ids: [String]
    @Binding var picked: Set<String>
    var showTitle = false
    private var values: [Binding<Bool>] {
        ids.map { key in
            Binding(get: { picked.contains(key) }, set: { on in
                if on { picked.insert(key) } else { picked.remove(key) }
            })
        }
    }
    var body: some View {
        if !ids.isEmpty {
            let toggle = Toggle(sources: values, isOn: \.self) { Text(title) }
                .toggleStyle(.checkbox).controlSize(.regular)
            if showTitle { toggle } else { toggle.labelsHidden().accessibilityLabel(title) }
        }
    }
}

struct RowLine: View {
    var inset: CGFloat = 16
    var body: some View { Divider().opacity(0.62).padding(.leading, inset) }
}

struct RowIcon: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 28
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.54, weight: .medium))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.12), radius: 0.75, y: 0.5)
            .frame(width: size, height: size)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.265, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: size * 0.265, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.38), .black.opacity(0.09)], startPoint: .top, endPoint: .bottom), lineWidth: 0.75))
            .accessibilityHidden(true)
    }
}

struct RowPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Highlight(label: configuration.label, pressed: configuration.isPressed)
    }
    private struct Highlight: View {
        let label: ButtonStyle.Configuration.Label
        let pressed: Bool
        @State private var hover = false
        var body: some View {
            label.frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(pressed ? 0.085 : (hover ? 0.035 : 0)))
                .contentShape(Rectangle()).onHover { hover = $0 }
        }
    }
}

struct SectionTitle<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing
    init(_ title: String, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.title = title
        self.trailing = trailing
    }
    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold))
            Spacer()
            trailing()
        }.padding(.horizontal, 4).frame(minHeight: 20)
    }
}

struct Heading: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 24, weight: .bold))
            Text(subtitle).font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct HintLine: View {
    let message: String
    var warning = false
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: warning ? "exclamationmark.triangle.fill" : "info.circle")
                .foregroundStyle(warning ? Color.orange : .secondary)
            Text(message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }.font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(2).padding(.horizontal, 3)
    }
}

struct FileSymbol: View {
    let folder: Bool
    private static let folderImage = NSWorkspace.shared.icon(for: .folder)
    private static let documentImage = NSWorkspace.shared.icon(for: .data)
    var body: some View {
        Image(nsImage: folder ? Self.folderImage : Self.documentImage)
            .resizable().scaledToFit().frame(width: 30, height: 30)
            .accessibilityHidden(true)
    }
}

struct InfoButton: View {
    let title: String
    let detail: String
    @State private var showing = false
    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: "info.circle").font(.system(size: 14)).frame(width: 20, height: 22)
        }.buttonStyle(.borderless).help(detail).accessibilityLabel("查看\(title)详情")
            .popover(isPresented: $showing) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(title).font(.headline)
                    Text(detail).textSelection(.enabled).lineSpacing(3).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(width: 282, alignment: .leading).padding(18)
            }
    }
}

