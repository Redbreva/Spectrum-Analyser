import AppKit
import CAudioEngine
import Foundation
import SpectrumCore

/// Command-line switches for pictures and checks. A normal launch has none of them.
///
///   --snapshot <folder>   draw the window with made-up music, save pictures, and quit
///   --music <file>       use this recording in those pictures instead
///   --icon <file>         save the app icon and quit
///   --log <file>          write one line of measurements every half second
///   --quit-after <s>      quit after that many seconds
///   --source <bundle id>  listen to one app
///   --view <name>         start with bars, curve, waterfall or meters
///   --vocals <-1...1>     take the vocals out, or leave only them
///   --vocals-shown-only    with --vocals, change the display and leave the sound alone
///   --reflect             bars and curve with left going up and right going down
///   --full-screen         go to the full screen spectrum after a second, and leave it two seconds before quitting
///   --boost <Hz>,<dB>     set one slider (repeatable); any of the last seven leaves saved settings alone
struct LaunchOptions {
    var snapshotFolder: String?
    var musicFile: String?
    var iconFile: String?
    var logFile: String?
    var quitAfter: Double?
    var source: String?
    var view: SpectrumView?
    var fullScreen = false
    var reflect = false
    var vocals: Double?
    var vocalsShownOnly = false
    var boosts: [(Double, Double)] = []

    var isSnapshot: Bool { snapshotFolder != nil }
    var usesSavedSettings: Bool { !isSnapshot && logFile == nil && source == nil && view == nil && !fullScreen && !reflect && vocals == nil && boosts.isEmpty }

    init(_ arguments: [String]) {
        var i = 1
        while i < arguments.count {
            let next = i + 1 < arguments.count ? arguments[i + 1] : ""
            switch arguments[i] {
            case "--snapshot": snapshotFolder = next; i += 1
            case "--music": musicFile = next; i += 1
            case "--icon": iconFile = next; i += 1
            case "--log": logFile = next; i += 1
            case "--quit-after": quitAfter = Double(next); i += 1
            case "--source": source = next; i += 1
            case "--view": view = SpectrumView(rawValue: next); i += 1
            case "--full-screen": fullScreen = true
            case "--reflect": reflect = true
            case "--vocals-shown-only": vocalsShownOnly = true
            case "--vocals": vocals = Double(next); i += 1
            case "--boost":
                let p = next.split(separator: ",").compactMap { Double($0) }
                if p.count == 2 { boosts.append((p[0], p[1])) }
                i += 1
            default: break
            }
            i += 1
        }
    }

    @MainActor func adjust(_ model: AppModel) {
        if let source { model.useSource(id: source) }
        if let view { model.view = view }
        if reflect { model.reflect = true }
        if vocals != nil { model.vocalsShownOnly = vocalsShownOnly }
        if let vocals { model.vocals = min(max(vocals, -1), 1) }
        guard !boosts.isEmpty else { return }
        model.autoLevel = false
        for (f, db) in boosts {
            if let band = model.layout.frequencies.firstIndex(where: { abs(log2($0 / f)) < 0.2 }) { model.setGain(band, db) }
        }
    }

    private static let analyser = SpectrumAnalyser()

    @MainActor func report(_ model: AppModel, tick: Int) {
        if let quitAfter, Double(tick) * 0.05 >= quitAfter { NSApp.terminate(nil); return }
        if fullScreen, tick == 20 || tick == quitAfter.map({ Int($0 * 20) - 40 }) { model.fullScreen.toggle() }
        guard let logFile, tick % 10 == 0 else { return }
        let bands = SpectrumAnalyser.Bands.perOctave(1)
        func levels(_ h: eq_history) -> [Double] {
            var v: [Float] = []
            Self.analyser.capture(model.engine, h)
            Self.analyser.measure(bands, into: &v)
            return v.map { (Double($0) * 10).rounded() / 10 }
        }
        let line: [String: Any] = [
            "t": Double(tick) * 0.05, "status": "\(model.status)", "source": model.sourceTitle, "device": model.deviceName,
            "rate": model.sampleRate, "frames": eq_frames(model.engine), "heard": eq_heard_sound(model.engine),
            "auto": Double(eq_auto_reduction(model.engine)), "load": Double(eq_load(model.engine)), "vocalsDelay": eq_vocals_delay(model.engine), "needsPermission": model.needsPermission,
            "in": levels(EQ_HISTORY_INPUT), "out": levels(EQ_HISTORY_OUTPUT),
            "playing": model.apps.filter(\.isPlaying).map(\.id),
        ]
        guard var data = try? JSONSerialization.data(withJSONObject: line, options: .sortedKeys) else { return }
        data.append(10)
        if let h = FileHandle(forWritingAtPath: logFile) { h.seekToEndOfFile(); h.write(data); try? h.close() }
        else { FileManager.default.createFile(atPath: logFile, contents: data) }
    }
}
