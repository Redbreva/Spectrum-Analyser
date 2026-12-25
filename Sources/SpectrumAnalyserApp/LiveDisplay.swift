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

    /// New waterfall rows since the last frame, 0...255 per column.
    private(set) var newRows: [[UInt8]] = []

    private unowned let model: AppModel
    private let analyser = SpectrumAnalyser()
    private static let curveBands = SpectrumAnalyser.Bands.curve(points: 480)
    private static let waterfallBands = SpectrumAnalyser.Bands.curve(points: waterfallColumns, width: 1.0 / 16)
    private var perOctave = 3
    private var lastView: SpectrumView?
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
        if model.view == .curve { if lastView != .curve { bands = Self.curveBands } }
        else {
            if model.perOctave != perOctave || model.view != lastView { bands = .perOctave(model.perOctave) }
        }

        perOctave = model.perOctave
        lastView = model.view

        // When nothing is connected, let everything fall gently to rest.
        let live = isLive
        if live { analyser.capture(engine, EQ_HISTORY_OUTPUT) }
        measure(bands, live)
        output.update(values, dt: dt)
        loudestOutput.follow(output.level, dt)

        newRows.removeAll(keepingCapacity: true)
        rowClock = min(rowClock + dt * Self.waterfallRowsPerSecond, 8)
        if rowClock >= 1 {
            if live { analyser.measure(Self.waterfallBands, into: &row) }
            else { row = [Float](repeating: SpectrumAnalyser.floorDB, count: Self.waterfallColumns) }
            let bytes = row.map { UInt8(255 * min(max(($0 - Self.bottomDB) / (Self.topDB - 10 - Self.bottomDB), 0), 1)) }
            while rowClock >= 1 { newRows.append(bytes); rowClock -= 1 }
        }

        if showsOriginal && model.view != .waterfall {
            if live { analyser.capture(engine, EQ_HISTORY_INPUT) }
            measure(bands, live)
            original.update(values, dt: dt)
            loudestShown.follow(output.level + original.level, dt)
        } else { loudestShown.follow(output.level, dt) }

        // Peak level of everything played since the last frame, so no peak is ever missed.
        let frames = eq_frames(engine)
        let n = Int(min(frames &- lastFrames, 8192))
        lastFrames = frames
        var peaks = [SpectrumAnalyser.floorDB, SpectrumAnalyser.floorDB]
        if live && n > 0 {
            eq_read_history(engine, EQ_HISTORY_OUTPUT, &left, &right, Int32(n))
            var l: Float = 1e-6, r: Float = 1e-6
            for i in 0..<n { l = max(l, abs(left[i])); r = max(r, abs(right[i])) }
            peaks = [20 * log10(l), 20 * log10(r)]
        } else if live, let now = meters.level.first {
            peaks = [now, meters.level[1]]                 // no new sound yet this frame: hold still
        }
        meters.update(peaks, dt: dt)
    }

    private func measure(_ b: SpectrumAnalyser.Bands, _ live: Bool) {
        if live { analyser.measure(b, into: &values) }
        else { values = [Float](repeating: SpectrumAnalyser.floorDB, count: b.count) }
    }

    /// Output level at a frequency, for the pointer readout.
    func level(at frequency: Double) -> Float? {
        guard output.level.count == bands.count else { return nil }
        var best = 0
        for i in 0..<bands.count where abs(log2(bands.centre[i] / frequency)) < abs(log2(bands.centre[best] / frequency)) { best = i }
        return output.level[best]
    }
}

/// Where things go, shared by the spectrum and the equaliser so that every slider sits directly
/// under the part of the spectrum it controls.
/// The level of the loudest part of the picture lately. Rises within a beat or so, holds, then drifts
/// down slowly enough not to be noticed.
struct LoudestLately {
    let quietest: Float
    private(set) var level: Float = -20
    private var age = 0.0

    init(quietest: Float) { self.quietest = quietest }

    mutating func follow(_ levels: [Float], _ dt: Double) {
        let loudest = max(quietest, levels.max() ?? quietest)
        if loudest > level {
            level += (loudest - level) * Float(1 - exp(-dt / 0.12))
            age = 0
        } else {
            age += dt
            if loudest > level - 3 { age = 0 }
            if age > 3 { level = max(loudest, level - 1.5 * Float(dt)) }
        }
    }
}

enum Metrics {
    static let left: CGFloat = 52, right: CGFloat = 92, top: CGFloat = 14, bottom: CGFloat = 24
    static let meterWidth: CGFloat = 14, meterGap: CGFloat = 5

    static func plot(_ size: CGSize) -> CGRect {
        CGRect(x: left, y: top, width: max(10, size.width - left - right), height: max(10, size.height - top - bottom))
    }
    /// Full screen has no scales or meters, so the picture runs to every edge.
    static func plot(_ size: CGSize, bare: Bool) -> CGRect { bare ? CGRect(origin: .zero, size: size) : plot(size) }
    static func meter(_ side: Int, _ size: CGSize) -> CGRect {
        let p = plot(size)
        let x = size.width - right / 2 - meterWidth - meterGap / 2 + CGFloat(side) * (meterWidth + meterGap)
        return CGRect(x: x, y: p.minY, width: meterWidth, height: p.height)
    }
}
