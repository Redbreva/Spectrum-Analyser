import SpectrumCore
import SwiftUI

/// The sliders, each directly under its part of the spectrum, with the resulting response behind them.
struct EqualiserPanel: View {
    @Bindable var model: AppModel
    @State private var drag: Drag?
    @State private var hovered: Int?
    @State private var lastClick: (band: Int, at: Date)?

    private struct Drag { var band: Int; var offset: CGFloat; var moved = false }
    private static let topSpace: CGFloat = 30, bottomSpace: CGFloat = 26
    private var active: Color { model.bypass ? Theme.inkThird : Theme.setting }

    var body: some View {
        GeometryReader { g in
            let full = Metrics.plot(g.size)
            let plot = CGRect(x: full.minX, y: Self.topSpace, width: full.width, height: max(20, g.size.height - Self.topSpace - Self.bottomSpace))
            ZStack(alignment: .topLeading) {
                Canvas { c, _ in draw(&c, plot) }
                ForEach(model.gains.indices, id: \.self) { i in band(i, plot) }
                Color.clear.contentShape(Rectangle())
                    .frame(width: plot.width, height: g.size.height)
                    .offset(x: plot.minX)
                    .gesture(dragging(plot))
                    .onContinuousHover(coordinateSpace: .named("equaliser")) { phase in
                        if case .active(let p) = phase { hovered = nearest(p.x, plot) } else { hovered = nil }
                    }
                    .help("Drag a slider. Hold Shift to draw across several. Double-click to return one to 0.")
                    .accessibilityHidden(true)
                LevelSlider(value: $model.level, tint: active)
                    .frame(width: Metrics.right - 20, height: g.size.height)
                    .offset(x: g.size.width - Metrics.right + 10)
            }
            .coordinateSpace(name: "equaliser")
        }
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.edge))
    }

    private func x(_ i: Int, _ plot: CGRect) -> CGFloat {
        plot.minX + plot.width * FrequencyAxis.position(model.layout.frequencies[i])
    }
    static func y(_ db: Double, _ plot: CGRect) -> CGFloat { plot.midY - plot.height / 2 * db / 12 }
    private func gain(_ y: CGFloat, _ plot: CGRect) -> Double {
        let v = Double((plot.midY - y) / (plot.height / 2)) * 12
        return abs(v) < 0.35 ? 0 : v                  // settles on zero
    }
    private func nearest(_ px: CGFloat, _ plot: CGRect) -> Int {
        model.gains.indices.min { abs(x($0, plot) - px) < abs(x($1, plot) - px) }!
    }

    private func draw(_ c: inout GraphicsContext, _ plot: CGRect) {
        for db in stride(from: -12.0, through: 12, by: 6) {
            let yy = Self.y(db, plot)
            c.stroke(Path { $0.move(to: CGPoint(x: plot.minX, y: yy)); $0.addLine(to: CGPoint(x: plot.maxX, y: yy)) },
                     with: .color(db == 0 ? Theme.gridStrong : Theme.grid), lineWidth: 1)
            let label = db == 0 ? "0 dB" : (db > 0 ? "+" : "−") + "\(Int(abs(db)))"
            c.draw(Text(label).font(Theme.label).foregroundStyle(Theme.inkThird), at: CGPoint(x: plot.minX - 8, y: yy), anchor: .trailing)
        }
        guard !model.isFlat else { return }
        var line = Path()
        for (k, db) in model.response.enumerated() {
            let p = CGPoint(x: plot.minX + plot.width * CGFloat(k) / CGFloat(model.response.count - 1), y: Self.y(min(max(db, -13.5), 13.5), plot))
            if k == 0 { line.move(to: p) } else { line.addLine(to: p) }
        }
        var fill = line
        fill.addLine(to: CGPoint(x: plot.maxX, y: plot.midY))
        fill.addLine(to: CGPoint(x: plot.minX, y: plot.midY))
        fill.closeSubpath()
        c.fill(fill, with: .color(active.opacity(0.12)))
        c.stroke(line, with: .color(active.opacity(0.75)), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
    }

    private func band(_ i: Int, _ plot: CGRect) -> some View {
        let f = model.layout.frequencies[i], g = model.gains[i], wide = model.layout == .ten
        let lit = drag?.band == i || (drag == nil && hovered == i)
        let unusable = f >= model.sampleRate * 0.47
        let tight = !wide && plot.width < 31 * 29                  // no room for plus signs or full-size text
        return ZStack(alignment: .topLeading) {
            Capsule().fill(Color.white.opacity(lit ? 0.24 : 0.12)).frame(width: 3, height: plot.height)
                .position(x: x(i, plot), y: plot.midY)
            RoundedRectangle(cornerRadius: 4)
                .fill(unusable ? Theme.inkThird : g == 0 && !lit ? Color(white: 0.72) : active)
                .overlay(Rectangle().fill(.black.opacity(0.45)).frame(height: 1.5).padding(.horizontal, wide ? 5 : 3))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.panel, lineWidth: 1))
                .frame(width: wide ? 30 : 18, height: wide ? 15 : 13)
                .position(x: x(i, plot), y: Self.y(g, plot))
            Text(tight && g > 0 ? String(signedDB(g).dropFirst()) : signedDB(g)).font(.system(size: wide ? 11.5 : tight ? 9 : 9.5, weight: .medium).monospacedDigit())
                .foregroundStyle(g == 0 ? Theme.inkThird : Theme.ink).fixedSize()
                .position(x: x(i, plot), y: 13)
            Text(shortFrequency(f)).font(.system(size: wide ? 11 : tight ? 8.5 : 9.5).monospacedDigit())
                .foregroundStyle(lit ? Theme.ink : Theme.inkSecond).fixedSize()
                .position(x: x(i, plot), y: plot.maxY + 14)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(shortFrequency(f)) hertz")
        .accessibilityValue("\(signedDB(g)) decibels")
        .accessibilityAdjustableAction { model.setGain(i, g + ($0 == .increment ? 1 : -1)) }
    }

    private func dragging(_ plot: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("equaliser"))
            .onChanged { v in
                let sweeping = NSEvent.modifierFlags.contains(.shift)
                if drag == nil {
                    let b = nearest(v.startLocation.x, plot)
                    let knob = Self.y(model.gains[b], plot)
                    // Picked up by the knob it moves from where it is; elsewhere it jumps to the pointer.
                    let grabbed = abs(v.startLocation.y - knob) < 11
                    drag = Drag(band: b, offset: grabbed && !sweeping ? knob - v.startLocation.y : 0)
                    if grabbed && !sweeping { return }
                }
                guard var d = drag else { return }
                if hypot(v.translation.width, v.translation.height) > 2 { d.moved = true }
                if sweeping {
                    d.offset = 0
                    let b = nearest(v.location.x, plot)
                    // A fast sweep can skip over sliders between two readings: fill those in.
                    let to = gain(v.location.y, plot), from = model.gains[d.band]
                    if abs(b - d.band) > 1 {
                        for k in min(b, d.band)...max(b, d.band) where k != d.band {
                            model.setGain(k, from + (to - from) * Double(k - d.band) / Double(b - d.band))
                        }
                    }
                    d.band = b
                }
                if d.moved || d.offset == 0 { model.setGain(d.band, gain(v.location.y + d.offset, plot)) }
                drag = d
            }
            .onEnded { _ in
                guard let d = drag else { return }
                drag = nil
                if d.moved { lastClick = nil; return }
                if let c = lastClick, c.band == d.band, Date().timeIntervalSince(c.at) < 0.4 {
                    model.setGain(d.band, 0)
                    lastClick = nil
                } else { lastClick = (d.band, Date()) }
            }
    }
}

/// Overall level, on the same scale as the bands.
private struct LevelSlider: View {
    @Binding var value: Double
    let tint: Color
    @State private var offset: CGFloat?
    @State private var lastClick = Date.distantPast

    var body: some View {
        GeometryReader { g in
            let plot = CGRect(x: 0, y: 30, width: g.size.width, height: max(20, g.size.height - 56))
            ZStack(alignment: .topLeading) {
                Capsule().fill(Color.white.opacity(0.12)).frame(width: 3, height: plot.height).position(x: plot.midX, y: plot.midY)
                RoundedRectangle(cornerRadius: 4).fill(value == 0 ? Color(white: 0.72) : tint)
                    .overlay(Rectangle().fill(.black.opacity(0.45)).frame(height: 1.5).padding(.horizontal, 6))
                    .frame(width: 36, height: 15)
                    .position(x: plot.midX, y: EqualiserPanel.y(value, plot))
                Text(signedDB(value)).font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(value == 0 ? Theme.inkThird : Theme.ink).position(x: plot.midX, y: 13)
                Text("Level").font(.system(size: 11)).foregroundStyle(Theme.inkSecond).position(x: plot.midX, y: plot.maxY + 14)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                if offset == nil {
                    let knob = EqualiserPanel.y(value, plot)
                    offset = abs(v.startLocation.y - knob) < 11 ? knob - v.startLocation.y : 0
                }
                let db = Double((plot.midY - v.location.y - offset!) / (plot.height / 2)) * 12
                value = abs(db) < 0.35 ? 0 : (min(max(db, -12), 12) * 10).rounded() / 10
            }.onEnded { v in
                offset = nil
                guard hypot(v.translation.width, v.translation.height) < 3 else { return }
                if Date().timeIntervalSince(lastClick) < 0.4 { value = 0 }
                lastClick = Date()
            })
            .help("Overall level. Double-click to return to 0.")
        }
        .accessibilityElement()
        .accessibilityLabel("Level")
        .accessibilityValue("\(signedDB(value)) decibels")
        .accessibilityAdjustableAction { value = min(max(value + ($0 == .increment ? 1 : -1), -12), 12) }
    }
}
