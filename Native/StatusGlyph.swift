import AppKit
import QuartzCore

struct StatusGlyph {
    static let size = CGSize(width: 24, height: 18)
    static let windUp = 0.105
    static let firstContact = 0.18
    static let turnDuration = 0.16
    static let smokeInterval = 0.19
    static let ramp = turnDuration / 2

    // Ramp from rest to cruising speed, then coast a quarter turn onto a flat side.
    static func turns(at time: Double, brakeAt: Double?) -> Double {
        let t = max(0, time - firstContact + ramp/2)
        if t < ramp { return t*t / (2*ramp*turnDuration) }
        if let end=brakeAt, time >= end {
            let u=min(1,(time-end)/ramp)
            return (end-firstContact)/turnDuration + 0.25*u*(2-u)
        }
        return (time-firstContact)/turnDuration
    }

    struct Sample: Equatable, Codable {
        var elapsed: Double
        var travel: Double    // Clockwise revolutions, including acceleration and braking.
        var spring: Double    // Core Animation presentation value, including overshoot.
        var braking: Bool
    }
    enum Pose: Equatable {
        case arriving(Double,Bool)
        indirect case departing(Pose,Double)
        case idle(Bool), running(Sample), reduced, resting(Double), waking(from:Double,elapsed:Double)
    }

    static func image(_ pose: Pose) -> NSImage {
        let image = NSImage(size:size,flipped:false) { _ in
            guard let ctx=NSGraphicsContext.current?.cgContext else {return false}
            draw(pose,in:ctx,ink:NSColor.black.cgColor)
            return true
        }
        image.isTemplate=true
        return image
    }

    // Reuse the menu bar's resting shape at every size, without its horizontal padding.
    static func drawMark(in ctx:CGContext, side:CGFloat, ink:CGColor, solid:Bool=false) {
        ctx.saveGState()
        let scale=side/size.height
        ctx.scaleBy(x:scale,y:scale)
        ctx.translateBy(x:(size.height-size.width)/2,y:0)
        draw(.idle(solid),in:ctx,ink:ink)
        ctx.restoreGState()
    }

    static func dialogIcon() -> NSImage {
        NSImage(size:NSSize(width:64,height:64),flipped:false) { bounds in
            guard let ctx=NSGraphicsContext.current?.cgContext else {return false}
            drawMark(in:ctx,side:bounds.width,ink:NSColor.labelColor.cgColor)
            return true
        }
    }

    static let restDuration=1.36   // Still pose for Reduce Motion; all three Zs are visible.
    static let sleepPeriod=2.40
    static let wakeDuration=0.54
    static let sleepFPS=15.0

    private static func ease(_ x:Double,_ a:Double,_ b:Double)->Double {
        let v=min(1,max(0,(x-a)/(b-a)))
        return v*v*(3-2*v)
    }

    // Wake duration never depends on how long the icon has been sleeping.
    static func wakeBody(from:Double,elapsed:Double)->Double {
        let initial=min(0.90,from)
        let contact=min(0.38,initial)
        let recover=ease(elapsed,0.045,0.19)
        let rise=ease(elapsed,0.15,wakeDuration)
        return (initial+(contact-initial)*recover)*(1-rise)
    }

    private static func drawRest(_ time:Double,waking:Double?=nil,in c:CGContext){
        let t=waking.map{wakeBody(from:time,elapsed:$0)} ?? min(0.90,time)
        let lean=sin(Double.pi*ease(t,0,0.24))
        let turn=pow(ease(t,0.105,0.38),1.35)
        let drop=ease(t,0.18,0.385)
        let shift=ease(t,0.02,0.37)
        let impact=max(0,t-0.38)
        let bounce=exp(-12*impact)*sin(impact*27)
        // A short squash on impact, then a slower collapse with a slack upper edge.
        let slump=ease(t,0.465,0.86)
        let push=(waking.map{sin(Double.pi*ease($0,0,0.14))} ?? 0)*slump
        let lift=(waking.map{sin(Double.pi*ease($0,0.14,0.43))} ?? 0)*min(1,time/0.38)
        let angle=0.23*lean-Double.pi/2*turn-0.068*drop+0.045*slump-0.14*bounce
        let halfW=6.085-2.87*drop-1.02*slump-1.37*bounce-0.28*push
        let halfH=6.085+0.57*drop+1.05*slump+0.92*bounce+0.4*push
        let r=min(halfW,1.635-0.16*slump)
        // The local negative x edge faces up after the quarter turn.
        let path=CGMutablePath()
        path.move(to:CGPoint(x:-halfW,y:-halfH+r))
        path.addCurve(to:CGPoint(x:-halfW,y:halfH-r),
            control1:CGPoint(x:-halfW+0.89*slump,y:-halfH*0.38),
            control2:CGPoint(x:-halfW+0.62*slump,y:halfH*0.33))
        path.addArc(tangent1End:CGPoint(x:-halfW,y:halfH),tangent2End:CGPoint(x:0,y:halfH),radius:r)
        path.addArc(tangent1End:CGPoint(x:halfW,y:halfH),tangent2End:CGPoint(x:halfW,y:0),radius:r)
        path.addArc(tangent1End:CGPoint(x:halfW,y:-halfH),tangent2End:CGPoint(x:0,y:-halfH),radius:r)
        path.addArc(tangent1End:CGPoint(x:-halfW,y:-halfH),tangent2End:CGPoint(x:-halfW,y:0),radius:r)
        path.closeSubpath()
        var rotation=CGAffineTransform(rotationAngle:angle)
        let bounds=path.copy(using:&rotation)!.boundingBoxOfPath
        let x=max(1.12-bounds.minX,12-3.40*shift-0.8*lean+0.42*bounce+0.40*slump)
        let floor=1.27-bounds.minY
        let y=min(16.93-bounds.maxY,max(floor,9+0.75*lean-4.18*drop-1.55*slump-1.50*bounce)+1.24*lift)
        c.saveGState()
        c.translateBy(x:x,y:y)
        c.rotate(by:angle)
        c.setLineWidth(1.83-0.20*drop-0.11*slump)
        c.addPath(path)
        c.strokePath()
        c.restoreGState()

        // Repeat only the lettering. On wake the current letters dissolve in place.
        let fade=waking.map{ease($0,0,0.145)} ?? 0
        guard time>=0.59,fade<1 else {return}
        let phase=(time-0.59).truncatingRemainder(dividingBy:sleepPeriod)
        for i in 0..<3 {
            let n=Double(i), age=phase-n*0.23
            let appear=ease(age,0,0.31)
            let disappear=ease(age,1.04,1.62)
            let alpha=appear*(1-disappear)*(1-fade)
            guard alpha>0.001 else {continue}
            let pop=sin(Double.pi*appear)
            let side=(2.22+0.83*n)*(0.60+0.40*appear+0.16*pop-0.12*disappear)
            let left=8.44+4.99*n-0.25*pop+0.25*disappear
            let bottom=8.89+1.20*n-1.08*(1-appear)+0.27*pop+1.06*ease(age,0.23,1.65)+0.45*fade
            c.setAlpha(alpha)
            c.setLineWidth(1.0+0.13*n)
            c.move(to:CGPoint(x:left,y:bottom+side))
            c.addLine(to:CGPoint(x:left+side,y:bottom+side))
            c.addLine(to:CGPoint(x:left,y:bottom))
            c.addLine(to:CGPoint(x:left+side,y:bottom))
            c.strokePath()
        }
    }

    static let entranceDuration=0.84
    static let exitDuration=0.42

    // One small tumbling hop. Carry the impact into a damped squash and rebound.
    private static func enter(_ t:Double,ready:Bool,in c:CGContext,ink:CGColor) {
        guard t>0.055 else {return}
        if t>=entranceDuration {draw(.idle(ready),in:c,ink:ink);return}
        let flight=min(1,(t-0.055)/0.325)
        let age=max(0,t-0.38)
        let arc=4*flight*(1-flight)
        let size=0.12+0.88*flight
        let decay=exp(-10*age)*(1-ease(age,0.31,0.46))
        let impact=decay*sin(27*age)
        let sx=size*(1-0.08*arc+0.245*impact)
        let sy=size*(1+0.08*arc-0.39*impact)
        let angle=(1-ease(flight,0,1))*1.72-0.19*impact
        let x=12-4.8*(1-flight)
        let y=2.1+6.05*flight+5.25*arc+0.85*ease(age,0.05,0.19)-2.4*impact
        c.saveGState()
        c.translateBy(x:x,y:y)
        c.rotate(by:angle)
        c.scaleBy(x:sx,y:sy)
        c.translateBy(x:-12,y:-9)
        draw(.idle(ready),in:c,ink:ink)
        c.restoreGState()

        // Tiny impact strokes share the rounded ends of the running mark.
        let p=ease(age,0,0.18)
        if p>0 && p<1 {
            c.setAlpha(sin(.pi*p))
            c.setLineWidth(1.13)
            for sign in [-1.0,1.0] {
                c.move(to:CGPoint(x:12+sign*(7.8+2.35*p),y:3+1.9*p))
                c.addLine(to:CGPoint(x:12+sign*(8.3+2.9*p),y:3.2+3.7*p))
                c.strokePath()
            }
        }
    }

    // Start exactly on the displayed frame, including its Zs or spinning trails.
    private static func leave(_ pose:Pose,age:Double,in c:CGContext,ink:CGColor){
        guard age<exitDuration else {return}
        let load=ease(age,0,0.145)
        let lift=ease(age,0.135,0.365)
        let size=1-lift
        if size>0.001 {
            let stretch:Double
            if case .idle=pose {stretch=0.17} else {stretch=0.012}
            c.saveGState()
            c.translateBy(x:12+1.4*lift,y:9-2.32*load+9.68*lift)
            c.rotate(by:0.05*load-1.72*lift)
            c.scaleBy(x:size*(1+stretch*load-0.20*lift),y:size*(1-0.32*load+0.62*lift))
            c.translateBy(x:-12,y:-9)
            draw(pose,in:c,ink:ink)
            c.restoreGState()
        }
        let p=ease(age,0.207,exitDuration)
        if p>0 && p<1 {
            c.setAlpha(sin(.pi*p))
            c.setLineWidth(1.18)
            for n in 0...1 {
                let offset=Double(n)
                let x=10.35+3.9*offset
                let y=1.45+10.2*p+1.1*offset
                c.move(to:CGPoint(x:x,y:y))
                c.addLine(to:CGPoint(x:x+0.55,y:y+(4.2-1.7*offset)*sin(.pi*p)))
                c.strokePath()
            }
        }
    }

    static func draw(_ pose:Pose,in ctx:CGContext,ink:CGColor) {
        ctx.saveGState()
        defer {ctx.restoreGState()}
        ctx.setFillColor(ink)
        ctx.setStrokeColor(ink)
        ctx.setLineCap(.round)
        func line(_ x:Double,_ y:Double,_ length:Double,_ width:Double){
            ctx.setLineWidth(width)
            ctx.move(to:CGPoint(x:x,y:y))
            ctx.addLine(to:CGPoint(x:x+length,y:y))
            ctx.strokePath()
        }

        var solid=false, exhaust=0.0, time=0.0, angle=0.0
        var x=12.0, y=9.0, tilt=0.0, stretch=1.0, blur=0.0
        switch pose {
        case .arriving(let elapsed,let ready):
            enter(elapsed,ready:ready,in:ctx,ink:ink)
            return
        case .departing(let source,let elapsed):
            leave(source,age:elapsed,in:ctx,ink:ink)
            return
        case .waking(let from,let elapsed):
            drawRest(from,waking:elapsed,in:ctx)
            return
        case .resting(let time):
            drawRest(time,in:ctx)
            return
        case .idle(let ready): solid=ready
        case .reduced:
            line(10,9,4,2)
        case .running(let s):
            time=s.elapsed
            let drive=min(1,max(0,s.spring))
            let overshoot=s.spring-drive
            let load=pow(sin(.pi*min(1,time/0.205)),2)
            angle=s.travel.truncatingRemainder(dividingBy:1)*2 * .pi
            blur=drive*drive*(3-2*drive)
            tilt=0.30*load - angle + 0.95*overshoot
            stretch=1+0.22*load+0.36*overshoot
            x=12+2.16*drive-2.15*load+1.45*overshoot
            y=9-1.15*load-0.65*blur
            exhaust=drive*(s.braking ? drive:1)
        }

        // The corners merge into a persistent, forward-leaning orbit. Keep its
        // axis independent of the angular position of the two passing streaks.
        let reach=sin(angle+0.8)
        let beat=sin(2*angle-0.6)
        let naturalWidth=(6.085 - blur*(0.20 - 0.23*reach))*stretch
        let ry=(6.085 - blur*(0.92 + 0.32*beat))/stretch
        let lean=blur*(3.79+0.40*beat+0.23*reach)
        // Leave space for the outer ink trails at the rightmost tangent.
        let limit=size.width-x-2.44
        let rx=min(naturalWidth,sqrt(max(0,limit*limit-lean*lean)))
        let r=6.085
        var t=CGAffineTransform(a:rx/r,b:0,c:lean/r,d:ry/r,tx:0,ty:0).rotated(by:tilt)
        let cr=1.635+(r-1.635)*blur
        let square=CGPath(roundedRect:CGRect(x:-r,y:-r,width:r*2,height:r*2),
                          cornerWidth:cr,cornerHeight:cr,transform:nil)
        let width=1.83-0.68*blur
        let bounds=square.copy(using:&t)!.boundingBoxOfPath
        let margin=width/2+0.25
        x=min(size.width-margin-bounds.maxX,max(margin-bounds.minX,x))
        y=min(size.height-margin-bounds.maxY,max(margin-bounds.minY,y))
        t.tx=x
        t.ty=y
        let shape=square.copy(using:&t)!
        if exhaust>0.002 {
            ctx.saveGState()
            let canvas=CGRect(origin:.zero,size:size)
            // Keep both the hollow centre and the space beside its rim clear.
            ctx.addRect(canvas)
            ctx.addPath(shape)
            ctx.clip(using:.evenOdd)
            ctx.addRect(canvas)
            ctx.addPath(shape.copy(strokingWithWidth:width+1.5,lineCap:.round,lineJoin:.round,miterLimit:1))
            ctx.clip(using:.evenOdd)
            func puff(_ x:Double,_ y:Double,_ r:Double){
                ctx.addEllipse(in:CGRect(x:x-r,y:y-r,width:2*r,height:2*r))
            }
            let cycles=(time-windUp)/smokeInterval
            for index in 0..<2 {
                let age=((cycles+Double(index))/2).truncatingRemainder(dividingBy:1)
                if age<0 {continue}
                let center=6.12-3.86*(1-pow(1-age,1.45))
                let rise=2.85+5.2*age*age
                let r=0.41+1.30*sin(.pi*age)
                let fade=min(1,age*7,(1-age)*3.1)
                ctx.setAlpha(exhaust*fade)
                puff(center-0.7*r,rise,r*0.92)
                puff(center-0.08*r,rise+0.74*r,r*0.87)
                puff(center+0.65*r,rise+0.14*r,r*0.73)
                puff(center+0.1*r,rise-0.22*r,r*0.76)
                ctx.fillPath()
                if age>0.32 {
                    ctx.setAlpha(min(1,(age-0.32)*7)*exhaust*fade*0.65)
                    puff(center-1.2,rise+2.17*r,0.64)
                    ctx.fillPath()
                }
            }
            let streak=0.5+0.5*cos(2 * .pi*cycles)
            ctx.setAlpha(exhaust*0.93)
            line(1.1+1.5*streak,11.5,6.1-1.5*streak,1.29)
            ctx.setAlpha(exhaust*0.67)
            line(4.1,14.2,3.4+2.4*streak,1.08)
            ctx.restoreGState()
        }
        ctx.setAlpha(1-0.31*blur)
        ctx.addPath(shape)
        ctx.setLineWidth(width)
        ctx.setLineJoin(.round)
        ctx.drawPath(using:solid ? .fillStroke : .stroke)
        guard blur>0.01 else { return }
        ctx.translateBy(x:x,y:y)

        // Sweep broad heads and long tapering tails along the same loop. Offset
        // normal to the ellipse, so even its tightest bends keep their weight.
        func sweep(head:Double, span:Double, thickness:Double, offset:Double, alpha:Double) {
            let n=32
            let path=CGMutablePath()
            var inside=[CGPoint]()
            inside.reserveCapacity(n+1)
            for i in 0...n {
                let fraction=Double(i)/Double(n)
                let u=fraction*fraction
                let a=head-u*span
                let sn=sin(a), cs=cos(a)
                let px=rx*cs-lean*sn, py = -ry*sn
                let dx=ry*cs, dy = -rx*sn-lean*cs
                let scale=1/hypot(dx,dy)
                let cap=max(0,1-u/0.092)
                let w=thickness*sqrt(1-cap*cap)*(1-u)*(1-u*u)*0.55
                let d=offset*blur
                func edge(_ distance:Double) -> CGPoint {
                    CGPoint(x:px+dx*scale*distance,y:py+dy*scale*distance)
                }
                if i==0 { path.move(to:edge(d)) }
                else { path.addLine(to:edge(d+w)) }
                inside.append(edge(d-w))
            }
            for p in inside.reversed() {path.addLine(to:p)}
            path.closeSubpath()
            ctx.setAlpha(alpha*blur*blur)
            ctx.addPath(path)
            ctx.fillPath()
        }
        let a=angle+0.11*sin(angle*2)
        sweep(head:a,span:3.65,thickness:3.40,offset:0,alpha:1)
        sweep(head:a + .pi,span:3.48,thickness:2.82,offset:-0.07,alpha:0.97)
        sweep(head:a-0.53,span:2.65,thickness:1.02,offset:1.85,alpha:0.76)
        sweep(head:a+2.65,span:2.55,thickness:0.94,offset:1.77,alpha:0.63)
        sweep(head:a+0.65,span:2.22,thickness:1.01,offset:-2.02,alpha:0.88)
    }
}

@MainActor
final class StatusMotion: NSObject {
    private weak var button: NSStatusBarButton?
    private var link: CADisplayLink?
    private var fallback:Timer?
    private var sleepTimer:Timer?
    var cyclingZs:Bool {sleepTimer?.isValid==true}
    private var lastFrame=0.0
    private(set) var fallbackFrames=0
    // Drive the template's geometry with actual Core Animation spring displacement.
    // This layer has no contents. Its x position is the continuous animation channel.
    private let driver=CALayer()
    private var start=0.0
    private var brakeAt: Double?
    private var brakeDuration=0.0
    private var ready=false
    private var working=false
    private var reduced=false
    private var sleeping=false
    private var restStart:Double?
    private var entering=false
    private var exiting:(source:StatusGlyph.Pose,reply:()->Void)?
    private(set) var launchFrames=0
    private(set) var exitFrames=0
    private(set) var pose:StatusGlyph.Pose?
    var animating:Bool {link != nil || cyclingZs}
    var onSample:((StatusGlyph.Sample)->Void)?
    private let workspace=NSWorkspace.shared

    init(_ button:NSStatusBarButton) {
        self.button=button
        super.init()
        button.wantsLayer=true
        button.layer?.addSublayer(driver)
        workspace.notificationCenter.addObserver(self,selector:#selector(accessibilityChanged),
            name:NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,object:nil)
        reduced=workspace.accessibilityDisplayShouldReduceMotion
        updateLabel()
        paint(.idle(false))
    }

    @objc private func accessibilityChanged() {
        setReduced(workspace.accessibilityDisplayShouldReduceMotion)
    }

    func launch(paused:Bool){
        guard exiting==nil else {return}
        stop()
        sleeping=paused
        updateLabel()
        guard !reduced,button != nil else {settle();return}
        entering=true
        paint(.arriving(0,ready))
        begin()
    }

    // Called once from applicationShouldTerminate. True means AppKit must await our reply.
    func leave(_ reply:@escaping ()->Void)->Bool {
        if exiting != nil {return true}
        guard !reduced,button != nil,let source=pose else {return false}
        stop()
        exiting=(source,reply)
        begin()
        return true
    }

    private func finishExit(){
        guard let ending=exiting else {return}
        exiting=nil
        stop()
        paint(.departing(ending.source,StatusGlyph.exitDuration))
        ending.reply()
    }

    func setReduced(_ value:Bool) {
        guard value != reduced else {return}
        reduced=value
        if exiting != nil {finishExit();return}
        stop()
        settle()
    }

    private func settle(){
        if sleeping {
            paint(.resting(StatusGlyph.restDuration))
            guard !reduced else {return}
            // Once flat, release the fast display link. This timer only animates Zs.
            let epoch=CACurrentMediaTime()-StatusGlyph.restDuration
            let timer=Timer(timeInterval:1/StatusGlyph.sleepFPS,repeats:true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self,self.sleepTimer===timer,self.sleeping,!self.reduced else {
                        timer.invalidate()
                        return
                    }
                    self.paint(.resting(CACurrentMediaTime()-epoch))
                }
            }
            timer.tolerance=0.008
            sleepTimer=timer
            RunLoop.main.add(timer,forMode:.common)
        }
        else if working && !reduced {begin()}
        else {paint(working ? .reduced : .idle(ready))}
    }

    func setSleeping(_ value:Bool,animated:Bool=true){
        guard exiting==nil,sleeping != value else {return}
        let from:Double
        switch pose {
        case .resting(let time): from=time
        case .waking(let origin,let elapsed): from=StatusGlyph.wakeBody(from:origin,elapsed:elapsed)
        default: from=0
        }
        stop()
        sleeping=value
        updateLabel()
        guard animated && !reduced else {settle();return}
        restStart=from
        begin()
    }

    func setReady(_ value:Bool) {
        ready=value
        updateLabel()
        if !animating && !working && !sleeping {paint(.idle(value))}
    }

    func setWorking(_ value:Bool) {
        guard working != value else {return}
        working=value
        updateLabel()
        guard !entering,exiting==nil,!sleeping,restStart==nil else {return}
        if reduced {paint(value ? .reduced : .idle(ready));return}
        if value {
            if !animating {begin()}
            else if brakeDuration==0 {brakeAt=nil}
        } else if brakeAt==nil {
            let age=CACurrentMediaTime()-start
            let contacts=max(6,ceil((age-StatusGlyph.firstContact)/StatusGlyph.turnDuration))
            brakeAt=StatusGlyph.firstContact+contacts*StatusGlyph.turnDuration
        }
    }

    private func updateLabel(){
        let label=sleeping ? "네모 · 비활성화됨" : working ? "네모 · 확인하는 중" : ready ? "네모 · 확인할 일정이 있어요" : "네모"
        button?.toolTip=label
        button?.setAccessibilityLabel(label)
    }

    private func paint(_ next:StatusGlyph.Pose){
        guard pose != next else {return}
        pose=next
        button?.image=StatusGlyph.image(next)
    }

    @discardableResult
    private func spring(outbound:Bool,at time:CFTimeInterval)->CFTimeInterval {
        let animation=CASpringAnimation(keyPath:"position.x")
        animation.mass=1
        animation.stiffness=outbound ? 480:400
        animation.damping=outbound ? 25:23
        animation.initialVelocity=outbound ? 3:1.4
        animation.fromValue=outbound ? 0.0:1.0
        animation.toValue=outbound ? 1.0:0.0
        animation.duration=animation.settlingDuration
        animation.beginTime=driver.convertTime(time,from:nil)
        animation.fillMode = .backwards
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        driver.position=CGPoint(x:outbound ? 1:0,y:0)
        driver.add(animation,forKey:"nemo.spring")
        CATransaction.commit()
        return animation.duration
    }

    private func begin(){
        guard let button else {return}
        start=CACurrentMediaTime()
        brakeAt=nil
        brakeDuration=0
        if !entering,exiting==nil,restStart==nil {spring(outbound:true,at:start+StatusGlyph.windUp)}
        let display=button.displayLink(target:self,selector:#selector(step(_:)))
        link=display
        display.add(to:.main,forMode:.common)
        lastFrame=start
        // A hosted status button may not receive any view-specific display callbacks.
        let timer=Timer(timeInterval:1.0/30,target:self,selector:#selector(checkFrame(_:)),userInfo:nil,repeats:true)
        fallback=timer
        RunLoop.main.add(timer,forMode:.common)
        // terminateLater runs a modal loop. The timer also handles an occluded
        // status item or an inactive display, so quitting never needs a frame.
        if exiting != nil {
            display.add(to:.main,forMode:.modalPanel)
            RunLoop.main.add(timer,forMode:.modalPanel)
        }
    }

    @objc private func checkFrame(_ timer:Timer){
        let now=CACurrentMediaTime()
        guard timer===fallback, link != nil, now-lastFrame>0.08 else {return}
        fallbackFrames+=1
        advance(at:now,usingTimer:true)
    }

    @objc private func step(_ display:CADisplayLink){
        guard link===display else {return}
        lastFrame=display.targetTimestamp
        advance(at:lastFrame,usingTimer:false)
    }

    // The same unit-mass spring when Core Animation is not presenting a layer.
    private func springValue(at age:Double)->Double {
        let returning=brakeDuration>0
        let t=max(0,age-(returning ? brakeAt! : StatusGlyph.windUp))
        let damping=returning ? 11.5:12.5
        let omega=sqrt((returning ? 400.0:480.0)-damping*damping)
        let v=returning ? 1.4:3.0
        let distance=exp(-damping*t)*(cos(omega*t)+(damping-v)/omega*sin(omega*t))
        return returning ? distance : 1-distance
    }

    private func advance(at timestamp:Double,usingTimer:Bool){
        let age=max(0,timestamp-start)
        if let ending=exiting {
            if age>=StatusGlyph.exitDuration {
                finishExit()
            } else {
                exitFrames+=1
                paint(.departing(ending.source,age))
            }
            return
        }
        if entering {
            if age<StatusGlyph.entranceDuration {
                launchFrames+=1
                paint(.arriving(age,ready))
            } else {
                stop()
                paint(.idle(ready))
                if sleeping {
                    restStart=0
                    begin()
                } else {settle()}
            }
            return
        }
        if let from=restStart {
            if sleeping && from+age<StatusGlyph.restDuration {
                paint(.resting(from+age))
            } else if !sleeping && age<StatusGlyph.wakeDuration {
                paint(.waking(from:from,elapsed:age))
            } else {
                stop()
                settle()
            }
            return
        }
        if let end=brakeAt, age>=end {
            if brakeDuration==0 {brakeDuration=spring(outbound:false,at:start+end)}
            if age>=end+brakeDuration {
                stop()
                paint(.idle(ready))
                if working {begin()}
                return
            }
        }
        let turns=StatusGlyph.turns(at:age,brakeAt:brakeAt)
        let presented = usingTimer ? nil : driver.presentation()?.position.x
        let progress = age<StatusGlyph.windUp ? 0 : presented ?? springValue(at:age)
        let frame=StatusGlyph.Sample(elapsed:age,travel:turns,spring:progress,braking:brakeDuration>0)
        onSample?(frame)
        paint(.running(frame))
    }

    private func stop(){
        entering=false
        restStart=nil
        sleepTimer?.invalidate()
        sleepTimer=nil
        fallback?.invalidate()
        fallback=nil
        link?.invalidate()
        link=nil
        driver.removeAllAnimations()
        brakeAt=nil
        brakeDuration=0
    }
}
