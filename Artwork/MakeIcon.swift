// Run from Artwork with "swift MakeIcon.swift".
import AppKit
import CoreGraphics

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
func ink(_ rgb: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: srgb, components: [
        CGFloat((rgb >> 16) & 255) / 255, CGFloat((rgb >> 8) & 255) / 255,
        CGFloat(rgb & 255) / 255, alpha
    ])!
}
func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
func canvas(_ size: Int) -> CGContext {
    CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
              space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}
func disc(_ center: CGPoint, _ radius: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: center.x-radius, y: center.y-radius, width: 2*radius, height: 2*radius), transform: nil)
}
func roundPolygon(_ points: [CGPoint], _ radius: CGFloat) -> CGPath {
    let path = CGMutablePath()
    func towards(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        let x = b.x - a.x, y = b.y - a.y
        let length = min(radius / hypot(x, y), 0.5)
        return p(a.x + x * length, a.y + y * length)
    }
    for (i, corner) in points.enumerated() {
        let a = towards(corner, points[(i + points.count - 1) % points.count])
        let b = towards(corner, points[(i + 1) % points.count])
        if i == 0 { path.move(to: a) } else { path.addLine(to: a) }
        path.addQuadCurve(to: b, control: corner)
    }
    path.closeSubpath()
    return path
}
func squircle() -> CGPath {
    let path = CGMutablePath()
    path.move(to: p(355, 100))
    for i in 0..<4 {
        func turn(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            switch i {
            case 0: return p(x, y)
            case 1: return p(1024-y, x)
            case 2: return p(1024-x, 1024-y)
            default: return p(y, 1024-x)
            }
        }
        path.addLine(to: turn(669, 100))
        path.addCurve(to: turn(861, 162), control1: turn(771, 100), control2: turn(820, 119))
        path.addCurve(to: turn(924, 355), control1: turn(904, 205), control2: turn(924, 253))
    }
    path.closeSubpath()
    return path
}
func sparkle(_ x: CGFloat, _ y: CGFloat, _ size: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.move(to: p(x+0.075*size, y-0.93*size))
    for i in 0..<4 {
        func turn(_ a: CGFloat, _ b: CGFloat) -> CGPoint {
            switch i {
            case 0: return p(x+a*size, y+b*size)
            case 1: return p(x-b*size, y+a*size)
            case 2: return p(x-a*size, y-b*size)
            default: return p(x+b*size, y-a*size)
            }
        }
        path.addCurve(to: turn(0.93, -0.075), control1: turn(0.20, -0.32), control2: turn(0.32, -0.20))
        path.addQuadCurve(to: turn(0.93, 0.075), control: turn(1.09, 0))
    }
    path.closeSubpath()
    return path
}
func artwork() -> CGImage {
    let factor: CGFloat = 2
    let c = canvas(Int(1024 * factor))
    c.translateBy(x: 0, y: 1024 * factor)
    c.scaleBy(x: factor, y: -factor)
    func fill(_ path: CGPath, _ color: CGColor) {
        c.setFillColor(color)
        c.addPath(path)
        c.fillPath()
    }
    func stroke(_ path: CGPath, _ color: CGColor, _ width: CGFloat) {
        c.setStrokeColor(color)
        c.setLineWidth(width)
        c.addPath(path)
        c.strokePath()
    }
    func clip(_ path: CGPath, _ paint: () -> Void) {
        c.saveGState()
        c.addPath(path)
        c.clip()
        paint()
        c.restoreGState()
    }
    func shadow(_ y: CGFloat, _ blur: CGFloat, _ color: CGColor, _ paint: () -> Void) {
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -y * factor), blur: blur * factor, color: color)
        paint()
        c.restoreGState()
    }
    func gradient(_ path: CGPath, _ start: CGPoint, _ end: CGPoint, _ colors: [CGColor]) {
        let wash = CGGradient(colorsSpace: srgb, colors: colors as CFArray, locations: nil)!
        clip(path) { c.drawLinearGradient(wash, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]) }
    }
    func glow(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ rgb: UInt32, _ alpha: CGFloat) {
        let wash = CGGradient(colorsSpace: srgb, colors: [ink(rgb, alpha), ink(rgb, 0)] as CFArray, locations: nil)!
        c.drawRadialGradient(wash, startCenter: p(x,y), startRadius: 0, endCenter: p(x,y), endRadius: radius, options: [])
    }

    // Soft blue glass tile, with a small light-catching rim.
    let tile = squircle()
    shadow(11, 17, ink(0x081B44, 0.24)) { fill(tile, ink(0x234FC3)) }
    gradient(tile, p(340, 105), p(690, 910), [ink(0x4DC9FF), ink(0x1788FB), ink(0x3A4DE0), ink(0x4634BA)])
    clip(tile) {
        glow(228, 86, 535, 0x92F9FF, 0.68)
        glow(915, 210, 560, 0x234AF7, 0.63)
        glow(0, 850, 640, 0x00C7FF, 0.49)
        glow(575, 835, 450, 0x1B25C5, 0.58)
        stroke(tile, ink(0xB5E8FF, 0.32), 9)
        c.saveGState()
        c.translateBy(x: 0, y: 4)
        stroke(tile, ink(0xEEFFFF, 0.32), 3)
        c.restoreGState()
    }

    // Rounded white carton. The three planes meet at the same point.
    let top = p(483, 222), l = p(228, 354), r = p(738, 354), joint = p(483, 491)
    let ll = p(228, 636), rr = p(738, 636), base = p(483, 784)
    let box = roundPolygon([top,r,rr,base,ll,l], 33)
    shadow(25, 42, ink(0x10226D, 0.4)) { fill(box, ink(0xDCE9FF)) }
    shadow(6, 9, ink(0x071894, 0.22)) { fill(box, ink(0xDFEEFF)) }
    clip(box) {
        gradient(box, l, p(426, 776), [ink(0xFFFFFF), ink(0xEFF6FF), ink(0xCCDEFF)])
        let side = roundPolygon([joint,r,p(775, 359), p(775, 797), p(483, 810)], 1)
        gradient(side, p(480, 555), p(758, 545), [ink(0x96B5F9),ink(0xB1D4FF),ink(0xC5E5FF)])
        let lid = roundPolygon([p(180,328),p(481,165),p(786,328),joint], 1)
        gradient(lid, p(378,249), p(601,473), [ink(0xFFFFFF),ink(0xF5FFFF),ink(0xE5F1FF)])

        // One strip of translucent blue packing tape wraps over the front.
        let fold = CGMutablePath()
        fold.move(to: p(358, 289))
        fold.addLine(to: p(609, 421))
        c.setLineCap(.round)
        stroke(fold, ink(0x90B5DA, 0.52), 4)
        let tape = roundPolygon([p(309, 397),p(568, 265),p(654, 309),p(395, 444)], 1)
        gradient(tape, p(311, 400), p(619, 278), [ink(0x93BBFF),ink(0xB5D8FF),ink(0xD1EAFF)])
        let tab = roundPolygon([p(309, 397),p(395, 443),p(395, 553),p(352, 507),p(309, 510)], 5)
        gradient(tab, p(378, 434), p(310, 515), [ink(0x6098EF),ink(0x8DBFFE)])
        let edges = CGMutablePath()
        edges.move(to: l)
        edges.addLine(to: joint)
        edges.addLine(to: r)
        stroke(edges, ink(0xFFFFFF, 0.58), 4)
        let ridge = CGMutablePath()
        ridge.move(to: joint)
        ridge.addLine(to: base)
        stroke(ridge, ink(0xFEFFFF, 0.58), 4)
        stroke(box, ink(0xFFFFFF, 0.52), 6)
    }

    // Mint remove badge with a recessed white minus.
    let badge = disc(p(707, 699), 148)
    shadow(19, 32, ink(0x0C226A, 0.44)) { fill(badge, ink(0x04698A)) }
    shadow(3, 7, ink(0x004777, 0.31)) { fill(badge, ink(0x04698A)) }
    gradient(badge, p(660,556), p(754,842), [ink(0x5CFFE4), ink(0x0EDABE), ink(0x00AEAC), ink(0x0088A8)])
    clip(badge) {
        glow(652, 560, 157, 0xE0FFFF, 0.43)
        stroke(badge, ink(0xDCFFFA, 0.58), 8)
    }
    let dash = CGPath(roundedRect: CGRect(x: 620, y: 677, width: 174, height: 45), cornerWidth: 22.5, cornerHeight: 22.5, transform: nil)
    shadow(4, 7, ink(0x005077, 0.29)) { fill(dash, ink(0xFFFFFF)) }
    shadow(1, 9, ink(0xACFCFF, 0.33)) {
        fill(sparkle(743, 246, 51), ink(0xFFFFFF))
        fill(sparkle(802, 302, 21), ink(0xC7FCFF))
    }
    return c.makeImage()!
}

let fm = FileManager.default
let folder = URL(fileURLWithPath: fm.currentDirectoryPath)
let source = artwork()
func png(_ side: Int) -> Data {
    let context = canvas(side)
    context.interpolationQuality = .high
    context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
    let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
    bitmap.size = NSSize(width: side, height: side)
    return bitmap.representation(using: .png, properties: [:])!
}
let iconset = folder.appendingPathComponent("build-\(UUID().uuidString).iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: iconset) }
for size in [16,32,128,256,512] {
    for scale in [1,2] {
        let data = png(size * scale)
        let suffix = scale == 1 ? "" : "@2x"
        try data.write(to: iconset.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
        if size * scale == 1024 { try data.write(to: folder.appendingPathComponent("Icon.png"), options: .atomic) }
    }
}
let convert = Process()
convert.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
convert.arguments = ["-c", "icns", "-o", folder.appendingPathComponent("AppIcon.icns").path, iconset.path]
try convert.run()
convert.waitUntilExit()
precondition(convert.terminationStatus == 0)
