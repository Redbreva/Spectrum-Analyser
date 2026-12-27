import CAudioEngine
import XCTest
@testable import SpectrumCore

final class EngineTests: XCTestCase {
    private func engine(_ rate: Double = 48000) -> OpaquePointer {
        let e = eq_create()!
        for l in BandLayout.allCases {
            for (i, f) in l.filterFrequencies.enumerated() { eq_define_filter(e, Int32(l.firstFilter + i), f, l.q) }
        }
        eq_set_output_enabled(e, true)
        eq_prepare(e, rate)
        return e
    }

    private func sine(_ f: Double, _ amp: Float, _ n: Int, _ rate: Double = 48000) -> [Float] {
        (0..<n).map { amp * Float(sin(2 * .pi * f * Double($0) / rate)) }
    }

    /// Runs in uneven chunks, as a real device might.
    @discardableResult
    private func run(_ e: OpaquePointer, _ x: [Float], _ y: [Float]? = nil) -> ([Float], [Float]) {
        let y = y ?? x
        var l = [Float](repeating: 0, count: x.count), r = l, at = 0, k = 0
        let sizes = [512, 480, 1, 37, 1024]
        while at < x.count {
            let n = min(sizes[k % sizes.count], x.count - at)
            k += 1
            x.withUnsafeBufferPointer { a in y.withUnsafeBufferPointer { b in
                l.withUnsafeMutableBufferPointer { c in r.withUnsafeMutableBufferPointer { d in
                    eq_process(e, a.baseAddress! + at, b.baseAddress! + at, c.baseAddress! + at, d.baseAddress! + at, Int32(n))
                } }
            } }
            at += n
        }
        return (l, r)
    }

    private func apply(_ e: OpaquePointer, _ layout: BandLayout, _ sliders: [Double], _ rate: Double = 48000) -> EqualiserFit {
        let fit = EqualiserFit(layout: layout, sliders: sliders, sampleRate: rate)
        for (i, g) in fit.filterGains.enumerated() { eq_set_filter_gain(e, Int32(layout.firstFilter + i), Float(g)) }
        return fit
    }

    private func rms(_ x: ArraySlice<Float>) -> Double { sqrt(x.reduce(0) { $0 + Double($1) * Double($1) } / Double(x.count)) }

    func testFlatIsExact() {
        let e = engine(); defer { eq_destroy(e) }
        let x = (0..<48000).map { _ in Float.random(in: -1...1) }
        let (l, _) = run(e, x)
        let d = Int(eq_latency(e))
        for i in 2000..<x.count { XCTAssertEqual(l[i], x[i - d]) }      // bit for bit, only delayed
    }

    func testBypassIsExactAfterFade() {
        let e = engine(); defer { eq_destroy(e) }
        _ = apply(e, .ten, [12, -12, 6, 0, 3, -5, 8, 0, -9, 12])
        eq_set_preamp(e, -6)
        eq_set_bypass(e, true)
        let x = (0..<144_000).map { _ in Float.random(in: -0.9...0.9) }
        let (l, _) = run(e, x)
        let d = Int(eq_latency(e))
        // The limiter may act on the loud equalised sound during the fade: allow it to let go.
        for i in 110_000..<x.count { XCTAssertEqual(l[i], x[i - d]) }
    }

    func testResponsePassesThroughTargets() {
        for rate in [44100.0, 48000, 96000] {
            for layout in BandLayout.allCases {
                let shapes: [[Double]] = [
                    layout.frequencies.map { _ in 6 },
                    layout.frequencies.indices.map { 8 * sin(Double($0) * 0.7) },
                    layout.frequencies.indices.map { $0 == layout.rawValue / 2 ? 12 : 0 },
                    layout.frequencies.indices.map { $0 % 2 == 0 ? 12 : -12 },
                ]
                for s in shapes {
                    let fit = EqualiserFit(layout: layout, sliders: s, sampleRate: rate)
                    for (f, want) in zip(layout.frequencies, fit.targets) where f < rate * 0.45 {
                        XCTAssertEqual(fit.responseDB(at: f), want, accuracy: 0.05, "\(layout) \(rate) \(f)")
                    }
                }
            }
        }
    }

    /// Two raised sliders with one left at 0 between them make one broad hump, not two spikes.
    func testRaisedSlidersCarryAcrossAnUntouchedOne() {
        var s = [Double](repeating: 0, count: 31)
        s[14] = 11.3; s[16] = 12                                  // 500 and 800 Hz, 630 untouched
        let fit = EqualiserFit(layout: .thirtyOne, sliders: s, sampleRate: 48000)
        for f in stride(from: 500.0, through: 800, by: 5) {
            XCTAssertEqual(fit.responseDB(at: f), 11.7, accuracy: 0.8, "\(f) Hz")
        }
        XCTAssertEqual(fit.responseDB(at: 400), 5.7, accuracy: 0.3)
        XCTAssertEqual(fit.responseDB(at: 1000), 6, accuracy: 0.3)
        for f in [100.0, 200, 250, 1600, 2000, 8000] { XCTAssertEqual(fit.responseDB(at: f), 0, accuracy: 0.6, "\(f) Hz") }
        print("500/800:", BandLayout.thirtyOne.frequencies[10...20].map { "\(Int($0)):" + String(format: "%.1f", fit.responseDB(at: $0)) }.joined(separator: " "))
    }

    /// Neighbouring sliders at nearly the same height give a flat top with no sag between them.
    func testNoSagBetweenNeighbours() {
        for layout in BandLayout.allCases {
            let f = layout.frequencies
            for start in 0..<(f.count - 2) {
                var s = [Double](repeating: 0, count: f.count)
                s[start] = 11.9; s[start + 1] = 12; s[start + 2] = 11.8
                let fit = EqualiserFit(layout: layout, sliders: s, sampleRate: 48000)
                let top = (0...60).map { fit.responseDB(at: f[start] * pow(f[start + 2] / f[start], Double($0) / 60)) }
                XCTAssertGreaterThan(top.min()!, 11.7, "\(layout) from \(f[start])")
                XCTAssertLessThan(top.max()!, 12.15, "\(layout) from \(f[start])")
            }
        }
    }

    func testFittingIsQuickEnoughToDrag() {
        let s = (0..<31).map { 8 * sin(Double($0)) }
        _ = EqualiserFit(layout: .thirtyOne, sliders: s, sampleRate: 48000)
        let t = Date()
        for _ in 0..<20 {
            let fit = EqualiserFit(layout: .thirtyOne, sliders: s, sampleRate: 48000)
            _ = FrequencyAxis.points(361).map(fit.responseDB)
        }
        let ms = Date().timeIntervalSince(t) * 50
        print("One slider step takes \(String(format: "%.1f", ms)) ms")
        XCTAssertLessThan(ms, 8)
    }

    func testBlendKeepsWhatTheSlidersShow() {
        // Level and evenly sloping sliders are untouched.
        let slope = (0..<10).map { Double($0) - 4 }
        for (a, b) in zip(EqualiserFit.blend(slope), slope) { XCTAssertEqual(a, b, accuracy: 0.51) }
        XCTAssertEqual(EqualiserFit.blend([Double](repeating: 6, count: 10)), [Double](repeating: 6, count: 10))
        // Presets stay close to their sliders in both layouts.
        for p in Preset.builtIn { for l in BandLayout.allCases {
            let s = p.gains(for: l), worst = zip(EqualiserFit.blend(s), s).map { abs($0 - $1) }.max()!
            print(p.name, l.rawValue, String(format: "%.2f", worst))
            XCTAssertLessThanOrEqual(worst, 2.5, p.name)
        } }
    }

    /// Raising a slider must never lower the sound there or make it jump, and full travel is always reached.
    func testBlendIsSmoothAndNeverBackwards() {
        for near in [[12.0, 12], [-12, -12], [12, -12], [5, 0], [0, -7], [0, 0]] {
            var last: Double?
            for step in -120...120 {
                let v = EqualiserFit.blend([0, near[0], Double(step) / 10, near[1], 0])[2]
                if let last { XCTAssertGreaterThanOrEqual(v, last - 1e-9); XCTAssertLessThan(v - last, 0.25) }
                last = v
                XCTAssertLessThanOrEqual(abs(v), 12 + 1e-9)
                if step == -120 { XCTAssertEqual(v, -12, accuracy: 1e-9) }
                if step == 120 { XCTAssertEqual(v, 12, accuracy: 1e-9) }
            }
        }
    }

    /// Equal sliders should give a nearly level response, right up to the top of the range.
    func testLevelSlidersGiveLevelResponse() {
        for (layout, top, sag) in [(BandLayout.ten, 16000.0, 0.3), (.thirtyOne, 20000, 0.3)] {
            let fit = EqualiserFit(layout: layout, sliders: layout.frequencies.map { _ in 6 }, sampleRate: 48000)
            for f in FrequencyAxis.points(400) where f > layout.frequencies[0] && f < top {
                XCTAssertEqual(fit.responseDB(at: f), 6, accuracy: sag, "\(layout) \(f)")
            }
        }
    }

    /// The sound that comes out must match the curve that is drawn.
    func testMeasuredGainMatchesCurve() {
        for layout in BandLayout.allCases {
            let sliders = layout.frequencies.indices.map { 7 * cos(Double($0) * 0.5) }
            for f in [40.0, 100, 440, 1000, 3000, 9000, 15000] {
                let e = engine(); defer { eq_destroy(e) }
                let fit = apply(e, layout, sliders)
                let x = sine(f, 0.1, 96000)
                let (l, r) = run(e, x)
                let gain = 20 * log10(rms(l[48000...]) / rms(x[48000...]))
                XCTAssertEqual(gain, fit.responseDB(at: f), accuracy: 0.05)
                XCTAssertEqual(rms(r[48000...]), rms(l[48000...]), accuracy: 1e-9)
            }
        }
    }

    func testLimiterHoldsFullScale() {
        let e = engine(); defer { eq_destroy(e) }
        eq_set_preamp(e, 12)
        _ = apply(e, .ten, [Double](repeating: 12, count: 10))
        var x = (0..<96000).map { _ in Float.random(in: -1...1) }
        for i in stride(from: 5000, to: 90000, by: 7777) { x[i] = 1 }
        let (l, r) = run(e, x)
        XCTAssertLessThanOrEqual((l + r).map(abs).max()!, 1.00001)
        XCTAssertLessThan(eq_take_limiter_gain(e), 0.5)
        XCTAssertEqual(eq_take_limiter_gain(e), 1)
    }

    /// Level of one frequency in a stretch of sound, relative to amplitude 1.
    private func tone(_ f: Double, _ x: ArraySlice<Float>) -> Double {
        var re = 0.0, im = 0.0
        for (k, v) in x.enumerated() { let p = 2 * .pi * f * Double(k) / 48000; re += Double(v) * cos(p); im += Double(v) * sin(p) }
        return 20 * log10(2 * hypot(re, im) / Double(x.count))
    }

    private func autoLevelled(_ sliders: [Double]) -> OpaquePointer {
        let e = engine()
        let fit = apply(e, .ten, sliders)
        eq_set_auto_level(e, Float(fit.peakDB))
        return e
    }
    private let bassBoost = [12.0, 0, 0, 0, 0, 0, 0, 0, 0, 0]

    /// Boosting a band the music does not use must not make the rest quieter.
    func testAutoLevelLeavesSoundAloneUntilItIsNeeded() {
        let e = autoLevelled(bassBoost); defer { eq_destroy(e) }
        let x = zip(sine(1000, 0.6, 192_000), sine(31.5, 0.05, 192_000)).map { $0 + $1 }
        let (l, _) = run(e, x)
        XCTAssertEqual(tone(1000, l[144_000...]) - tone(1000, x[144_000...]), 0, accuracy: 0.05)
        XCTAssertEqual(tone(31.5, l[96_000..<192_000]) - tone(31.5, x[96_000..<192_000]), 12, accuracy: 0.1)
        XCTAssertEqual(eq_auto_reduction(e), 0)
    }

    /// When the boosted band is loud, only the excess comes off, and the limiter can then rest.
    func testAutoLevelTakesOffOnlyTheExcess() {
        let e = autoLevelled(bassBoost); defer { eq_destroy(e) }
        let x = zip(sine(1000, 0.6, 288_000), sine(31.5, 0.25, 288_000)).map { $0 + $1 }     // peaks at 1.6 once boosted
        let (l, _) = run(e, x)
        XCTAssertLessThanOrEqual(l.map(abs).max()!, 1.00001)
        XCTAssertEqual(eq_auto_reduction(e), 4.1, accuracy: 0.4)
        _ = eq_take_limiter_gain(e)
        run(e, x)
        XCTAssertGreaterThan(eq_take_limiter_gain(e), 0.97)
    }

    func testAutoLevelLetsGo() {
        let e = autoLevelled(bassBoost); defer { eq_destroy(e) }
        run(e, sine(31.5, 0.8, 96_000))
        let held = eq_auto_reduction(e)
        XCTAssertGreaterThan(held, 8)
        run(e, sine(1000, 0.3, 48000 * 4))
        XCTAssertEqual(eq_auto_reduction(e), held, accuracy: 0.01)            // waits, so quiet moments do not swell
        run(e, sine(1000, 0.3, 48000 * 12))
        XCTAssertEqual(eq_auto_reduction(e), held - 4, accuracy: 0.8)         // then eases back
        _ = apply(e, .ten, [Double](repeating: 0, count: 10))
        eq_set_auto_level(e, 0)
        run(e, sine(1000, 0.3, 48000))
        XCTAssertEqual(eq_auto_reduction(e), 0)                               // sliders down: straight back
    }

    /// A steady chord on an organ-like sound: nothing in it for the voice isolation to keep.
    private func chord(_ n: Int) -> [Float] {
        let notes = [130.81, 164.81, 196.0].map { f in (1...6).map { sine(f * Double($0), 0.12 / Float($0), n) } }.flatMap { $0 }
        return (0..<n).map { i in notes.reduce(0) { $0 + $1[i] } }
    }

    func testVocalsAtNormalLeaveSoundAlone() throws {
        let plain = engine(), e = engine()
        defer { eq_destroy(plain); eq_destroy(e) }
        try XCTSkipUnless(eq_load_vocals(e))
        let x = chord(48000)
        XCTAssertEqual(run(plain, x).0, run(e, x).0)
        XCTAssertEqual(eq_vocals_delay(e), 0)
    }

    func testOnlyVocalsTakesOutTheMusicAndLetsGo() throws {
        let e = engine(); defer { eq_destroy(e) }
        try XCTSkipUnless(eq_load_vocals(e))
        let x = chord(96000), tail = 86400..<96000
        eq_set_vocals(e, 1)
        let only = run(e, x).0
        XCTAssertLessThan(20 * log10(rms(only[tail]) / rms(x[tail])), -20)

        // The original shown beside it is the untouched sound, delayed to match.
        let late = Int((eq_vocals_delay(e) * 48000).rounded())
        XCTAssertGreaterThan(late, 0)
        var l = [Float](repeating: 0, count: 9600), r = l
        eq_read_history(e, EQ_HISTORY_INPUT, &l, &r, 9600)
        XCTAssertEqual(l, Array(x[(96000 - 9600 - late)..<(96000 - late)]))

        // Back at normal the sound is exact again, with no delay beyond the limiter's.
        eq_set_vocals(e, 0)
        let after = run(e, x).0, look = Int(eq_latency(e))
        XCTAssertEqual(eq_vocals_delay(e), 0)
        XCTAssertEqual(Array(after[tail]), Array(x[(tail.lowerBound - look)..<(tail.upperBound - look)]))
    }

    func testVocalsNeverClickWhileMoving() throws {
        let e = engine(); defer { eq_destroy(e) }
        try XCTSkipUnless(eq_load_vocals(e))
        let x = chord(24000), steepest = zip(x, x.dropFirst()).map { abs($1 - $0) }.max()!
        run(e, x)
        var last: Float?
        for amount: Float in [-1, -1, 0.5, 0, -0.3, 1, 1, 0, 0, 0, 0] {
            eq_set_vocals(e, amount)
            let y = run(e, x).0
            if let last { XCTAssertLessThan(abs(y[0] - last), steepest * 1.5 + 0.01) }
            // Between the joins in the test sound itself.
            for (a, b) in zip(y[8000...], y[8001...]) { XCTAssertLessThan(abs(b - a), steepest * 1.5 + 0.01) }
            last = y.last
        }
    }

    func testVocalsOnDisplayOnlyLeaveSoundAlone() throws {
        let plain = engine(), e = engine()
        defer { eq_destroy(plain); eq_destroy(e) }
        try XCTSkipUnless(eq_load_vocals(e))
        for x in [plain, e] { eq_set_filter_gain(x, 2, 6) }
        eq_set_vocals_shown_only(e, true)
        eq_set_vocals(e, 1)
        let x = chord(96000)
        XCTAssertEqual(run(plain, x).0, run(e, x).0)
        XCTAssertEqual(eq_vocals_delay(e), 0)

        // The display sees the music gone, beside the original from the same moment.
        var l = [Float](repeating: 0, count: 9600), r = l
        eq_read_history(e, EQ_HISTORY_OUTPUT, &l, &r, 9600)
        XCTAssertLessThan(20 * log10(rms(l[...]) / rms(x[86400...])), -20)
        eq_read_history(e, EQ_HISTORY_INPUT, &l, &r, 9600)
        eq_set_vocals_shown_only(e, false)
        run(e, x)
        let late = Int((eq_vocals_delay(e) * 48000).rounded())
        XCTAssertGreaterThan(late, 0)
        XCTAssertEqual(l, Array(x[(96000 - 9600 - late)..<(96000 - late)]))
    }

    func testVocalsNeverClickWhenChangingOver() throws {
        let e = engine(); defer { eq_destroy(e) }
        try XCTSkipUnless(eq_load_vocals(e))
        let x = chord(24000), steepest = zip(x, x.dropFirst()).map { abs($1 - $0) }.max()!
        eq_set_vocals(e, -1)
        run(e, x + x)
        for shownOnly in [true, false, true, true, false, false] {
            eq_set_vocals_shown_only(e, shownOnly)
            let y = run(e, x).0
            for (a, b) in zip(y, y.dropFirst()) { XCTAssertLessThan(abs(b - a), steepest * 1.5 + 0.01) }
        }
    }

    func testBadInputDoesNotStickInVocals() throws {
        let e = engine(); defer { eq_destroy(e) }
        try XCTSkipUnless(eq_load_vocals(e))
        eq_set_vocals(e, -1)
        run(e, [Float](repeating: .nan, count: 4800) + [Float](repeating: .infinity, count: 4800))
        XCTAssertTrue(run(e, chord(48000)).0.allSatisfy(\.isFinite))
    }

    func testListeningIsSilent() {
        let e = engine(); defer { eq_destroy(e) }
        eq_set_output_enabled(e, false)
        run(e, [Float](repeating: 0, count: 1000))
        XCTAssertFalse(eq_heard_sound(e))
        let (l, _) = run(e, sine(1000, 0.5, 9600))
        XCTAssertTrue(eq_heard_sound(e))
        XCTAssertEqual(l.map(abs).max(), 0)
    }

    func testBadInputDoesNotStick() {
        let e = engine(); defer { eq_destroy(e) }
        _ = apply(e, .thirtyOne, [Double](repeating: 5, count: 31))
        var x = sine(500, 0.2, 48000)
        x[100] = .nan; x[101] = .infinity
        let (l, _) = run(e, x)
        XCTAssertTrue(l.allSatisfy { $0.isFinite })
        XCTAssertGreaterThan(rms(l[40000...]), 0.1)
    }

    /// Moving a slider mid-note must not click: no step bigger than the waveform itself makes.
    func testSliderMovesSmoothly() {
        let e = engine(); defer { eq_destroy(e) }
        let x = sine(100, 0.2, 48000)
        run(e, x)
        _ = apply(e, .ten, [12, 12, 12, 0, 0, 0, 0, 0, 0, 0])
        let (l, _) = run(e, x)
        let step = zip(l.dropFirst(), l).map { abs($0 - $1) }.max()!
        XCTAssertLessThan(step, 0.2 * 4.2 * Float(2 * Double.pi * 100 / 48000) * 1.3)
    }

    func testCallbackRoutesTapToChosenChannels() {
        let e = engine(); defer { eq_destroy(e) }
        eq_set_output_channels(e, 2, 3)
        let n = 512
        // A mono microphone buffer first, then the stereo tap, as in a headset's aggregate device.
        let input = AudioBufferList.allocate(maximumBuffers: 2), output = AudioBufferList.allocate(maximumBuffers: 1)
        defer { free(input.unsafeMutablePointer); free(output.unsafeMutablePointer) }
        let mic = UnsafeMutablePointer<Float>.allocate(capacity: n), tap = UnsafeMutablePointer<Float>.allocate(capacity: n * 2)
        let out = UnsafeMutablePointer<Float>.allocate(capacity: n * 4)
        defer { mic.deallocate(); tap.deallocate(); out.deallocate() }
        for i in 0..<n { mic[i] = 0.9; tap[2 * i] = 0.25; tap[2 * i + 1] = -0.5 }
        input[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(n * 4), mData: mic)
        input[1] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(n * 8), mData: tap)
        output[0] = AudioBuffer(mNumberChannels: 4, mDataByteSize: UInt32(n * 16), mData: out)
        var t = AudioTimeStamp()
        for _ in 0..<10 { _ = eq_io_proc(0, &t, input.unsafePointer, &t, output.unsafeMutablePointer, &t, UnsafeMutableRawPointer(e)) }
        let last = (n - 1) * 4
        XCTAssertEqual([out[last], out[last + 1], out[last + 2], out[last + 3]], [0, 0, 0.25, -0.5])
    }

    func testSpeed() {
        let e = engine(); defer { eq_destroy(e) }
        _ = apply(e, .thirtyOne, (0..<31).map { 6 * sin(Double($0)) })
        let x = (0..<480_000).map { _ in Float.random(in: -0.5...0.5) }
        let t = Date()
        run(e, x)
        let share = Date().timeIntervalSince(t) / 10
        print("31 bands use \(String(format: "%.2f", share * 100))% of one core at 48 kHz")
    }
}

/// SplitMix64: a random number generator that always starts from the same place.
private struct Repeatable: RandomNumberGenerator {
    var state: UInt64 = 1
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

final class AnalyserTests: XCTestCase {
    private func levels(_ bands: SpectrumAnalyser.Bands, rate: Double = 48000, by a: SpectrumAnalyser = SpectrumAnalyser(), _ signal: (Int) -> Float) -> [Float] {
        let e = eq_create()!; defer { eq_destroy(e) }
        eq_prepare(e, rate)
        let x = (0..<80000).map(signal)
        var l = [Float](repeating: 0, count: x.count), r = l
        eq_process(e, x, x, &l, &r, Int32(x.count))
        a.capture(e, EQ_HISTORY_INPUT)
        var out: [Float] = []
        a.measure(bands, into: &out)
        return out
    }

    func testFullScaleSineReadsZero() {
        let bands = SpectrumAnalyser.Bands.perOctave(3)
        for rate in [44100.0, 48000, 96000] {
            for band in [9, 17, 24, 27] {
                let f = bands.centre[band]
                let out = levels(bands, rate: rate) { Float(sin(2 * .pi * f * Double($0) / rate)) }
                XCTAssertEqual(out[band], 0, accuracy: 0.3, "\(f) Hz")
                XCTAssertEqual(out.indices.max { out[$0] < out[$1] }, band)
                XCTAssertLessThan(out[band - 3], -40)
            }
        }
    }

    func testWaterfallReadsTheSameLevels() {
        let bands = SpectrumAnalyser.Bands.perOctave(3)
        for rate in [44100.0, 48000, 96000] {
            for band in [9, 13, 17, 24, 27] {
                let f = bands.centre[band]
                let out = levels(bands, rate: rate, by: .forWaterfall()) { Float(sin(2 * .pi * f * Double($0) / rate)) }
                XCTAssertEqual(out[band], 0, accuracy: 0.4, "\(f) Hz")
                XCTAssertEqual(out.indices.max { out[$0] < out[$1] }, band)
            }
        }
    }

    /// One click has to make one straight line on the waterfall: every pitch loudest at the same moment.
    func testWaterfallShowsAClickAtOneMoment() {
        let bands = SpectrumAnalyser.Bands.perOctave(1)
        let step = 192                                          // 4 ms
        func loudestAt(_ make: () -> SpectrumAnalyser) -> [Int] {
            var best = [Float](repeating: -200, count: bands.count), when = [Int](repeating: 0, count: bands.count)
            for ago in stride(from: 0, to: 16384, by: step) {
                let out = levels(bands, by: make()) { $0 == 79999 - ago ? 1 : 0 }
                for i in out.indices where out[i] > best[i] + 0.01 { best[i] = out[i]; when[i] = ago }
            }
            return when
        }
        let lined = loudestAt { .forWaterfall() }, standard = loudestAt { SpectrumAnalyser() }
        XCTAssertLessThanOrEqual(lined.max()! - lined.min()!, 2 * step)
        XCTAssertEqual(Double(lined[5]), 4096, accuracy: Double(2 * step))
        XCTAssertGreaterThan(standard.max()! - standard.min()!, 4800, "the bars' readings are over 100 ms apart")
    }

    func testBandsLineUpWithSliders() {
        for (n, layout) in [(1, BandLayout.ten), (3, .thirtyOne)] {
            let b = SpectrumAnalyser.Bands.perOctave(n)
            XCTAssertEqual(b.count, layout.rawValue)
            for (c, f) in zip(b.centre, layout.frequencies) { XCTAssertEqual(log2(c / f), 0, accuracy: 0.03) }
        }
        XCTAssertEqual(SpectrumAnalyser.Bands.perOctave(12).count, 124)
    }

    func testNotesAreAtConcertPitch() {
        XCTAssertEqual(Tuning.frequency(69), 440)
        XCTAssertEqual(Tuning.frequency(60), 261.626, accuracy: 0.001)
        XCTAssertEqual(Tuning.frequency(21), 27.5, accuracy: 1e-9)
        XCTAssertEqual(Tuning.note(at: 880), 81, accuracy: 1e-9)
        let b = SpectrumAnalyser.Bands.notes
        XCTAssertEqual(b.low.first!, FrequencyAxis.low, accuracy: 1e-9)
        XCTAssertEqual(b.high.last!, FrequencyAxis.high, accuracy: 1e-6)
        for i in 1..<b.count { XCTAssertEqual(b.low[i], b.high[i - 1], accuracy: 1e-6) }
    }

    func testEachNoteReadsHighestInItsOwnBand() {
        let bands = SpectrumAnalyser.Bands.notes
        for n in 28...108 {              // from E1; below that the notes are too close together for the bass readings
            let f = Tuning.frequency(Double(n)), out = levels(bands) { Float(sin(2 * .pi * f * Double($0) / 48000)) }
            XCTAssertEqual(Tuning.onAxis.lowerBound + out.indices.max { out[$0] < out[$1] }!, n)
        }
    }

    /// White noise rises 3 dB per octave in equal-ratio bands, with no jump where the FFTs hand over.
    func testNoiseIsSmoothAcrossHandovers() {
        for a in [SpectrumAnalyser(), .forWaterfall()] {
            var g = Repeatable()                               // the same noise every time
            let bands = SpectrumAnalyser.Bands.perOctave(1)
            var sum = [Float](repeating: 0, count: 10)
            for _ in 0..<48 {
                let out = levels(bands, by: a) { _ in Float.random(in: -0.5...0.5, using: &g) }
                for i in out.indices { sum[i] += pow(10, out[i] / 10) / 48 }      // the average power
            }
            for i in 3..<9 { XCTAssertEqual(10 * log10(sum[i] / sum[i - 1]), 3.01, accuracy: 0.7, "octave \(i)") }
        }
    }

    func testPresetsKeepTheirShape() {
        for p in Preset.builtIn {
            XCTAssertEqual(p.gains.count, 10)
            let wide = p.gains(for: .thirtyOne)
            XCTAssertEqual(wide.count, 31)
            XCTAssertEqual(wide[17], p.gains[5], accuracy: 0.05)
            XCTAssertTrue(wide.allSatisfy(EqualiserFit.range.contains))
        }
    }
}
