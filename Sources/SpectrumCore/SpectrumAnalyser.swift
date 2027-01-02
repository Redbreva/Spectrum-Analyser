import Accelerate
import CAudioEngine
import Foundation

/// Measures how much sound there is at each frequency, from the engine's recent history.
///
/// One FFT size cannot serve the whole range: long ones separate bass notes but smear drums, short
/// ones do the opposite. Three run side by side and each takes the range it is best at, blending
/// over half an octave. Levels are in dBFS: a full-scale sine wave reads 0.
///
/// The bars want the newest sound, so every FFT ends now. A picture of the last few seconds wants the
/// low and high parts of one drum beat side by side instead, so there they can share the same middle.
public final class SpectrumAnalyser {
    /// A set of frequency ranges to measure.
    public struct Bands: Sendable {
        public let low: [Double], centre: [Double], high: [Double]
        public var count: Int { centre.count }

        /// Side-by-side bands, a whole number to the octave, lined up with the ISO centres.
        public static func perOctave(_ n: Int) -> Bands {
            // 1 kHz is always a centre for 1 and 3 to the octave; finer sets divide those bands up.
            let step = 1 / Double(n)
            let divide = max(1, n / 3)
            let first = n == 1 ? -5.5 : -17.5 / 3
            let count = n == 1 ? 10 : 31 * divide
            let edges = (0...count).map { 1000 * pow(2, first + Double($0) * step) }
            return Bands(low: Array(edges.dropLast()),
                         centre: (0..<count).map { sqrt(edges[$0] * edges[$0 + 1]) },
                         high: Array(edges.dropFirst()))
        }

        /// One band to a note, each reaching halfway to its neighbours. The two at the ends stop with the axis.
        public static let notes: Bands = {
            let n = Tuning.onAxis.map(Double.init)
            return Bands(low: n.map { max(FrequencyAxis.low, Tuning.frequency($0 - 0.5)) },
                         centre: n.map(Tuning.frequency),
                         high: n.map { min(FrequencyAxis.high, Tuning.frequency($0 + 0.5)) })
        }()

        /// Closely spaced, overlapping bands, for a smooth line.
        public static func curve(points: Int, width: Double = 1.0 / 12) -> Bands {
            let c = FrequencyAxis.points(points)
            let half = pow(2, width / 2)
            return Bands(low: c.map { $0 / half }, centre: c, high: c.map { $0 * half })
        }
    }

    private final class Stage {
        let size: Int
        let setup: vDSP_DFT_Setup
        var window: [Float]
        let scale: Float
        var re: [Float], im: [Float], outRe: [Float], outIm: [Float]
        /// Running total of power, so that any band is one subtraction. Double, to keep the quiet end exact.
        /// For both channels together, or the left one when they are kept apart.
        var cumulative: [Double]
        var rightCumulative: [Double]

        init(size: Int) {
            self.size = size
            setup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .FORWARD)!
            window = [Float](repeating: 0, count: size)
            vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_DENORM))
            var sum: Float = 0
            vDSP_svesq(window, 1, &sum, vDSP_Length(size))
            // Left and right go through one complex transform as real and imaginary parts:
            // |Z[k]|^2 + |Z[-k]|^2 = 2(|L|^2 + |R|^2). Averaged, and scaled so a sine of amplitude 1 totals 1.
            scale = 4 / (Float(size) * sum) / 4
            re = window; im = window; outRe = window; outIm = window
            cumulative = [Double](repeating: 0, count: size / 2 + 1)
            rightCumulative = cumulative
        }
        deinit { vDSP_DFT_DestroySetup(setup) }

        func run(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>, apart: Bool) {
            let n = vDSP_Length(size)
            vDSP_vmul(left, 1, window, 1, &re, 1, n)
            vDSP_vmul(right, 1, window, 1, &im, 1, n)
            vDSP_DFT_Execute(setup, re, im, &outRe, &outIm)
            var total = 0.0
            if apart {
                // 2L[k] = Z[k] + conj Z[-k] and 2iR[k] = Z[k] - conj Z[-k]. Their average is the total for both below.
                var totalRight = 0.0
                for k in 0..<(size / 2) {
                    let m = k == 0 ? 0 : size - k
                    let a = outRe[k] + outRe[m], b = outIm[k] - outIm[m], c = outRe[k] - outRe[m], d = outIm[k] + outIm[m]
                    total += Double((a * a + b * b) * scale)
                    totalRight += Double((c * c + d * d) * scale)
                    cumulative[k + 1] = total
                    rightCumulative[k + 1] = totalRight
                }
                return
            }
            for k in 0..<(size / 2) {
                let m = k == 0 ? 0 : size - k
                let p = outRe[k] * outRe[k] + outIm[k] * outIm[k] + outRe[m] * outRe[m] + outIm[m] * outIm[m]
                total += Double(p * scale)
                cumulative[k + 1] = total
            }
        }

        /// Power between two frequencies. Bin k covers k-0.5 to k+0.5.
        func power(_ low: Double, _ high: Double, _ rate: Double, ofRight: Bool) -> Double {
            let a = low * Double(size) / rate + 0.5, b = high * Double(size) / rate + 0.5
            return max(0, ofRight ? at(b, rightCumulative) - at(a, rightCumulative) : at(b, cumulative) - at(a, cumulative))
        }
        private func at(_ x: Double, _ sums: [Double]) -> Double {
            let p = min(max(x, 0), Double(size / 2) - 0.001)
            let i = Int(p)
            return sums[i] + (sums[i + 1] - sums[i]) * (p - Double(i))
        }
    }

    public static let floorDB: Float = -120
    private var stages: [Stage] = []
    private var rate = 0.0
    private var left: [Float] = [], right: [Float] = []
    private let sizes: [Int], sharesMiddle: Bool
    // Where one FFT hands over to the next.
    private let handover: [Double]

    /// Sizes are for 44.1 and 48 kHz, longest first, with the frequencies where each hands over to the next.
    public init(sizes: [Int] = [16384, 4096, 2048], handover: [Double] = [250, 2000], sharesMiddle: Bool = false) {
        precondition(!sizes.isEmpty && handover.count == sizes.count - 1)
        self.sizes = sizes; self.handover = handover; self.sharesMiddle = sharesMiddle
    }

    /// For the waterfall: shorter readings, so that beats stay separate, lined up with each other.
    /// 171, 85, 43 and 21 ms at 48 kHz, so the picture runs 85 ms behind the sound.
    public static func forWaterfall() -> SpectrumAnalyser {
        SpectrumAnalyser(sizes: [8192, 4096, 2048, 1024], handover: [200, 1000, 4000], sharesMiddle: true)
    }

    private var isApart = false

    /// Takes a fresh look at the newest sound. Call once per picture, then measure any bands. With apart, the
    /// left and right channels are kept separate; otherwise their average power is measured.
    public func capture(_ engine: OpaquePointer, _ which: eq_history, apart: Bool = false) {
        isApart = apart
        let r = eq_sample_rate(engine)
        if r != rate {
            rate = r
            // The same length of time at every sample rate: as standard, 341, 85 and 43 ms at 48 kHz.
            let up = r > 150_000 ? 4 : r > 70_000 ? 2 : 1
            stages = sizes.map { Stage(size: $0 * up) }
            left = [Float](repeating: 0, count: stages[0].size)
            right = left
        }
        let n = left.count
        eq_read_history(engine, which, &left, &right, Int32(n))
        left.withUnsafeBufferPointer { l in
            right.withUnsafeBufferPointer { r in
                for s in stages {
                    let start = sharesMiddle ? (n - s.size) / 2 : n - s.size
                    s.run(l.baseAddress! + start, r.baseAddress! + start, apart: apart)
                }
            }
        }
    }

    /// Levels in dBFS for the sound last captured. If the channels were kept apart, all of the left one's
    /// bands come first and then all of the right one's.
    public func measure(_ bands: Bands, into out: inout [Float]) {
        let count = bands.count * (isApart ? 2 : 1)
        if out.count != count { out = [Float](repeating: Self.floorDB, count: count) }
        guard !stages.isEmpty else { return }
        for i in 0..<bands.count {
            let lo = bands.low[i], hi = min(bands.high[i], rate / 2), c = bands.centre[i]
            for side in 0..<(isApart ? 2 : 1) {
                let at = i + side * bands.count
                guard lo < rate / 2 else { out[at] = Self.floorDB; continue }
                var p = 0.0
                for s in stages.indices {
                    let w = weight(s, c)
                    if w > 0 { p += w * stages[s].power(lo, hi, rate, ofRight: side == 1) }
                }
                out[at] = max(Self.floorDB, Float(10 * log10(p + 1e-13)))
            }
        }
    }

    private func weight(_ stage: Int, _ f: Double) -> Double {
        func after(_ h: Double) -> Double { min(max(log2(f / h) * 2 + 0.5, 0), 1) }
        let up = stage == 0 ? 1 : after(handover[stage - 1])
        let down = stage == handover.count ? 0 : after(handover[stage])
        return up * (1 - down)
    }
}

/// How a meter moves: up at once, down at a steady rate, with a marker left at the recent peak.
public struct Ballistics {
    public var fall: Float            // dB per second
    public var hold: Double = 0.9     // seconds
    public private(set) var level: [Float] = []
    public private(set) var peak: [Float] = []
    private var age: [Double] = []

    public init(fall: Float) { self.fall = fall }

    public mutating func update(_ new: [Float], dt: Double) {
        if level.count != new.count {
            level = new; peak = new; age = [Double](repeating: 0, count: new.count)
            return
        }
        // Rises are smoothed over about 12 ms, enough to stop flicker without lagging the beat.
        let rise = Float(1 - exp(-dt / 0.012)), drop = fall * Float(dt)
        for i in new.indices {
            level[i] = new[i] > level[i] ? level[i] + (new[i] - level[i]) * rise : max(new[i], level[i] - drop)
            if level[i] >= peak[i] { peak[i] = level[i]; age[i] = 0 } else {
                age[i] += dt
                if age[i] > hold { peak[i] = max(level[i], peak[i] - 22 * Float(dt)) }
            }
        }
    }
}
