import AppKit
let root = URL(fileURLWithPath:CommandLine.arguments[1])
try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
for pt in [16,32,128,256,512] {
    for ratio in [1,2] {
        let size = pt * ratio
        let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:size,pixelsHigh:size,bitsPerSample:8,
              samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:rep)
        let c = NSGraphicsContext.current!.cgContext
        c.scaleBy(x:CGFloat(size)/1024,y:CGFloat(size)/1024)
        let base = NSBezierPath(roundedRect:NSRect(x:91,y:91,width:842,height:842),xRadius:197,yRadius:197)
        c.setShadow(offset:CGSize(width:0,height:-15),blur:25,color:NSColor.black.withAlphaComponent(0.25).cgColor)
        NSColor(calibratedRed:0.02,green:0.15,blue:0.19,alpha:1).setFill();base.fill()
        c.setShadow(offset:.zero,blur:0,color:nil)
        NSGradient(starting:NSColor(calibratedRed:0.02,green:0.14,blue:0.18,alpha:1),
                   ending:NSColor(calibratedRed:0.015,green:0.45,blue:0.39,alpha:1))!.draw(in:base,angle:56)
        let path = NSBezierPath()
        path.move(to:NSPoint(x:512,y:804))
        path.curve(to:NSPoint(x:767,y:710),controlPoint1:NSPoint(x:597,y:782),controlPoint2:NSPoint(x:708,y:739))
        path.line(to:NSPoint(x:767,y:546))
        path.curve(to:NSPoint(x:512,y:230),controlPoint1:NSPoint(x:767,y:395),controlPoint2:NSPoint(x:660,y:288))
        path.curve(to:NSPoint(x:257,y:546),controlPoint1:NSPoint(x:364,y:288),controlPoint2:NSPoint(x:257,y:395))
        path.line(to:NSPoint(x:257,y:710))
        path.curve(to:NSPoint(x:512,y:804),controlPoint1:NSPoint(x:316,y:739),controlPoint2:NSPoint(x:427,y:782))
        path.close()
        path.lineWidth = 47;path.lineJoinStyle = .round
        NSColor.white.setStroke();path.stroke()
        let line = NSBezierPath();line.lineWidth = 48;line.lineCapStyle = .round;line.lineJoinStyle = .round
        line.move(to:NSPoint(x:348,y:526))
        for (x,y) in [(418,526),(475,640),(543,427),(604,547),(676,547)] {
            line.line(to:NSPoint(x:x,y:y))
        }
        NSColor(calibratedRed:0.39,green:1,blue:0.79,alpha:1).setStroke();line.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let filename = "icon_\(pt)x\(pt)" + (ratio==2 ? "@2x" : "") + ".png"
        try rep.representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent(filename))
    }
}
