import AppKit
import ImageIO
import UniformTypeIdentifiers

@main struct Preview {
    static func canvas(_ width:Int,_ height:Int,_ body:(CGContext)->Void) -> CGImage {
        let c=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        body(c)
        return c.makeImage()!
    }
    static func stamp(_ c:CGContext, _ pose:StatusGlyph.Pose, _ x:Int,_ y:Int,_ scale:Int,_ dark:Bool){
        c.saveGState()
        c.translateBy(x:CGFloat(x),y:CGFloat(y))
        c.scaleBy(x:CGFloat(scale),y:CGFloat(scale))
        c.setFillColor(CGColor(gray:dark ? 0.13:0.975,alpha:1))
        c.fill(CGRect(x:0,y:0,width:36,height:26))
        c.translateBy(x:6,y:4)
        StatusGlyph.draw(pose,in:c,ink:CGColor(gray:dark ? 1:0.09,alpha:1))
        c.restoreGState()
    }
    static func dest(_ file:String,_ type:UTType,_ frames:Int) -> CGImageDestination {
        let url=URL(fileURLWithPath:file)
        return CGImageDestinationCreateWithURL(url as CFURL,type.identifier as CFString,frames,nil)!
    }
    // Render into a padded buffer. Any alpha outside the 24×18 pt template
    // would be lost on the menu bar even though it appears in an expanded preview.
    static func checkEdges(_ poses:[StatusGlyph.Pose]) {
        let scale=2, pad=4
        let w=Int(StatusGlyph.size.width)*scale+pad*2
        let h=Int(StatusGlyph.size.height)*scale+pad*2
        let c=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w,
            space:nil,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.alphaOnly.rawValue))!
        c.translateBy(x:CGFloat(pad),y:CGFloat(pad))
        c.scaleBy(x:CGFloat(scale),y:CGFloat(scale))
        let bytes=c.data!.assumingMemoryBound(to:UInt8.self)
        for s in poses {
            c.clear(CGRect(x:-2,y:-2,width:28,height:22))
            StatusGlyph.draw(s,in:c,ink:CGColor(gray:0,alpha:1))
            for i in 0..<(w*h) where bytes[i]>0 {
                let x=i%w,y=i/w
                precondition(x>=pad && x<w-pad && y>=pad && y<h-pad,
                    "Clipped at \(x),\(y) in frame \(s)")
            }
        }
        print("Retina ink bounds OK for",poses.count,"frames")
    }
    static func launchPreview(_ running:[StatusGlyph.Sample]){
        let incoming=(0...210).map{ StatusGlyph.Pose.arriving(Double($0)/250,false) }
        let sources:[StatusGlyph.Pose] = [.idle(false),.idle(true),.resting(1.36),.resting(2.33),.waking(from:1.68,elapsed:0.24)]
        let extra=stride(from:0,to:running.count,by:15).map{StatusGlyph.Pose.running(running[$0])}
        let departing=(sources+extra).flatMap { source in
            (0...42).map{StatusGlyph.Pose.departing(source,Double($0)/100)}
        }
        checkEdges(incoming+departing)
        let sheet=canvas(36*6*5,26*4*5) { c in
            let times=[0.0,0.082,0.14,0.19,0.235,0.29,0.34,0.38,0.435,0.50,0.55,0.72,
                       0,0.05,0.10,0.15,0.19,0.218,0.246,0.271,0.306,0.335,0.365,0.42]
            for i in times.indices {
                let pose:StatusGlyph.Pose=i<12 ? .arriving(times[i],false):.departing(.idle(false),times[i])
                stamp(c,pose,i%6*180,(3-i/6)*130,5,i>=12)
            }
        }
        let contact=dest(".build/launch-quit.png",.png,1)
        CGImageDestinationAddImage(contact,sheet,nil)
        precondition(CGImageDestinationFinalize(contact))
        let first=Int(round(StatusGlyph.entranceDuration*50))
        let last=first+Int(round(StatusGlyph.exitDuration*50))
        let gif=dest(".build/launch-quit.gif",.gif,last+1)
        CGImageDestinationSetProperties(gif,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFLoopCount:0]] as CFDictionary)
        for i in 0...last {
            let pose:StatusGlyph.Pose=i<=first ? .arriving(Double(i)/50,false):.departing(.idle(false),Double(i-first)/50)
            let frame=canvas(360,130) { c in
                stamp(c,pose,0,0,5,false)
                stamp(c,pose,180,0,5,true)
            }
            let delay=i==first ? 1.06 : (i==last ? 0.68:0.02)
            CGImageDestinationAddImage(gif,frame,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFDelayTime:delay]] as CFDictionary)
        }
        precondition(CGImageDestinationFinalize(gif))
    }
    static func main() {
        let file=CommandLine.arguments.dropFirst().first ?? ".build/motion-samples.json"
        let source=try! Data(contentsOf:URL(fileURLWithPath:file))
        let samples=try! JSONDecoder().decode([StatusGlyph.Sample].self,from:source)
        let fullCycle=(0..<960).map { i -> StatusGlyph.Sample in
            let t=0.40+Double(i)/960*3.04
            return .init(elapsed:t,travel:StatusGlyph.turns(at:t,brakeAt:nil),spring:1,braking:false)
        }
        launchPreview(fullCycle+samples)
        let rest=(0...1480).map{ StatusGlyph.Pose.resting(Double($0)/250) }
        let wake=[0.12,0.30,0.57,1.10,1.36,2.04,2.68,4.16].flatMap { start in
            (0...135).map{StatusGlyph.Pose.waking(from:start,elapsed:Double($0)/250)}
        }
        checkEdges((samples+fullCycle).map(StatusGlyph.Pose.running)+rest+wake)
        func sampleData(_ pose:StatusGlyph.Pose)->Data {
            let image=canvas(72,52){stamp($0,pose,0,0,2,false)}
            return image.dataProvider!.data! as Data
        }
        let quiet=sampleData(.resting(2.76))
        let full=sampleData(.resting(1.36))
        precondition(full != quiet)
        precondition(full==sampleData(.resting(1.36+StatusGlyph.sleepPeriod)))
        precondition(quiet==sampleData(.resting(2.76+StatusGlyph.sleepPeriod)))
        precondition(sampleData(.waking(from:62.36,elapsed:StatusGlyph.wakeDuration))==sampleData(.resting(0)))
        print("sleep cycle: Zs appear and fade, repeat, wake returns to the same contour: OK")
        let sleepEnd=4.20
        let restSheet=canvas(36*6*5,26*6*5) { c in
            let moments=[0.0,0.12,0.22,0.29,0.36,0.42,0.54,0.68,0.85,1.08,1.36,1.63,
                         1.92,2.17,2.32,2.55,2.72,3.13,3.34,3.57,3.85,4.04,4.12,4.20]
            for j in 0..<36 {
                let pose:StatusGlyph.Pose = j<24 ? .resting(moments[j]) :
                    .waking(from:sleepEnd,elapsed:Double(j-24)*0.049)
                stamp(c,pose,j%6*180,(5-j/6)*130,5,j/6%2==1)
            }
        }
        let contact=dest(".build/sleep.png",.png,1)
        CGImageDestinationAddImage(contact,restSheet,nil)
        precondition(CGImageDestinationFinalize(contact))
        let fall=Int(round(sleepEnd*50)), rise=Int(round(StatusGlyph.wakeDuration*50))
        let nap=dest(".build/sleep.gif",.gif,fall+rise+1)
        CGImageDestinationSetProperties(nap,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFLoopCount:0]] as CFDictionary)
        for j in 0...(fall+rise) {
            let pose:StatusGlyph.Pose
            if j==0 || j==fall+rise {pose = .idle(false)}
            else if j<=fall {
                let t=Double(j)/50
                let dt=t-StatusGlyph.restDuration, fps=StatusGlyph.sleepFPS
                pose = .resting(dt<0 ? t:StatusGlyph.restDuration+floor(dt*fps)/fps)
            } else {pose = .waking(from:sleepEnd,elapsed:Double(j-fall)/50)}
            let image=canvas(360,130) { context in
                stamp(context,pose,0,0,5,false)
                stamp(context,pose,180,0,5,true)
            }
            let delay=j==0 ? 0.82 : 0.02
            CGImageDestinationAddImage(nap,image,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFDelayTime:delay]] as CFDictionary)
        }
        precondition(CGImageDestinationFinalize(nap))
        func moment(_ time: Double) -> StatusGlyph.Pose {
            if time <= 0 || time >= samples.last!.elapsed { return .idle(false) }
            let nearest=samples.min { abs($0.elapsed-time)<abs($1.elapsed-time) }!
            return .running(nearest)
        }
        let sheet=canvas(36*8*5,26*6*5) { c in
            for j in 0..<48 {
                let pose=moment(Double(j)*0.034)
                stamp(c,pose,j%8*180,(5-j/8)*130,5,(j/8)%2==1)
            }
        }
        let pixels=canvas(36*8*2,26*6*2) { c in
            for j in 0..<48 {
                stamp(c,moment(Double(j)*0.034),j%8*72,(5-j/8)*52,2,(j/8)%2==1)
            }
        }
        let retina=dest(".build/retina.png",.png,1)
        CGImageDestinationAddImage(retina,pixels,nil)
        precondition(CGImageDestinationFinalize(retina))
        let png=dest(".build/contact.png",.png,1)
        CGImageDestinationAddImage(png,sheet,nil)
        precondition(CGImageDestinationFinalize(png))
        let n=Int(ceil(samples.last!.elapsed*50))
        let gif=dest(".build/네모-스핀.gif",.gif,n+1)
        CGImageDestinationSetProperties(gif,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFLoopCount:0]] as CFDictionary)
        for j in 0...n {
            let pose=moment(Double(j)/50)
            let frame=canvas(360,130) {c in
                stamp(c,pose,0,0,5,false)
                stamp(c,pose,180,0,5,true)
            }
            let duration:Double=j==0 || j==n ? 0.56 : 0.02
            CGImageDestinationAddImage(gif,frame,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFDelayTime:duration]] as CFDictionary)
        }
        precondition(CGImageDestinationFinalize(gif))
    }
}
