// Renders LightPod's app icon into an .iconset folder: the hero studio condenser (the same drawing as
// Sources/LightPod/StudioMic.swift) on a near-black macOS squircle, lit by a soft green glow and a green rim light.
// Small sizes drop the grille and bands so the mic still reads at 16 px. Run through scripts/make-icon.sh.
import AppKit

let green = CGColor(srgbRed: 0.239, green: 0.863, blue: 0.518, alpha: 1)

func hex(_ value: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
}

func gradient(_ stops: [(UInt32, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map { hex($0.0) } as CFArray,
               locations: stops.map(\.1))!
}

let satin = gradient([(0x1B1F1D, 0), (0x5B6660, 0.35), (0x9AA6A0, 0.5), (0x4B5551, 0.65), (0x151816, 1)])
let mesh = gradient([(0x0E100F, 0), (0x3A423E, 0.4), (0x6E7A74, 0.55), (0x2A302D, 0.75), (0x0B0C0B, 1)])

func fillAcross(_ context: CGContext, _ path: CGPath, _ shading: CGGradient) {
    let box = path.boundingBox
    context.saveGState()
    context.addPath(path)
    context.clip()
    context.drawLinearGradient(shading, start: CGPoint(x: box.minX, y: box.midY), end: CGPoint(x: box.maxX, y: box.midY), options: [])
    context.restoreGState()
}

func render(pixels: Int) -> Data {
    let size = CGFloat(pixels)
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Work in a 1024 canvas, y down like the SwiftUI drawing.
    context.translateBy(x: 0, y: size)
    context.scaleBy(x: size / 1024, y: -size / 1024)
    let detailed = pixels >= 64
    let tiny = pixels <= 32

    // The squircle: 824 px on the 1024 grid, as macOS icons are drawn.
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    context.addPath(tile)
    context.clip()
    context.drawLinearGradient(gradient([(0x1A1F1E, 0), (0x0B0D0C, 1)]), start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [green.copy(alpha: tiny ? 0.55 : 0.45)!, green.copy(alpha: 0)!] as CFArray, locations: [0, 1])!
    context.drawRadialGradient(glow, startCenter: CGPoint(x: 540, y: 430), startRadius: 0, endCenter: CGPoint(x: 540, y: 430),
                               endRadius: tiny ? 380 : 330, options: [])

    // The mic: StudioMic's 200 x 280 units, scaled to stand in the tile.
    let scale: CGFloat = tiny ? 2.75 : 2.45
    context.translateBy(x: 512 - 100 * scale, y: 512 - 140 * scale + 10)
    context.scaleBy(x: scale, y: scale)
    let edge = hex(0x2C3330)

    let stand = CGPath(roundedRect: CGRect(x: 94, y: 196, width: 12, height: 62), cornerWidth: 3, cornerHeight: 3, transform: nil)
    fillAcross(context, stand, satin)
    let base = CGPath(ellipseIn: CGRect(x: 54, y: 253, width: 92, height: 18), transform: nil)
    context.addPath(base); context.setFillColor(hex(0x0C0E0D)); context.fillPath()
    context.addPath(base); context.setStrokeColor(edge); context.setLineWidth(tiny ? 3 : 1); context.strokePath()
    let yoke = CGPath(roundedRect: CGRect(x: 56, y: 186, width: 88, height: 22), cornerWidth: 8, cornerHeight: 8, transform: nil)
    fillAcross(context, yoke, satin)

    let head = CGRect(x: 54, y: 30, width: 92, height: 162)
    let capsule = CGPath(roundedRect: head, cornerWidth: 46, cornerHeight: 46, transform: nil)
    fillAcross(context, capsule, mesh)
    if detailed {
        context.saveGState()
        context.addPath(capsule); context.clip()
        for x in stride(from: -280.0, through: 200, by: 8) {
            context.move(to: CGPoint(x: x, y: 0)); context.addLine(to: CGPoint(x: x + 280, y: 280))
            context.move(to: CGPoint(x: x, y: 280)); context.addLine(to: CGPoint(x: x + 280, y: 0))
        }
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.14)); context.setLineWidth(0.8); context.strokePath()
        context.restoreGState()
    }
    context.saveGState()
    context.addPath(capsule); context.clip()
    let shine = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [CGColor(gray: 1, alpha: 0.5), CGColor(gray: 1, alpha: 0)] as CFArray,
                           locations: [0, 1])!
    let spot = CGPoint(x: head.minX + head.width * 0.3, y: head.minY + head.height * 0.2)
    context.drawRadialGradient(shine, startCenter: spot, startRadius: 0, endCenter: spot, endRadius: 72, options: [])
    // The rim light, in the healthy-level green.
    let rim = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [green.copy(alpha: 0)!, green.copy(alpha: 0)!, green.copy(alpha: 0.9)!] as CFArray,
                         locations: [0, 0.55, 1])!
    context.addPath(capsule)
    context.setLineWidth(tiny ? 9 : 5)
    context.replacePathWithStrokedPath()
    context.clip()
    context.drawLinearGradient(rim, start: CGPoint(x: head.minX, y: head.midY), end: CGPoint(x: head.maxX, y: head.midY), options: [])
    context.restoreGState()
    context.addPath(capsule); context.setStrokeColor(hex(0x39413D)); context.setLineWidth(tiny ? 2.5 : 1.5); context.strokePath()
    if !tiny {
        for y in [100.0, 136] {
            fillAcross(context, CGPath(roundedRect: CGRect(x: 52, y: y, width: 96, height: 9), cornerWidth: 4, cornerHeight: 4, transform: nil), satin)
        }
    }

    let image = context.makeImage()!
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let name = factor == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        try render(pixels: points * factor).write(to: folder.appendingPathComponent(name))
    }
}
