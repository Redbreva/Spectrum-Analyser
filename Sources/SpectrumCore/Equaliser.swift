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

    /// The engine's filters: one at every slider, one halfway between each pair, and one beyond
    /// each end where there is room. With filters only at the sliders the response sags in the gaps
    /// and bulges at the ends.
    public var filterFrequencies: [Double] {
        let f = frequencies
        let below = f[0] / sqrt(f[1] / f[0])
        let between = zip(f, f.dropFirst()).flatMap { [$0, sqrt($0 * $1)] }
        return [below] + between + [f.last!] + (hasFilterAbove ? [20000] : [])
    }
    /// 31 bands already reach the top of the range.
    var hasFilterAbove: Bool { self == .ten }

    /// Filter width, chosen so that level sliders give a level line. EqualiserFit corrects for the
    /// overlap.
    public var q: Double { self == .ten ? 1.4 : 4 }

    /// Where this layout's filters sit in the engine, which keeps both layouts loaded.
    public var firstFilter: Int { self == .ten ? 0 : Self.ten.filterFrequencies.count }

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
/// This happens in two steps. First `blend` decides how loud each band should be: a slider that is
/// raised also lifts its neighbours, as on a hardware graphic equaliser. Then, because the filters
/// themselves overlap, the fitter solves for the gains that make the combined response pass
/// through those levels rather than well beyond them.
public struct EqualiserFit: Sendable {
    public static let range: ClosedRange<Double> = -12...12
    public static let filterLimit = 24.0

    public let layout: BandLayout
    public let sampleRate: Double
    /// The level the response passes through at each slider, in dB.
    public let targets: [Double]
    /// One gain per filter in layout.filterFrequencies, in dB.
    public let filterGains: [Double]

    public init(layout: BandLayout, sliders: [Double], sampleRate: Double) {
        self.layout = layout
        self.sampleRate = sampleRate
        precondition(sliders.count == layout.rawValue)
        let f = layout.filterFrequencies
        targets = Self.blend(sliders)
        // Beyond the ends, carry on at the level of the last slider.
        let wanted = [targets[0]] + Self.withMidpoints(targets) + (layout.hasFilterAbove ? [targets.last!] : [])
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
                    ? wanted[i] - Self.response(at: f[i], layout: layout, gains: gains, sampleRate: sampleRate) : 0
            }
            for i in f.indices {
                var step = 0.0
                for j in f.indices { step += inverse[i][j] * error[j] }
                gains[i] = min(max(gains[i] + step, -Self.filterLimit), Self.filterLimit)
            }
        }
        filterGains = gains.map { abs($0) < 0.005 ? 0 : $0 }
    }

    /// How far a slider reaches: half its value at the next band, a tenth at the one after.
    static let reach = [0.5, 0.1]

    /// The level wanted at each band once neighbours are taken into account.
    ///
    /// A slider at 0 adds nothing of its own, so the sound there follows its neighbours: between two
    /// raised sliders it stays up instead of dropping into a notch. Half from each side is exactly
    /// the straight line between them, so level or evenly sloping sliders are not altered at all.
    static func blend(_ sliders: [Double]) -> [Double] {
        sliders.indices.map { i in
            // The strongest pull from each side, boosts and cuts counted separately.
            var pull = 0.0
            for side in [-1, 1] {
                var boost = 0.0, cut = 0.0
                for (k, share) in reach.enumerated() {
                    let j = i + side * (k + 1)
                    guard sliders.indices.contains(j) else { break }
                    boost = max(boost, sliders[j] * share)
                    cut = max(cut, -sliders[j] * share)
                }
                pull += boost - cut
            }
            let own = sliders[i]
            if own * pull >= 0 { return abs(own) > abs(pull) ? own : pull }     // same way: the larger wins
            // Set against its neighbours, a slider works from their level, and still reaches its full
            // value at the end of its travel.
            return pull + own * (1 + abs(pull) / range.upperBound)
        }
    }

    /// Adds the level halfway between each pair, on a smooth line that never rises above or dips
    /// below the two it joins (a monotone cubic).
    static func withMidpoints(_ t: [Double]) -> [Double] {
        var slope = [Double](repeating: 0, count: t.count)
        for i in 1..<(t.count - 1) {
            let a = t[i] - t[i - 1], b = t[i + 1] - t[i]
            slope[i] = a * b > 0 ? 2 * a * b / (a + b) : 0
        }
        var out = [t[0]]
        for i in 1..<t.count {
            let middle: Double = (t[i - 1] + t[i]) / 2
            let bend: Double = (slope[i - 1] - slope[i]) / 8
            out.append(middle + bend)
            out.append(t[i])
        }
        return out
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
        for (centre, gain) in zip(layout.filterFrequencies, gains) where gain != 0 {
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
        let f = layout.filterFrequencies, probe = 6.0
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

/// Equal temperament at concert pitch: A4 is 440 Hz and every semitone is the same step. Notes are
/// numbered as in MIDI, so middle C (C4) is 60 and A4 is 69.
public enum Tuning {
    public static let piano = 21...108                       // A0 to C8
    /// Every note with any part of its range on the frequency axis.
    public static let onAxis = Int(note(at: FrequencyAxis.low).rounded())...Int(note(at: FrequencyAxis.high).rounded())

    public static func frequency(_ note: Double) -> Double { 440 * pow(2, (note - 69) / 12) }
    public static func note(at frequency: Double) -> Double { 69 + 12 * log2(frequency / 440) }
    /// 0 for C up to 11 for B.
    public static func step(_ note: Int) -> Int { ((note % 12) + 12) % 12 }
    public static func isBlackKey(_ note: Int) -> Bool { [1, 3, 6, 8, 10].contains(step(note)) }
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
