import LightPodCore
import SwiftUI

/// LightSwitch's ring in its white state (ClickWheel.swift there, commit 7a4424a), copied rather than shared: a white
/// stroke with a soft white outer glow round a translucent disc. `brightness` (0 to 1, the voice level) drives the
/// stroke and the glow; `tint` replaces the white (paused is red). The outer edge carries the GLITCH RGB split, and
/// while `active` a brief scanline flicker crosses it (steady with Reduce Motion).
struct PodRing<Centre: View>: View {
    let brightness: Double
    var tint: Color?
    var active = false
    var size: CGFloat = 208
    var hub: CGFloat = 132
    @ViewBuilder var centre: Centre
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let style = tint ?? Theme.ink
        // As strong as the main window's mic glow (a 210 pt disc, blur 40, scale 0.85 to 1.15, opacity up to 0.55),
        // with a wider range: almost nothing when quiet, a bloom past the ring on loud words.
        let swell = 1 + 0.08 * max(0, brightness - PodRingGlow.idle)
        ZStack {
            Circle().fill(style).scaleEffect(0.8 + 0.35 * brightness).blur(radius: 22 + 22 * brightness)
                .opacity(0.75 * brightness * brightness)
            Circle().strokeBorder(style, lineWidth: 12 + 18 * brightness).blur(radius: 6 + 16 * brightness)
                .opacity(min(1, 1.1 * brightness)).scaleEffect(swell)
            Group {
                Circle().strokeBorder(Theme.red, lineWidth: 1.5).offset(x: -1).opacity(Theme.Glitch.opacity)
                Circle().strokeBorder(Theme.blue, lineWidth: 1.5).offset(x: 1).opacity(Theme.Glitch.opacity)
                Circle().strokeBorder(style, lineWidth: 2.5).opacity(0.6 + 0.4 * brightness)
            }
            .scaleEffect(swell)
            if active && !reduceMotion {
                TimelineView(.periodic(from: .now, by: 0.06)) { context in
                    scanlines.opacity(PodRingGlow.flickers(at: context.date.timeIntervalSinceReferenceDate) ? 0.5 : 0)
                }
            }
            Circle().fill(Theme.glassRaised).padding(4)
            centre
                .frame(width: hub, height: hub)
                .background(Theme.glassPanel, in: Circle())
                .overlay(Circle().strokeBorder(Theme.line))
                .contentShape(Circle())
        }
        .frame(width: size, height: size)
    }

    private var scanlines: some View {
        Canvas { context, canvas in
            for y in stride(from: 0, to: canvas.height, by: 3) {
                context.fill(Path(CGRect(x: 0, y: y, width: canvas.width, height: 1)), with: .color(Theme.ink.opacity(0.35)))
            }
        }
        .mask(Circle().strokeBorder(lineWidth: 12).blur(radius: 2))
        .allowsHitTesting(false)
    }
}
