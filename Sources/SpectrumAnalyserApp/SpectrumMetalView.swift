import AppKit
import Metal
import QuartzCore
import SpectrumCore
import SwiftUI

/// Draws the moving parts of the picture: spectrum, waterfall and level meters.
@MainActor
final class SpectrumRenderer {
    private struct Vertex {
        var position: SIMD2<Float>      // points, y down
        var local: SIMD2<Float>         // y: height above the baseline in points; x: fraction of full height
        var colour: SIMD4<Float>
        var kind: Float                 // 0 plain, 1 segmented bar, 2 fading fill, 3 segmented bar in its own colour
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

    fragment float4 shape_fragment(Varying in [[stage_in]], constant float4 *scheme [[buffer(2)]]) {
        float4 c = in.colour;
        if (in.kind > 1.5 && in.kind < 2.5) {
            c.a *= 0.10 + 0.55 * in.local.x;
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
    private let texture: MTLTexture, waterfallColours: MTLTexture
    private var newest = 0
    private var buffers: [MTLBuffer] = []
    private var nextBuffer = 0
    private let inFlight = DispatchSemaphore(value: 3)
    private var multisample: MTLTexture?
    private var vertices: [Vertex] = []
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
            func pipeline(_ fragment: String) throws -> MTLRenderPipelineState {
                let p = MTLRenderPipelineDescriptor()
                p.vertexFunction = library.makeFunction(name: "shape_vertex")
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
            Vertex(position: [Float(x), Float(y)], local: [Float((base - y) / full), Float(base - y)], colour: c, kind: kind)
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
        let bare = model.fullScreen.isOn
        let p = Metrics.plot(size, bare: bare)
        let peaks = model.showPeaks && !bare
        let span = CGFloat((bare ? live.fullScreenTop : LiveDisplay.topDB) - LiveDisplay.bottomDB)
        func y(_ db: Float) -> CGFloat { p.maxY - p.height * min(max(CGFloat(db - LiveDisplay.bottomDB) / span, 0), 1) }

        let blue = SIMD4<Float>(0.40, 0.655, 0.937, 1), pale = SIMD4<Float>(0.80, 0.89, 1.0, 1)
        let neutral = SIMD4<Float>(0.78, 0.77, 0.74, 0.85), track = SIMD4<Float>(1, 1, 1, 0.045)

        if colours != model.barColours { loadColours() }
        func fraction(_ db: Float) -> Float { Float(p.maxY - y(db)) / Float(p.height) }

        // The level meters share the spectrum's scale.
        for side in 0..<2 where live.meters.level.count == 2 && !bare {
            let m = Metrics.meter(side, size)
            quad(m.minX, m.minY, m.maxX, m.maxY, track)
            quad(m.minX, y(live.meters.level[side]), m.maxX, m.maxY, blue, kind: 1, base: m.maxY, full: m.height)
            let top = live.meters.peak[side]
            if peaks, top > LiveDisplay.bottomDB { quad(m.minX, y(top) - 1, m.maxX, y(top) + 1, colours.peak(at: fraction(top))) }
        }

        let waterfallStart = vertices.count
        let b = live.bands
        guard live.output.level.count == b.count else { return waterfallStart }
        let original = live.showsOriginal && live.original.level.count == b.count ? live.original.level : []

        switch model.view {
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
            var steps: [CGPoint] = []
            let reach = CGFloat(max(0.05, fraction(live.colourTop)))      // the height that gets the top colour
            for i in 0..<b.count {
                let x0 = p.minX + p.width * FrequencyAxis.position(b.low[i]), x1 = p.minX + p.width * FrequencyAxis.position(b.high[i])
                let gap = min(3, max(1, (x1 - x0) * 0.12)) / 2
                let pitch = Float(i) / Float(max(1, b.count - 1))
                quad(x0 + gap, y(live.output.level[i]), x1 - gap, p.maxY, colours.isByPitch ? colours.colour(at: pitch) : blue,
                     kind: colours.isByPitch ? 3 : 1, base: p.maxY, full: p.height * reach)
                let top = live.output.peak[i]
                if peaks, top > LiveDisplay.bottomDB { quad(x0 + gap, y(top) - 1, x1 - gap, y(top) + 1, colours.peak(at: colours.isByPitch ? pitch : min(1, fraction(top) / Float(reach)))) }
                if !original.isEmpty { steps += [CGPoint(x: x0, y: y(original[i])), CGPoint(x: x1, y: y(original[i]))] }
            }
            // The original as a stepped outline.
            for i in stride(from: 0, to: steps.count, by: 2) {
                quad(steps[i].x, steps[i].y - 0.75, steps[i + 1].x, steps[i].y + 0.75, neutral)
                if i + 2 < steps.count {
                    let a = min(steps[i].y, steps[i + 2].y), c = max(steps[i].y, steps[i + 2].y)
                    quad(steps[i + 1].x - 0.5, a, steps[i + 1].x + 0.5, c, neutral * [1, 1, 1, 0.6])
                }
            }

        case .curve:
            func path(_ v: [Float]) -> [CGPoint] {
                v.indices.map { CGPoint(x: p.minX + p.width * FrequencyAxis.position(b.centre[$0]), y: y(v[$0])) }
            }
            let out = path(live.output.level)
            func v(_ q: CGPoint) -> Vertex {
                Vertex(position: [Float(q.x), Float(q.y)], local: [Float((p.maxY - q.y) / p.height), 0], colour: blue * [0.55, 0.65, 0.85, 1], kind: 2)
            }
            for i in 1..<out.count {
                let a = out[i - 1], c = out[i], d = CGPoint(x: a.x, y: p.maxY), e = CGPoint(x: c.x, y: p.maxY)
                vertices += [v(a), v(c), v(d), v(c), v(e), v(d)]
            }
            // One faint line at a time: the original if it is showing, otherwise the recent peaks.
            if !original.isEmpty { line(path(original), width: 1.5, neutral) }
            else if peaks { line(path(live.output.peak), width: 1, pale * [1, 1, 1, 0.45]) }
            line(out, width: 2, blue)
        }
        return waterfallStart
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
        if count > split {
            if model.view == .waterfall { encoder.setRenderPipelineState(waterfall) }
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
