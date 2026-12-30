import AppKit

/// Writes the Finder icon as an .iconset folder, which `iconutil` turns into an .icns file.
func renderAppIcon(to folder: String) throws {
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let side = points * scale
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            drawAppIcon(CGFloat(side))
            NSGraphicsContext.restoreGraphicsState()
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: folder)
                .appendingPathComponent("icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
        }
    }
}

private func drawAppIcon(_ side: CGFloat) {
    // Apple's icon grid: an 824-point tile on a 1024-point canvas. Drawn with y pointing down.
    let context = NSGraphicsContext.current!.cgContext
    context.translateBy(x: 0, y: side)
    context.scaleBy(x: side / 1024, y: -side / 1024)
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(srgbRed: 0.208, green: 0.769, blue: 0.863, alpha: 1),
               ending: NSColor(srgbRed: 0.043, green: 0.310, blue: 0.541, alpha: 1))!.draw(in: tile, angle: 90)
    // A speaker with rounded corners
    NSColor.white.set()
    let speaker = NSBezierPath()
    speaker.move(to: NSPoint(x: 244, y: 454))
    for (x, y) in [(354, 454), (498, 326), (498, 698), (354, 570), (244, 570)] as [(CGFloat, CGFloat)] { speaker.line(to: NSPoint(x: x, y: y)) }
    speaker.close()
    speaker.lineWidth = 44; speaker.lineJoinStyle = .round
    speaker.fill(); speaker.stroke()
    // Two sound waves
    for (x, radius, half) in [(508, 130, 45), (508, 249, 45)] as [(CGFloat, CGFloat, CGFloat)] {
        let wave = NSBezierPath()
        wave.appendArc(withCenter: NSPoint(x: x, y: 512), radius: radius, startAngle: -half, endAngle: half)
        wave.lineWidth = 50; wave.lineCapStyle = .round
        wave.stroke()
    }
}
