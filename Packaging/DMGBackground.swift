import AppKit
let width=720, height=486
func color(_ hex:UInt32) -> NSColor {
  NSColor(srgbRed: CGFloat((hex>>16)&255)/255,green:CGFloat((hex>>8)&255)/255,blue:CGFloat(hex&255)/255,alpha:1)
}
for scale in [1,2] {
    let img=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width*scale,pixelsHigh:height*scale,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    img.size=NSSize(width:width,height:height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:img)!
    func label(_ text:String,_ y:CGFloat,_ size:CGFloat,_ weight:NSFont.Weight,_ ink:UInt32) {
        let attr=NSAttributedString(string:text,attributes:[.font:NSFont.systemFont(ofSize:size,weight:weight),.foregroundColor:color(ink)])
        let n=attr.size()
        attr.draw(at:NSPoint(x:(720-n.width)/2,y:486-y-n.height/2))
    }
    color(0xF5F5F7).setFill();NSRect(x:0,y:0,width:720,height:486).fill()
    color(0xffffff).setFill()
    NSBezierPath(roundedRect:NSRect(x:20,y:222,width:680,height:244),xRadius:18,yRadius:18).fill()
    label("安装ABC下载",54,24,.semibold,0x1D1D1F)
    label("将左边的应用拖到右边的「应用程序」文件夹",88,15,.regular,0x535359)
    let path=NSBezierPath()
    path.move(to:NSPoint(x:310,y:318));path.line(to:NSPoint(x:410,y:318))
    path.move(to:NSPoint(x:393,y:335));path.line(to:NSPoint(x:410,y:318));path.line(to:NSPoint(x:393,y:301))
    path.lineWidth=5;path.lineCapStyle = .round;path.lineJoinStyle = .round;color(0x007AFF).setStroke();path.stroke()
    label("浏览器扩展",297,18,.semibold,0x1D1D1F)
    label("打开安装好的应用，点左下角拼图，选择「准备浏览器扩展」",325,14,.regular,0x535359)
    NSGraphicsContext.restoreGraphicsState()
    let suffix = scale == 2 ? "@2x" : ""
    try img.representation(using:.png, properties:[:])!.write(to:URL(fileURLWithPath:CommandLine.arguments[1]+suffix+".png"))
}
