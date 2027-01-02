import AppKit
import Metal
import QuartzCore
import SpectrumCore
import SwiftUI
import simd

/// Draws the moving parts of the picture: spectrum, waterfall and level meters.
@MainActor
final class SpectrumRenderer {
    private struct Vertex {
        var position: SIMD2<Float>      // points, y down
        var local: SIMD2<Float>         // y: height above the baseline in points; x: fraction of full height
        var colour: SIMD4<Float>
        var kind: Float                 // 0 plain, 1 segmented bar, 2 solid fill, 3 segmented bar in its own colour, 4 solid fill in its own colour
        var pad: Float = 0
        var pad2: SIMD2<Float> = .zero
    }
    private struct Uniforms {
        var size: SIMD2<Float>
        var newest: Float, rows: Float, rowFraction: Float      // the waterfall's place in its texture
        var quietest: Float, range: Float                       // dB, from its darkest colour to its brightest
        var liftLow: Float, liftHigh: Float                     // dB, at the ends of the frequency axis
        var pad: Float = 0
    }

    /// Where one curve goes and how it looks. Its shape is worked out from the levels by the graphics processor.
    private struct Curve {
        var size: SIMD2<Float>, origin: SIMD2<Float>        // origin: the left end of its baseline
        var step: Float, tall: Float, ceiling: Float        // points
        var bottomDB: Float, spanDB: Float, reach: Float
        var pitchStep: Float
        var last: UInt32
        var fillTop: Float, fillFoot: Float                 // how strongly the colour shows under the line
        var fade: Float, pale: Float                        // the line: towards the panel, towards white
        var byPitch: Float
        var width: Float = 1, alpha: Float = 1
        var isHidden: Float = 0                             // partly, by the next curve forward
        var flip: Float = 0                                 // if not 0, turn upside down: twice the height to turn about
    }

    static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Vertex { float2 position; float2 local; float4 colour; float kind; float pad; float2 pad2; };
    struct Uniforms { float2 size; float newest; float rows; float rowFraction; float quietest; float range; float liftLow; float liftHigh; float pad; };
    struct Varying { float4 position [[position]]; float2 local; float4 colour; float kind; };

    vertex Varying shape_vertex(uint id [[vertex_id]], const device Vertex *v [[buffer(0)]], constant Uniforms &u [[buffer(1)]]) {
        Vertex a = v[id];
        Varying o;
        o.position = float4(a.position.x / u.size.x * 2 - 1, 1 - a.position.y / u.size.y * 2, 0, 1);
        o.local = a.local; o.colour = a.colour; o.kind = a.kind;
        return o;
    }

    struct Curve {
        float2 size, origin;
        float step, tall, ceiling, bottomDB, spanDB, reach, pitchStep;
        uint last;
        float fillTop, fillFoot, fade, pale, byPitch, width, alpha, isHidden, flip;
    };
    constant float3 panel = float3(\(BarColours.quiet.x), \(BarColours.quiet.y), \(BarColours.quiet.z));

    static float curve_height(int i, const device float *levels, constant Curve &c) {
        return clamp((levels[clamp(i, 0, int(c.last))] - c.bottomDB) / c.spanDB, 0.0, 1.0);
    }
    static float2 curve_point(int i, const device float *levels, constant Curve &c) {
        return float2(c.origin.x + c.step * clamp(i, 0, int(c.last)), max(c.ceiling, c.origin.y - c.tall * curve_height(i, levels, c)));
    }
    // Everything is worked out the right way up. This turns it over at the end, if it is to be.
    static float4 curve_place(float2 p, constant Curve &c) {
        float y = c.flip > 0 ? c.flip - p.y : p.y;
        return float4(p.x / c.size.x * 2 - 1, 1 - y / c.size.y * 2, 0, 1);
    }
    static float3 curve_colour(int i, const device float *levels, constant Curve &c, constant float4 *scheme) {
        float t = c.byPitch > 0 ? i * c.pitchStep : curve_height(i, levels, c) / c.reach;
        return scheme[int(clamp(t, 0.0, 1.0) * \(BarColours.tableSize - 1) + 0.5)].rgb;
    }

    // Two corners for each level: on the curve, then on the baseline, or just inside the next curve
    // forward (n) if that hides the rest. n may have two points for each of these.
    vertex Varying curve_fill(uint id [[vertex_id]], const device float *levels [[buffer(0)]], constant Curve &c [[buffer(1)]],
                              constant float4 *scheme [[buffer(2)]], const device float *nearer [[buffer(3)]], constant Curve &n [[buffer(4)]]) {
        int i = id / 2;
        bool foot = id & 1;
        float2 p = curve_point(i, levels, c);
        float up = 1;                                   // how far up from the baseline to the curve
        if (foot) {
            float top = p.y, low = c.origin.y;
            if (c.isHidden > 0) {
                int every = n.last > c.last ? 2 : 1, j = i * every;
                float lowest = max3(curve_point(j - 1, nearer, n).y, curve_point(j, nearer, n).y, curve_point(j + 1, nearer, n).y);
                low = clamp(lowest + 3, top, max(top, low));
            }
            p.y = low;
            up = c.origin.y - top > 0.01 ? (c.origin.y - low) / (c.origin.y - top) : 0;
        }
        Varying o;
        o.position = curve_place(p, c);
        o.local = float2(up * curve_height(i, levels, c) / c.reach, mix(c.fillFoot, c.fillTop, up));
        o.colour = float4(curve_colour(i, levels, c, scheme), 1);
        o.kind = c.byPitch > 0 ? 4 : 2;
        return o;
    }

    // Two corners for each level: either side of the line.
    vertex Varying curve_line(uint id [[vertex_id]], const device float *levels [[buffer(0)]], constant Curve &c [[buffer(1)]],
                              constant float4 *scheme [[buffer(2)]]) {
        int i = id / 2;
        float2 along = curve_point(i + 1, levels, c) - curve_point(i - 1, levels, c);
        float2 across = float2(-along.y, along.x) / max(length(along), 0.001) * c.width / 2;
        float2 p = curve_point(i, levels, c) + (id & 1 ? across : -across);
        Varying o;
        o.position = curve_place(p, c);
        o.local = float2(0);
        o.colour = float4(mix(mix(panel, curve_colour(i, levels, c, scheme), c.fade), float3(1), c.pale), c.alpha);
        o.kind = 0;
        return o;
    }

    fragment float4 shape_fragment(Varying in [[stage_in]], constant float4 *scheme [[buffer(2)]]) {
        float4 c = in.colour;
        if (in.kind > 3.5 || (in.kind > 1.5 && in.kind < 2.5)) {
            // Under a curve: local.x is the height for the colour, local.y how strongly it shows over the panel.
            if (in.kind < 3.5) c.rgb = scheme[int(clamp(in.local.x, 0.0, 1.0) * \(BarColours.tableSize - 1) + 0.5)].rgb;
            c.rgb = mix(panel, c.rgb, in.local.y);
        } else if (in.kind > 0.5) {
            if (in.kind < 1.5) c.rgb = scheme[int(clamp(in.local.x, 0.0, 1.0) * \(BarColours.tableSize - 1) + 0.5)].rgb;
            else c.rgb *= 0.55 + 0.45 * min(in.local.x, 1.0);
            float p = fmod(in.local.y, 6.0), w = fwidth(in.local.y);
            c.a *= smoothstep(0.0, w, p) * (1 - smoothstep(4.5, 4.5 + w, p));
        }
        return float4(c.rgb * c.a, c.a);
    }

    fragment float4 waterfall_fragment(Varying in [[stage_in]], constant Uniforms &u [[buffer(1)]],
                                       texture2d<float> t [[texture(0)]], texture2d<float> colours [[texture(1)]]) {
        constexpr sampler s(filter::linear, s_address::clamp_to_edge, t_address::repeat);
        constexpr sampler look(filter::linear, address::clamp_to_edge);
        float pitch = in.local.x, age = max(in.local.y - u.rowFraction, 0.0);       // rows since the newest
        float row = (fmod(u.newest - age + 2 * u.rows, u.rows) + 0.5) / u.rows;
        // Several readings share each pixel in a small window: use them all, so that thin lines stay whole.
        float2 wide = float2(dfdx(pitch), dfdy(pitch));
        float across = abs(wide.x) + abs(wide.y), level = 0;
        for (int i = 0; i < 4; i++) level += t.sample(s, float2(pitch + across * (i * 0.25 - 0.375), row)).r / 4;
        float db = (level - 1) * \(-SpectrumAnalyser.floorDB) + mix(u.liftLow, u.liftHigh, pitch);
        return float4(colours.sample(look, float2(clamp((db - u.quietest) / u.range, 0.0, 1.0) * \(1 - 1 / Float(BarColours.tableSize)) + \(0.5 / Float(BarColours.tableSize)), pitch)).rgb, 1);
    }
    """

    let device: MTLDevice
    let live: LiveDisplay
    private unowned let model: AppModel
    private let queue: MTLCommandQueue
    private let shapes: MTLRenderPipelineState, waterfall: MTLRenderPipelineState
    private let curveFill: MTLRenderPipelineState, curveLine: MTLRenderPipelineState
    private let texture: MTLTexture, waterfallColours: MTLTexture
    private var newest = 0
    private var buffers: [MTLBuffer] = []
    private var nextBuffer = 0
    private let inFlight = DispatchSemaphore(value: 3)
    private var multisample: MTLTexture?
    private var vertices: [Vertex] = []
    private var curves: [[([Float], Curve)]] = []       // for each side, furthest first
    private var colours = BarColours.blue
    private var colourTable = BarColours.blue.table
    static let rows = 720                               // 12 seconds, of which a few rows are never shown
    static let shownRows = rows - 8
    static let shownSeconds = Double(shownRows) / LiveDisplay.waterfallRowsPerSecond
    static let format = MTLPixelFormat.bgra8Unorm

    init?(model: AppModel) {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { return nil }
        device = d; queue = q
        self.model = model
        live = LiveDisplay(model: model)
        do {
            let library = try d.makeLibrary(source: Self.shader, options: nil)
            func pipeline(_ fragment: String, _ vertex: String = "shape_vertex") throws -> MTLRenderPipelineState {
                let p = MTLRenderPipelineDescriptor()
                p.vertexFunction = library.makeFunction(name: vertex)
                p.fragmentFunction = library.makeFunction(name: fragment)
                p.rasterSampleCount = 4
                let c = p.colorAttachments[0]!
                c.pixelFormat = Self.format
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .one
                c.sourceAlphaBlendFactor = .one
                c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                return try d.makeRenderPipelineState(descriptor: p)
            }
            shapes = try pipeline("shape_fragment")
            waterfall = try pipeline("waterfall_fragment")
            curveFill = try pipeline("shape_fragment", "curve_fill")
            curveLine = try pipeline("shape_fragment", "curve_line")
        } catch {
            NSLog("Spectrum Analyser: %@", "\(error)")
            return nil
        }
        let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: LiveDisplay.waterfallColumns, height: Self.rows, mipmapped: false)
        t.storageMode = .shared
        guard let tex = d.makeTexture(descriptor: t) else { return nil }
        texture = tex
        let ct = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: BarColours.tableSize, height: BarColours.pitchSteps, mipmapped: false)
        ct.storageMode = .shared
        guard let look = d.makeTexture(descriptor: ct) else { return nil }
        waterfallColours = look
        let blank = [UInt8](repeating: 0, count: LiveDisplay.waterfallColumns * Self.rows)
        tex.replace(region: MTLRegionMake2D(0, 0, LiveDisplay.waterfallColumns, Self.rows), mipmapLevel: 0, withBytes: blank, bytesPerRow: LiveDisplay.waterfallColumns)
        for _ in 0..<3 {
            guard let b = d.makeBuffer(length: 24_000 * MemoryLayout<Vertex>.stride, options: .storageModeShared) else { return nil }
            buffers.append(b)
        }
        loadColours()
    }

    private func loadColours() {
        colours = model.barColours
        colourTable = colours.table
        let bytes = colours.waterfallTable.flatMap { c in (0..<4).map { UInt8((c[$0] * 255).rounded()) } }
        waterfallColours.replace(region: MTLRegionMake2D(0, 0, BarColours.tableSize, BarColours.pitchSteps), mipmapLevel: 0,
                                 withBytes: bytes, bytesPerRow: BarColours.tableSize * 4)
    }

    func update(dt: Double) {
        live.update(dt: dt)
        for r in live.newRows {
            newest = (newest + 1) % Self.rows
            texture.replace(region: MTLRegionMake2D(0, newest, LiveDisplay.waterfallColumns, 1), mipmapLevel: 0,
                            withBytes: r, bytesPerRow: LiveDisplay.waterfallColumns)
        }
    }

    // MARK: Shapes

    private func quad(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ c: SIMD4<Float>, kind: Float = 0, base: CGFloat = 0, full: CGFloat = 1) {
        func v(_ x: CGFloat, _ y: CGFloat) -> Vertex {
            Vertex(position: [Float(x), Float(y)], local: [Float(abs(base - y) / full), Float(abs(base - y))], colour: c, kind: kind)
        }
        let a = v(x0, y0), b = v(x1, y0), d = v(x0, y1), e = v(x1, y1)
        vertices += [a, b, d, b, e, d]
    }

    private func line(_ points: [CGPoint], width: CGFloat, _ c: SIMD4<Float>) {
        guard points.count > 1 else { return }
        var edge: [(CGPoint, CGPoint)] = []
        for i in points.indices {
            let a = points[max(0, i - 1)], b = points[min(points.count - 1, i + 1)]
            let dx = b.x - a.x, dy = b.y - a.y, k = width / 2 / max(0.001, hypot(dx, dy))
            let p = points[i]
            edge.append((CGPoint(x: p.x - dy * k, y: p.y + dx * k), CGPoint(x: p.x + dy * k, y: p.y - dx * k)))
        }
        func v(_ p: CGPoint) -> Vertex { Vertex(position: [Float(p.x), Float(p.y)], local: .zero, colour: c, kind: 0) }
        for i in 1..<edge.count {
            let (a, b) = edge[i - 1], (d, e) = edge[i]
            vertices += [v(a), v(b), v(d), v(b), v(e), v(d)]
        }
    }

    private func build(_ size: CGSize) -> Int {
        vertices.removeAll(keepingCapacity: true)
        curves.removeAll(keepingCapacity: true)
        let bare = model.fullScreen.isOn
        let p = Metrics.plot(size, bare: bare, keys: model.keys)
        let peaks = model.showPeaks && !bare
        let span = CGFloat((bare ? live.fullScreenTop : LiveDisplay.topDB) - LiveDisplay.bottomDB)
        // Reflected, the left channel goes up from the middle and the right one down.
        let sides = live.sides, tall = p.height / CGFloat(sides)
        func base(_ side: Int) -> CGFloat { sides == 1 ? p.maxY : p.midY + (side == 0 ? -2 : 2) }
        func y(_ db: Float, _ side: Int = 0) -> CGFloat {
            let up = tall * min(max(CGFloat(db - LiveDisplay.bottomDB) / span, 0), 1)
            return side == 0 ? base(0) - up : base(1) + up
        }

        let blue = SIMD4<Float>(0.40, 0.655, 0.937, 1), pale = SIMD4<Float>(0.80, 0.89, 1.0, 1)
        let neutral = SIMD4<Float>(0.78, 0.77, 0.74, 0.85), track = SIMD4<Float>(1, 1, 1, 0.045)

        if colours != model.barColours { loadColours() }
        func fraction(_ db: Float) -> Float { Float(base(0) - y(db)) / Float(tall) }

        // The level meters share the spectrum's scale.
        for side in 0..<2 where live.meters.level.count == 2 && !bare && model.view != .meters && sides == 1 {
            let m = Metrics.meter(side, size, p)
            quad(m.minX, m.minY, m.maxX, m.maxY, track)
            quad(m.minX, y(live.meters.level[side]), m.maxX, m.maxY, blue, kind: 1, base: m.maxY, full: m.height)
            let top = live.meters.peak[side]
            if peaks, top > LiveDisplay.bottomDB { quad(m.minX, y(top) - 1, m.maxX, y(top) + 1, colours.peak(at: fraction(top))) }
        }

        let waterfallStart = vertices.count
        if model.view == .meters {
            for (side, d) in MeterDial.pair(in: size, bare: bare).enumerated() {
                let needle = live.vu.needles[side], face = model.meterFace
                func draw(_ level: Double, _ width: CGFloat, _ c: SIMD4<Float>) {
                    let m = live.vu.multiple(level)
                    // A soft shadow on the dial, then the needle standing clear of it.
                    for w in [8.0, 5.5, 3.0] { line(d.needle(m, shift: CGPoint(x: 5, y: 5)), width: w * d.scale, [0, 0, 0, 0.09]) }
                    line(d.needle(m), width: width * d.scale, c)
                }
                if model.showPeaks { draw(needle.highest, 2.2, face.highestNeedle) }
                draw(needle.level, 2.8, face.needle)
            }
            return waterfallStart
        }
        let b = live.bands
        guard live.output.level.count == b.count * sides else { return waterfallStart }
        let original = live.showsOriginal && live.original.level.count == b.count * sides ? live.original.level : []

        if sides == 2 { quad(p.minX, p.midY - 0.5, p.maxX, p.midY + 0.5, neutral * [1, 1, 1, 0.7]) }
        switch model.view {
        case .meters: break                            // drawn already

        case .waterfall:
            let shown = Float(Self.shownRows)
            func v(_ x: CGFloat, _ yy: CGFloat, _ u: Float, _ age: Float) -> Vertex {
                Vertex(position: [Float(x), Float(yy)], local: [u, age], colour: .zero, kind: 0)
            }
            // Pitch and age at each corner. Left to right, low notes are at the bottom and now is at the right.
            let across = model.waterfallDirection == .leftToRight
            let a = v(p.minX, p.minY, across ? 1 : 0, across ? shown : 0), c = v(p.maxX, p.minY, 1, 0)
            let d = v(p.minX, p.maxY, 0, shown), e = v(p.maxX, p.maxY, across ? 0 : 1, across ? 0 : shown)
            vertices += [a, c, d, c, e, d]

        case .bars:
            let reach = CGFloat(max(0.05, fraction(live.colourTop)))      // the height that gets the top colour
            for side in 0..<sides {
                var steps: [CGPoint] = []
                for i in 0..<b.count {
                    let at = side * b.count + i
                    let x0 = p.minX + p.width * FrequencyAxis.position(b.low[i]), x1 = p.minX + p.width * FrequencyAxis.position(b.high[i])
                    let gap = min(3, max(1, (x1 - x0) * 0.12)) / 2
                    let pitch = Float(i) / Float(max(1, b.count - 1))
                    quad(x0 + gap, y(live.output.level[at], side), x1 - gap, base(side), colours.isByPitch ? colours.colour(at: pitch) : blue,
                         kind: colours.isByPitch ? 3 : 1, base: base(side), full: tall * reach)
                    let top = live.output.peak[at]
                    if peaks, top > LiveDisplay.bottomDB { quad(x0 + gap, y(top, side) - 1, x1 - gap, y(top, side) + 1, colours.peak(at: colours.isByPitch ? pitch : min(1, fraction(top) / Float(reach)))) }
                    if !original.isEmpty { steps += [CGPoint(x: x0, y: y(original[at], side)), CGPoint(x: x1, y: y(original[at], side))] }
                }
                // The original as a stepped outline.
                for i in stride(from: 0, to: steps.count, by: 2) {
                    quad(steps[i].x, steps[i].y - 0.75, steps[i + 1].x, steps[i].y + 0.75, neutral)
                    if i + 2 < steps.count {
                        let a = min(steps[i].y, steps[i + 2].y), c = max(steps[i].y, steps[i + 2].y)
                        quad(steps[i + 1].x - 0.5, a, steps[i + 1].x + 0.5, c, neutral * [1, 1, 1, 0.6])
                    }
                }
            }

        case .curve:
            func path(_ v: [Float], _ side: Int) -> [CGPoint] {
                (0..<b.count).map { CGPoint(x: p.minX + p.width * FrequencyAxis.position(b.centre[$0]), y: y(v[side * b.count + $0], side)) }
            }
            let reach = max(0.05, fraction(live.colourTop))                // the height that gets the top colour

            /// One curve, solid down to its own baseline so that it hides what is behind it. Away runs from
            /// 0 for now to 1 for the oldest, which is further back: higher, smaller and fainter. It goes
            /// straight back, so that a held note is a ridge above its own frequency. By the end it has risen
            /// most of the way and shrunk to about what is left, so that even the loudest fits under the top.
            func curve(_ levels: [Float], every: Int, away: Float, side: Int) {
                let far: Float = 1.9, near = 1 / (1 + far * away), back = (1 - near) * (1 + far) / far
                let isNow = away == 0, fade = isNow ? 1 : pow(1 - away, 0.6) * 0.75
                curves[side].append((levels, Curve(
                    size: [Float(size.width), Float(size.height)], origin: [Float(p.minX), Float(base(0) - tall * 0.7 * CGFloat(back))],
                    step: Float(p.width) * Float(every) / Float(b.count - 1), tall: Float(tall) * near, ceiling: Float(p.minY),
                    bottomDB: LiveDisplay.bottomDB, spanDB: Float(span), reach: reach, pitchStep: 1 / Float(levels.count - 1), last: UInt32(levels.count - 1),
                    fillTop: isNow ? 0.62 : 0.30 * fade, fillFoot: isNow ? 0.10 : 0, fade: fade, pale: isNow ? 0.35 : 0,
                    byPitch: colours.isByPitch ? 1 : 0, flip: side == 0 ? 0 : Float(p.midY * 2))))
            }
            for side in 0..<sides {
                curves.append([])
                for (i, levels) in live.trail.enumerated().reversed() where levels.count == sides && levels[side].count * 2 >= b.count {
                    let away = (Float(i) + live.trailFraction) / Float(LiveDisplay.trailLength)
                    if away > 0.004 && away < 1 { curve(levels[side], every: 2, away: away, side: side) }
                }
                curve(Array(live.output.level[side * b.count..<(side + 1) * b.count]), every: 1, away: 0, side: side)
            }
            // One faint line at a time: the original if it is showing, otherwise the recent peaks. The trail
            // shows where the sound has been already.
            for side in 0..<sides {
                if !original.isEmpty { line(path(original, side), width: 1.5, neutral) }
                else if peaks && !model.showTrail { line(path(live.output.peak, side), width: 1, pale * [1, 1, 1, 0.45]) }
            }
        }
        return waterfallStart
    }

    private func drawCurves(_ curves: [([Float], Curve)], _ encoder: MTLRenderCommandEncoder) {
        encoder.setVertexBytes(colourTable, length: MemoryLayout<SIMD4<Float>>.stride * colourTable.count, index: 2)
        for (i, (levels, look)) in curves.enumerated() {
            let nearer = curves[min(i + 1, curves.count - 1)].0
            var inFront = curves[min(i + 1, curves.count - 1)].1
            encoder.setVertexBytes(nearer, length: MemoryLayout<Float>.stride * nearer.count, index: 3)
            encoder.setVertexBytes(&inFront, length: MemoryLayout<Curve>.stride, index: 4)
            encoder.setVertexBytes(levels, length: MemoryLayout<Float>.stride * levels.count, index: 0)
            func draw(_ pipeline: MTLRenderPipelineState, width: Float = 1, alpha: Float = 1) {
                var c = look
                c.width = width; c.alpha = alpha; c.isHidden = i + 1 < curves.count ? 1 : 0
                encoder.setRenderPipelineState(pipeline)
                encoder.setVertexBytes(&c, length: MemoryLayout<Curve>.stride, index: 1)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: levels.count * 2)
            }
            draw(curveFill)
            if look.pale > 0 { draw(curveLine, width: 7, alpha: 0.16) }     // a soft glow for the newest
            draw(curveLine, width: look.pale > 0 ? 2 : 1.25)
        }
    }

    /// Draws into target; size is in points, scale is pixels per point.
    func draw(to target: MTLTexture, size: CGSize, present: CAMetalDrawable? = nil, wait: Bool = false) {
        inFlight.wait()
        let split = build(size)
        let buffer = buffers[nextBuffer]
        nextBuffer = (nextBuffer + 1) % buffers.count
        let count = min(vertices.count, buffer.length / MemoryLayout<Vertex>.stride)
        vertices.withUnsafeBytes { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: count * MemoryLayout<Vertex>.stride) }

        if multisample?.width != target.width || multisample?.height != target.height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.format, width: target.width, height: target.height, mipmapped: false)
            d.textureType = .type2DMultisample
            d.sampleCount = 4
            d.storageMode = .memoryless
            d.usage = .renderTarget
            multisample = device.makeTexture(descriptor: d)
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = multisample
        pass.colorAttachments[0].resolveTexture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
            inFlight.signal(); return
        }
        var u = Uniforms(size: [Float(size.width), Float(size.height)], newest: Float(newest), rows: Float(Self.rows), rowFraction: live.rowFraction,
                         quietest: live.waterfallTop - LiveDisplay.waterfallRange, range: LiveDisplay.waterfallRange,
                         liftLow: LiveDisplay.waterfallLiftEnds.low, liftHigh: LiveDisplay.waterfallLiftEnds.high)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setFragmentBytes(colourTable, length: MemoryLayout<SIMD4<Float>>.stride * colourTable.count, index: 2)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentTexture(waterfallColours, index: 1)
        encoder.setRenderPipelineState(shapes)
        if split > 0 { encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: min(split, count)) }
        for side in curves { drawCurves(side, encoder) }
        if count > split {
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)           // the curves had their own
            encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setRenderPipelineState(model.view == .waterfall ? waterfall : shapes)
            encoder.drawPrimitives(type: .triangle, vertexStart: split, vertexCount: count - split)
        }
        encoder.endEncoding()
        if let present { commands.present(present) }
        let done = inFlight
        commands.addCompletedHandler { _ in done.signal() }
        commands.commit()
        if wait { commands.waitUntilCompleted() }
    }

    func image(size: CGSize, scale: CGFloat) -> CGImage? {
        let w = Int(size.width * scale), h = Int(size.height * scale)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.format, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        draw(to: t, size: size, wait: true)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        t.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        return CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)?.makeImage()
    }
}

/// Hosts the renderer, in step with the screen's own refresh.
final class SpectrumNSView: NSView {
    let renderer: SpectrumRenderer
    private let metal = CAMetalLayer()
    private var link: CADisplayLink?
    private var last = 0.0

    init(renderer: SpectrumRenderer) {
        self.renderer = renderer
        super.init(frame: .zero)
        wantsLayer = true
        metal.device = renderer.device
        metal.pixelFormat = SpectrumRenderer.format
        metal.isOpaque = false
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func makeBackingLayer() -> CALayer { metal }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }      // the pointer belongs to the overlay

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        resize()
        let l = displayLink(target: self, selector: #selector(frame(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); resize() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); resize() }

    private func resize() {
        let s = window?.backingScaleFactor ?? 2
        metal.contentsScale = s
        metal.drawableSize = CGSize(width: max(1, bounds.width * s), height: max(1, bounds.height * s))
    }

    @objc private func frame(_ link: CADisplayLink) {
        guard window?.occlusionState.contains(.visible) == true, bounds.width > 1 else { last = 0; return }
        let now = link.timestamp
        let dt = last == 0 ? 1.0 / 60 : min(0.1, now - last)
        last = now
        renderer.update(dt: dt)
        guard let drawable = metal.nextDrawable() else { return }
        renderer.draw(to: drawable.texture, size: bounds.size, present: drawable)
    }
}

struct SpectrumMetalView: NSViewRepresentable {
    let renderer: SpectrumRenderer
    func makeNSView(context: Context) -> SpectrumNSView { SpectrumNSView(renderer: renderer) }
    func updateNSView(_ view: SpectrumNSView, context: Context) {}
}
