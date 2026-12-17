import LightPodCore
import SwiftUI

/// LightPod's palette, GLITCH RGB (2026-12-16): neutral near-blacks and two accents, glitch red (record, too loud,
/// notices) and blue (good and ready, the guest, the level glow, the glitch split). No green, no amber and no teal;
/// the window is always dark.
enum Theme {
    static let stage = Color(hex: 0x08080A)
    static let stageLift = Color(hex: 0x141417)
    static let panel = Color(hex: 0x111113)
    static let raised = Color(hex: 0x1A1A1D)
    static let line = Color(hex: 0x26262A)
    static let ink = Color(hex: 0xEDEDF0)
    static let mute = Color(hex: 0x8B8B93)
    static let red = Color(GlowMeter.redColour)
    static let blue = Color(GlowMeter.blueColour)
    static let corner: CGFloat = 12
    /// LightSwitch's glass (Theme.swift there): over the menu-bar window's own blurred backdrop, discs and pills stay
    /// dark but let it show.
    static let glassRaised = raised.opacity(0.77)
    static let glassPanel = panel.opacity(0.87)

    /// LightSwitch's RGB split: red shifted left, blue right, behind the original.
    enum Glitch {
        static let offset: CGFloat = 1
        static let opacity = 0.55
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    init(_ rgb: GlowMeter.RGB) {
        self.init(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}

extension View {
    /// LightSwitch's split: a red and a blue copy of this view's shape, 1 pt either side, behind it. Static, so Reduce
    /// Motion needs nothing. It draws the view twice more, so keep it to stateless views (text, strokes, symbols).
    func glitchSplit() -> some View {
        background {
            ZStack {
                Theme.red.mask { self }.offset(x: -Theme.Glitch.offset)
                Theme.blue.mask { self }.offset(x: Theme.Glitch.offset)
            }
            .opacity(Theme.Glitch.opacity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// GLITCH RGB split: a red copy 1 pt left and a blue copy 1 pt right, behind the text in `ink`.
    func glitchSplit(_ ink: Color) -> some View {
        foregroundStyle(ink).background {
            ZStack {
                foregroundStyle(Theme.red.opacity(0.55)).offset(x: -1)
                foregroundStyle(Theme.blue.opacity(0.55)).offset(x: 1)
            }
        }
    }

    /// A small caps header with the split, as in the menu bar panel.
    func glitchHeader(size: CGFloat = 11) -> some View {
        font(.system(size: size, weight: .semibold)).tracking(1.4).glitchSplit(Theme.ink)
    }
}

/// The one button, in the applet and the window alike, as a ButtonStyle. Monospaced caps with the RGB split, in a
/// thin outline pill; `lit` is full ink on translucent glass. Pressed dims it; disabled greys it.
struct PillButton: ButtonStyle {
    var lit = false
    var wide = false
    var size: CGFloat = 10
    /// Unlit text. The menu-bar panel passes ink: its glass sits over whatever is behind, where mute washes out.
    var dim = Theme.mute
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size, weight: .medium, design: .monospaced)).tracking(0.6)
            .textCase(.uppercase)
            .multilineTextAlignment(.center)
            .foregroundStyle(lit ? Theme.ink : dim)
            .glitchSplit()
            .frame(maxWidth: wide ? .infinity : nil)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(lit ? Theme.glassRaised : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(lit ? Theme.ink.opacity(0.45) : Theme.line, lineWidth: 0.75))
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

/// LightSwitch's neon bulb (ClickWheel.swift there): a thin outline SF Symbol with the RGB split and a soft glow in
/// its own colour, white by default. Static, so nothing for Reduce Motion to stop.
struct NeonIcon: View {
    let name: String
    var size: CGFloat = 32
    var colour = Theme.ink

    var body: some View {
        Image(systemName: name).font(.system(size: size, weight: .thin)).symbolVariant(.none)
            .foregroundStyle(colour)
            .glitchSplit()
            .shadow(color: colour.opacity(0.9), radius: 3)
            .shadow(color: colour.opacity(0.6), radius: 10)
            .accessibilityHidden(true)
    }
}

struct Panel<Content: View>: View {
    var border = Theme.line
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(border))
    }
}

/// A small soft status chip: a coloured dot and a few words.
struct Chip: View {
    let text: String
    var colour = Theme.blue
    var tinted = false

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(colour).frame(width: 7, height: 7)
            Text(text)
        }
        .font(.system(size: 12))
        .foregroundStyle(tinted ? colour : Theme.mute)
        .padding(.horizontal, 10).padding(.vertical, 4)
        .overlay(Capsule().strokeBorder(tinted ? colour.opacity(0.35) : Theme.line))
    }
}
