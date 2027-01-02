import SpectrumCore
import XCTest

final class VUMeterTests: XCTestCase {
    private let frame = 1.0 / 120

    /// The mean size of each screen frame's worth of a tone.
    private func tone(_ f: Double, _ amplitude: Double, seconds: Double) -> [Double] {
        (0..<Int(seconds / frame)).map { k in
            var sum = 0.0
            for i in 0..<400 { sum += abs(sin(2 * Double.pi * f * Double(k * 400 + i) / 48000)) }
            return amplitude * sum / 400
        }
    }

    func testSteadyToneReadsItsOwnPeak() {
        for (f, dB) in [(50.0, -14.0), (1000, -14), (1000, -40), (9000, 0)] {
            var m = VUMeter()
            for a in tone(f, pow(10, dB / 20), seconds: 2) { m.update(average: a, dt: frame) }
            XCTAssertEqual(VUMeter.dB(m.level), dB, accuracy: 0.15)
        }
    }

    func testMovesLikeAStandardMeter() {
        var m = VUMeter(), reached: Double?, highest = 0.0
        for i in 1...2000 {
            m.update(average: 2 / .pi, dt: 0.001)
            if reached == nil, m.level >= 0.99 { reached = Double(i) * 0.001 }
            highest = max(highest, m.level)
        }
        XCTAssertEqual(reached!, 0.3, accuracy: 0.03)          // the standard allows 10%
        XCTAssertGreaterThan(highest, 1.01)
        XCTAssertLessThan(highest, 1.015)
    }

    func testSameAtAnyFrameRate() {
        let levels = [30.0, 60, 120].map { rate -> Double in
            var m = VUMeter()
            for _ in 0..<Int(rate * 0.2) { m.update(average: 0.3, dt: 1 / rate) }
            return m.level
        }
        XCTAssertEqual(levels.max()!, levels.min()!, accuracy: levels[0] * 0.01)
    }

    func testHighestStaysThenSinks() {
        var m = VUMeter()
        for _ in 0..<120 { m.update(average: 0.5, dt: frame) }
        let top = m.highest
        for _ in 0..<180 { m.update(average: 0, dt: frame) }
        XCTAssertEqual(m.highest, top)
        XCTAssertLessThan(m.level, top * 0.01)
        for _ in 0..<1200 { m.update(average: 0, dt: frame) }
        XCTAssertLessThan(m.highest, top * 0.05)
    }

    func testAutomaticZeroSettlesAndStays() {
        for loud in [-5.0, -30] {
            var r = VUReference()
            for i in 0..<(120 * 40) { r.follow(i % 120 < 30 ? loud : loud - 9, dt: frame) }
            XCTAssertEqual(r.level, loud, accuracy: 0.01)
            let settled = r.level
            for i in 0..<(120 * 20) { r.follow(i % 120 < 30 ? loud - 1 : loud - 9, dt: frame) }
            XCTAssertEqual(r.level, settled)
            for _ in 0..<(120 * 20) { r.follow(-100, dt: frame) }           // a pause between tracks
            XCTAssertEqual(r.level, settled)
        }
    }
}
