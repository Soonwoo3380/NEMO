import AppKit
let dark=NSColor(srgbRed:0.028,green:0.26,blue:0.24,alpha:1)
let mint=NSColor(srgbRed:0.76,green:0.97,blue:0.73,alpha:1)
let sun=NSColor(srgbRed:1,green:0.66,blue:0.31,alpha:1)
func png(_ file:String, _ n:Int,_ body:()->Void) {
    if file.hasPrefix("Demo/") && FileManager.default.fileExists(atPath:file) {return}
    let img=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.saveGraphicsState()
    let c=NSGraphicsContext(bitmapImageRep:img)!
    NSGraphicsContext.current=c
    c.cgContext.scaleBy(x:CGFloat(n)/1024,y:CGFloat(n)/1024)
    body()
    NSGraphicsContext.restoreGraphicsState()
    try! img.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:file))
}
func rect(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ r:CGFloat,_ color:NSColor){
    color.setFill();NSBezierPath(roundedRect:NSRect(x:x,y:y,width:w,height:h),xRadius:r,yRadius:r).fill()
}
func label(_ t:String,_ x:CGFloat,_ y:CGFloat,_ size:CGFloat,_ color:NSColor,_ weight:NSFont.Weight){
    (t as NSString).draw(at:NSPoint(x:x,y:y),withAttributes:[.font:NSFont.systemFont(ofSize:size,weight:weight),.foregroundColor:color])
}
@main struct Artwork {
    static func main() {
        try! FileManager.default.createDirectory(atPath:".build/Nemo.iconset",withIntermediateDirectories:true)
        for size in [16,32,128,256,512] {
            for scale in 1...2 {
                png(".build/Nemo.iconset/icon_\(size)x\(size)\(scale==2 ? "@2x":"").png", size*scale) {
                    let ctx=NSGraphicsContext.current!.cgContext
                    // Finder uses a static image. A narrow white backing keeps the same
                    // outline legible against both dark and light desktop backgrounds.
                    ctx.saveGState()
                    ctx.translateBy(x:-48,y:-48)
                    StatusGlyph.drawMark(in:ctx,side:1120,ink:CGColor(gray:1,alpha:1),solid:true)
                    ctx.restoreGState()
                    StatusGlyph.drawMark(in:ctx,side:1024,ink:CGColor(gray:0.085,alpha:1))
                }
            }
        }
        png("Demo/poster.png",1024) {
            rect(0,0,1024,1024,0,dark)
            for i in 0...8 {
                let x=CGFloat(i)*128
                rect(x,0,2,1024,0,NSColor.white.withAlphaComponent(0.10))
                rect(0,x,1024,2,0,NSColor.white.withAlphaComponent(0.10))
            }
            label("모눈 마켓",66,730,166,.white,.heavy)
            label("부산 팝업스토어",78,622,76,mint,.bold)
            rect(74,210,320,320,160,sun)
            rect(400,210,320,320,62,mint)
            rect(712,210,238,320,116,NSColor.white)
            label("2027. 02. 05 — 02. 12",72,95,72,.white,.bold)
            label("네모  /  가상 행사",79,41,31,mint,.medium)
        }
        png("Demo/calendar.png",1024) {
            rect(0,0,1024,1024,0,.white)
            label("모눈 마켓 팝업",70,735,106,dark,.heavy)
            label("사전 예약 시작",76,536,72,dark,.bold)
            label("2028. 04. 05 18:00",66,385,83,dark,.bold)
            rect(78,144,860,12,6,sun)
            label("가상 행사",80,60,38,dark,.medium)
        }
    }
}
