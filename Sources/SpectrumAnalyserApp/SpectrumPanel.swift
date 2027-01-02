import SpectrumCore
import SwiftUI

/// The spectrum: moving parts drawn by Metal, with the scales, pointer readout and messages on top.
struct SpectrumPanel: View {
    let model: AppModel
    let renderer: SpectrumRenderer?
    var still: CGImage?                       // a finished picture, used for documentation
    @State private var pointer: CGPoint?

    var body: some View {
        let full = model.fullScreen, corner: CGFloat = full.isOn ? 0 : 10
        GeometryReader { g in
            let plot = Metrics.plot(g.size, bare: full.isOn, keys: model.keys)
            let isMeters = model.view == .meters, hasScales = !full.isOn && !isMeters
            ZStack(alignment: .topLeading) {
                if isMeters { MeterFaces(face: model.meterFace, bare: full.isOn).equatable() }
                if model.view != .waterfall && hasScales { Canvas { c, _ in grid(&c, plot) } }
                if let still { Image(decorative: still, scale: 2).resizable() }
                else if let renderer { SpectrumMetalView(renderer: renderer) }
                else { Text("This Mac’s graphics could not be started.").foregroundStyle(Theme.ink).position(x: plot.midX, y: plot.midY) }
                if isMeters { MeterFronts(model: model, live: renderer?.live, bare: full.isOn) }
                if model.keys != .none { NoteOverlay(plot: plot, keys: model.keys) }
                if hasScales { Canvas { c, size in scales(&c, plot, size) }.allowsHitTesting(false) }
                if model.view != .waterfall && hasScales { legend.padding(.top, Metrics.top + 8).frame(width: plot.maxX - 10, alignment: .trailing) }
                if model.view == .waterfall && !full.isOn { waterfallKey(plot) }
                message.frame(width: isMeters ? g.size.width : plot.width, height: plot.height).offset(x: isMeters ? 0 : plot.minX, y: plot.minY)
                Color.clear.contentShape(Rectangle())
                    .frame(width: plot.width, height: plot.height)
                    .onContinuousHover(coordinateSpace: .named("spectrum")) { phase in
                        if case .active(let p) = phase, plot.contains(p) { pointer = p } else { pointer = nil }
                    }
                    .offset(x: plot.minX, y: plot.minY)
                    .allowsHitTesting(!showsButton)
                if let p = pointer, hasScales { readout(p, plot) }
            }
            .coordinateSpace(name: "spectrum")
        }
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: corner))
        .overlay(RoundedRectangle(cornerRadius: corner).strokeBorder(full.isOn ? .clear : Theme.edge))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.view == .meters ? "VU meters" : "Spectrum")
    }

    private func y(_ db: Double, _ plot: CGRect) -> CGFloat {
        plot.minY + plot.height * (Double(LiveDisplay.topDB) - db) / Double(LiveDisplay.topDB - LiveDisplay.bottomDB)
    }

    /// The dB scale: each level to mark, and its height. Reflected, it runs both ways from the middle.
    private func levels(_ plot: CGRect) -> [(dB: Int, y: CGFloat)] {
        guard model.isReflected else { return stride(from: 0, through: -80, by: -10).map { ($0, y(Double($0), plot)) } }
        let up = stride(from: 0, through: -80, by: -20).map { (dB: $0, y: plot.minY + (y(Double($0), plot) - plot.minY) / 2) }
        return up + up.dropLast().map { ($0.dB, plot.minY + plot.maxY - $0.y) }
    }

    private func grid(_ c: inout GraphicsContext, _ plot: CGRect) {
        for (db, y) in levels(plot) {
            c.stroke(Path { $0.move(to: CGPoint(x: plot.minX, y: y)); $0.addLine(to: CGPoint(x: plot.maxX, y: y)) },
                     with: .color(db == -80 ? Theme.gridStrong : Theme.grid), lineWidth: 1)
        }
        for f in BandLayout.ten.frequencies {
            let x = plot.minX + plot.width * FrequencyAxis.position(f)
            c.stroke(Path { $0.move(to: CGPoint(x: x, y: plot.minY)); $0.addLine(to: CGPoint(x: x, y: plot.maxY)) }, with: .color(Theme.grid.opacity(0.6)), lineWidth: 1)
        }
    }

    private func scales(_ c: inout GraphicsContext, _ plot: CGRect, _ size: CGSize) {
        func text(_ s: String, _ p: CGPoint, _ anchor: UnitPoint, _ colour: Color = Theme.inkThird) {
            c.draw(Text(s).font(Theme.label).foregroundStyle(colour), at: p, anchor: anchor)
        }
        let left = plot.minX - 8, foot = plot.maxY + 12 + (model.keys == .below ? Metrics.keyLength : 0)
        for side in 0..<2 {
            if model.isReflected {          // in place of the level meters, which would only repeat it
                c.draw(Text(side == 0 ? "Left" : "Right").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.inkSecond),
                       at: CGPoint(x: size.width - Metrics.right / 2, y: plot.minY + plot.height * (side == 0 ? 0.25 : 0.75)), anchor: .center)
            } else { text(side == 0 ? "L" : "R", CGPoint(x: Metrics.meter(side, size, plot).midX, y: plot.maxY + 12), .center) }
        }
        if model.view == .waterfall {
            let times = stride(from: 0.0, through: 10, by: 2)
            func ago(_ s: Double) -> String { s == 0 ? "now" : "\(Int(s)) s ago" }
            if sideways {
                for s in times { text(ago(s), CGPoint(x: plot.maxX - plot.width * s / SpectrumRenderer.shownSeconds, y: foot), s == 0 ? .trailing : .center) }
                for f in BandLayout.ten.frequencies {
                    text(shortFrequency(f), CGPoint(x: left, y: plot.maxY - plot.height * FrequencyAxis.position(f)), .trailing)
                }
                text("Hz", CGPoint(x: left, y: foot), .trailing)
                return
            }
            for s in times { text(s == 0 ? "now" : "\(Int(s)) s", CGPoint(x: left, y: plot.minY + (s == 0 ? 5 : plot.height * s / SpectrumRenderer.shownSeconds)), .trailing) }
        } else {
            for (db, y) in levels(plot) {
                text(db == 0 ? "0 dB" : "\(db)".replacingOccurrences(of: "-", with: "−"), CGPoint(x: left, y: y), .trailing)
            }
        }
        for f in BandLayout.ten.frequencies {
            text(shortFrequency(f), CGPoint(x: plot.minX + plot.width * FrequencyAxis.position(f), y: foot), .center)
        }
        text("Hz", CGPoint(x: left, y: foot), .trailing)
    }

    /// The waterfall is on show with time running left to right, so frequency runs up the side.
    private var sideways: Bool { model.view == .waterfall && model.waterfallDirection == .leftToRight }

    /// What the colours mean, in a corner of the oldest part of the picture.
    private func waterfallKey(_ plot: CGRect) -> some View {
        HStack(spacing: 6) {
            Text("Quiet")
            RoundedRectangle(cornerRadius: 1.5).fill(LinearGradient(gradient: model.barColours.waterfallGradient, startPoint: .leading, endPoint: .trailing))
                .frame(width: 60, height: 8)
            Text("Loud")
        }
        .font(.system(size: 11)).foregroundStyle(Theme.inkSecond)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Theme.panel.opacity(0.85), in: RoundedRectangle(cornerRadius: 5))
        .padding(8)
        .frame(width: plot.width, height: plot.height, alignment: sideways ? .topLeading : .bottomTrailing)
        .offset(x: plot.minX, y: plot.minY)
        .allowsHitTesting(false)
    }

    private var legend: some View {
        HStack(spacing: 14) {
            key(outputTitle) { RoundedRectangle(cornerRadius: 1.5)
                    .fill(LinearGradient(gradient: model.barColours.gradient, startPoint: .leading, endPoint: .trailing))
                    .frame(width: 26, height: 8) }
            if model.showOriginal && model.isChangingSound {
                key("Original") { Rectangle().fill(Theme.original).frame(width: 14, height: 1.5) }
            }
        }
        .allowsHitTesting(false)
    }

    /// With the vocals on the display only, the bars are no longer the sound you hear.
    private var outputTitle: String {
        guard model.vocalsShownOnly, model.vocals != 0 else { return "Output" }
        return model.vocals > 0 ? "Vocals" : "Music"
    }

    private func key<S: View>(_ name: String, @ViewBuilder _ swatch: () -> S) -> some View {
        HStack(spacing: 6) { swatch(); Text(name).font(.system(size: 11)).foregroundStyle(Theme.inkSecond) }
    }

    private func readout(_ p: CGPoint, _ plot: CGRect) -> some View {
        let right = (p.x - plot.minX) / plot.width, down = (p.y - plot.minY) / plot.height
        let f = FrequencyAxis.frequency(at: sideways ? 1 - down : right)
        let onLeft = p.x > plot.maxX - 170
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.white.opacity(0.35))
                .frame(width: sideways ? plot.width : 1, height: sideways ? 1 : plot.height)
                .offset(x: sideways ? plot.minX : p.x, y: sideways ? p.y : plot.minY)
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                HStack(spacing: 10) {
                    Text(f >= 1000 ? String(format: "%.2f kHz", f / 1000) : String(format: "%.0f Hz", f)).foregroundStyle(Theme.ink)
                    Text(noteName(f)).foregroundStyle(Theme.inkSecond)
                    if model.view == .waterfall {
                        Text(String(format: "%.1f s ago", (sideways ? 1 - right : down) * SpectrumRenderer.shownSeconds)).foregroundStyle(Theme.ink)
                    } else if let db = renderer?.live.level(at: f, side: model.isReflected && down > 0.5 ? 1 : 0) {
                        if model.isReflected { Text(down > 0.5 ? "Right" : "Left").foregroundStyle(Theme.inkSecond) }
                        Text(db <= LiveDisplay.bottomDB ? "quiet" : String(format: "%.0f dB", db)).foregroundStyle(Theme.ink)
                    }
                }
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.edge))
                .fixedSize()
            }
            .frame(width: 160, alignment: onLeft ? .trailing : .leading)
            .offset(x: onLeft ? p.x - 170 : p.x + 10, y: max(plot.minY + 4, min(p.y - 34, plot.maxY - 30)))
        }
        .allowsHitTesting(false)
    }

    // MARK: Messages

    private var showsButton: Bool {
        if case .failed = model.status { return true }
        return model.status == .off || model.needsPermission
    }

    @ViewBuilder private var message: some View {
        if still == nil {
            switch model.status {
            case .off:
                note("Off", "Your Mac’s sound is untouched.") { Button("Turn On") { model.isOn = true }.keyboardShortcut(.defaultAction) }
            case .waitingForApp:
                note("Waiting for \(model.sourceTitle)", "It will connect as soon as the app is open.") {}
            case .listening where model.needsPermission:
                note("Nothing is arriving",
                     "If music is playing now, macOS is not sharing it. Allow Spectrum Analyser under “System Audio Recording Only”, then quit and reopen the app. Until then your sound plays as normal.") {
                    Button("Open Privacy Settings") { model.openPrivacySettings() }
                }
            case .listening:
                note("Ready", "Play some music in \(model.sourceID == nil ? "any app" : model.sourceTitle).") {}
            case .failed(let why):
                note("Not connected", why) { Button("Try Again") { model.reconnect() } }
            case .starting where model.isBeingAsked:
                note("Waiting for permission", "macOS is asking whether Spectrum Analyser may listen to the sound from your apps. Choose Allow to connect.") {}
            case .starting, .running:
                EmptyView()
            }
        }
    }

    private func note<B: View>(_ title: String, _ detail: String, @ViewBuilder _ button: () -> B) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
            Text(detail).font(.system(size: 13)).foregroundStyle(Theme.inkSecond).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            button().padding(.top, 6)
        }
        .frame(maxWidth: 380)
        .padding(20)
        .background(Theme.panel.opacity(0.9), in: RoundedRectangle(cornerRadius: 10))
    }
}
