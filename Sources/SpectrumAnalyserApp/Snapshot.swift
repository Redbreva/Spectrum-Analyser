import AppKit
import AVFoundation
import CAudioEngine
import SpectrumCore
import SwiftUI

/// Pictures of the window for the documentation, made with invented music so that no sound,
/// permission or screen recording is needed.
@MainActor
enum Snapshot {
    static func save(to folder: String, options: LaunchOptions) -> Bool {
        _ = NSApplication.shared
        NSApp.appearance = NSAppearance(named: .darkAqua)
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let shots: [(String, SpectrumView, BandLayout, String, Int, CGSize)] = [
            ("bars", .bars, .ten, "Loudness", 3, CGSize(width: 1240, height: 780)),
            ("curve", .curve, .thirtyOne, "Vocal Clarity", 3, CGSize(width: 1240, height: 780)),
            ("curve-flat", .curve, .ten, "Flat", 3, CGSize(width: 1240, height: 780)),
            ("curve-plain", .curve, .ten, "Flat", 3, CGSize(width: 960, height: 600)),
            ("fullscreen-curve", .curve, .ten, "Flat", 3, CGSize(width: 1470, height: 920)),
            ("waterfall", .waterfall, .ten, "Bass Boost", 3, CGSize(width: 1240, height: 780)),
            ("waterfall-down", .waterfall, .ten, "Flat", 3, CGSize(width: 1240, height: 780)),
            ("waterfall-smallest", .waterfall, .ten, "Flat", 3, CGSize(width: 960, height: 600)),
            ("fullscreen-waterfall", .waterfall, .ten, "Flat", 3, CGSize(width: 1470, height: 920)),
            ("smallest", .bars, .thirtyOne, "Rock", 12, CGSize(width: 960, height: 600)),
            ("flat", .bars, .ten, "Flat", 6, CGSize(width: 1240, height: 780)),
            ("fullscreen", .bars, .ten, "Loudness", 12, CGSize(width: 1470, height: 920)),
            ("fullscreen-bar", .bars, .ten, "Loudness", 12, CGSize(width: 1470, height: 920)),
            ("vocals", .bars, .ten, "Loudness", 3, CGSize(width: 1240, height: 780)),
            ("smallest-vocals", .bars, .ten, "Loudness", 3, CGSize(width: 960, height: 600)),
            ("reflected", .bars, .ten, "Loudness", 3, CGSize(width: 1240, height: 780)),
            ("curve-reflected", .curve, .ten, "Flat", 3, CGSize(width: 1240, height: 780)),
            ("smallest-reflected", .bars, .ten, "Rock", 12, CGSize(width: 960, height: 600)),
            ("fullscreen-reflected", .bars, .ten, "Flat", 12, CGSize(width: 1470, height: 920)),
            ("fullscreen-curve-reflected", .curve, .ten, "Flat", 3, CGSize(width: 1470, height: 920)),
            ("meters", .meters, .ten, "Flat", 3, CGSize(width: 1240, height: 780)),
            ("meters-amber", .meters, .ten, "Flat", 3, CGSize(width: 1240, height: 780)),
            ("meters-ivory", .meters, .ten, "Flat", 3, CGSize(width: 1240, height: 780)),
            ("meters-blue", .meters, .ten, "Flat", 3, CGSize(width: 1240, height: 780)),
            ("meters-night", .meters, .ten, "Flat", 3, CGSize(width: 1240, height: 780)),
            ("meters-smallest", .meters, .ten, "Flat", 3, CGSize(width: 960, height: 600)),
            ("fullscreen-meters", .meters, .ten, "Flat", 3, CGSize(width: 1470, height: 920)),
            ("bars-notes", .bars, .ten, "Flat", 12, CGSize(width: 1240, height: 780)),
            ("curve-notes", .curve, .ten, "Flat", 3, CGSize(width: 1240, height: 780)),
            ("waterfall-notes", .waterfall, .ten, "Flat", 3, CGSize(width: 1240, height: 780)),
            ("waterfall-down-notes", .waterfall, .ten, "Flat", 3, CGSize(width: 1240, height: 780)),
            ("smallest-notes", .bars, .ten, "Flat", 3, CGSize(width: 960, height: 600)),
            ("fullscreen-notes", .bars, .ten, "Flat", 12, CGSize(width: 1470, height: 920)),
            ("fullscreen-curve-notes", .curve, .ten, "Flat", 3, CGSize(width: 1470, height: 920)),
            ("fullscreen-waterfall-notes", .waterfall, .ten, "Flat", 3, CGSize(width: 1470, height: 920)),
        ]
        for (name, view, layout, preset, detail, size) in shots {
            let model = AppModel(options: options)
            model.setLayout(layout)
            model.apply(Preset.builtIn.first { $0.name == preset }!)
            model.view = view
            model.perOctave = detail
            if name == "smallest" { model.barColours = .traffic }
            if name.hasSuffix("vocals") { model.vocals = name == "vocals" ? 1 : -0.6 }
            model.vocalsShownOnly = name == "smallest-vocals"
            if name == "smallest-vocals" { model.level = 12 }        // everything in the bar at its widest
            if view == .meters { model.meterFace = MeterFace(rawValue: name.replacingOccurrences(of: "meters-", with: "")) ?? .lime }
            model.reflect = name.hasSuffix("reflected")
            model.showNotes = name.hasSuffix("notes")
            let isFull = name.hasPrefix("fullscreen")
            if view == .waterfall { model.barColours = .fire; model.waterfallDirection = name.contains("down") ? .downwards : .leftToRight }
            if view == .curve { model.barColours = .aurora; model.showTrail = name != "curve-plain" }
            if isFull { if view == .bars { model.barColours = .traffic }; model.fullScreen.pretend(controls: name.hasSuffix("bar")) }
            model.pretendToRun(limiting: name == "smallest-vocals")
            guard let renderer = SpectrumRenderer(model: model) else { return false }

            var music = Music(recording: options.musicFile.flatMap(recording) ?? [])
            var l = [Float](repeating: 0, count: 800), r = l, ol = l, or = l      // one 60th of a second
            for _ in 0..<810 {
                music.next(&l, &r)
                eq_process(model.engine, l, r, &ol, &or, 800)
                renderer.update(dt: 1.0 / 60)
            }

            model.readAutoLevel()

            // First pass to find out how big the spectrum is, then again with its picture in place.
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            let height = size.height - 8 - 14 - 30 - 26 - 30 - Snapshot.equaliserHeight(size)
            let picture = renderer.image(size: isFull ? size : CGSize(width: size.width - 28, height: height), scale: 2)
            let host = NSHostingView(rootView: ContentView(model: model, renderer: renderer, still: picture))
            host.sizingOptions = []
            window.contentView = host
            window.setContentSize(size)
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            let scale = 2
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
                                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return false }
            bitmap.size = size
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { return false }
            do { try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")) } catch { return false }
        }
        return saveColours(.bars, to: "colours", folder, options) && saveColours(.waterfall, to: "waterfall-colours", folder, options)
            && saveColours(.curve, to: "curve-colours", folder, options)
    }

    /// A 48 kHz stereo recording, to try the pictures on real music.
    private static func recording(_ path: String) -> [[Float]]? {
        guard let f = try? AVAudioFile(forReading: URL(fileURLWithPath: path)), f.processingFormat.sampleRate == 48000, f.processingFormat.channelCount == 2,
              let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
              (try? f.read(into: b)) != nil, b.frameLength > 0, let d = b.floatChannelData else { return nil }
        return (0..<2).map { Array(UnsafeBufferPointer(start: d[$0], count: Int(b.frameLength))) }
    }

    /// One picture showing every colour scheme.
    private static func saveColours(_ view: SpectrumView, to name: String, _ folder: String, _ options: LaunchOptions) -> Bool {
        let model = AppModel(options: options)
        model.view = view
        model.pretendToRun()
        guard let renderer = SpectrumRenderer(model: model) else { return false }
        var music = Music(recording: view == .waterfall ? options.musicFile.flatMap(recording) ?? [] : [], louder: 1.3)
        var l = [Float](repeating: 0, count: 800), r = l, ol = l, or = l
        for _ in 0..<(view == .bars ? 395 : 810) {
            music.next(&l, &r)
            eq_process(model.engine, l, r, &ol, &or, 800)
            renderer.update(dt: 1.0 / 60)
        }
        let cell = CGSize(width: 620, height: 270), all = BarColours.allCases, rows = (all.count + 1) / 2
        let size = CGSize(width: cell.width * 2, height: cell.height * CGFloat(rows))
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return false }
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor(Theme.panel).setFill()
        NSRect(origin: .zero, size: size).fill()
        for (i, c) in all.enumerated() {
            model.barColours = c
            guard let picture = renderer.image(size: CGSize(width: cell.width, height: cell.height - 26), scale: 2) else { return false }
            let x = cell.width * CGFloat(i % 2), y = size.height - cell.height * CGFloat(i / 2 + 1)
            NSImage(cgImage: picture, size: .zero).draw(in: NSRect(x: x, y: y, width: cell.width, height: cell.height - 26))
            (c.title as NSString).draw(at: NSPoint(x: x + Metrics.left, y: y + cell.height - 28), withAttributes: [
                .font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor(Theme.ink)])
        }
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))) != nil
    }

    // The equaliser panel takes what it is offered up to its limit, sharing with the spectrum.
    private static func equaliserHeight(_ size: CGSize) -> CGFloat {
        min(280, max(190, (size.height - 108) / 2))
    }

    /// A simple tune: kick drum, bass line, chords, hi-hat and a little noise.
    private struct Music {
        var recording: [[Float]] = []
        var louder: Float = 1
        var t = 0
        var pink: Float = 0
        var seed: UInt64 = 7
        mutating func noise() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(Int32(truncatingIfNeeded: seed >> 32)) / Float(Int32.max)
        }
        mutating func next(_ l: inout [Float], _ r: inout [Float]) {
            let chords: [[Double]] = [[220, 261.6, 329.6], [174.6, 220, 261.6], [130.8, 164.8, 196], [196, 246.9, 293.7]]
            if let n = recording.first?.count {
                for i in l.indices { l[i] = recording[0][t % n]; r[i] = recording[1][t % n]; t += 1 }
                return
            }
            for i in l.indices {
                let s = Double(t) / 48000, beat = s.truncatingRemainder(dividingBy: 0.5), half = s.truncatingRemainder(dividingBy: 0.25)
                let chord = chords[Int(s / 2) % 4]
                func wave(_ f: Double, _ harmonics: Int, _ fall: Double) -> Double {
                    (1...harmonics).reduce(0) { $0 + sin(2 * .pi * f * Double($1) * s) / pow(Double($1), fall) }
                }
                let kick = sin(2 * .pi * (48 * beat - 6 * exp(-beat * 30))) * exp(-beat * 9) * 0.5
                let bass = wave(chord[0] / 4, 8, 1.4) * 0.16
                var pad = 0.0
                for (k, f) in chord.enumerated() { pad += wave(f * (1 + 0.001 * Double(k)), 24, 1.15) * 0.035 }
                let lead = wave(chord[Int(s / 0.25) % 3] * 4, 10, 1.3) * exp(-half * 7) * 0.07
                let n = noise()
                pink = pink * 0.97 + n * 0.03
                let hat = Double(n) * exp(-half * 38) * 0.10
                let centre = kick + bass + hat + Double(pink) * 0.25 + Double(n) * 0.004
                l[i] = Float(centre + pad + lead * 0.6) * louder
                r[i] = Float(centre + pad * 0.85 + lead) * louder
                t += 1
            }
        }
    }
}
