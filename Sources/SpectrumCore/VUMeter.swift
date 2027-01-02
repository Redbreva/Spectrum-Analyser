import Foundation

/// The moving part of a VU meter. It shows the average size of the sound, not its peaks, and it has weight:
/// it takes 0.3 seconds to reach a steady tone and runs 1 to 1.5% past it before settling, as the standard for
/// VU meters asks. Levels are amplitudes, scaled so that a steady tone reads its own peak: 1 is full scale.
public struct VUMeter {
    public private(set) var level = 0.0
    /// The highest the needle has been lately. Stays a while, then sinks back.
    public private(set) var highest = 0.0
    private var speed = 0.0, age = 0.0
    private static let damping = 0.81, stiffness = 13.4        // these two give the 0.3 seconds and the overshoot
    private static let hold = 2.5, sink = 12.0                 // seconds, then dB per second

    public init() {}

    /// average is the mean size of the samples since the last update.
    public mutating func update(average: Double, dt: Double) {
        let target = average * .pi / 2, steps = max(1, Int((dt / 0.001).rounded(.up))), h = dt / Double(steps)
        for _ in 0..<steps {
            speed += (Self.stiffness * Self.stiffness * (target - level) - 2 * Self.damping * Self.stiffness * speed) * h
            level += speed * h
        }
        if level < 0 { level = 0; speed = max(0, speed) }
        if level >= highest { highest = level; age = 0 } else {
            age += dt
            if age > Self.hold { highest = max(level, highest * pow(10, -Self.sink * dt / 20)) }
        }
    }

    public static func dB(_ amplitude: Double) -> Double { 20 * log10(max(amplitude, 1e-5)) }
}

/// Chooses the level that reads 0 VU, so that the loudest parts of whatever is playing come to about 0. It
/// waits until they are well off before moving, so for most of a piece of music it stays still.
public struct VUReference {
    public private(set) var level = -14.0          // dB
    private var loudest = -100.0, loudestBefore = -14.0, age = 0.0      // in this stretch of time, and the one before
    private var isMoving = false
    private static let slack = 2.0, stretch = 6.0, limits = -40.0 ... 0.0

    public init() {}

    public mutating func follow(_ dB: Double, dt: Double) {
        guard dB > -60 else { return }             // a pause says nothing about the music
        loudest = max(loudest, dB)
        age += dt
        let target = min(max(max(loudest, loudestBefore), Self.limits.lowerBound), Self.limits.upperBound)
        if age >= Self.stretch { loudestBefore = loudest; loudest = -100; age = 0 }
        if abs(target - level) > Self.slack { isMoving = true }
        guard isMoving else { return }
        level = target > level ? min(target, level + 6 * dt) : max(target, level - 3 * dt)
        if level == target { isMoving = false }
    }
}
