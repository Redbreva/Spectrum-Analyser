import AppKit
import SwiftUI
import simd

/// Colour schemes for the bars, level meters and waterfall. Most colour by height: on the meters against full
/// scale, and on the bars against the loudest bars lately (see LiveDisplay.colourTop). Rainbow
/// colours each bar by its pitch instead. On the waterfall every scheme starts from dark for quiet.
enum BarColours: String, CaseIterable, Codable {
    case blue, traffic, led, fire, aurora, synthwave, rainbow, phosphor

    var title: String {
        switch self {
        case .blue: return "Blue"
        case .traffic: return "Green, Amber, Red"
        case .led: return "Hi-Fi LEDs"
        case .fire: return "Fire"
        case .aurora: return "Aurora"
        case .synthwave: return "Synthwave"
        case .rainbow: return "Rainbow"
        case .phosphor: return "Phosphor"
        }
    }

    var isByPitch: Bool { self == .rainbow }

    /// Colours from the bottom of the scale (0) to the top (1). On the meters the top is 0 dB and the
    /// bottom −80, so 0.75 is −20 dB. Two stops in the same place make a hard edge.
    private var stops: [(Float, UInt32)] {
        switch self {
        case .blue: return [(0, 0x1C5297), (0.4, 0x2C6FC9), (1, 0x7DB8FA)]
        case .traffic: return [(0, 0x0E6B34), (0.35, 0x1FA64A), (0.55, 0x6CC43A), (0.68, 0xE8C22E), (0.78, 0xF79A1E), (0.90, 0xEE3B2B), (1, 0xFF2A2A)]
        case .led: return [(0, 0x22C55E), (0.70, 0x22C55E), (0.70, 0xFFB020), (0.85, 0xFFB020), (0.85, 0xFF3B30), (1, 0xFF3B30)]
        case .fire: return [(0, 0x5A0E12), (0.3, 0xB3201A), (0.55, 0xF0601C), (0.78, 0xFFB52E), (1, 0xFFF3C4)]
        case .aurora: return [(0, 0x0D5C63), (0.35, 0x18B58F), (0.55, 0x5BE08A), (0.75, 0x7B8CFF), (1, 0xD66BFF)]
        case .synthwave: return [(0, 0x3B1C8C), (0.35, 0x8A2BE2), (0.6, 0xF72BA0), (0.8, 0xFF7A59), (1, 0xFFD166)]
        case .rainbow: return [(0, 0xFF4D4D), (0.17, 0xFF9F2E), (0.33, 0xF2D93B), (0.5, 0x45D168), (0.67, 0x2FC4E0), (0.83, 0x5B7CFF), (1, 0xC65BFF)]
        case .phosphor: return [(0, 0x0C5A4C), (0.5, 0x1FBF9A), (1, 0xA8FFE4)]
        }
    }

    func colour(at t: Float) -> SIMD4<Float> {
        func rgb(_ h: UInt32) -> SIMD4<Float> {
            [Float(h >> 16 & 255) / 255, Float(h >> 8 & 255) / 255, Float(h & 255) / 255, 1]
        }
        let s = stops
        guard let hi = s.firstIndex(where: { $0.0 > t }) else { return rgb(s.last!.1) }
        if hi == 0 { return rgb(s[0].1) }
        let f = (t - s[hi - 1].0) / (s[hi].0 - s[hi - 1].0)
        return simd_mix(rgb(s[hi - 1].1), rgb(s[hi].1), SIMD4(repeating: f))
    }

    /// The marker left at a recent peak: the bar's own colour there, made paler.
    func peak(at t: Float) -> SIMD4<Float> {
        simd_mix(colour(at: t), [1, 1, 1, 1], SIMD4(repeating: 0.55))
    }

    static let tableSize = 128
    /// The scheme as a look-up table for the graphics processor.
    var table: [SIMD4<Float>] { (0..<Self.tableSize).map { colour(at: Float($0) / Float(Self.tableSize - 1)) } }

    var gradient: Gradient { Self.gradient { colour(at: $0) } }

    private static func gradient(_ colour: (Float) -> SIMD4<Float>) -> Gradient {
        Gradient(stops: (0...40).map { i in
            let c = colour(Float(i) / 40)
            return .init(color: Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z)), location: Double(i) / 40)
        })
    }

    // MARK: Waterfall

    /// Quiet parts of the waterfall fade into the panel behind it.
    static let quiet = SIMD4<Float>(0.055, 0.063, 0.078, 1)

    /// Loudness runs from 0, the quietest that shows, to 1, the loudest lately. Only Rainbow uses the pitch.
    func waterfall(loudness t: Float, pitch: Float) -> SIMD4<Float> {
        func ease(_ a: Float, _ b: Float) -> Float { let x = min(max((t - a) / (b - a), 0), 1); return x * x * (3 - 2 * x) }
        func mix(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ x: Float) -> SIMD4<Float> { simd_mix(a, b, SIMD4(repeating: x)) }
        let lit = mix(Self.quiet, colour(at: isByPitch ? pitch : t), ease(0, 0.65))
        // Blue is the only scheme that hardly changes towards the top, and Rainbow has no top colour at all.
        return self == .blue || isByPitch ? mix(lit, [0.93, 0.97, 1, 1], 0.8 * ease(0.65, 1)) : lit
    }

    static let pitchSteps = 64
    /// As a picture for the graphics processor to look up: loudness across, pitch down.
    var waterfallTable: [SIMD4<Float>] {
        (0..<Self.pitchSteps).flatMap { p in
            (0..<Self.tableSize).map { waterfall(loudness: Float($0) / Float(Self.tableSize - 1), pitch: Float(p) / Float(Self.pitchSteps - 1)) }
        }
    }

    var waterfallGradient: Gradient { Self.gradient { waterfall(loudness: $0, pitch: 0.62) } }

    /// A small sample for menus.
    var swatch: NSImage {
        NSImage(size: NSSize(width: 34, height: 12), flipped: false) { r in
            NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).addClip()
            for x in 0..<34 {
                let c = colour(at: Float(x) / 33)
                NSColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1).setFill()
                NSRect(x: x, y: 0, width: 1, height: 12).fill()
            }
            return true
        }
    }
}
