import AppKit

// Draw at the final scale for a sharp glass rim at every size, including Finder list view.
func icon(_ size:Int) throws -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes:nil, pixelsWide:size,pixelsHigh:size,bitsPerSample:8,
       samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    let ctx = NSGraphicsContext(bitmapImageRep:rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    defer { NSGraphicsContext.restoreGraphicsState() }
    ctx.cgContext.scaleBy(x:CGFloat(size)/1024,y:CGFloat(size)/1024)
    func color(_ r:CGFloat,_ g:CGFloat,_ b:CGFloat,_ a:CGFloat=1)->NSColor {
        NSColor(srgbRed:r/255,green:g/255,blue:b/255,alpha:a)
    }
    let tile = NSBezierPath(roundedRect:NSRect(x:92,y:96,width:840,height:840),xRadius:196,yRadius:196)
    ctx.saveGraphicsState()
    let shadow=NSShadow()
    shadow.shadowColor=color(0,15,44,0.33)
    shadow.shadowOffset=NSSize(width:0,height:-15)
    shadow.shadowBlurRadius=24
    shadow.set()
    color(10,34,55).setFill(); tile.fill()
    ctx.restoreGraphicsState()
    ctx.saveGraphicsState()
    tile.addClip()
    NSGradient(colors:[color(15,28,68),color(21,83,146),color(53,189,209)])!.draw(in:tile,angle:57)
    let shade=NSBezierPath()
    shade.move(to:NSPoint(x:0,y:820))
    shade.curve(to:NSPoint(x:1010,y:210),controlPoint1:NSPoint(x:280,y:1060),controlPoint2:NSPoint(x:740,y:0))
    shade.line(to:NSPoint(x:1100,y:0))
    shade.line(to:.zero)
    shade.close()
    NSGradient(colors:[color(6,12,49,0.66),color(0,53,178,0.12)])!.draw(in:shade,angle:90)
    color(239,250,255,0.38).setStroke();tile.lineWidth=10;tile.stroke()
    ctx.restoreGraphicsState()
    let bar = NSBezierPath(roundedRect:NSRect(x:182,y:365,width:660,height:302),xRadius:151,yRadius:151)
    ctx.saveGraphicsState()
    shadow.shadowBlurRadius=32;shadow.shadowOffset=NSSize(width:0,height:-18);shadow.set()
    color(10,45,93,0.2).setFill();bar.fill()
    ctx.restoreGraphicsState()
    NSGradient(colors:[color(141,226,255,0.23),color(233,249,255,0.49)])!.draw(in:bar,angle:90)
    color(234,254,255,0.91).setStroke();bar.lineWidth = size < 64 ? 22:14;bar.stroke()
    let ring=NSBezierPath(ovalIn:NSRect(x:274,y:464,width:134,height:134))
    let tail=NSBezierPath()
    tail.move(to:NSPoint(x:391,y:480));tail.line(to:NSPoint(x:449,y:422));tail.lineCapStyle = .round
    NSColor.white.setStroke()
    for p in [ring,tail] {p.lineWidth = size < 64 ? 44 : 35;p.stroke()}
    let cursor=NSBezierPath(roundedRect:NSRect(x:706,y:433,width:size < 64 ? 33:26,height:166),xRadius:13,yRadius:13)
    NSColor.white.setFill();cursor.fill()
    ctx.flushGraphics()
    return rep.representation(using:.png,properties:[:])!
}
let folder = URL(fileURLWithPath:CommandLine.arguments[1])
try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
for points in [16,32,128,256,512] {
    for scale in [1,2] {
        let filename = "icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "") + ".png"
        try icon(points*scale).write(to:folder.appendingPathComponent(filename))
    }
}
