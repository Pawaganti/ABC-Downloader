import AppKit

// Run 'swift Icon.swift SIZE PATH' to emit a PNG. Add 'app' for a macOS safe area.
// All coordinates use a bottom-left origin.
func draw(_ dimension:Int, _ path:String, _ app: Bool) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:dimension,pixelsHigh:dimension,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    rep.size = NSSize(width:dimension,height:dimension)
    NSGraphicsContext.saveGraphicsState()
    let canvas = NSGraphicsContext(bitmapImageRep:rep)!
    NSGraphicsContext.current = canvas
    let cg = canvas.cgContext
    let scale = CGFloat(dimension) / 1024
    cg.scaleBy(x:scale,y:scale)
    if app {
        cg.translateBy(x:100,y:100)
        cg.scaleBy(x:0.805,y:0.805)
    }
    func rgb(_ v:Int,_ a:CGFloat=1) -> NSColor {
        return NSColor(srgbRed: CGFloat((v>>16)&255)/255, green:CGFloat((v>>8)&255)/255, blue:CGFloat(v&255)/255, alpha:a)
    }
    func pt(_ x:CGFloat, _ y:CGFloat) -> NSPoint { NSPoint(x:x,y:y) }
    let rect = NSRect(x:0,y:0,width:1024,height:1024)
    let tile = NSBezierPath(roundedRect:rect,xRadius:229,yRadius:229)
    if app {
        cg.saveGState()
        cg.setShadow(offset:CGSize(width:0,height:-17),blur:34,color:rgb(0x001B24,0.29).cgColor)
        rgb(0x066A71).setFill()
        tile.fill()
        cg.restoreGState()
    }
    tile.addClip()
    // Continuous colour across the tile preserves the spectrum at 16 px.
    let colors = [0xFF355E,0xFF7937,0xFFB928,0x17C982,0x00B2D8,0x3560F5,0x873AEE,0xDD38CD]
    NSGradient(colors:colors.map { rgb($0) })!.draw(in:tile,angle:-37)
    NSGradient(colors:[rgb(0x220068,0.26),rgb(0xFFFFFF,0.02),rgb(0xFFFFFF,0.10)])!.draw(in:tile,angle:83)
    let arrow=NSBezierPath()
    arrow.lineWidth=dimension < 64 ? 120 : 108
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.move(to:pt(512,823));arrow.line(to:pt(512,414))
    arrow.move(to:pt(299,592));arrow.line(to:pt(512,377));arrow.line(to:pt(725,592))
    let tray=NSBezierPath()
    tray.lineWidth=dimension < 64 ? 110 : 96
    tray.lineCapStyle = .round
    tray.move(to:pt(202,335))
    tray.line(to:pt(202,304))
    tray.curve(to:pt(306,201),controlPoint1:pt(202,229),controlPoint2:pt(231,201))
    tray.line(to:pt(718,201))
    tray.curve(to:pt(822,304),controlPoint1:pt(793,201),controlPoint2:pt(822,229))
    tray.line(to:pt(822,335))
    cg.saveGState()
    cg.setShadow(offset:CGSize(width:0,height:-8),blur:24,color:rgb(0x162076,0.31).cgColor)
    NSColor.white.setStroke()
    arrow.stroke()
    tray.stroke()
    cg.restoreGState()
    let rim=NSBezierPath(roundedRect:rect.insetBy(dx:5,dy:5),xRadius:224,yRadius:224)
    rgb(0xFFFFFF,0.20).setStroke();rim.lineWidth=10;rim.stroke()
    canvas.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:path))
}

if CommandLine.arguments.count >= 3, let size=Int(CommandLine.arguments[1]), (1...8192).contains(size) {
    try draw(size,CommandLine.arguments[2],CommandLine.arguments.dropFirst(3).first == "app")
} else {
    print("Usage: swift Icon.swift 1024 app.png app")
    exit(1)
}
