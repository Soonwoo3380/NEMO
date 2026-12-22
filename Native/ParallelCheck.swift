import AppKit

// Barriers prove overlap without measuring network latency. The test engine still
// goes through the normal Python bridge, SQLite, and verify/acknowledge requests.
private final class BurstEngine {
    let folder:URL
    let images:[String:Int]
    private let lock=NSLock()
    private var captures=Set<Int>(), lookups=Set<String>()
    private var writer:String?
    let first=DispatchSemaphore(value:0), others=DispatchSemaphore(value:0)
    let web=DispatchSemaphore(value:0)
    init(folder:URL,images:[String:Int]) {self.folder=folder;self.images=images}

    var counts:[Int] {lock.withLock {[captures.count,lookups.count,writer==nil ? 0:1]}}

    func run(_ input:Map)->Map {
        var request=input
        let op=input.str("op"),id=input.str("id")
        switch op {
        case "probe":
            let image=input.array("frames").first!.str("image")
            let n=images[image]!
            request["number"]=n
            lock.withLock {precondition(captures.insert(n).inserted)}
            precondition((n==1 ? first:others).wait(timeout:.now()+30) == .success)
        case "tick":
            lock.withLock {precondition(!id.isEmpty && lookups.insert(id).inserted)}
            precondition(web.wait(timeout:.now()+30) == .success)
        case "verify","verifyFinding":
            lock.withLock {precondition(writer==nil);writer=id}
        case "saved","findingSaved":
            lock.withLock {precondition(writer==id)}
        case "commitCapture","commitLookup":
            lock.withLock {precondition(writer==nil)}
        default:break
        }
        let out=execute(request,testFolder:folder)
        precondition(out["error"]==nil,"\(op) failed in the offline fixture")
        if op=="saved" || op=="findingSaved" {lock.withLock {writer=nil}}
        return out
    }
}

@MainActor
func checkParallelCaptures(){
    let folder=root.appendingPathComponent(".build/probe").appendingPathComponent(UUID().uuidString)
    try! fm.createDirectory(at:folder,withIntermediateDirectories:true)
    defer {try? fm.removeItem(at:folder)}
    let d=Desk(testing:true)
    d.resolveDirectory={folder}
    d.prefs.screenshotsEnabled=true
    d.prefs.screenshotsUnlimited=true
    d.prefs.automationID="offline-burst"
    d.prefs.originalImageConsent=true
    var files=[Data]()
    for n in 1...5 {
        let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:240,pixelsHigh:180,bitsPerSample:8,
            samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:bitmap)!
        NSColor(white:CGFloat(n)/6,alpha:1).setFill()
        NSRect(x:0,y:0,width:240,height:180).fill()
        NSGraphicsContext.restoreGraphicsState()
        files.append(bitmap.representation(using:.png,properties:[:])!)
    }
    let engine=BurstEngine(folder:folder,images:Dictionary(uniqueKeysWithValues:
        files.enumerated().map{($0.element.base64EncodedString(),$0.offset+1)}))
    d.testEngine=engine.run
    var saves=[Bool](),news=Set<String>(),activity=[Bool]()
    d.activity={activity.append($0)}
    d.testOutput={plan in
        precondition(engine.counts[2]==1)
        saves.append(plan.reminder)
        return "simulated-\(saves.count)|event"
    }
    d.testFinding={plan in
        precondition(engine.counts[2]==1 && news.insert(plan.subject).inserted)
        return ("simulated-\(news.count)|news",false)
    }
    func wait(_ condition:()->Bool,line:UInt=#line){
        let end=Date().addingTimeInterval(20)
        while !condition() && Date()<end {RunLoop.main.run(until:Date().addingTimeInterval(0.03))}
        precondition(condition(),"burst timeout, counts \(engine.counts)",line:line)
    }
    func save(_ n:Int,as name:String){
        let url=folder.appendingPathComponent(name+".png")
        try! files[n-1].write(to:url)
        let marker=try! PropertyListSerialization.data(fromPropertyList:true,format:.binary,options:0)
        let rc=marker.withUnsafeBytes {setxattr(url.path,"com.apple.metadata:kMDItemIsScreenCapture",$0.baseAddress,marker.count,0,0)}
        precondition(rc==0)
        RunLoop.main.run(until:Date().addingTimeInterval(0.01))
    }
    d.start()
    wait {!d.processing}
    for n in 1...4 {save(n,as:"shot\(n)")}
    wait {engine.counts[0]==4}
    // More screenshots arrive during active analysis, including an exact repeat.
    save(1,as:"same")
    save(5,as:"extra")
    for _ in 0..<4 {engine.others.signal()}
    wait {engine.counts[1]==4}
    for _ in 0..<3 {d.poll()}
    precondition(d.tracked.filter{d.trackingRow($0).working}.count==4)
    precondition(saves.isEmpty && activity==[true])
    d.setPaused(true)
    for _ in 0..<5 {engine.web.signal()}
    wait {d.tracked.filter{!$0.map("draft").isEmpty}.count==4}
    precondition(saves.isEmpty && news.isEmpty && d.tracked.allSatisfy{!d.trackingRow($0).working})
    d.setPaused(false)
    d.poll()
    wait {news.count==4 && engine.counts[2]==0}
    precondition(d.processing && activity==[true])
    engine.first.signal()
    wait {!d.processing}
    precondition(engine.counts==[5,5,0] && d.tracked.count==5)
    precondition(d.prefs.fileStamps.count==6 && (d.prefs.deferred ?? []).isEmpty)
    precondition(saves.count==5 && saves.filter{$0}.count==3 && news.count==5)
    precondition(d.tracked.allSatisfy{!d.trackingRow($0).working && $0.str("status")=="saved"})
    precondition(d.latestSummary?.contains("모눈 전시 5")==true && activity==[true,false])
    d.prepareForExit()
    print("parallel burst: 4 captures, 4 lookups, overlap, 6 files → 5 unique, 10 serial writes, pause/resume, latest preserved: OK")
}
