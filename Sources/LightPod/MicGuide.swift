import LightPodCore
import SwiftUI

/// "Set up my mic": the Blue Yeti's controls, drawn front and back, with the live level beside them so the gain can
/// be set while looking. Facts checked 2026-12-15 against Blue's Yeti manual (four patterns, 48 kHz 16-bit, start
/// with the gain centred), Burnaby Public Library's Yeti sheet (gain and pattern dials on the back, volume dial and
/// mute button on the front, headphone jack underneath, logo faces you) and Harvard Library's Yeti guide.
struct MicGuide: View {
    @ObservedObject var model: LiveTranscript
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("SET UP MY MIC").glitchHeader(size: 15)
                Text("Blue Yeti").font(.system(size: 13)).foregroundStyle(Theme.mute)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            HStack(alignment: .top, spacing: 18) {
                VStack(spacing: 6) {
                    YetiDiagram().frame(width: 300, height: 250)
                    HStack(spacing: 40) {
                        Text("Front (logo to you)")
                        Text("Back")
                    }
                    .font(.system(size: 11)).foregroundStyle(Theme.mute)
                }
                LiveLevel(model: model).frame(maxWidth: .infinity)
            }
            VStack(alignment: .leading, spacing: 8) {
                step(1, "Face the front to you", "The front is the side with the logo. The Yeti hears from its side, so speak into the front of the grille, not the top.")
                step(2, "Pattern knob, back: Cardioid", "The heart shape. It hears what is in front and turns away the room behind. Stereo, omni and bidirectional all bring in more of the room, and stereo puts a solo voice off-centre.")
                step(3, "Gain knob, back", "Start a third to halfway up (Blue's manual says centred). Speak as you will on the recording: ordinary words blue on the glow, loud words just turning red, never fully red. That is peaks around -12 to -6 dBFS.")
                step(4, "Headphone volume knob, front", "Only what you hear in headphones plugged into the Yeti (the jack is underneath). It never changes the recording.")
                step(5, "Mute button, front", "Its red light flashes while muted. LightPod's own mute (M) is separate and keeps the recording going with silence.")
                step(6, "Distance", "10 to 15 cm, about a hand span, a little off to one side so p and b sounds don't pop. A pop filter helps.")
                step(7, "Mac input volume", inputVolumeAdvice)
            }
            Text("The Yeti records 48 kHz, 16-bit. High and Studio keep exactly that, untouched.")
                .font(.system(size: 11)).foregroundStyle(Theme.mute)
        }
        .padding(22)
        .frame(width: 640)
        .foregroundStyle(Theme.ink)
        .background(Theme.stage)
        .preferredColorScheme(.dark)
    }

    private var inputVolumeAdvice: String {
        if let volume = model.inputVolume {
            return "Set Mic level to 100% (now \(Int((volume * 100).rounded()))%) and do the rest with the gain knob."
        }
        return "macOS doesn't offer a level for \(model.activeInput?.name ?? "this mic"); the gain knob does it all."
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)").font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(Theme.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.mute).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The level right now, in dBFS and in words, against the -12 to -6 target band.
private struct LiveLevel: View {
    @ObservedObject var model: LiveTranscript

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Your level now").font(.system(size: 12)).foregroundStyle(Theme.mute)
            Text(model.muted ? "Muted" : model.levelDB <= -99 ? "–" : String(format: "%.0f dBFS", model.levelDB))
                .font(.system(size: 30, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color(model.glow.colour))
            Text(model.muted ? "Press M to unmute" : LevelAdvice.words(peakDB: model.levelDB))
                .font(.system(size: 13))
            TargetBar(levelDB: model.levelDB).frame(height: 26)
            Text("Aim for the bright band: -12 to -6.").font(.system(size: 11)).foregroundStyle(Theme.mute)
            Text("Mic: \(model.activeInput?.name ?? "none")").font(.system(size: 11)).foregroundStyle(Theme.mute)
        }
        .padding(14)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.line))
    }
}

/// -60 to 0 dBFS, with the target band marked and a needle at the current peak.
private struct TargetBar: View {
    let levelDB: Float

    var body: some View {
        GeometryReader { geo in
            let x = { (db: Float) in geo.size.width * CGFloat((max(-60, min(0, db)) + 60) / 60) }
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.raised).frame(height: 8)
                Rectangle().fill(Theme.blue.opacity(0.35)).frame(width: x(-6) - x(-12), height: 8).offset(x: x(-12))
                Rectangle().fill(Theme.blue.opacity(0.35)).frame(width: x(-3) - x(-6), height: 8).offset(x: x(-6))
                Rectangle().fill(Theme.red.opacity(0.35)).frame(width: x(0) - x(-3), height: 8).offset(x: x(-3))
                Capsule().fill(Theme.ink).frame(width: 3, height: 20).offset(x: x(levelDB) - 1.5)
                    .animation(.linear(duration: 0.08), value: levelDB)
            }
            .frame(maxHeight: .infinity)
        }
    }
}

/// A flat drawing of the Yeti, front and back, numbered to match the steps.
private struct YetiDiagram: View {
    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 300, size.height / 250)
            context.scaleBy(x: scale, y: scale)
            drawYeti(in: &context, at: 70, front: true)
            drawYeti(in: &context, at: 220, front: false)
        }
        .accessibilityLabel("Blue Yeti: front with headphone volume knob and mute button, back with gain and pattern knobs")
    }

    private func drawYeti(in context: inout GraphicsContext, at centre: CGFloat, front: Bool) {
        let metal = Color(hex: 0x3C3C42), edge = Color(hex: 0x5E5E66)
        let head = CGRect(x: centre - 34, y: 14, width: 68, height: 150)
        let capsule = Path(roundedRect: head, cornerRadius: 34)
        context.fill(capsule, with: .color(Theme.raised))
        context.drawLayer { grille in
            grille.clip(to: Path(roundedRect: head.insetBy(dx: 6, dy: 6), cornerRadius: 28))
            var lines = Path()
            for y in stride(from: head.minY, through: head.minY + 70, by: 5) {
                lines.move(to: CGPoint(x: head.minX, y: y)); lines.addLine(to: CGPoint(x: head.maxX, y: y))
            }
            grille.stroke(lines, with: .color(Color.white.opacity(0.12)), lineWidth: 1)
        }
        context.stroke(capsule, with: .color(edge), lineWidth: 1.5)
        // Yoke and stand.
        var yoke = Path()
        yoke.move(to: CGPoint(x: head.minX - 8, y: 90)); yoke.addLine(to: CGPoint(x: head.minX - 8, y: 190))
        yoke.move(to: CGPoint(x: head.maxX + 8, y: 90)); yoke.addLine(to: CGPoint(x: head.maxX + 8, y: 190))
        context.stroke(yoke, with: .color(metal), style: StrokeStyle(lineWidth: 5, lineCap: .round))
        context.fill(Path(roundedRect: CGRect(x: centre - 50, y: 188, width: 100, height: 16), cornerRadius: 8), with: .color(metal))

        if front {
            context.draw(Text("logo").font(.system(size: 8)).foregroundStyle(Theme.mute), at: CGPoint(x: centre, y: 98))
            knob(&context, CGPoint(x: centre, y: 122), colour: Theme.mute, number: 4, side: -1)
            mute(&context, CGPoint(x: centre, y: 144), number: 5)
            context.draw(Text("jack underneath").font(.system(size: 8)).foregroundStyle(Theme.mute), at: CGPoint(x: centre, y: 218))
        } else {
            knob(&context, CGPoint(x: centre, y: 112), colour: Theme.mute, number: 3, side: 1, label: "gain")
            knob(&context, CGPoint(x: centre, y: 142), colour: Theme.blue, number: 2, side: 1, label: "pattern")
        }
    }

    private func knob(_ context: inout GraphicsContext, _ point: CGPoint, colour: Color, number: Int, side: CGFloat, label: String? = nil) {
        let ring = Path(ellipseIn: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
        context.fill(ring, with: .color(Color(hex: 0x0E0E10)))
        context.stroke(ring, with: .color(colour), lineWidth: 1.5)
        var tick = Path()
        tick.move(to: point); tick.addLine(to: CGPoint(x: point.x, y: point.y - 7))
        context.stroke(tick, with: .color(colour), lineWidth: 1.5)
        callout(&context, from: point, number: number, side: side, label: label)
    }

    private func mute(_ context: inout GraphicsContext, _ point: CGPoint, number: Int) {
        let button = Path(roundedRect: CGRect(x: point.x - 10, y: point.y - 5, width: 20, height: 10), cornerRadius: 5)
        context.fill(button, with: .color(Theme.red.opacity(0.8)))
        callout(&context, from: point, number: number, side: -1)
    }

    private func callout(_ context: inout GraphicsContext, from point: CGPoint, number: Int, side: CGFloat, label: String? = nil) {
        let end = CGPoint(x: point.x + side * 52, y: point.y)
        var line = Path()
        line.move(to: CGPoint(x: point.x + side * 11, y: point.y)); line.addLine(to: end)
        context.stroke(line, with: .color(Theme.blue.opacity(0.6)), lineWidth: 1)
        let badge = CGRect(x: end.x - 8, y: end.y - 8, width: 16, height: 16)
        context.fill(Path(ellipseIn: badge), with: .color(Theme.blue))
        context.draw(Text("\(number)").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.stage), at: end)
        if let label {
            context.draw(Text(label).font(.system(size: 8)).foregroundStyle(Theme.mute),
                         at: CGPoint(x: end.x + side * 2, y: end.y + 14))
        }
    }
}
