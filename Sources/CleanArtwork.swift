import SwiftUI

/// Transparent, resolution-independent empty state illustration.
struct CleanArtwork: View {
    @Environment(\.colorScheme) private var scheme
    var analysis = false

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 360, size.height / 256)
            context.translateBy(x: (size.width - scale * 360) / 2, y: (size.height - scale * 256) / 2)
            context.scaleBy(x: scale, y: scale)
            draw(in: &context, dark: scheme == .dark)
        }
        .accessibilityHidden(true)
    }

    private func draw(in canvas: inout GraphicsContext, dark: Bool) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        func ink(_ hex: UInt32, _ alpha: Double = 1) -> Color {
            Color(.sRGB, red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255,
                  blue: Double(hex & 255) / 255, opacity: alpha)
        }
        func wash(_ start: CGPoint, _ end: CGPoint, _ colors: Color...) -> GraphicsContext.Shading {
            .linearGradient(Gradient(colors: colors), startPoint: start, endPoint: end)
        }
        func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: x-r, y: y-r, width: r*2, height: r*2))
        }
        let white = Color.white

        // Diffuse contact shadow, fading at both ends.
        canvas.drawLayer { layer in
            layer.translateBy(x: 181, y: 221)
            layer.scaleBy(x: 1, y: 0.113)
            let c = dark ? Color.black : ink(0x326799)
            layer.fill(circle(0, 0, 156), with: .radialGradient(
                Gradient(colors: [c.opacity(0.27), c.opacity(0.13), c.opacity(0)]),
                center: .zero, startRadius: 12, endRadius: 156))
        }

        let back = Path { path in
            path.move(to: p(63, 199))
            path.addLine(to: p(58, 48))
            path.addQuadCurve(to: p(73, 32), control: p(57, 32))
            path.addLine(to: p(90, 32))
            path.addCurve(to: p(117, 51), control1: p(103, 32), control2: p(103, 51))
            path.addLine(to: p(277, 51))
            path.addQuadCurve(to: p(292, 67), control: p(293, 51))
            path.addLine(to: p(284, 199))
            path.closeSubpath()
        }
        canvas.fill(back, with: wash(p(125, 32), p(127, 155), ink(0x68C5FB), ink(0x349CF2), ink(0x2886DC)))
        canvas.stroke(back, with: .color(ink(0x157ECB, 0.30)), lineWidth: 1.3)

        func sheet(_ x: CGFloat, _ y: CGFloat, _ angle: CGFloat, _ tint: Color,
                   _ context: inout GraphicsContext) {
            context.drawLayer { paper in
                paper.translateBy(x: x, y: y)
                paper.rotate(by: .degrees(angle))
                let page = Path(roundedRect: CGRect(x: -81, y: 0, width: 162, height: 141), cornerRadius: 9)
                paper.addFilter(.shadow(color: ink(0x073D73, 0.18), radius: 2.8, x: 0, y: 2))
                paper.fill(page, with: wash(p(0, 0), p(0, 87), tint, ink(0xBDDDF8)))
                paper.stroke(page, with: .color(white.opacity(0.86)), lineWidth: 1.65)
            }
        }
        sheet(192, 37, 6, ink(0xEAF6FF), &canvas)
        sheet(163, 52, -7, ink(0xF4FAFF), &canvas)
        sheet(179, 68, 3, white, &canvas)

        // The frosted lip sits in front of the paper. The upper edge catches the light.
        let front = Path { path in
            path.move(to: p(61, 92))
            path.addLine(to: p(291, 92))
            path.addQuadCurve(to: p(305, 108), control: p(308, 92))
            path.addLine(to: p(290, 202))
            path.addQuadCurve(to: p(271, 218), control: p(288, 218))
            path.addLine(to: p(81, 218))
            path.addQuadCurve(to: p(62, 202), control: p(64, 218))
            path.addLine(to: p(47, 108))
            path.addQuadCurve(to: p(61, 92), control: p(44, 92))
            path.closeSubpath()
        }
        canvas.fill(front, with: wash(p(169, 91), p(180, 219),
            ink(0xB5ECFF, 0.91), ink(0x83D4FF, 0.98), ink(0x5AB5F8), ink(0x3B9DF0)))
        canvas.drawLayer { layer in
            layer.clip(to: front)
            layer.fill(front, with: wash(p(74, 90), p(275, 162), white.opacity(0.28), white.opacity(0), ink(0x1E85F9, 0.10)))
            layer.stroke(front, with: wash(p(0, 92), p(0, 216), white.opacity(0.88), white.opacity(0.34), white.opacity(0.11)), lineWidth: 6)
        }
        canvas.stroke(front, with: wash(p(0, 90), p(0, 218),
            ink(0x5FB7EF, 0.48), ink(0x338DD8, 0.58)), lineWidth: 1.35)

        if analysis {
            // Rotate the handle as one piece to keep the metallic ferrule and grip aligned.
            canvas.drawLayer { handle in
                handle.translateBy(x: 251, y: 163)
                handle.rotate(by: .degrees(43))
                handle.addFilter(.shadow(color: ink(0x102853, 0.24), radius: 3.6, x: 2, y: 3))
                let collar = Path(roundedRect: CGRect(x: 42, y: -7, width: 22, height: 14), cornerRadius: 2)
                handle.fill(collar, with: wash(p(0, -7), p(0, 7), ink(0x6D8FB4), white, ink(0xB1CDE8), ink(0x51739E)))
                let grip = Path(roundedRect: CGRect(x: 54, y: -10.5, width: 44, height: 21), cornerRadius: 7)
                handle.fill(grip, with: wash(p(0, -10.5), p(0, 10.5),
                    ink(0x3459A0), ink(0x6389CB), ink(0x30549A), ink(0x203D78), ink(0x163469)))
                handle.stroke(grip, with: .color(ink(0x8EB9EC, 0.5)), lineWidth: 1.1)
            }

            let rim = circle(251, 163, 48)
            canvas.drawLayer { layer in
                layer.addFilter(.shadow(color: ink(0x124071, 0.32), radius: 5, x: 0, y: 4))
                layer.stroke(circle(251, 163, 44), with: .color(ink(0x678BB5)), lineWidth: 8)
            }
            canvas.stroke(circle(251, 163, 44), with: wash(p(226, 121), p(278, 203),
                white, ink(0xF2F8FE), ink(0xA2C5E9), ink(0xF3FAFF), ink(0x789ECD)), lineWidth: 8)
            canvas.stroke(rim, with: .color(ink(0xF1FAFF, 0.85)), lineWidth: 1.6)
            let lens = circle(251, 163, 40)
            canvas.fill(lens, with: wash(p(239, 126), p(263, 201),
                ink(0xCDEBFF, 0.88), white.opacity(0.94), ink(0xBCF1FF, 0.78)))
            canvas.stroke(lens, with: wash(p(240, 126), p(262, 201), ink(0x5B86B6), ink(0xA7D9FF), white), lineWidth: 2)
            let reflection = Path { path in
                path.move(to: p(219, 153))
                path.addQuadCurve(to: p(244, 131), control: p(225, 135))
            }
            canvas.stroke(reflection, with: .color(white.opacity(0.90)), style: StrokeStyle(lineWidth: 4, lineCap: .round))

            // Keep the three bars readable at the nominal 180 × 128 pt size.
            func bar(_ x: CGFloat, _ height: CGFloat, _ light: UInt32, _ deep: UInt32,
                     _ context: inout GraphicsContext) {
                let rect = CGRect(x: x-5.5, y: 181-height, width: 11, height: height)
                let column = Path(roundedRect: rect, cornerRadius: 3.5)
                context.fill(column, with: wash(p(x, rect.minY), p(x, rect.maxY), ink(light), ink(deep)))
            }
            bar(235, 23, 0x44CCFF, 0x2685F3, &canvas)
            bar(251, 42, 0x48E1BC, 0x0EB087, &canvas)
            bar(267, 32, 0xA695FF, 0x7963E9, &canvas)
        } else {
            // A rim of cool white separates the check from the folder.
            let badge = circle(269, 184, 41)
            canvas.drawLayer { layer in
                layer.addFilter(.shadow(color: ink(0x0A456D, 0.27), radius: 5, x: 0, y: 4))
                layer.fill(badge, with: wash(p(250, 141), p(286, 225), white, ink(0xE6FFF8)))
            }
            let inset = circle(269, 184, 37.5)
            canvas.fill(inset, with: wash(p(261, 146), p(277, 221), ink(0x69EBBB), ink(0x21CE90), ink(0x05AA76)))
            canvas.stroke(inset, with: .color(ink(0x0D9D7C, 0.27)), lineWidth: 1)
            let tick = Path { path in
                path.move(to: p(252, 184))
                path.addLine(to: p(264, 196))
                path.addLine(to: p(287, 171))
            }
            canvas.drawLayer { layer in
                layer.addFilter(.shadow(color: ink(0x097752, 0.19), radius: 1, x: 0, y: 1))
                layer.stroke(tick, with: .color(white), style: StrokeStyle(lineWidth: 8.2, lineCap: .round, lineJoin: .round))
            }
        }
        func glint(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: Color, _ context: inout GraphicsContext) {
            let star = Path { path in
                path.move(to: p(x, y-r))
                path.addQuadCurve(to: p(x+r*0.82, y), control: p(x+0.10*r, y-0.11*r))
                path.addQuadCurve(to: p(x, y+r), control: p(x+0.10*r, y+0.11*r))
                path.addQuadCurve(to: p(x-r*0.82, y), control: p(x-0.10*r, y+0.11*r))
                path.addQuadCurve(to: p(x, y-r), control: p(x-0.10*r, y-0.11*r))
            }
            context.fill(star, with: .color(color))
        }
        glint(311, 43, 17, ink(0x67C7FB), &canvas)
        glint(34, 79, 10, ink(0x8ED8FB), &canvas)
    }
}
