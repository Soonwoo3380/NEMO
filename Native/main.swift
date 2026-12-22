import AppKit

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    private let checking=CommandLine.arguments.contains("--check-lifecycle")
    lazy var desk=Desk(testing:checking)
    lazy var commands = NemoMenu(desk)
    var statusItem: NSStatusItem!

    var motion: StatusMotion!

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: 30)
        statusItem.menu = commands.menu
        if let button = statusItem.button {
            motion = StatusMotion(button)
            motion.launch(paused:desk.prefs.paused)
            desk.sleepingChanged = { [weak self] value in self?.motion.setSleeping(value) }
            desk.badge = { [weak self] ready in self?.motion.setReady(ready) }
            desk.activity = { [weak self] working in self?.motion.setWorking(working) }
        }
        if checking {
            // This instance has no file monitor, real settings, analysis or output.
            DispatchQueue.main.asyncAfter(deadline:.now()+1.10) { [self] in
                let menu=commands.menu
                menu.performActionForItem(at:menu.indexOfItem(withTitle:"네모 종료"))
            }
            return
        }
        desk.start(recheckLast:CommandLine.arguments.contains("--recheck-last"))
        if CommandLine.arguments.contains("--show-tracking") {commands.tracking.show(desk)}
    }

    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        desk.prepareForExit()
        guard let motion else {return .terminateNow}
        let deferred=motion.leave {sender.reply(toApplicationShouldTerminate:true)}
        return deferred ? .terminateLater:.terminateNow
    }

    func applicationWillTerminate(_ notification:Notification) {
        if checking {
            print("launch/quit menu frames",motion?.launchFrames ?? 0,motion?.exitFrames ?? 0)
            fflush(stdout)
        }
    }
}

// A separate non-UI process. Read the original only from stdin.
if CommandLine.arguments.dropFirst().first=="--crop" {
    let parts=CommandLine.arguments.dropFirst(2)
    let coords=parts.compactMap{Int($0)}
    guard parts.count==4,coords.count==4,
          let image=VisualCapture.crop(FileHandle.standardInput.readDataToEndOfFile(),coords) else {exit(1)}
    FileHandle.standardOutput.write(image)
    exit(0)
}
MainActor.assumeIsolated {
let app=NSApplication.shared
app.setActivationPolicy(.accessory)
if CommandLine.arguments.contains("--preflight-last") {
    // Verify only the file already recorded by the watcher. No inferences or remote calls.
    let out=root.appendingPathComponent(".build/last-preflight.json")
    func inspect() -> Map {
        guard let data=try? Data(contentsOf:prefPath),
              let p=try? JSONDecoder().decode(Preferences.self,from:data),
              let last=p.fileStamps.last else {return ["status":"no-stamp"]}
        var directories=[ScreenshotLocation.current()]
        if let path=p.folder {directories.append(URL(fileURLWithPath:path))}
        for directory in directories {
            guard let picked=try? ScreenshotFile.candidates(in:directory,since:.distantPast,excluding:[],replay:last).first else {continue}
            if p.screenshotsEnabled==true && p.originalImageConsent==true {
                let frame=VisualCapture.prepare(picked.url)
                let ready = !frame.str("image").isEmpty
                return ["status":ready ? "matched":"image-error","mode":"image",
                        "ocr":frame.str("text").count,"eligible":ready]
            }
            guard let text=try? readText(picked.url) else {return ["status":"ocr-error"]}
            let r=execute(["op":"preflight","text":text])
            return ["status":r["error"]==nil ? "matched":"engine-error","ocr":r["ocr"] as? Int ?? 0,
                    "usable":r["usable"] as? Int ?? 0,"eligible":r.flag("eligible")]
        }
        return ["status":"no-match"]
    }
    try? JSONSerialization.data(withJSONObject:inspect()).write(to:out,options:.atomic)
    exit(0)
}
if CommandLine.arguments.contains("--check") {
    checkWorkerReuse()
    checkParallelCaptures()
    let result=execute(["op":"demo"])
    let ocr=(try? readText(root.appendingPathComponent("Demo/poster.png"))) ?? ""
    print("demo",result.array("frames").map{$0.str("kind")},result.str("error"))
    print("demo OCR",ocr)
    let schedule=(try? readText(root.appendingPathComponent("Demo/calendar.png"))) ?? ""
    print("일정 OCR",schedule)
    let probe=execute(["op":"probe","texts":[ocr,schedule]])
    print("일정 초안",probe.array("items").first?.map("draft").str("when") ?? "-")
    let calendarOK=probe.array("items").first?.map("draft").str("when").hasPrefix("2028-04-05T18:00")==true
    let d=Desk(testing:true)
    var activity=[Bool]()
    d.activity={activity.append($0)}
    let commands=NemoMenu(d)
    // Exercise the same NSAlert factory used by results, permissions and confirmations.
    let iconName=Bundle.main.object(forInfoDictionaryKey:"CFBundleIconFile") as! String
    let resource=Bundle.main.url(forResource:iconName,withExtension:"icns")!
    func checkMark(_ image:NSImage,_ name:String,light:Bool) {
        let pixels=128
        let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:pixels,pixelsHigh:pixels,
            bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,
            colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:rep)!
        image.draw(in:NSRect(x:0,y:0,width:pixels,height:pixels))
        NSGraphicsContext.restoreGraphicsState()
        let edge=rep.colorAt(x:20,y:64)!.usingColorSpace(.deviceRGB)!
        precondition(edge.alphaComponent>0.75 && abs(edge.redComponent-edge.greenComponent)<0.05)
        precondition(light ? edge.redComponent<0.4 : edge.redComponent>0.6)
        let center=rep.colorAt(x:64,y:64)!.usingColorSpace(.deviceRGB)!
        if name=="bundle" {precondition(center.redComponent>0.95)}
        else {precondition(center.alphaComponent<0.05)}
        try! rep.representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent(".build/icon-\(name).png"))
    }
    checkMark(NSImage(contentsOf:resource)!,"bundle",light:true)
    for light in [true,false] {
        let appearance=NSAppearance(named:light ? .aqua : .darkAqua)!
        appearance.performAsCurrentDrawingAppearance {
            let alert=commands.makeAlert("최근 캡처 결과","관심사에 추가했어요.")
            alert.addButton(withTitle:"확인")
            alert.window.appearance=appearance
            alert.layout()
            checkMark(alert.icon,light ? "light":"dark",light:light)
        }
    }
    print("bundle and interest dialogs, light and dark square: OK")
    let menu=commands.menu
    let basic=menu.items.filter{!$0.isSeparatorItem}
    print("main menu", basic.map{$0.title})
    precondition(basic.count==6 && menu.item(withTitle:"자동 추적 및 등록 시작…") != nil && menu.item(withTitle:"미리 알림") != nil && menu.item(withTitle:"캘린더") != nil)
    precondition(menu.item(withTitle:"캡처 폴더 선택…")==nil)
    precondition(menu.items.allSatisfy{$0.view==nil})
    let interest=menu.item(withTitle:"관심사")!.submenu!
    precondition(interest.items.first?.title=="추적 목록")
    interest.performActionForItem(at:interest.indexOfItem(withTitle:"추적 목록"))
    let listWindow=commands.tracking.window!
    precondition(listWindow.isVisible && commands.tracking.model.rows.isEmpty)
    func checkList(_ name:String){
        RunLoop.main.run(until:Date().addingTimeInterval(0.16))
        let view=listWindow.contentView!
        view.layoutSubtreeIfNeeded()
        let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds)!
        view.cacheDisplay(in:view.bounds,to:rep)
        try! rep.representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent(".build/list-\(name).png"))
    }
    checkList("empty")
    let row:Map=["id":"group","title":"모눈밴드","goal":"콘서트·팬미팅, 선예매 인증과 일반 예매, 새 앨범 발매일을 확인해요.",
                 "note":"공연 날짜가 발표되면 다시 확인해요.","online":true,"status":"waiting"]
    let second:Map=["id":"sample","title":"별길 대전","goal":"다음 업데이트와 사전 예약 일정을 확인해요.",
                    "online":true,"status":"ready","draft":["action":"테스트 신청"]]
    let third:Map=["id":"show","title":"어느 겨울, 무대 뒤에서","goal":"모눈 스튜디오 · 중심 대상과 다음 활동 확인",
                   "online":true,"status":"waiting","content":["publisher":"모눈 스튜디오"]]
    d.items=[row,second,third,["online":true,"status":"done"],["online":false],["session":"revoked","online":true]]
    precondition(commands.tracking.model.rows.map(\.id)==["group","sample","show"])
    checkList("active")
    let next=Date().addingTimeInterval(86400).timeIntervalSince1970
    var detailed=row
    detailed["due"]=next
    detailed["history"]=[["kind":"FINDING"]]
    detailed["nextCheck"]="서울 공연의 추가 좌석과 새 앨범 공개일을 확인해요."
    detailed["highlights"]=[
        ["title":"서울 공연 예매와 좌석 안내","url":"https://band.example/tickets"],
        ["title":"잘못된 주소","url":"file:///private/test"],
        ["title":"신곡 라이브 영상 공개","url":"https://band.example/live"],
        ["title":"공연 무대가 만들어지는 과정과 제작진 인터뷰","url":"https://band.example/story"],
        ["title":"다른 소식","url":"https://band.example/more"]]
    let newsModel=commands.tracking.model
    d.items=[detailed,second]
    newsModel.expanded.insert("group")
    let shown=newsModel.rows[0]
    precondition(shown.highlights.map(\.url.lastPathComponent)==["tickets","live","story"])
    precondition(shown.note.isEmpty && shown.nextCheck==detailed.str("nextCheck"))
    checkList("news")
    listWindow.setContentSize(NSSize(width:400,height:390))
    listWindow.appearance=NSAppearance(named:.darkAqua)
    checkList("news-narrow")
    listWindow.appearance=nil
    listWindow.setContentSize(NSSize(width:492,height:390))
    detailed["history"]=[["kind":"ERROR"]]
    detailed["note"]="조회 실패"
    d.items=[detailed]
    precondition(newsModel.expanded.contains("group") && newsModel.rows[0].note=="조회 실패")
    d.items=[second]
    precondition(newsModel.expanded.isEmpty && newsModel.rows[0].highlights.isEmpty)
    print("tracking highlights: three links, next check, reload, error and removal: OK")
    let pending:Map=["id":"pending","title":"모눈 SUV","goal":"차종 확인 후 시승 일정을 찾아요.",
                     "online":true,"status":"waiting","content":["brand":"모눈"],"due":next]
    d.items=[pending,row,second]
    let list=commands.tracking.model
    precondition(list.rows[0].state=="다음 조회 대기" && !list.rows[0].upcoming.isEmpty)
    precondition(!list.rows[0].working && list.rows[1].state=="조회 순서 대기")
    checkList("waiting")
    d.writing=true
    d.receiveProgress(["progress":"investigate"])
    precondition(list.activity=="캡처 대상 확인 중" && list.rows.allSatisfy{!$0.working})
    d.receiveProgress(["progress":"recheck"])
    precondition(list.activity=="캡처 원본 다시 확인 중" && list.rows.allSatisfy{!$0.working})
    d.receiveProgress(["progress":"lookup","watch":"group"])
    precondition(list.rows[1].state=="관련 소식 확인 중")
    d.receiveProgress(["progress":"lookup","watch":"pending"])
    precondition(list.rows[0].state=="모델 대조 중" && list.rows[0].due==nil && list.activity==nil)
    precondition(list.rows.filter{$0.working}.map(\.id)==["pending"])
    checkList("working")
    d.finish(["items":[pending,row,second]])
    precondition(!list.rows[0].working && list.rows[0].state=="다음 조회 대기")
    precondition(list.rows[1].state=="조회 순서 대기" && list.rows[1].due==nil && list.rows[1].upcoming.isEmpty)
    d.request(["op":"list"])
    precondition(activity==[true,false])
    activity.removeAll()
    d.items=[row,second,third]
    print("live work status: capture, matching one ID, waiting and unrestricted queue: OK")
    var sleepingStates=[Bool]()
    d.sleepingChanged={sleepingStates.append($0)}
    menu.performActionForItem(at:menu.indexOfItem(withTitle:"비활성화"))
    precondition(d.monitor.directory==nil && commands.tracking.model.paused)
    let remembered=try! JSONDecoder().decode(Preferences.self,from:JSONEncoder().encode(d.prefs))
    precondition(remembered.paused && commands.tracking.model.rows.count==3)
    checkList("paused")
    listWindow.close()
    d.items=[]
    commands.rebuild()
    precondition(d.prefs.paused && menu.item(withTitle:"활성화") != nil)
    let pausedReports=menu.item(withTitle:"관심사")!.submenu!
    pausedReports.performActionForItem(at:pausedReports.indexOfItem(withTitle:"추적 목록"))
    precondition(commands.tracking.model.rows.isEmpty && commands.tracking.window===listWindow)
    listWindow.close()
    menu.performActionForItem(at:menu.indexOfItem(withTitle:"활성화"))
    precondition(!d.prefs.paused && sleepingStates==[true,false])
    d.sleepingChanged=nil
    print("tracking list: live rows, exclusions, pause, reopen, state restoration: OK")

    let path=root.appendingPathComponent(".build/probe").appendingPathComponent(UUID().uuidString)
    let other=path.appendingPathComponent("changed")
    try! fm.createDirectory(at:other,withIntermediateDirectories:true)
    let fixture=try! Data(contentsOf:root.appendingPathComponent("Demo/calendar.png"))
    func save(_ file:URL,marked:Bool=true){
        try! fixture.write(to:file,options:.atomic)
        if marked {
            let data=try! PropertyListSerialization.data(fromPropertyList:true,format:.binary,options:0)
            let rc=data.withUnsafeBytes { setxattr(file.path,"com.apple.metadata:kMDItemIsScreenCapture",$0.baseAddress,data.count,0,0) }
            precondition(rc==0 && ScreenshotFile.marker(file))
        }
    }
    func waitWhile(_ test:()->Bool){
        let timeout=Date().addingTimeInterval(10)
        while test() && Date()<timeout {RunLoop.main.run(until:Date().addingTimeInterval(0.05))}
        precondition(!test())
    }
    precondition(ScreenshotLocation.directory(nil)==fm.urls(for:.desktopDirectory,in:.userDomainMask)[0])
    precondition(ScreenshotLocation.directory(other.absoluteString).path==other.path)
    precondition(ScreenshotLocation.directory("~/Desktop").path==ScreenshotLocation.directory(nil).path)
    var destination=path
    d.resolveDirectory={destination}
    let old=path.appendingPathComponent("old.png")
    save(old)
    try! fm.setAttributes([.modificationDate:Date().addingTimeInterval(-12)],ofItemAtPath:old.path)
    d.setAutoAnalysis(true)
    d.prefs.screenshotsUnlimited=true
    precondition(d.uncapped)
    d.setAutoAnalysis(false)
    precondition(!d.uncapped && d.monitor.directory?.path==path.path)
    save(path.appendingPathComponent("local.png"))
    waitWhile {d.prefs.lastWasLocal != true || d.processing}
    precondition(activity.isEmpty && d.prefs.fileStamps.count==1 && d.items.isEmpty)
    print("local detection without OCR or model: OK")
    d.setAutoAnalysis(true)
    d.poll()
    waitWhile { d.processing }
    let pastIgnored=d.items.isEmpty && activity.isEmpty
    let file=path.appendingPathComponent("화면 테스트.png")
    save(path.appendingPathComponent("Screenshot 2028-04-05 at 8.31.25 PM.png"),marked:false)
    save(file)
    try! fm.createSymbolicLink(at:path.appendingPathComponent("shortcut.png"),withDestinationURL:file)
    // No manual poll. The directory event alone must reach OCR and the test agent.
    waitWhile { activity.count<2 || d.processing }
    precondition(activity == [true,false] && d.monitor.events>0 && d.prefs.fileStamps.count==2)
    let watchOK=d.items.first?.map("draft").str("when")=="2028-04-05T18:00:00+09:00"
    try! fm.moveItem(at:file,to:path.appendingPathComponent("renamed.png"))
    d.poll()
    waitWhile { d.processing }
    precondition(activity.count==2)
    d.setPaused(true)
    save(path.appendingPathComponent("paused.png"))
    RunLoop.main.run(until:Date().addingTimeInterval(0.8))
    d.setPaused(false)
    d.poll()
    waitWhile { d.processing }
    precondition(activity.count==2)
    destination=other
    d.poll()
    waitWhile { d.processing }
    precondition(d.monitor.directory?.path==other.path)
    save(other.appendingPathComponent("화면 캡처.png"))
    waitWhile { activity.count<4 || d.processing }
    precondition(activity==[true,false,true,false] && d.prefs.fileStamps.count==3)
    print("past ignored",pastIgnored,"watch",watchOK,"rename dedup, pause, OS target change, tagged files only: OK")
    commands.rebuild()
    let reports=menu.item(withTitle:"관심사")?.submenu
    precondition(reports?.item(withTitle:"최근 캡처 결과…") != nil)
    let details=reports?.items.last?.submenu
    precondition(details?.item(withTitle:"캘린더에 추가…")?.isEnabled==true)
    precondition(details?.item(withTitle:"웹 추적 허용…")?.isEnabled==true)
    precondition(!d.items[0].flag("online"))
    precondition(details?.item(withTitle:"확인할 내용…") != nil)
    d.recordReports([["code":"ERROR","message":"테스트","retry":true],["code":"SKIP","retry":false]],stamps:["hold","skip"],directory:other.path)
    precondition(d.prefs.deferredDirectories?["hold"]==other.path)
    precondition(d.prefs.deferred==["hold"] && d.prefs.fileStamps.contains("skip") && !d.prefs.fileStamps.contains("hold"))
    d.recordReports([["code":"NEW","message":"성공","retry":false]],stamps:["hold"])
    precondition(d.prefs.deferredDirectories?.isEmpty==true && d.prefs.deferred==[] && d.prefs.fileStamps.contains("hold"))
    let repeatDesk=Desk(testing:true)
    repeatDesk.prefs=d.prefs
    repeatDesk.resolveDirectory={other}
    repeatDesk.prefs.fileStamps=[d.prefs.fileStamps[2]]
    repeatDesk.setAutoAnalysis(false)
    repeatDesk.prefs.approvedOnce=repeatDesk.prefs.fileStamps.last
    repeatDesk.start(recheckLast:true)
    waitWhile { repeatDesk.processing }
    precondition(repeatDesk.items.count==1 && repeatDesk.prefs.fileStamps.count==1)
    precondition(repeatDesk.prefs.approvedOnce==nil && !repeatDesk.autoAnalysis)
    d.setPaused(true)
    repeatDesk.setPaused(true)
    let flow=Desk(testing:true)
    flow.resolveDirectory={other}
    flow.testEngine={execute($0,testFolder:path)}
    flow.prefs.screenshotsEnabled=true
    flow.prefs.automationID="check-session"
    precondition(!flow.visualEnabled)
    let previousSettings=Data(#"{"screenshotsEnabled":true,"visualConsent":true,"paused":false,"fileStamps":[]}"#.utf8)
    let previous=try! JSONDecoder().decode(Preferences.self,from:previousSettings)
    precondition(previous.originalImageConsent != true)
    flow.setVisual(true)
    let activeMenu=NemoMenu(flow)
    precondition(activeMenu.menu.item(withTitle:"관심사")?.submenu?.item(withTitle:"이미지 함께 분석")?.state == .on)
    precondition(activeMenu.menu.items.filter{!$0.isSeparatorItem}.map{$0.title}==["관심사","비활성화","캘린더","미리 알림","네모 종료"])
    precondition(activeMenu.menu.item(withTitle:"관심사")?.submenu?.item(withTitle:"자동 추적 및 등록 중지…") != nil)
    let restored=try! JSONDecoder().decode(Preferences.self,from:JSONEncoder().encode(flow.prefs))
    precondition(restored.automationID==flow.automation && restored.originalImageConsent==true)
    var flowActivity=[Bool]()
    flow.activity={ flowActivity.append($0) }
    var writes=[OutputPlan]()
    var denied=true
    flow.testOutput={ [weak flow] plan in
        precondition(flowActivity.last==true && flow?.activityLabel==plan.label+"에 반영 중…")
        if denied {throw OutputFailure("권한 보류")}
        writes.append(plan)
        return "simulated-"+String(writes.count)+"|fingerprint"
    }
    var discoveries=[FindingPlan]()
    flow.testFinding={ plan in
        precondition(plan.title.contains("모눈 방송") && plan.notes.contains("새 무대") && plan.url.host=="nemo.example")
        discoveries.append(plan)
        return ("new-discovery|signature",false)
    }
    flow.start()
    waitWhile {flow.processing}
    save(other.appendingPathComponent("새 예약.png"))
    waitWhile {flow.issue.isEmpty || flow.processing}
    precondition(flow.issue=="권한 보류" && writes.isEmpty && flow.items.count==1)
    precondition(flowActivity==[true,false] && flow.activityLabel==nil)
    flowActivity.removeAll()
    precondition(flow.autoCandidate(flow.items[0]))
    precondition(flow.items[0].array("history").first?.str("source")=="vision")
    denied=false
    flow.retryOutputs()
    waitWhile {flow.processing || writes.count<1}
    precondition(writes[0].reminder && writes[0].alarm==writes[0].date && writes[0].notes.contains("사전 예약"))
    precondition(flow.items[0].str("status")=="saved")
    precondition(flowActivity==[true,false] && flow.activityLabel==nil)
    flowActivity.removeAll()
    let poster=other.appendingPathComponent("새 방송.png")
    save(poster)
    try! Data(contentsOf:root.appendingPathComponent("Demo/poster.png")).write(to:poster)
    waitWhile {flow.items.count != 2 || flow.processing}
    precondition(flow.canTrack(flow.items[0]))
    // No manual poll between the image and the first web lookup or either save.
    precondition(writes.count==2 && flowActivity==[true,false] && flow.activityLabel==nil)
    precondition(discoveries.count==1 && flow.items[0].map("finding").str("token")=="new-discovery|signature")
    precondition(flow.latestSummary?.contains("모눈 방송")==true && flow.latestSummary?.contains("다음 생중계")==true)
    precondition(flow.items[0].array("history").contains{$0.str("kind")=="SUBJECT"})
    print("single activity interval: image → web → verify → calendar → acknowledgement, reminder retry: OK")
    let failed=Desk(testing:true)
    var failureActivity=[Bool]()
    failed.activity={failureActivity.append($0)}
    failed.testEngine={_ in ["error":"네트워크 보류"]}
    failed.request(["op":"tick"])
    precondition(failed.activityLabel=="관심사 웹 조회 중…")
    waitWhile {failed.processing}
    precondition(failureActivity==[true,false] && failed.activityLabel==nil)
    print("independent web activity, no stuck spinner after failure: OK")
    precondition(!writes[1].reminder && writes[1].notes.contains("nemo.example") && writes[1].alarm==writes[1].date.addingTimeInterval(-1800))
    flow.setPaused(true)
    let resumed=Desk(testing:true)
    resumed.resolveDirectory={other}
    resumed.prefs=flow.prefs
    resumed.testEngine=flow.testEngine
    resumed.testOutput=flow.testOutput
    resumed.start()
    waitWhile {resumed.processing}
    precondition(!resumed.pollingEnabled && resumed.monitor.directory==nil)
    resumed.setPaused(false)
    precondition(resumed.pollingEnabled && resumed.monitor.directory != nil)
    resumed.poll()
    waitWhile {resumed.processing}
    precondition(writes.count==2 && resumed.items.allSatisfy{$0.str("status")=="saved"})
    precondition(resumed.canTrack(resumed.items[0]))
    // A local, synthetic screen that used to hit the private-document check.
    let passwordPoster=other.appendingPathComponent("테스트 안내.png")
    let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:1280,pixelsHigh:540,bitsPerSample:8,
        samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:bitmap)!
    NSColor.white.setFill()
    NSRect(x:0,y:0,width:1280,height:540).fill()
    ("PASSWORD" as NSString).draw(at:NSPoint(x:80,y:200),withAttributes:[
        .font:NSFont.systemFont(ofSize:112),.foregroundColor:NSColor.black])
    NSGraphicsContext.restoreGraphicsState()
    let posterBytes=bitmap.representation(using:.png,properties:[:])!
    try! posterBytes.write(to:passwordPoster)
    let sensitiveFrame=VisualCapture.prepare(passwordPoster)
    precondition(sensitiveFrame.str("text").lowercased().contains("password"))
    precondition(Data(base64Encoded:sensitiveFrame.str("image"))==posterBytes)
    print("sensitive OCR on synthetic screenshot, exact original PNG: OK")
    let plain=other.appendingPathComponent("시각 자료.png")
    let prepared=checkVisualCapture(plain)
    precondition(!prepared.str("image").isEmpty && prepared.str("text").isEmpty)
    let originalBytes=Data(base64Encoded:prepared.str("image"))!
    precondition(VisualCapture.crop(originalBytes,[0,0,0,500])==nil)
    precondition(VisualCapture.crop(originalBytes,[100,100,1001,990])==nil)
    let enlarged=VisualCapture.crop(originalBytes,[200,150,460,520])!
    precondition(enlarged != originalBytes && NSImage(data:enlarged) != nil)
    print("image crop valid, bad coordinates refused: OK")
    // The preceding two captures and one web lookup leave one capped capture available.
    let thirdCapture=execute(["op":"probe","approved":true,"imageApproved":true,"frames":[prepared]],testFolder:path)
    precondition(thirdCapture.array("reports").first?.str("code")=="REVIEW")
    let extraFrame:Map=["image":enlarged.base64EncodedString(),"text":""]
    let capped=execute(["op":"probe","approved":true,"imageApproved":true,"frames":[extraFrame]],testFolder:path)
    precondition(capped.array("reports").first?.str("code")=="LIMIT")
    let sample=execute(["op":"probe","approved":true,"imageApproved":true,"uncapped":true,"frames":[extraFrame]],testFolder:path)
    precondition(sample.array("reports").first?.str("code")=="REVIEW")
    precondition(sample.array("items").first?.array("history").first?.str("source")=="vision")
    print("image consent, original PNG/JPEG byte equality, full resolution, textless PNG → review, visual evidence: OK")
    // Same real textless PNG, independent test DB, deterministic product model.
    let photoTest=path.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
    try! fm.createDirectory(at:photoTest,withIntermediateDirectories:true)
    var receivedPhases=[String]()
    let product=execute(["op":"probe","approved":true,"imageApproved":true,"frames":[prepared],
                        "session":"offline-visual-product"],testFolder:photoTest,progress:{receivedPhases.append($0.str("progress"))})
    precondition(receivedPhases==["analyze","zoom"])
    print("worker progress and native image crop via stdin: OK")
    let visualItem=product.array("items").first!
    precondition(visualItem.flag("online") && visualItem.str("title")=="모눈 바람" && visualItem.map("draft").isEmpty)
    precondition(product.array("reports").first?.str("code")=="NEW")
    try! fm.removeItem(at:photoTest)
    print("textless original PNG → public product → online watch without guessed timing: OK")
    resumed.disableAutomation()
    precondition(!resumed.visualEnabled && resumed.prefs.originalImageConsent==false)
    precondition(!resumed.canTrack(resumed.items[0]))
    resumed.setPaused(true)
    precondition(!resumed.pollingEnabled && resumed.monitor.directory==nil)
    print("isolated capture → OCR → permission retry → reminder + web → calendar, restart and revoke: OK")
    checkOutputPlans()
    let original=discoveries[0]
    let nextFinding:Map=["key":"new","url":"https://nemo.example/preview","action":"예고편 보기",
                        "quote":"모눈 방송 새 예고편","at":"2028-01-01T12:00:00+09:00"]
    var updated=flow.items[0]
    updated["findingDraft"]=nextFinding
    let update=try! FindingPlan(updated)
    let changes=try! update.replacement(title:"개인 제목",notes:original.notes+"\n내 메모",url:original.url)
    precondition(changes.personal && changes.title=="개인 제목" && changes.notes.hasSuffix("내 메모"))
    precondition(changes.notes.contains("새 예고편") && !changes.notes.contains("새 무대"))
    precondition((try? update.replacement(title:original.title,notes:"다른 메모",url:original.url))==nil)
    // Preserve the live menu path, confirmation and SQLite writes. Only the Apple store is mocked.
    precondition(flow.prefs.paused && flow.tracked.count==1)
    var confirmations=0,removals=0
    var allow=false,failedRemoval=true,notice=""
    activeMenu.testConfirm={alert in
        confirmations+=1
        precondition(alert.alertStyle == .warning && alert.buttons.first?.title=="취소")
        precondition(alert.buttons[1].hasDestructiveAction)
        return allow
    }
    flow.removalNotice={notice=$0}
    flow.testRemoval={ links in
        removals+=1
        precondition(Set(links.map(\.destination))==Set(["calendar","finding"]))
        let link=links.first!
        precondition(link.matches(current:link.token,notes:link.tag,correctList:true,isReminder:link.reminder,safe:true))
        precondition(!link.matches(current:link.token,notes:link.tag,correctList:false,isReminder:link.reminder,safe:true))
        precondition(!link.matches(current:"user-edited",notes:link.tag,correctList:true,isReminder:link.reminder,safe:true))
        precondition(!link.matches(current:link.token,notes:"wrong",correctList:true,isReminder:link.reminder,safe:true))
        if failedRemoval {throw OutputFailure("권한 보류")}
        return 0
    }
    activeMenu.tracking.model.remove?(nil)
    precondition(confirmations==1 && !flow.busy && removals==0 && flow.items.count==2)
    allow=true
    activeMenu.tracking.model.remove?(flow.tracked[0].str("id"))
    waitWhile {flow.busy}
    precondition(notice=="권한 보류" && flow.tracked.count==1 && removals==1)
    failedRemoval=false
    activeMenu.tracking.model.remove?(nil)
    waitWhile {flow.busy}
    // The capped and uncapped image probes each added an untracked entry after this view opened.
    precondition(flow.tracked.isEmpty && flow.items.count==3 && removals==2)
    precondition(flow.items.filter{$0.str("title")=="그림"}.count==2)
    precondition(flow.prefs.lastInterestID==nil && flow.prefs.lastCapture==nil)
    activeMenu.rebuild()
    let records=activeMenu.menu.item(withTitle:"관심사")!.submenu!
    let single=records.items.last!.submenu!
    allow=false
    single.performActionForItem(at:single.indexOfItem(withTitle:"기록 삭제…"))
    precondition(confirmations==4 && !flow.busy && flow.items.count==3)
    allow=true
    single.performActionForItem(at:single.indexOfItem(withTitle:"기록 삭제…"))
    waitWhile {flow.busy}
    precondition(flow.items.count==2 && removals==2)
    activeMenu.rebuild()
    let allRecords=activeMenu.menu.item(withTitle:"관심사")!.submenu!
    allRecords.performActionForItem(at:allRecords.indexOfItem(withTitle:"관심사 기록 전체 삭제…"))
    waitWhile {flow.busy}
    precondition(confirmations==6 && flow.items.isEmpty && removals==2)
    print("undated discovery, personal edits, destructive confirmation, linked removal, failure, records only: OK")
    try! fm.removeItem(at:path)
    print("prior capture replay, result menu, failure handling: OK")
    precondition(app.windows.allSatisfy{!$0.isVisible})
    print("menu controls, pause, resume, item actions, no panel: OK")
    let testItem=NSStatusBar.system.statusItem(withLength:30)
    let icon=StatusMotion(testItem.button!)
    icon.setReduced(false)
    precondition(icon.pose == .idle(false) && !icon.animating)
    RunLoop.main.run(until:Date().addingTimeInterval(0.6))
    var samples=[StatusGlyph.Sample]()
    icon.onSample={samples.append($0)}
    icon.setWorking(true)
    precondition(icon.animating)
    RunLoop.main.run(until:Date().addingTimeInterval(0.5))
    if case .running(let f)=icon.pose {precondition(f.elapsed>0)} else {fatalError("no movement")}
    icon.setReady(true)
    RunLoop.main.run(until:Date().addingTimeInterval(0.72))
    precondition(icon.animating)
    icon.setWorking(false)
    RunLoop.main.run(until:Date().addingTimeInterval(2.05))
    precondition(!icon.animating && icon.pose == .idle(true))
    samples.removeAll()
    icon.setReady(false)
    icon.setWorking(true)
    icon.setWorking(false)
    RunLoop.main.run(until:Date().addingTimeInterval(2.05))
    precondition(!icon.animating && icon.pose == .idle(false))
    let low=samples.map{$0.spring}.min() ?? 0
    let high=samples.map{$0.spring}.max() ?? 0
    print("display samples",samples.count,"spring range",low, high,"total fallback frames",icon.fallbackFrames)
    let revolutions=samples.last!.travel
    precondition(abs(revolutions-6.25)<0.0001)
    precondition(zip(samples,samples.dropFirst()).allSatisfy{$0.travel <= $1.travel})
    let cruise=samples.filter { !$0.braking && $0.elapsed>0.35 }
    precondition(cruise.count>1)
    let rate=(cruise.last!.travel-cruise.first!.travel)/(cruise.last!.elapsed-cruise.first!.elapsed)
    precondition(abs(rate-6.25)<0.001)
    print("revolutions",revolutions,"cruise turns/s",rate)
    try! JSONEncoder().encode(samples).write(to:root.appendingPathComponent(".build/motion-samples.json"),options:.atomic)
    icon.onSample=nil
    precondition(samples.count>12 && low < 0 && high > 1)
    icon.setWorking(true)
    icon.setReduced(true)
    precondition(!icon.animating && icon.pose == .reduced)
    icon.setWorking(false)
    precondition(icon.pose == .idle(false))
    let asleep=StatusGlyph.Pose.resting(StatusGlyph.restDuration)
    icon.setSleeping(true)
    precondition(icon.pose==asleep && !icon.animating)
    icon.setWorking(true)
    icon.setReady(true)
    precondition(icon.pose==asleep && !icon.animating)
    icon.setReduced(false)
    icon.setSleeping(false)
    RunLoop.main.run(until:Date().addingTimeInterval(0.9))
    if case .running=icon.pose {} else {fatalError("did not resume working after wake")}
    icon.setSleeping(true)
    icon.setWorking(false)
    RunLoop.main.run(until:Date().addingTimeInterval(0.44))
    if case .resting(let t)=icon.pose {precondition(t>0 && t<StatusGlyph.restDuration)} else {fatalError("missing fall")}
    icon.setSleeping(false)
    RunLoop.main.run(until:Date().addingTimeInterval(0.10))
    icon.setSleeping(true)
    RunLoop.main.run(until:Date().addingTimeInterval(1.6))
    precondition(icon.cyclingZs && testItem.button?.image?.isTemplate==true)
    guard case .resting(let firstZ)=icon.pose else {fatalError("expected sleep cycle")}
    RunLoop.main.run(until:Date().addingTimeInterval(StatusGlyph.sleepPeriod+0.25))
    guard case .resting(let nextZ)=icon.pose else {fatalError("expected repeating Zs")}
    precondition(nextZ-firstZ>=StatusGlyph.sleepPeriod && icon.cyclingZs)
    icon.setSleeping(false)
    precondition(!icon.cyclingZs)
    RunLoop.main.run(until:Date().addingTimeInterval(0.25))
    if case .waking(let from,_)=icon.pose {precondition(from>=nextZ)} else {fatalError("missing spring wake")}
    RunLoop.main.run(until:Date().addingTimeInterval(0.55))
    precondition(icon.pose == .idle(true) && !icon.animating)
    icon.setSleeping(true,animated:false)
    precondition(icon.pose==asleep && icon.cyclingZs)
    icon.setReduced(true)
    precondition(icon.pose==asleep && !icon.animating)
    icon.setSleeping(false)
    precondition(icon.pose == .idle(true) && !icon.animating)
    print("sleep mark: tumble, repeating Zs, spring wake, interruption, reduce motion, restored pause: OK")
    precondition(!icon.leave {fatalError("Reduce Motion must quit synchronously")})
    icon.setReduced(false)
    icon.launch(paused:false)
    icon.setWorking(true)
    icon.setReady(false)
    RunLoop.main.run(until:Date().addingTimeInterval(0.35))
    guard case .arriving=icon.pose else {fatalError("startup was interrupted")}
    RunLoop.main.run(until:Date().addingTimeInterval(0.72))
    guard case .running=icon.pose else {fatalError("startup did not resume work")}
    var replies=0
    precondition(icon.leave {replies+=1})
    precondition(icon.leave {fatalError("second quit reply")})
    icon.setWorking(false)
    icon.setSleeping(true)
    icon.setReady(true)
    RunLoop.main.run(until:Date().addingTimeInterval(0.65))
    precondition(replies==1 && !icon.animating && icon.launchFrames>1 && icon.exitFrames>1)
    icon.launch(paused:true)
    RunLoop.main.run(until:Date().addingTimeInterval(2.46))
    precondition(icon.cyclingZs)
    precondition(icon.leave {replies+=1})
    precondition(!icon.cyclingZs)
    RunLoop.main.run(until:Date().addingTimeInterval(0.62))
    precondition(replies==2 && !icon.animating)
    icon.launch(paused:false)
    precondition(icon.leave {replies+=1})
    icon.setReduced(true)
    precondition(replies==3 && !icon.animating)
    print("launch and quit: idle, pending work, sleep, early quit, single reply, reduce motion: OK")
    NSStatusBar.system.removeStatusItem(testItem)
    for i in samples {
        let img=StatusGlyph.image(.running(i))
        precondition(img.isTemplate && img.size==StatusGlyph.size && img.tiffRepresentation != nil)
    }
    print("template, capture, sustained work, spring stop, reduce motion: OK")
    let t=Date()
    let fingerprint=OutputBridge.digest(["네모",String(t.timeIntervalSince1970)])
    let edited=OutputBridge.digest(["다른 제목",String(t.timeIntervalSince1970)])
    print("calendar edit signature changed",edited != fingerprint)
    exit(pastIgnored && watchOK && !d.busy && edited != fingerprint && calendarOK && ocr.contains("마켓") && result.array("frames").count==8 ? 0:1)
}
let delegate=Delegate()
app.delegate=delegate
app.run()
}
