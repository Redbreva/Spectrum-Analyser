import CAudioEngine
import SpectrumCore
import XCTest

final class ChannelTests: XCTestCase {
    private func levels(_ l: [Float], _ r: [Float], _ bands: SpectrumAnalyser.Bands, apart: Bool) -> [Float] {
        let e = eq_create()!, a = SpectrumAnalyser(); defer { eq_destroy(e) }
        var ol = l, or = r, out: [Float] = []
        eq_process(e, l, r, &ol, &or, Int32(l.count))
        a.capture(e, EQ_HISTORY_INPUT, apart: apart)
        a.measure(bands, into: &out)
        return out
    }
    private func tone(_ f: Double, _ amplitude: Double) -> [Float] {
        (0..<48000).map { Float(amplitude * sin(2 * Double.pi * f * Double($0) / 48000)) }
    }

    func testLeftAndRightAreKeptApart() {
        let bands = SpectrumAnalyser.Bands.perOctave(1)                  // 31.5 Hz to 16 kHz
        let v = levels(tone(250, 0.5), tone(4000, 0.05), bands, apart: true), n = bands.count
        XCTAssertEqual(v.count, 2 * n)
        XCTAssertEqual(v[3], -6.02, accuracy: 0.1)
        XCTAssertEqual(v[n + 7], -26.02, accuracy: 0.1)
        XCTAssertLessThan(v[7], -90)                                     // nothing leaks across
        XCTAssertLessThan(v[n + 3], -90)
    }

    func testTheirAverageIsTheLevelOfBoth() {
        var seed: UInt64 = 3
        func noise(_ a: Float) -> [Float] {
            (0..<48000).map { _ in seed = seed &* 6364136223846793005 &+ 1442695040888963407; return a * Float(Int32(truncatingIfNeeded: seed >> 32)) / Float(Int32.max) }
        }
        let l = noise(0.4), r = noise(0.1), bands = SpectrumAnalyser.Bands.perOctave(12), n = bands.count
        let both = levels(l, r, bands, apart: false), each = levels(l, r, bands, apart: true)
        for i in 0..<n {
            let mean = (pow(10, each[i] / 10) + pow(10, each[n + i] / 10)) / 2
            XCTAssertEqual(10 * log10(mean), both[i], accuracy: 0.01)
        }
    }
}
