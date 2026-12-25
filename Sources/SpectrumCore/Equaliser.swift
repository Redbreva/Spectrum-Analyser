import Foundation

/// The two slider layouts, both on the standard ISO centre frequencies.
public enum BandLayout: Int, CaseIterable, Codable, Sendable {
    case ten = 10
    case thirtyOne = 31

    public var frequencies: [Double] {
        switch self {
        case .ten: return [31.5, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
        case .thirtyOne: return [20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160, 200, 250, 315, 400, 500, 630, 800,
                                 1000, 1250, 1600, 2000, 2500, 3150, 4000, 5000, 6300, 8000, 10000, 12500, 16000, 20000]
        }
    }

    /// Filter width: a little over an octave, or a third of one, so the response stays smooth
    /// between sliders. EqualiserFit corrects for the overlap.
    public var q: Double { self == .ten ? 1.1 : 3.5 }

    /// Where this layout's filters sit in the engine, which keeps both layouts loaded.
    public var firstFilter: Int { self == .ten ? 0 : 10 }

    public var title: String { "\(rawValue) bands" }
}

/// The response of one peaking filter (RBJ cookbook), worked out exactly as the engine does it.
public enum PeakingFilter {
    public static func responseDB(at f: Double, centre: Double, q: Double, gainDB: Double, sampleRate: Double) -> Double {
        if gainDB == 0 || centre >= sampleRate * 0.47 { return 0 }
        let a = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * centre / sampleRate
        let alpha = sin(w0) * sinh(asinh(1 / (2 * q)) * w0 / sin(w0))   // keeps its width near the top
        let c0 = cos(w0)
        let w = 2 * Double.pi * min(f, sampleRate * 0.499) / sampleRate
        func power(_ b0: Double, _ b1: Double, _ b2: Double) -> Double {
            let re = b0 + b1 * cos(w) + b2 * cos(2 * w)
            let im = b1 * sin(w) + b2 * sin(2 * w)
            return re * re + im * im
        }
        let num = power(1 + alpha * a, -2 * c0, 1 - alpha * a)
        let den = power(1 + alpha / a, -2 * c0, 1 - alpha / a)
        return 10 * log10(max(num, 1e-30) / max(den, 1e-30))
    }
}

/// Turns slider positions into filter gains.
///
/// Neighbouring filters overlap, so sending the slider values straight to the filters would give
/// far more boost than the sliders show. The fitter solves for the gains that make the combined
/// response pass through every slider.
public struct EqualiserFit: Sendable {
    public static let range: ClosedRange<Double> = -12...12
    public static let filterLimit = 24.0

    public let layout: BandLayout
    public let sampleRate: Double
    /// One gain per band, in dB, for the engine's filters.
    public let filterGains: [Double]

    public init(layout: BandLayout, sliders: [Double], sampleRate: Double) {
        self.layout = layout
        self.sampleRate = sampleRate
        let f = layout.frequencies
        precondition(sliders.count == f.count)
        guard sliders.contains(where: { $0 != 0 }) else {
            filterGains = [Double](repeating: 0, count: f.count)
            return
        }
        let inverse = Self.inverseInteraction(layout, sampleRate)
        var gains = [Double](repeating: 0, count: f.count)
        for _ in 0..<6 {
            var error = [Double](repeating: 0, count: f.count)
            for i in f.indices {
                error[i] = f[i] < sampleRate * 0.47
                    ? sliders[i] - Self.response(at: f[i], layout: layout, gains: gains, sampleRate: sampleRate) : 0
            }
            for i in f.indices {
                var step = 0.0
                for j in f.indices { step += inverse[i][j] * error[j] }
                gains[i] = min(max(gains[i] + step, -Self.filterLimit), Self.filterLimit)
            }
        }
        filterGains = gains.map { abs($0) < 0.005 ? 0 : $0 }
    }

    /// The equaliser's combined response in dB at one frequency.
    public func responseDB(at frequency: Double) -> Double {
        Self.response(at: frequency, layout: layout, gains: filterGains, sampleRate: sampleRate)
    }

    /// The highest point of the response, never below 0 dB.
    public var peakDB: Double {
        guard filterGains.contains(where: { $0 != 0 }) else { return 0 }
        return FrequencyAxis.points(240).reduce(0) { max($0, responseDB(at: $1)) }
    }

    static func response(at f: Double, layout: BandLayout, gains: [Double], sampleRate: Double) -> Double {
        var sum = 0.0
        for (centre, gain) in zip(layout.frequencies, gains) where gain != 0 {
            sum += PeakingFilter.responseDB(at: f, centre: centre, q: layout.q, gainDB: gain, sampleRate: sampleRate)
        }
        return sum
    }

    // How much each filter leaks into each band, inverted. Depends only on layout and sample rate.
    private struct Key: Hashable { let layout: BandLayout; let rate: Double }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [Key: [[Double]]] = [:]

    private static func inverseInteraction(_ layout: BandLayout, _ rate: Double) -> [[Double]] {
        lock.lock(); defer { lock.unlock() }
        let key = Key(layout: layout, rate: rate)
        if let known = cache[key] { return known }
        let f = layout.frequencies, probe = 6.0
        var m = f.indices.map { i in
            f.indices.map { j -> Double in
                if f[i] >= rate * 0.47 || f[j] >= rate * 0.47 { return i == j ? 1 : 0 }
                return PeakingFilter.responseDB(at: f[i], centre: f[j], q: layout.q, gainDB: probe, sampleRate: rate) / probe
            }
        }
        // Gauss-Jordan with partial pivoting.
        let n = f.count
        var inv = (0..<n).map { i in (0..<n).map { $0 == i ? 1.0 : 0.0 } }
        for c in 0..<n {
            let p = (c..<n).max { abs(m[$0][c]) < abs(m[$1][c]) }!
            m.swapAt(c, p); inv.swapAt(c, p)
            let d = m[c][c]
            for k in 0..<n { m[c][k] /= d; inv[c][k] /= d }
            for r in 0..<n where r != c {
                let factor = m[r][c]
                if factor == 0 { continue }
                for k in 0..<n { m[r][k] -= factor * m[c][k]; inv[r][k] -= factor * inv[c][k] }
            }
        }
        cache[key] = inv
        return inv
    }
}

/// The horizontal axis shared by the spectrum and the sliders: 20 Hz to 20 kHz, a little beyond
/// at each end so the outer third-octave bands fit, with every octave the same width.
public enum FrequencyAxis {
    public static let low = 1000 * pow(2.0, -17.5 / 3)      // 17.5 Hz
    public static let high = 1000 * pow(2.0, 13.5 / 3)      // 22.6 kHz
    public static let octaves = log2(high / low)

    public static func position(_ f: Double) -> Double { log2(f / low) / octaves }
    public static func frequency(at position: Double) -> Double { low * pow(2, position * octaves) }
    public static func points(_ count: Int) -> [Double] {
        (0..<count).map { frequency(at: Double($0) / Double(count - 1)) }
    }
}

public struct Preset: Codable, Identifiable, Hashable, Sendable {
    public var name: String
    public var layout: BandLayout
    public var gains: [Double]
    public var id: String { name }

    public init(name: String, layout: BandLayout, gains: [Double]) {
        self.name = name
        self.layout = layout
        self.gains = gains
    }

    /// The preset's gains for either layout.
    public func gains(for target: BandLayout) -> [Double] {
        Self.convert(gains, from: layout, to: target)
    }

    /// Moves a set of slider positions to another layout, keeping its shape.
    public static func convert(_ gains: [Double], from: BandLayout, to: BandLayout) -> [Double] {
        if from == to { return gains }
        let x = from.frequencies.map(log2)
        return to.frequencies.map { f in
            let p = log2(f)
            guard let hi = x.firstIndex(where: { $0 >= p }) else { return gains.last! }
            if hi == 0 { return gains[0] }
            let t = (p - x[hi - 1]) / (x[hi] - x[hi - 1])
            return ((gains[hi - 1] + (gains[hi] - gains[hi - 1]) * t) * 10).rounded() / 10
        }
    }

    public static let builtIn: [Preset] = [
        Preset(name: "Flat", layout: .ten, gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        Preset(name: "Bass Boost", layout: .ten, gains: [7, 6, 4.5, 2, 0, 0, 0, 0, 0, 0]),
        Preset(name: "Bass Cut", layout: .ten, gains: [-9, -7, -4.5, -2, 0, 0, 0, 0, 0, 0]),
        Preset(name: "Treble Boost", layout: .ten, gains: [0, 0, 0, 0, 0, 0, 1.5, 3.5, 5.5, 6.5]),
        Preset(name: "Treble Cut", layout: .ten, gains: [0, 0, 0, 0, 0, 0, -1.5, -3.5, -6, -8]),
        Preset(name: "Laptop Speakers", layout: .ten, gains: [-6, -2, 4, 3.5, 1, -1, -1, 1.5, 2, 1]),
        Preset(name: "Loudness", layout: .ten, gains: [6, 5, 2.5, 0, -1, -1, 0, 1.5, 4, 5]),
        Preset(name: "Vocal Clarity", layout: .ten, gains: [-4, -3, -2, -1, 0.5, 2, 3.5, 3, 1, 0]),
        Preset(name: "Rock", layout: .ten, gains: [4.5, 3.5, 2, 0, -1.5, -1, 1, 2.5, 3.5, 3.5]),
        Preset(name: "Pop", layout: .ten, gains: [-1, 0.5, 2, 2.5, 1.5, 0.5, 1, 2, 2.5, 2]),
        Preset(name: "Jazz", layout: .ten, gains: [3, 2, 1, 1.5, -1, -1, 0, 1, 2, 3]),
        Preset(name: "Classical", layout: .ten, gains: [3, 2.5, 1.5, 0.5, 0, 0, 0, 1, 2, 2.5]),
        Preset(name: "Electronic", layout: .ten, gains: [5.5, 5, 1.5, 0, -2, 1, 0, 1, 3.5, 4.5]),
        Preset(name: "Late Night", layout: .ten, gains: [-8, -6, -3, 0, 1.5, 2.5, 2, 0.5, -2, -4]),
    ]
}
