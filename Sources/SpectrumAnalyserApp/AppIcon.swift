import AppKit

/// Draws the app icon: spectrum bars with an equaliser curve across them, on the standard macOS shape.
enum AppIcon {
    static func save(to path: String) -> Bool {
        let n = 1024
        guard let c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
        let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
        let shape = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgb(0, 0, 0, 0.4))
        c.addPath(shape); c.setFillColor(rgb(0.06, 0.07, 0.09)); c.fillPath()
        c.restoreGState()
        c.saveGState()
        c.addPath(shape); c.clip()
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        c.drawLinearGradient(CGGradient(colorsSpace: space, colors: [rgb(0.15, 0.17, 0.22), rgb(0.045, 0.05, 0.07)] as CFArray, locations: nil)!,
                             start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
        let heights: [CGFloat] = [0.50, 0.80, 0.98, 0.70, 0.56, 0.74, 0.46]
        let base: CGFloat = 236, tall: CGFloat = 540, width: CGFloat = 66, pitch: CGFloat = 92
        let start = 512 - (pitch * 6 + width) / 2
        for (i, h) in heights.enumerated() {
            let x = start + CGFloat(i) * pitch
            var y = base
            while y < base + tall * h {
                let t = (y - base) / tall
                c.setFillColor(rgb(0.13 + 0.45 * t, 0.38 + 0.42 * t, 0.74 + 0.24 * t))
                c.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: 28), cornerWidth: 6, cornerHeight: 6, transform: nil))
                c.fillPath()
                y += 38
            }
        }
        let curve = CGMutablePath()
        curve.move(to: CGPoint(x: 100, y: 520))
        curve.addCurve(to: CGPoint(x: 470, y: 520), control1: CGPoint(x: 260, y: 800), control2: CGPoint(x: 330, y: 760))
        curve.addCurve(to: CGPoint(x: 924, y: 620), control1: CGPoint(x: 620, y: 270), control2: CGPoint(x: 740, y: 640))
        c.setLineCap(.round)
        c.addPath(curve); c.setStrokeColor(rgb(0.05, 0.055, 0.075)); c.setLineWidth(50); c.strokePath()
        c.addPath(curve); c.setStrokeColor(rgb(0.95, 0.66, 0.23)); c.setLineWidth(26); c.strokePath()
        c.restoreGState()
        guard let image = c.makeImage(), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path))) != nil
    }
}
