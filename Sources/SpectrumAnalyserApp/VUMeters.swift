import SpectrumCore
import SwiftUI
import simd

/// The colour of the light behind the meters.
enum MeterFace: String, CaseIterable, Codable {
    case lime, amber, ivory, blue, night
    var title: String {
        switch self {
        case .lime: return "Lime"
        case .amber: return "Amber"
        case .ivory: return "Ivory"
        case .blue: return "Ice Blue"
        case .night: return "Night"
        }
    }
    private var colours: (centre: UInt32, edge: UInt32, ink: UInt32, mark: UInt32) {
        switch self {
        case .lime: return (0xD2F56A, 0x86BE2C, 0x1B2A0E, 0xD2561A)
        case .amber: return (0xFFDC8C, 0xD08A2E, 0x2E1B08, 0xC22F12)
        case .ivory: return (0xFFF9E8, 0xD9CAA4, 0x1F1B15, 0xC8321A)
        case .blue: return (0xD6F2FF, 0x62ABD8, 0x0B2231, 0xD1481A)
        case .night: return (0x2A2F38, 0x101317, 0xE9E6DC, 0xFF7A33)
        }
    }
    static func rgb(_ h: UInt32) -> SIMD4<Float> { [Float(h >> 16 & 255) / 255, Float(h >> 8 & 255) / 255, Float(h & 255) / 255, 1] }
    private static func colour(_ h: UInt32) -> Color { let c = rgb(h); return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z)) }
    var centre: Color { Self.colour(colours.centre) }
    var edge: Color { Self.colour(colours.edge) }
    var ink: Color { Self.colour(colours.ink) }
    /// For the highest level lately, and everything over 0 VU.
    var mark: Color { Self.colour(colours.mark) }
    var needle: SIMD4<Float> { Self.rgb(colours.ink) }
    var highestNeedle: SIMD4<Float> { Self.rgb(colours.mark) }

    var swatch: NSImage {
        NSImage(size: NSSize(width: 34, height: 12), flipped: false) { r in
            NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).addClip()
            NSGradient(colors: [NSColor(edge), NSColor(centre), NSColor(edge)])?.draw(in: r, angle: 0)
            return true
        }
    }
}

/// The level that reads 0 VU.
enum MeterZero: Int, CaseIterable, Codable {
    case auto = 0, ten = -10, fourteen = -14, eighteen = -18, twenty = -20
    var title: String { self == .auto ? "Automatic" : "−\(-rawValue) dB" }
}

/// Where everything on one meter goes. Measured in a space 540 wide, then scaled to fit.
struct MeterDial {
    static let size = CGSize(width: 540, height: 368)
    static let face = CGRect(x: 27, y: 28, width: 486, height: 288)
    static let centre = CGPoint(x: 270, y: 374), radius: CGFloat = 245, swing = 42.0      // degrees either side
    static let most = pow(10, 3.0 / 20)                                                   // +3 VU, as a multiple of 0 VU
    let origin: CGPoint, scale: CGFloat

    /// The left and right meters, side by side in the middle of the space.
    static func pair(in space: CGSize, bare: Bool) -> [MeterDial] {
        let margin: CGFloat = bare ? 36 : 12, gap: CGFloat = 22
        let s = max(0.05, min((space.width - margin * 2) / (size.width * 2 + gap), (space.height - margin * 2) / size.height))
        let x = (space.width - (size.width * 2 + gap) * s) / 2, y = (space.height - size.height * s) / 2
        return [0, 1].map { MeterDial(origin: CGPoint(x: x + CGFloat($0) * (size.width + gap) * s, y: y), scale: s) }
    }

    /// Like a real one, the needle moves evenly with voltage, which is what bunches up the low end of the scale.
    static func angle(_ multiple: Double) -> Double { (-swing + 2 * swing * min(max(multiple / most, 0), 1.02)) * .pi / 180 }
    static func angle(vu: Double) -> Double { angle(pow(10, vu / 20)) }
    static func point(_ r: CGFloat, _ angle: Double) -> CGPoint { CGPoint(x: centre.x + r * sin(angle), y: centre.y - r * cos(angle)) }

    /// The visible part of a needle, in the view's own points.
    func needle(_ multiple: Double, from foot: CGFloat = 312, to r: CGFloat = 278, shift: CGPoint = .zero) -> [CGPoint] {
        let a = Self.angle(multiple)
        return [Self.point((Self.centre.y - foot) / cos(a), a), Self.point(r, a)].map {
            CGPoint(x: origin.x + ($0.x + shift.x) * scale, y: origin.y + ($0.y + shift.y) * scale)
        }
    }
}

/// Everything on the meters that stays still and lies behind the needles.
struct MeterFaces: View, Equatable {
    let face: MeterFace
    let bare: Bool

    var body: some View {
        Canvas { c, size in
            for (side, d) in MeterDial.pair(in: size, bare: bare).enumerated() {
                var m = c
                m.translateBy(x: d.origin.x, y: d.origin.y)
                m.scaleBy(x: d.scale, y: d.scale)
                surround(m)
                light(m)
                scale(m)
                m.draw(Text(side == 0 ? "LEFT" : "RIGHT").font(Self.font(17)).foregroundStyle(face.ink.opacity(0.75)), at: CGPoint(x: 50, y: 55), anchor: .leading)
                m.draw(Text("VU").font(Self.font(46, .light)).foregroundStyle(face.ink), at: CGPoint(x: 270, y: 222), anchor: .center)
                screw(m, CGPoint(x: 176, y: 288), turned: side == 0 ? 0.5 : -0.3)
                screw(m, CGPoint(x: 364, y: 288), turned: side == 0 ? -0.7 : 0.9)
            }
        }
    }

    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight).width(.condensed) }

    private func metal(_ light: Double) -> Gradient {
        func g(_ v: Double) -> Color { Color(red: v * light, green: v * light * 0.985, blue: v * light * 0.93) }
        return Gradient(stops: [.init(color: g(0.72), location: 0), .init(color: g(0.44), location: 0.12), .init(color: g(0.34), location: 0.5),
                                .init(color: g(0.42), location: 0.85), .init(color: g(0.58), location: 1)])
    }

    private func surround(_ c: GraphicsContext) {
        let outer = Path(roundedRect: CGRect(x: 0, y: 0, width: 540, height: 343), cornerRadius: 38, style: .continuous)
        var lug = Path()                                  // the tongue that holds the adjusting screw
        lug.move(to: CGPoint(x: 196, y: 340))
        lug.addCurve(to: CGPoint(x: 236, y: 366), control1: CGPoint(x: 222, y: 342), control2: CGPoint(x: 220, y: 366))
        lug.addLine(to: CGPoint(x: 304, y: 366))
        lug.addCurve(to: CGPoint(x: 344, y: 340), control1: CGPoint(x: 320, y: 366), control2: CGPoint(x: 318, y: 342))
        lug.closeSubpath()
        c.fill(lug, with: .linearGradient(metal(0.95), startPoint: CGPoint(x: 0, y: 300), endPoint: CGPoint(x: 0, y: 368)))
        c.fill(outer, with: .linearGradient(metal(1), startPoint: .zero, endPoint: CGPoint(x: 0, y: 343)))
        c.stroke(Path(roundedRect: CGRect(x: 1, y: 1, width: 538, height: 341), cornerRadius: 37, style: .continuous),
                 with: .linearGradient(Gradient(colors: [.white.opacity(0.55), .white.opacity(0.05), .white.opacity(0.18)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: 343)), lineWidth: 1.5)
        // A dark step down to the glass.
        c.fill(Path(roundedRect: MeterDial.face.insetBy(dx: -9, dy: -9), cornerRadius: 30, style: .continuous), with: .color(Color(white: 0.05)))
        c.stroke(Path(roundedRect: MeterDial.face.insetBy(dx: -9.5, dy: -9.5), cornerRadius: 30.5, style: .continuous),
                 with: .linearGradient(Gradient(colors: [.black.opacity(0.7), .white.opacity(0.35)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: 343)), lineWidth: 1.5)
        // The adjusting screw.
        let knob = CGRect(x: 254, y: 327, width: 32, height: 32)
        c.fill(Path(ellipseIn: knob.insetBy(dx: -2, dy: -2).offsetBy(dx: 0, dy: 1.5)), with: .color(.black.opacity(0.55)))
        c.fill(Path(ellipseIn: knob), with: .linearGradient(Gradient(colors: [Color(white: 0.94), Color(white: 0.52)]), startPoint: CGPoint(x: 260, y: 327), endPoint: CGPoint(x: 280, y: 359)))
        c.stroke(Path(ellipseIn: knob.insetBy(dx: 3, dy: 3)), with: .color(.white.opacity(0.5)), lineWidth: 1)
        c.stroke(Path { $0.move(to: CGPoint(x: 270, y: 331)); $0.addLine(to: CGPoint(x: 270, y: 344)) }, with: .color(Color(white: 0.12)), lineWidth: 2.5)
    }

    private func light(_ c: GraphicsContext) {
        let f = MeterDial.face, shape = Path(roundedRect: f, cornerRadius: 22, style: .continuous)
        c.fill(shape, with: .radialGradient(Gradient(stops: [.init(color: face.centre, location: 0), .init(color: face.centre, location: 0.25), .init(color: face.edge, location: 1)]),
                                            center: CGPoint(x: f.midX, y: f.midY - 10), startRadius: 0, endRadius: 320))
        // The case throws a shadow round the edge, deepest at the top.
        var inside = c
        inside.clip(to: shape)
        for i in 1...40 {
            inside.stroke(Path(roundedRect: f.offsetBy(dx: 0, dy: 2), cornerRadius: 22, style: .continuous),
                          with: .color(.black.opacity(0.03 * pow(1 - Double(i) / 41, 1.5))), lineWidth: CGFloat(i) * 1.6)
        }
    }

    private func scale(_ c: GraphicsContext) {
        typealias D = MeterDial
        let r = D.radius, ink = face.ink
        func arc(_ radius: CGFloat, _ a: Double, _ b: Double) -> Path {
            Path { $0.addArc(center: D.centre, radius: radius, startAngle: .radians(a - .pi / 2), endAngle: .radians(b - .pi / 2), clockwise: false) }
        }
        func tick(_ a: Double, _ from: CGFloat, _ to: CGFloat) -> Path { Path { $0.move(to: D.point(from, a)); $0.addLine(to: D.point(to, a)) } }
        func text(_ s: String, _ size: CGFloat, _ radius: CGFloat, _ a: Double, _ colour: Color) {
            var t = c
            let p = D.point(radius, a)
            t.translateBy(x: p.x, y: p.y)
            t.rotate(by: .radians(a))
            t.draw(Text(s).font(Self.font(size)).foregroundStyle(colour), at: .zero, anchor: .center)
        }
        let zero = D.angle(vu: 0), top = D.angle(vu: 3)
        // Over 0 VU.
        var band = arc(r + 15, zero, top)
        band.addLine(to: D.point(r, top))
        band.addArc(center: D.centre, radius: r, startAngle: .radians(top - .pi / 2), endAngle: .radians(zero - .pi / 2), clockwise: true)
        band.closeSubpath()
        c.fill(band, with: .color(face.mark.opacity(0.55)))
        c.stroke(arc(r, D.angle(0), zero), with: .color(ink), lineWidth: 2.5)
        c.stroke(arc(r, zero, top), with: .color(face.mark), lineWidth: 2.5)

        let small: [Double] = [-15, -12, -9, -8, -6, -5.5, -4.5, -4, -3.5, -2.5, -1.5, -0.5, 0.5, 1.5, 2.5]
        for v in small { c.stroke(tick(D.angle(vu: v), r, r + 15), with: .color(v > 0 ? face.mark : ink.opacity(0.85)), lineWidth: 1.2) }
        for v in [-20.0, -10, -7, -5, -3, -2, -1, 0, 1, 2, 3] {
            let a = D.angle(vu: v), colour = v > 0 ? face.mark : ink
            c.stroke(tick(a, r, r + 28), with: .color(colour), lineWidth: 1.8)
            text(v == 0 ? "0" : v > 0 ? "+\(Int(v))" : "−\(Int(-v))", 23, r + 45, a, colour)
        }
        for p in stride(from: 0.0, through: 100, by: 20) {
            let a = D.angle(p / 100), dot = D.point(r - 11, a)
            c.fill(Path(ellipseIn: CGRect(x: dot.x - 1.8, y: dot.y - 1.8, width: 3.6, height: 3.6)), with: .color(ink))
            text("\(Int(p))", 13, r - 24, a, ink.opacity(0.85))
        }
    }

    private func screw(_ c: GraphicsContext, _ p: CGPoint, turned: Double) {
        let r = CGRect(x: p.x - 12, y: p.y - 12, width: 24, height: 24)
        c.fill(Path(ellipseIn: r.offsetBy(dx: 1, dy: 2.5)), with: .color(.black.opacity(0.35)))
        c.fill(Path(ellipseIn: r), with: .linearGradient(Gradient(colors: [Color(white: 0.86), Color(red: 0.30, green: 0.34, blue: 0.40)]),
                                                         startPoint: CGPoint(x: r.minX + 4, y: r.minY), endPoint: CGPoint(x: r.maxX - 4, y: r.maxY)))
        c.stroke(Path(ellipseIn: r.insetBy(dx: 0.5, dy: 0.5)), with: .color(.black.opacity(0.45)), lineWidth: 1)
        for a in [turned, turned + .pi / 2] {
            let x = cos(a) * 6.5, y = sin(a) * 6.5
            c.stroke(Path { $0.move(to: CGPoint(x: p.x - x, y: p.y - y)); $0.addLine(to: CGPoint(x: p.x + x, y: p.y + y)) }, with: .color(Color(white: 0.10)), lineWidth: 3)
        }
    }
}

/// What lies over the needles: the cover at their foot, the readings, the overload lamps and the glass.
struct MeterFronts: View {
    let model: AppModel
    let live: LiveDisplay?
    let bare: Bool

    var body: some View {
        ZStack {
            Canvas { c, size in
                for d in MeterDial.pair(in: size, bare: bare) {
                    var m = c
                    m.translateBy(x: d.origin.x, y: d.origin.y)
                    m.scaleBy(x: d.scale, y: d.scale)
                    cover(m)
                }
            }
            TimelineView(.periodic(from: .now, by: 0.2)) { t in
                Canvas { c, size in
                    _ = t.date
                    for (side, d) in MeterDial.pair(in: size, bare: bare).enumerated() {
                        var m = c
                        m.translateBy(x: d.origin.x, y: d.origin.y)
                        m.scaleBy(x: d.scale, y: d.scale)
                        readings(m, side)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func cover(_ c: GraphicsContext) {
        let f = MeterDial.face
        var inside = c
        inside.clip(to: Path(roundedRect: f, cornerRadius: 22, style: .continuous))
        let plate = Path(roundedRect: CGRect(x: 192, y: 303, width: 156, height: 30), cornerRadius: 9)
        let dome = Path(ellipseIn: CGRect(x: 222, y: 264, width: 96, height: 96))
        inside.fill(plate.offsetBy(dx: 0, dy: -2), with: .color(.black.opacity(0.3)))
        inside.fill(plate, with: .color(Color(white: 0.09)))
        inside.fill(dome, with: .radialGradient(Gradient(colors: [Color(white: 0.32), Color(white: 0.08), Color(white: 0.03)]), center: CGPoint(x: 258, y: 282), startRadius: 2, endRadius: 60))
        inside.stroke(dome, with: .color(.black.opacity(0.6)), lineWidth: 1.5)
        let hub = CGRect(x: 253, y: 294, width: 34, height: 34)
        inside.fill(Path(ellipseIn: hub), with: .linearGradient(Gradient(colors: [Color(white: 0.42), Color(white: 0.10)]), startPoint: CGPoint(x: 262, y: 294), endPoint: CGPoint(x: 278, y: 322)))
        // Light from above on the glass.
        var glare = Path()
        glare.move(to: CGPoint(x: f.minX, y: f.minY))
        glare.addLine(to: CGPoint(x: f.maxX, y: f.minY))
        glare.addLine(to: CGPoint(x: f.maxX, y: f.minY + 36))
        glare.addQuadCurve(to: CGPoint(x: f.minX, y: f.minY + 104), control: CGPoint(x: f.midX, y: f.minY + 52))
        glare.closeSubpath()
        inside.fill(glare, with: .linearGradient(Gradient(colors: [.white.opacity(model.meterFace == .night ? 0.10 : 0.22), .white.opacity(0.03)]),
                                                 startPoint: CGPoint(x: 0, y: f.minY), endPoint: CGPoint(x: 0, y: f.minY + 100)))
    }

    private func readings(_ c: GraphicsContext, _ side: Int) {
        let face = model.meterFace, ink = face.ink, vu = live?.vu
        func box(_ title: String, _ dB: Double?, _ x: CGFloat, _ colour: Color, right: Bool) {
            let r = CGRect(x: x, y: 266, width: 94, height: 36)
            c.stroke(Path(roundedRect: r, cornerRadius: 6), with: .color(ink.opacity(0.35)), lineWidth: 1.2)
            c.draw(Text(title).font(MeterFaces.font(13, .medium)).foregroundStyle(ink.opacity(0.8)), at: CGPoint(x: right ? r.maxX : r.minX, y: 257), anchor: right ? .trailing : .leading)
            let s = dB.map { $0 <= -80 ? "––" : String(format: "%.1f", $0).replacingOccurrences(of: "-", with: "−") } ?? "––"
            c.draw(Text(s).font(MeterFaces.font(25, .light).monospacedDigit()).foregroundStyle(colour), at: CGPoint(x: r.midX, y: r.midY), anchor: .center)
        }
        box("CURRENT", vu?.shown[side].now, 46, ink, right: false)
        box("MAX.", vu?.shown[side].highest, 400, face.mark, right: true)

        let zero = Int((vu?.zero ?? -14).rounded())
        c.draw(Text("0 VU = \(zero < 0 ? "−\(-zero)" : "0") dB").font(MeterFaces.font(14)).foregroundStyle(ink.opacity(0.7)), at: CGPoint(x: 492, y: 54), anchor: .trailing)

        // The overload lamp.
        let lit = vu?.overload[side] ?? 0, lamp = CGRect(x: 476, y: 196, width: 16, height: 16)
        if lit > 0 {
            c.fill(Path(ellipseIn: lamp.insetBy(dx: -15, dy: -15)),
                   with: .radialGradient(Gradient(colors: [Color(red: 1, green: 0.2, blue: 0.1).opacity(0.75 * lit), .clear]), center: CGPoint(x: lamp.midX, y: lamp.midY), startRadius: 4, endRadius: 23))
        }
        c.fill(Path(ellipseIn: lamp.insetBy(dx: -1.5, dy: -1.5)), with: .color(.black.opacity(0.5)))
        c.fill(Path(ellipseIn: lamp), with: .radialGradient(Gradient(colors: [Color(red: 0.34 + 0.66 * lit, green: 0.10 + 0.35 * lit, blue: 0.08 + 0.2 * lit), Color(red: 0.14 + 0.72 * lit, green: 0.03, blue: 0.02)]),
                                                          center: CGPoint(x: lamp.minX + 6, y: lamp.minY + 5), startRadius: 0, endRadius: 11))
        c.draw(Text("OL").font(MeterFaces.font(15)).foregroundStyle(ink.opacity(0.85)), at: CGPoint(x: lamp.midX, y: 224), anchor: .center)
    }
}

/// What the meters are showing, worked out once per frame.
struct MeterLevels {
    private(set) var needles = [VUMeter(), VUMeter()]
    /// The level that reads 0 VU, in dB.
    private(set) var zero = -14.0
    /// The readings in dB, changed a few times a second so that they can be read.
    private(set) var shown = [(now: -100.0, highest: -100.0), (now: -100.0, highest: -100.0)]
    /// How brightly each overload lamp is lit, 0...1.
    private(set) var overload = [0.0, 0.0]
    private var reference = VUReference(), average = [0.0, 0.0], sinceShown = 1.0

    /// average and peak are for the sound since the last frame, or nil if none has arrived.
    mutating func update(_ new: (average: [Double], peak: [Float])?, isLive: Bool, zero choice: MeterZero, dt: Double) {
        if let new { average = new.average } else if !isLive { average = [0, 0] }
        for i in 0..<2 {
            needles[i].update(average: average[i], dt: dt)
            // Full scale: there is nothing above it. Stays lit long enough to notice, then fades.
            overload[i] = (new?.peak[i] ?? 0) >= 0.9999 ? 1.5 : max(0, overload[i] - dt * 1.2)
        }
        reference.follow(VUMeter.dB(max(needles[0].level, needles[1].level)), dt: dt)
        zero = choice == .auto ? reference.level : Double(choice.rawValue)
        sinceShown += dt
        if sinceShown >= 0.25 {
            sinceShown = 0
            shown = needles.map { (VUMeter.dB($0.level), VUMeter.dB($0.highest)) }
        }
    }

    /// A level as a multiple of the one that reads 0 VU.
    func multiple(_ level: Double) -> Double { level / pow(10, zero / 20) }
}
