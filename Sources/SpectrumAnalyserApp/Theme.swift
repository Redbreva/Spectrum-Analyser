import SwiftUI

/// Blue is the sound, amber is your settings, and grey is the sound as it arrived.
enum Theme {
    static let window = Color(red: 0.082, green: 0.086, blue: 0.098)
    static let panel = Color(red: 0.055, green: 0.063, blue: 0.078)
    static let edge = Color.white.opacity(0.08)
    static let grid = Color.white.opacity(0.07)
    static let gridStrong = Color.white.opacity(0.18)
    static let ink = Color(red: 0.93, green: 0.93, blue: 0.91)
    static let inkSecond = Color(red: 0.70, green: 0.70, blue: 0.67)
    static let inkThird = Color(red: 0.56, green: 0.56, blue: 0.54)
    static let sound = Color(red: 0.40, green: 0.655, blue: 0.937)
    static let original = Color(red: 0.78, green: 0.77, blue: 0.74)
    static let setting = Color(red: 0.91, green: 0.62, blue: 0.20)
    static let warning = Color(red: 0.95, green: 0.42, blue: 0.36)
    static let label = Font.system(size: 10.5).monospacedDigit()
}

func shortFrequency(_ f: Double) -> String {
    f >= 1000 ? (f / 1000).formatted(.number.precision(.fractionLength(0...2))) + "k" : f.formatted(.number.precision(.fractionLength(0...1)))
}
func signedDB(_ v: Double) -> String {
    v == 0 ? "0" : (v > 0 ? "+" : "−") + String(format: "%.1f", abs(v))
}

/// The nearest musical note, with A4 at 440 Hz.
func noteName(_ f: Double) -> String {
    let n = Int((69 + 12 * log2(f / 440)).rounded())
    let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
    return names[((n % 12) + 12) % 12] + "\(Int((Double(n) / 12).rounded(.down)) - 1)"
}
