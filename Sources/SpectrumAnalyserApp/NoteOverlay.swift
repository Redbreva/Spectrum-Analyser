import SpectrumCore
import SwiftUI

/// Marks where the notes are, at concert pitch (A4 = 440 Hz): a piano keyboard along the frequency axis,
/// a pale stripe across the picture for each white key, and a line where each octave starts. Every
/// semitone is the same width, which is what lines the keys up with the sound.
struct NoteOverlay: View {
    let plot: CGRect
    let keys: Metrics.Keys

    var body: some View {
        Canvas { c, _ in
            let upwards = keys == .beside
            let semitone = (upwards ? plot.height : plot.width) / (FrequencyAxis.octaves * 12)

            /// How far along the axis a note is, in points, kept within the picture.
            func along(_ note: Double) -> CGFloat {
                let f = min(max(FrequencyAxis.position(Tuning.frequency(note)), 0), 1)
                return upwards ? plot.maxY - plot.height * f : plot.minX + plot.width * f
            }
            /// From one note to another along the axis, and from the picture's edge (0) outwards to the
            /// far end of the keys (1) across it.
            func key(_ a: Double, _ b: Double, to length: CGFloat) -> CGRect {
                let p = along(a), q = along(b), l = length * Metrics.keyLength
                return upwards ? CGRect(x: plot.minX - l, y: min(p, q), width: l, height: abs(q - p))
                    : CGRect(x: min(p, q), y: plot.maxY, width: abs(q - p), height: l)
            }
            func across(_ a: Double, _ b: Double) -> CGRect {
                let p = along(a), q = along(b)
                return upwards ? CGRect(x: plot.minX, y: min(p, q), width: plot.width, height: abs(q - p))
                    : CGRect(x: min(p, q), y: plot.minY, width: abs(q - p), height: plot.height)
            }

            // Stripes thinner than this would only be a haze.
            if semitone >= 4 {
                for n in Tuning.onAxis where !Tuning.isBlackKey(n) {
                    c.fill(Path(across(Double(n) - 0.5, Double(n) + 0.5)), with: .color(.white.opacity(0.05)))
                }
            }
            for n in Tuning.onAxis where Tuning.step(n) == 0 {
                let p = along(Double(n) - 0.5)
                c.stroke(Path {
                    $0.move(to: upwards ? CGPoint(x: plot.minX, y: p) : CGPoint(x: p, y: plot.minY))
                    $0.addLine(to: upwards ? CGPoint(x: plot.maxX, y: p) : CGPoint(x: p, y: plot.maxY))
                }, with: .color(.white.opacity(0.28)), lineWidth: 1)
            }

            // The keys. A white key reaches under half of each black key beside it. Those beyond a real piano are dim.
            func isReal(_ n: Int) -> Bool { Tuning.piano.contains(n) }
            for n in Tuning.onAxis where !Tuning.isBlackKey(n) {
                let low = Double(n) - (Tuning.isBlackKey(n - 1) ? 1 : 0.5), high = Double(n) + (Tuning.isBlackKey(n + 1) ? 1 : 0.5)
                let r = key(low, high, to: 1).insetBy(dx: upwards ? 0 : 0.4, dy: upwards ? 0.4 : 0)
                c.fill(Path(r), with: .color(n == 69 ? Theme.setting : Color(white: isReal(n) ? 0.80 : 0.34)))
            }
            for n in Tuning.onAxis where Tuning.isBlackKey(n) {
                c.fill(Path(key(Double(n) - 0.5, Double(n) + 0.5, to: 0.55)), with: .color(Color(white: isReal(n) ? 0.07 : 0.13)))
            }
            for n in Tuning.onAxis where Tuning.step(n) == 0 && isReal(n) {
                let p = along(Double(n) + 0.25), l = Metrics.keyLength * (upwards ? 0.7 : 0.78)
                if semitone < 6 {        // the keys are too fine to write on, so clear a space
                    c.fill(Path(roundedRect: CGRect(x: (upwards ? plot.minX - l : p) - 7, y: (upwards ? p : plot.maxY + l) - 5, width: 14, height: 10), cornerRadius: 2),
                           with: .color(Color(white: 0.80)))
                }
                c.draw(Text(noteName(Tuning.frequency(Double(n)))).font(.system(size: 8, weight: .semibold)).foregroundStyle(Color(white: 0.1)),
                       at: upwards ? CGPoint(x: plot.minX - l, y: p) : CGPoint(x: p, y: plot.maxY + l), anchor: .center)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
