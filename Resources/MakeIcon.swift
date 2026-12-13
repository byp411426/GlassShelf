import AppKit
let destination = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16,32,128,256,512] {
    for scale in [1,2] {
        let pixels = size * scale
        let image = NSImage(size: NSSize(width: pixels, height: pixels), flipped: false) { _ in
            let t = NSAffineTransform()
            t.scale(by: CGFloat(pixels) / 128)
            t.concat()
            let tile = NSBezierPath(roundedRect: NSRect(x: 7, y: 7, width: 114, height: 114), xRadius: 26, yRadius: 26)
            let slate = NSColor(srgbRed: 0.30, green: 0.36, blue: 0.42, alpha: 1)
            let mist = NSColor(srgbRed: 0.74, green: 0.79, blue: 0.80, alpha: 1)
            NSGradient(starting: slate, ending: mist)?.draw(in: tile, angle: 72)

            func folder(base: CGFloat, shoulder: CGFloat) -> NSBezierPath {
                let p = NSBezierPath()
                p.move(to: NSPoint(x: 23, y: shoulder-7))
                p.curve(to: NSPoint(x: 30,y: shoulder), controlPoint1: NSPoint(x:23,y:shoulder-2), controlPoint2: NSPoint(x:25,y:shoulder))
                p.line(to: NSPoint(x:48,y:shoulder))
                p.curve(to:NSPoint(x:64,y:shoulder-5),controlPoint1:NSPoint(x:55,y:shoulder),controlPoint2:NSPoint(x:56,y:shoulder-5))
                p.line(to:NSPoint(x:98,y:shoulder-5))
                p.curve(to:NSPoint(x:105,y:shoulder-12),controlPoint1:NSPoint(x:103,y:shoulder-5),controlPoint2:NSPoint(x:105,y:shoulder-7))
                p.line(to:NSPoint(x:105,y:base+8))
                p.curve(to:NSPoint(x:97,y:base),controlPoint1:NSPoint(x:105,y:base+3),controlPoint2:NSPoint(x:101,y:base))
                p.line(to:NSPoint(x:31,y:base))
                p.curve(to:NSPoint(x:23,y:base+8),controlPoint1:NSPoint(x:26,y:base),controlPoint2:NSPoint(x:23,y:base+3))
                p.close()
                return p
            }
            let back = folder(base: 27, shoulder: 95)
            NSGradient(starting: NSColor(white:0.65,alpha:1), ending:NSColor(white:0.89,alpha:1))?.draw(in:back,angle:90)
            for (x,y,angle) in [(31,39,5),(38,38,-3)] {
                NSGraphicsContext.saveGraphicsState()
                let rotation = NSAffineTransform()
                rotation.translateX(by: CGFloat(x), yBy: CGFloat(y))
                rotation.rotate(byDegrees: CGFloat(angle))
                rotation.concat()
                let sheet = NSBezierPath(roundedRect: NSRect(x:0,y:0,width:60,height:49),xRadius:4,yRadius:4)
                NSColor(white:0.98,alpha:1).setFill(); sheet.fill()
                NSColor(white:0.7,alpha:1).setStroke(); sheet.lineWidth=0.7; sheet.stroke()
                for (i,w) in [35,42,23].enumerated() {
                    NSColor(white:0.72,alpha:1).setFill()
                    NSBezierPath(roundedRect:NSRect(x:7,y:CGFloat(36-i*5),width:CGFloat(w),height:1.5),xRadius:0.75,yRadius:0.75).fill()
                }
                NSGraphicsContext.restoreGraphicsState()
            }
            let front = folder(base: 27, shoulder: 64)
            NSGradient(starting: NSColor(white:0.86,alpha:0.98), ending:NSColor(white:1,alpha:0.88))?.draw(in:front,angle:90)
            NSColor.white.withAlphaComponent(0.82).setStroke(); front.lineWidth=1.1; front.stroke()
            return true
        }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 2 ? "@2x" : ""
        try bitmap.representation(using: .png, properties: [:])!.write(to:
            destination.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
