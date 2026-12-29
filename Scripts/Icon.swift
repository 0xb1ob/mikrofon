import AppKit

for points in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let size = points * scale
        let output = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: output)
        let k = CGFloat(size) / 1024
        NSGraphicsContext.current!.cgContext.scaleBy(x: k, y: k)
        let square = NSBezierPath(roundedRect: NSRect(x: 90, y: 90, width: 844, height: 844), xRadius: 200, yRadius: 200)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.2)
        shadow.shadowOffset = NSSize(width: 0, height: -12 * k)
        shadow.shadowBlurRadius = 22 * k
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        NSColor.systemRed.setFill()
        square.fill()
        NSGraphicsContext.restoreGraphicsState()
        let start = NSColor(srgbRed: 1, green: 0.54, blue: 0.38, alpha: 1)
        let end = NSColor(srgbRed: 0.9, green: 0.21, blue: 0.16, alpha: 1)
        NSGradient(starting: start, ending: end)!.draw(in: square, angle: -70)
        NSColor.white.withAlphaComponent(0.38).setStroke()
        square.lineWidth = 6
        square.stroke()
        NSColor.white.setFill()
        for (i, height) in [170, 355, 508, 290, 150].enumerated() {
            let bar = NSRect(x: 512 + (i - 2) * 119 - 35, y: 512 - height / 2, width: 70, height: height)
            NSBezierPath(roundedRect: bar, xRadius: 35, yRadius: 35).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let filename = "icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "") + ".png"
        try output.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/AppIcon.iconset/" + filename))
    }
}
