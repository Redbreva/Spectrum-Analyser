import CAudioEngine
import CoreGraphics
import QuartzCore
import SpectrumCore

/// Turns the engine's recent history into what the picture needs, once per frame.
@MainActor
final class LiveDisplay {
    static let topDB: Float = 0, bottomDB: Float = -80
    static let waterfallColumns = 1024
    static let waterfallRowsPerSecond = 60.0

    private(set) var output = Ballistics(fall: 40)
    private(set) var original = Ballistics(fall: 40)
    private(set) var meters = Ballistics(fall: 26)
    private(set) var vu = MeterLevels()
    private(set) var bands = SpectrumAnalyser.Bands.perOctave(3)
    /// The level that gets the top bar colour: about that of the loudest bar lately. One bar holds
    /// only its own slice of the sound, far below the level meters, and the finer the bars the smaller
    /// the slice, so a fixed scale would leave the top colours unused.
    var colourTop: Float { loudestOutput.level }
    private var loudestOutput = LoudestLately(quietest: -50)      // so that faint sound stays a quiet colour

    /// The level at the top of the picture in full screen, where there is no scale to keep to: a little
    /// above the loudest thing shown lately, so that the picture fills the screen.
    var fullScreenTop: Float { min(Self.topDB, loudestShown.level + (loudestShown.level - Self.bottomDB) * 0.09) }
    private var loudestShown = LoudestLately(quietest: -40)       // so that faint sound stays low

    /// New waterfall rows since the last frame, 0...255 per column, for floorDB to 0 dB.
    private(set) var newRows: [[UInt8]] = []
    /// How far towards the next row time has moved on, so that the waterfall glides.
    var rowFraction: Float { Float(rowClock) }
    /// The waterfall's brightest colour is for the loudest sound still in the picture, or about that,
    /// and its darkest for anything this far below.
    static let waterfallRange: Float = 40
    var waterfallTop: Float { loudestDrawn.level }
    private var loudestDrawn = LoudestLately(quietest: -50, hold: 12, drift: 4)
    /// Most music gets quieter towards the treble. This much per octave, about 1 kHz, evens up the picture.
    static let waterfallLift: Float = 1.5
    /// The lift at each end of the frequency axis, in dB.
    static let waterfallLiftEnds = (low: waterfallLift * Float(log2(FrequencyAxis.low / 1000)), high: waterfallLift * Float(log2(FrequencyAxis.high / 1000)))

    /// The curve as it was at even steps back in time, newest first, with every other point left out.
    /// One for each side: both channels together, or left and then right.
    private(set) var trail: [[[Float]]] = []
    /// How far towards the next step time has moved on, so that the trail glides.
    var trailFraction: Float { Float(trailClock) }
    static let trailLength = 32, trailStepsPerSecond = 12.0
    private var trailClock = 0.0

    private unowned let model: AppModel
    private let analyser = SpectrumAnalyser(), waterfallAnalyser = SpectrumAnalyser.forWaterfall()
    private static let curveBands = SpectrumAnalyser.Bands.curve(points: 481)      // odd, so that every other one reaches both ends
    private static let waterfallBands = SpectrumAnalyser.Bands.curve(points: waterfallColumns, width: 1.0 / 24)
    private var perOctave = 3
    private var byNote = false
    private var lastView: SpectrumView?
    /// 2 when left and right are drawn separately. Levels are then left's bands followed by right's.
    private(set) var sides = 1
    private var values: [Float] = []
    private var row: [Float] = []
    private var rowClock = 0.0
    private var lastFrames: UInt64 = 0
    private var left = [Float](repeating: 0, count: 8192), right = [Float](repeating: 0, count: 8192)

    init(model: AppModel) { self.model = model }

    var isLive: Bool { model.status == .running || model.status == .listening || model.options.isSnapshot }
    var showsOriginal: Bool { model.showOriginal && model.isChangingSound }

    func update(dt: Double) {
        let engine = model.engine
        output.fall = model.fall.perSecond
        original.fall = model.fall.perSecond
        // With the notes showing, the finest bars line up with them, one each.
        let notes = model.showNotes && model.perOctave == 12
        if model.view == .curve { if lastView != .curve { bands = Self.curveBands } }
        else {
            if model.perOctave != perOctave || notes != byNote || model.view != lastView { bands = notes ? .notes : .perOctave(model.perOctave) }
        }

        if sides != (model.isReflected ? 2 : 1) { sides = model.isReflected ? 2 : 1; trail = [] }
        perOctave = model.perOctave
        byNote = notes
        lastView = model.view

        // When nothing is connected, let everything fall gently to rest.
        let live = isLive, needsSpectrum = model.view != .meters
        if needsSpectrum {
            if live { analyser.capture(engine, EQ_HISTORY_OUTPUT, apart: sides == 2) }
            measure(bands, live)
            output.update(values, dt: dt)
            loudestOutput.follow(output.level, dt)
        }

        if model.view == .curve && model.showTrail {
            trailClock += dt * Self.trailStepsPerSecond
            if trailClock >= 1 {
                trailClock = trailClock.truncatingRemainder(dividingBy: 1)
                trail.insert((0..<sides).map { s in stride(from: 0, to: bands.count, by: 2).map { output.level[s * bands.count + $0] } }, at: 0)
                if trail.count > Self.trailLength { trail.removeLast() }
            }
        } else if !trail.isEmpty { trail = [] }

        newRows.removeAll(keepingCapacity: true)
        rowClock = min(rowClock + dt * Self.waterfallRowsPerSecond, 8)
        if rowClock >= 1 {
            if live {
                waterfallAnalyser.capture(engine, EQ_HISTORY_OUTPUT)
                waterfallAnalyser.measure(Self.waterfallBands, into: &row)
            } else { row = [Float](repeating: SpectrumAnalyser.floorDB, count: Self.waterfallColumns) }
            let bytes = row.map { UInt8(255 * min(max(1 - $0 / SpectrumAnalyser.floorDB, 0), 1)) }
            let ends = Self.waterfallLiftEnds, step = (ends.high - ends.low) / Float(row.count - 1)
            for i in row.indices { row[i] += ends.low + step * Float(i) }
            loudestDrawn.follow(row, rowClock.rounded(.down) / Self.waterfallRowsPerSecond)
            while rowClock >= 1 { newRows.append(bytes); rowClock -= 1 }
        }

        if showsOriginal && needsSpectrum && model.view != .waterfall {
            if live { analyser.capture(engine, EQ_HISTORY_INPUT, apart: sides == 2) }
            measure(bands, live)
            original.update(values, dt: dt)
            loudestShown.follow(output.level + original.level, dt)
        } else { loudestShown.follow(output.level, dt) }

        // Peak level of everything played since the last frame, so no peak is ever missed.
        let frames = eq_frames(engine)
        let n = Int(min(frames &- lastFrames, 8192))
        lastFrames = frames
        var peaks = [SpectrumAnalyser.floorDB, SpectrumAnalyser.floorDB]
        var heard: (average: [Double], peak: [Float])?
        if live && n > 0 {
            eq_read_history(engine, EQ_HISTORY_OUTPUT, &left, &right, Int32(n))
            var l: Float = 1e-6, r: Float = 1e-6
            var sum = SIMD2<Double>.zero
            for i in 0..<n {
                let a = abs(left[i]), b = abs(right[i])
                l = max(l, a); r = max(r, b)
                sum += [Double(a), Double(b)]
            }
            heard = ([sum.x / Double(n), sum.y / Double(n)], [l, r])
            peaks = [20 * log10(l), 20 * log10(r)]
        } else if live, let now = meters.level.first {
            peaks = [now, meters.level[1]]                 // no new sound yet this frame: hold still
        }
        meters.update(peaks, dt: dt)
        vu.update(heard, isLive: live, zero: model.meterZero, dt: dt)
    }

    private func measure(_ b: SpectrumAnalyser.Bands, _ live: Bool) {
        if live { analyser.measure(b, into: &values) }
        else { values = [Float](repeating: SpectrumAnalyser.floorDB, count: b.count * sides) }
    }

    /// Output level at a frequency, for the pointer readout.
    func level(at frequency: Double, side: Int) -> Float? {
        guard side < sides, output.level.count == bands.count * sides else { return nil }
        var best = 0
        for i in 0..<bands.count where abs(log2(bands.centre[i] / frequency)) < abs(log2(bands.centre[best] / frequency)) { best = i }
        return output.level[side * bands.count + best]
    }
}

/// Where things go, shared by the spectrum and the equaliser so that every slider sits directly
/// under the part of the spectrum it controls.
/// The level of the loudest part of the picture lately. Rises within a beat or so, holds, then drifts
/// down slowly enough not to be noticed.
struct LoudestLately {
    let quietest: Float
    let hold: Double          // seconds
    let drift: Float          // dB per second
    private(set) var level: Float = -20
    private var age = 0.0

    init(quietest: Float, hold: Double = 3, drift: Float = 1.5) { self.quietest = quietest; self.hold = hold; self.drift = drift }

    mutating func follow(_ levels: [Float], _ dt: Double) {
        let loudest = max(quietest, levels.max() ?? quietest)
        if loudest > level {
            level += (loudest - level) * Float(1 - exp(-dt / 0.12))
            age = 0
        } else {
            age += dt
            if loudest > level - 3 { age = 0 }
            if age > hold { level = max(loudest, level - drift * Float(dt)) }
        }
    }
}

enum Metrics {
    static let left: CGFloat = 52, right: CGFloat = 92, top: CGFloat = 14, bottom: CGFloat = 24
    static let meterWidth: CGFloat = 14, meterGap: CGFloat = 5

    /// Where the piano keys go when the notes are showing: along the frequency axis, just outside the picture.
    /// Beside means on the right, where the newest sound is.
    enum Keys { case none, below, beside }
    static let keyLength: CGFloat = 24

    /// Full screen has no scales or meters, so the picture runs to every edge.
    static func plot(_ size: CGSize, bare: Bool = false, keys: Keys = .none) -> CGRect {
        var p = bare ? CGRect(origin: .zero, size: size)
            : CGRect(x: left, y: top, width: max(10, size.width - left - right), height: max(10, size.height - top - bottom))
        if keys == .below { p.size.height = max(10, p.height - keyLength) }
        if keys == .beside { p.size.width = max(10, p.width - keyLength) }
        return p
    }
    /// The level meters share the plot's scale, so they are the same height.
    static func meter(_ side: Int, _ size: CGSize, _ p: CGRect) -> CGRect {
        let x = size.width - right / 2 - meterWidth - meterGap / 2 + CGFloat(side) * (meterWidth + meterGap)
        return CGRect(x: x, y: p.minY, width: meterWidth, height: p.height)
    }
}
