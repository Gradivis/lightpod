import SwiftUI

/// The hero studio condenser, drawn like the wireframe's SVG (200 x 280 units): satin body, a dark mesh capsule with
/// a diagonal grille, a soft top-left highlight and a rim light on the right in the glow's colour.
/// A photographic render replaces this later.
struct StudioMic: View {
    var rim: Color
    var rimStrength: Double

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 200, size.height / 280)
            context.translateBy(x: (size.width - 200 * scale) / 2, y: (size.height - 280 * scale) / 2)
            context.scaleBy(x: scale, y: scale)

            let satin = Gradient(stops: [
                .init(color: Color(hex: 0x1C1C1F), location: 0), .init(color: Color(hex: 0x5E5E66), location: 0.35),
                .init(color: Color(hex: 0xA0A0A8), location: 0.5), .init(color: Color(hex: 0x4E4E55), location: 0.65),
                .init(color: Color(hex: 0x151517), location: 1),
            ])
            let mesh = Gradient(stops: [
                .init(color: Color(hex: 0x0E0E10), location: 0), .init(color: Color(hex: 0x3C3C42), location: 0.4),
                .init(color: Color(hex: 0x72727A), location: 0.55), .init(color: Color(hex: 0x2C2C31), location: 0.75),
                .init(color: Color(hex: 0x0B0B0C), location: 1),
            ])
            func across(_ gradient: Gradient, _ rect: CGRect) -> GraphicsContext.Shading {
                .linearGradient(gradient, startPoint: CGPoint(x: rect.minX, y: rect.midY), endPoint: CGPoint(x: rect.maxX, y: rect.midY))
            }
            let edge = Color(hex: 0x2E2E33)

            let stand = CGRect(x: 94, y: 196, width: 12, height: 62)
            context.fill(Path(roundedRect: stand, cornerRadius: 3), with: across(satin, stand))
            let base = Path(ellipseIn: CGRect(x: 54, y: 253, width: 92, height: 18))
            context.fill(base, with: .color(Color(hex: 0x0C0C0E)))
            context.stroke(base, with: .color(edge), lineWidth: 1)
            let yoke = CGRect(x: 56, y: 186, width: 88, height: 22)
            context.fill(Path(roundedRect: yoke, cornerRadius: 8), with: across(satin, yoke))
            context.stroke(Path(roundedRect: yoke, cornerRadius: 8), with: .color(edge), lineWidth: 1)

            let head = CGRect(x: 54, y: 30, width: 92, height: 162)
            let capsule = Path(roundedRect: head, cornerRadius: 46)
            context.fill(capsule, with: across(mesh, head))
            context.drawLayer { grille in
                grille.clip(to: capsule)
                var lines = Path()
                for x in stride(from: -280.0, through: 200, by: 8) {
                    lines.move(to: CGPoint(x: x, y: 0)); lines.addLine(to: CGPoint(x: x + 280, y: 280))
                    lines.move(to: CGPoint(x: x, y: 280)); lines.addLine(to: CGPoint(x: x + 280, y: 0))
                }
                grille.stroke(lines, with: .color(.white.opacity(0.14)), lineWidth: 0.8)
            }
            context.fill(capsule, with: .radialGradient(Gradient(colors: [.white.opacity(0.5), .white.opacity(0)]),
                                                         center: CGPoint(x: head.minX + head.width * 0.3, y: head.minY + head.height * 0.2),
                                                         startRadius: 0, endRadius: 72))
            context.stroke(capsule, with: .color(Color(hex: 0x3C3C42)), lineWidth: 1.5)
            context.stroke(capsule, with: .linearGradient(Gradient(colors: [.clear, .clear, rim.opacity(0.75 * rimStrength)]),
                                                          startPoint: CGPoint(x: head.minX, y: head.midY),
                                                          endPoint: CGPoint(x: head.maxX, y: head.midY)), lineWidth: 2)
            for y in [100.0, 136] {
                let band = CGRect(x: 52, y: y, width: 96, height: 9)
                context.fill(Path(roundedRect: band, cornerRadius: 4), with: across(satin, band))
            }
        }
        .accessibilityHidden(true)
    }
}
