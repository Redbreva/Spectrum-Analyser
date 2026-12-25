import CAudioEngine
import XCTest
@testable import SpectrumCore

final class EngineTests: XCTestCase {
    private func engine(_ rate: Double = 48000) -> OpaquePointer {
        let e = eq_create()!
        for l in BandLayout.allCases {
            for (i, f) in l.frequencies.enumerated() { eq_define_filter(e, Int32(l.firstFilter + i), f, l.q) }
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

    func testSlidersAreWhatYouGet() {
        for rate in [44100.0, 48000, 96000] {
            for layout in BandLayout.allCases {
                let shapes: [[Double]] = [
                    layout.frequencies.map { _ in 6 },
                    layout.frequencies.indices.map { 8 * sin(Double($0) * 0.7) },
                    layout.frequencies.indices.map { $0 == layout.rawValue / 2 ? 12 : 0 },
                ]
                for s in shapes {
                    let fit = EqualiserFit(layout: layout, sliders: s, sampleRate: rate)
                    for (f, want) in zip(layout.frequencies, s) where f < rate * 0.45 {
                        XCTAssertEqual(fit.responseDB(at: f), want, accuracy: 0.25, "\(layout) \(rate) \(f)")
                    }
                }
            }
        }
    }

    /// Equal sliders should give a nearly level response, right up to the top of the range.
    func testLevelSlidersGiveLevelResponse() {
        for (layout, top, sag) in [(BandLayout.ten, 16000.0, 1.5), (.thirtyOne, 20000, 1.0)] {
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

final class AnalyserTests: XCTestCase {
    private func levels(_ bands: SpectrumAnalyser.Bands, rate: Double = 48000, _ signal: (Int) -> Float) -> [Float] {
        let e = eq_create()!; defer { eq_destroy(e) }
        eq_prepare(e, rate)
        let x = (0..<80000).map(signal)
        var l = [Float](repeating: 0, count: x.count), r = l
        eq_process(e, x, x, &l, &r, Int32(x.count))
        let a = SpectrumAnalyser()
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

    func testBandsLineUpWithSliders() {
        for (n, layout) in [(1, BandLayout.ten), (3, .thirtyOne)] {
            let b = SpectrumAnalyser.Bands.perOctave(n)
            XCTAssertEqual(b.count, layout.rawValue)
            for (c, f) in zip(b.centre, layout.frequencies) { XCTAssertEqual(log2(c / f), 0, accuracy: 0.03) }
        }
        XCTAssertEqual(SpectrumAnalyser.Bands.perOctave(12).count, 124)
    }

    /// White noise rises 3 dB per octave in equal-ratio bands, with no jump where the FFTs hand over.
    func testNoiseIsSmoothAcrossHandovers() {
        var g = SystemRandomNumberGenerator()
        let bands = SpectrumAnalyser.Bands.perOctave(1)
        var sum = [Float](repeating: 0, count: 10)
        for _ in 0..<12 {
            let out = levels(bands) { _ in Float.random(in: -0.5...0.5, using: &g) }
            for i in out.indices { sum[i] += out[i] / 12 }
        }
        for i in 3..<9 { XCTAssertEqual(sum[i] - sum[i - 1], 3.01, accuracy: 1.2, "octave \(i)") }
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
