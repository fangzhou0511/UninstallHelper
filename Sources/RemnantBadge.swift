import AppKit
import SwiftUI

@MainActor enum BrandLibrary {
    private static let folder: URL? = {
        #if RENDER
        let artwork = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("Artwork/Brands")
        if FileManager.default.fileExists(atPath:artwork.path) { return artwork }
        #endif
        return Bundle.main.resourceURL?.appendingPathComponent("Brands")
    }()
    private static let colors: [String:String] = {
        guard let url = folder?.appendingPathComponent("Colors.json"),let data = try? Data(contentsOf:url) else { return [:] }
        return (try? JSONDecoder().decode([String:String].self,from:data)) ?? [:]
    }()
    private static var images = [String:NSImage]()
    static func image(_ key:String) -> NSImage? {
        if let icon = images[key] { return icon }
        guard colors[key] != nil, let url = folder?.appendingPathComponent(key+".svg"),
              let image = NSImage(contentsOf:url), image.isValid else { return nil }
        images[key] = image
        return image
    }
    static func tint(_ key:String) -> Color {
        guard let raw = colors[key],let hex = Int(raw,radix:16) else { return .blue }
        let red = Double(hex >> 16)/255
        let green = Double((hex >> 8) & 255)/255
        let blue = Double(hex & 255)/255
        if red + green + blue < 0.35 || hex == 0xffffff { return Color(white:0.14) }
        return Color(red:red, green:green, blue:blue)
    }
}

struct RemnantBadge: View {
    let name: RemnantName
    var size: CGFloat = 36
    var body: some View {
        Group {
            if let data = name.png, let icon = NSImage(data:data) {
                Image(nsImage:icon).resizable().scaledToFit().help("本机应用图标")
            } else if let key = name.brand, let image = BrandLibrary.image(key) {
                let color = BrandLibrary.tint(key)
                let edge = RoundedRectangle(cornerRadius:size * 0.25,style:.continuous)
                Image(nsImage:image).resizable().renderingMode(.template)
                    .scaledToFit().foregroundStyle(.white)
                    .padding(size * 0.176)
                    .background(color.gradient,in:edge)
                    .overlay(edge.strokeBorder(.primary.opacity(0.09),lineWidth:0.7))
                    .help("离线品牌标识")
            } else {
                let styles: [Color] = [.blue,.indigo,.teal,.purple,.orange,.pink]
                let index = name.title.utf8.reduce(0) { ($0 + Int($1)) % styles.count }
                RowIcon(symbol:name.symbol, tint:name.recognized ? styles[index] : .gray, size:size)
                    .help("用途图标")
            }
        }.frame(width:size, height:size).accessibilityHidden(true)
    }
}

extension RemnantRisk {
    var tint: Color {
        switch self {
        case .low: return .green
        case .review: return .orange
        case .keep: return .secondary
        }
    }
}

struct AdvicePill: View {
    let advice: RemnantAdvice
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let risk = advice.risk
        HStack(spacing:4) {
            Image(systemName:risk.symbol).foregroundStyle(risk.tint)
            Text(risk.title).fontWeight(.medium)
        }.font(.system(size:11.5))
        .foregroundStyle(scheme == .light ? Color.primary.opacity(0.83) : Color.primary)
        .padding(.horizontal,8).padding(.vertical,4)
        .background(risk.tint.opacity(risk == .keep ? 0.09 : 0.13), in:Capsule())
        .fixedSize()
        .help(advice.reason)
        .accessibilityElement(children:.ignore).accessibilityLabel(risk.title + "。" + advice.reason)
    }
}

struct RemnantSummary: View {
    @ObservedObject var model: Model
    let app: AppTarget
    var body: some View {
        let info = model.owner(app)
        let owner = model.advice(app)
        let extra = model.scan.items.map { RemnantAdvice.item($0, owner: owner) }
            .max { $0.risk.rawValue < $1.risk.rawValue }
        let recommendation = extra.flatMap { $0.risk.rawValue > owner.risk.rawValue ? $0 : nil } ?? owner
        let source = info.png != nil ? "本机图标" : (info.brand.flatMap(BrandLibrary.image) == nil ? "用途图标" : "离线品牌标识")
        return VStack(alignment:.leading,spacing:10) {
            HStack(spacing:10) {
                Text(info.detail).font(.headline)
                Spacer()
                Text(info.source + " · " + source).font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            HStack(alignment:.center,spacing:10) {
                AdvicePill(advice:recommendation)
                Text(recommendation.reason).lineSpacing(2)
                    .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
            }
        }.padding(15).groupedSurface()
    }
}
