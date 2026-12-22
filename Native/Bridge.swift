import AppKit
import Vision

typealias Map = [String:Any]
extension Dictionary where Key==String, Value==Any {
    func str(_ k:String) -> String { self[k] as? String ?? "" }
    func map(_ k:String) -> Map { self[k] as? Map ?? [:] }
    func array(_ k:String) -> [Map] { self[k] as? [Map] ?? [] }
    func flag(_ k:String) -> Bool { self[k] as? Bool ?? false }
}
let fm=FileManager.default
let root=Bundle.main.bundleURL.deletingLastPathComponent()
func fmt(_ iso:String) -> String {
    guard let d=ISO8601DateFormatter().date(from:iso) else { return iso }
    let f=DateFormatter()
    f.locale=Locale(identifier:"ko_KR")
    f.timeZone=TimeZone(identifier:"Asia/Seoul")
    f.dateFormat="yyyy. M. d. (E)  HH:mm"
    return f.string(from:d)
}

private final class PythonProcess {
    let child=Process(), input=Pipe(), output=Pipe()
    let reusable:Bool
    init(folder:URL?,reuse:Bool) throws {
        reusable=reuse
        child.executableURL=root.appendingPathComponent(".venv/bin/python")
        child.arguments=["-I","-c","import runpy,sys;sys.path.insert(0,'Core');runpy.run_path('Core/main.py',run_name='__main__')"]
        if reuse {child.arguments?.append("--worker")}
        if let testFolder=folder {
            guard CommandLine.arguments.contains("--check") else {throw CocoaError(.fileReadNoPermission)}
            child.arguments=["-I","-B","-c","import runpy,sys;sys.path.insert(0,'Core');runpy.run_path('Tests/native_fixture.py',run_name='__main__')",testFolder.path]
        }
        child.currentDirectoryURL=root
        child.environment=["PATH":"/usr/bin:/bin:/opt/homebrew/bin","HOME":NSHomeDirectory(),
                           "LANG":"en_US.UTF-8","TIKTOKEN_CACHE_DIR":root.appendingPathComponent("data/cache").path]
        child.standardInput=input
        child.standardOutput=output
        child.standardError=FileHandle.nullDevice
        try child.run()
    }
    deinit {try? input.fileHandleForWriting.close()}

    func send(_ body:Map,progress:((Map)->Void)?) throws -> Map {
        var payload=body
        if progress != nil {payload["streamProgress"]=true}
        var data=try JSONSerialization.data(withJSONObject:payload)
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf:data)
        if !reusable {try input.fileHandleForWriting.close()}
        var buffer=Data()
        while true {
            let chunk=output.fileHandleForReading.availableData
            guard !chunk.isEmpty else {throw CocoaError(.fileReadCorruptFile)}
            buffer.append(chunk)
            while let end=buffer.firstIndex(of:10) {
                let line=Data(buffer[..<end])
                buffer.removeSubrange(...end)
                guard let event=(try? JSONSerialization.jsonObject(with:line)) as? Map else {continue}
                if !event.str("progress").isEmpty {progress?(event);continue}
                if !reusable {
                    child.waitUntilExit()
                    guard child.terminationStatus==0 else {throw CocoaError(.fileReadCorruptFile)}
                }
                return event
            }
        }
    }
}

// Keep one idle interpreter between adjacent capture and lookup requests. A failed
// request is never replayed. Only the caller using a worker holds it while it is busy.
private final class PythonPool {
    static let shared=PythonPool()
    private let lock=NSLock()
    private var idle:PythonProcess?
    private var generation=0
    func take()->PythonProcess? {
        lock.lock();defer {lock.unlock()}
        defer {idle=nil}
        return idle?.child.isRunning==true ? idle:nil
    }
    func put(_ worker:PythonProcess) {
        lock.lock();defer {lock.unlock()}
        idle=worker
        generation+=1
        let ticket=generation
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+60){[weak self] in
            guard let self else {return}
            self.lock.lock();defer {self.lock.unlock()}
            if self.generation==ticket {self.idle=nil}
        }
    }
}

func execute(_ body:Map, testFolder:URL?=nil, progress:((Map)->Void)?=nil) -> Map {
    do {
        let reuse=testFolder==nil && ["capture","tick"].contains(body.str("op"))
        let process=try (reuse ? PythonPool.shared.take():nil) ?? PythonProcess(folder:testFolder,reuse:reuse)
        let result=try process.send(body,progress:progress)
        if reuse {PythonPool.shared.put(process)}
        return result
    } catch {
        return ["error":"네모 폴더 안에 앱과 .venv, Core 폴더가 함께 있는지 확인하세요."]
    }
}

func checkWorkerReuse() {
    let worker=try! PythonProcess(folder:nil,reuse:true)
    let first=try! worker.send(["op":"preflight","text":"검사"],progress:nil)
    precondition(first.flag("eligible"))
    PythonPool.shared.put(worker)
    let warm=PythonPool.shared.take()!
    precondition(warm===worker)
    let second=try! warm.send(["op":"preflight","text":""],progress:nil)
    precondition(!second.flag("eligible") && (second["ocr"] as? Int)==0)
    print("worker reuse: same process, separate replies: OK")
}

func readText(_ file:URL) throws -> String {
    let req=VNRecognizeTextRequest()
    req.recognitionLevel = .accurate
    req.recognitionLanguages=["ko-KR","en-US"]
    req.usesLanguageCorrection = true
    req.customWords=["모눈","마켓","사전예약","팝업스토어","팝업"]
    try VNImageRequestHandler(url:file,options:[:]).perform([req])
    return (req.results ?? []).compactMap{$0.topCandidates(1).first?.string}.joined(separator:"\n")
}

struct Preferences:Codable {
    // Read the legacy folder only to support explicit retries of old captures.
    var folder:String?=nil
    var screenshotsEnabled:Bool?
    var screenshotsUnlimited:Bool?
    var paused=false
    var notifications:Bool?=false // keep older preferences readable
    var automationID:String?
    var setupOffered:Bool?
    var originalImageConsent:Bool?
    var visualOffered:Bool?
    var destinationIDs:[String:String]?
    var fileStamps:[String]=[]
    var deferred:[String]?
    var deferredDirectories:[String:String]?
    var lastCapture:String?
    var lastInterestID:String?
    var lastOutput:String?
    var lastWasLocal:Bool?
    var approvedOnce:String?
}
let prefPath=root.appendingPathComponent("data/menu.json")
@MainActor
final class Desk {
    var trackingChanged:(()->Void)?
    var sleepingChanged:((Bool)->Void)?
    var items:[Map]=[] {didSet {trackingChanged?()}}
    var busy=false {didSet {if !busy {activeWatchID=nil};trackingChanged?()}}
    private(set) var activeWatchID:String?
    var interacting=false
    var issue="" {didSet {badge?(awaiting)}}
    var hint=""
    var configured=false
    var usesGoogleImages=false
    var limit="3"
    var prefs:Preferences
    var badge:((Bool)->Void)?
    var activity:((Bool)->Void)?
    private(set) var activityLabel:String? {
        didSet {
            if (oldValue==nil) != (activityLabel==nil) {activity?(activityLabel != nil)}
            trackingChanged?()
        }
    }
    private func finishActivityIfIdle(){
        if !busy {activityLabel=nil}
    }
    func receiveProgress(_ event:Map) {
        guard busy else {return}
        switch event.str("progress") {
        case "analyze": activityLabel="캡처 이미지 분석 중"
        case "zoom": activityLabel="세부 영역 확대 중"
        case "investigate": activityLabel="캡처 대상 확인 중"
        case "references": activityLabel="Google 사진 역검색 중"
        case "recheck": activityLabel="캡처 원본 다시 확인 중"
        case "lookup":
            let id=event.str("watch")
            guard let item=items.first(where:{$0.str("id")==id && canTrack($0)}) else {return}
            activeWatchID=id
            let content=item.map("content")
            activityLabel=content.isEmpty ? "관련 소식 확인 중" :
                (content.str("brand").isEmpty ? "관심 대상 확인 중":"모델 대조 중")
        default: break
        }
    }
    func trackingRow(_ w:Map)->TrackingRow {
        let running=busy && !prefs.paused && w.str("id")==activeWatchID
        return TrackingRow(w,working:running ? activityLabel:nil)
    }
    let outputs=OutputBridge()
    var automation:String {autoAnalysis ? (prefs.automationID ?? ""):""}
    var enabled:Bool {!automation.isEmpty}
    var offerSetup:(()->Void)?
    var offerVisual:(()->Void)?
    var visualEnabled:Bool {autoAnalysis && prefs.originalImageConsent==true}
    func setVisual(_ on:Bool){
        guard !busy,autoAnalysis else {return}
        prefs.visualOffered=true
        prefs.originalImageConsent=on
        if on {visualSince=Date()}
        persist()
    }
    private var visualSince=Date.distantPast
    private var retryAt=[String:Date]()
    private var checking=false
    private var lastReload=Date.distantPast
    var testFinding:((FindingPlan) throws -> (String,Bool))?
    var testRemoval:(([OwnedLink]) throws -> Int)?
    var removalNotice:((String)->Void)?
    var testOutput:((OutputPlan) throws -> String)?
    var testEngine:((Map)->Map)?
    func isAutomatic(_ item:Map)->Bool {
        enabled && item.str("session")==automation && item.str("status") != "done"
    }
    func canTrack(_ item:Map)->Bool {
        item.flag("online") && (item.str("session").isEmpty || isAutomatic(item))
    }
    func autoCandidate(_ w:Map)->Bool {
        isAutomatic(w) && !w.map("draft").str("destination").isEmpty && w.str("blocked").isEmpty &&
            ["ready","correction"].contains(w.str("status"))
    }
    func readyForWrite(_ w:Map)->Bool {
        autoCandidate(w) && (retryAt[w.str("id")] ?? .distantPast)<=Date()
    }
    func canPublish(_ w:Map)->Bool {
        isAutomatic(w) && canTrack(w) && !w.map("findingDraft").isEmpty
    }
    private func findingReady(_ w:Map)->Bool {
        canPublish(w) && (retryAt["finding-"+w.str("id")] ?? .distantPast)<=Date()
    }
    func enableAutomation() {
        guard !busy,!checking else {return}
        checking=true
        busy=true
        activityLabel="캘린더와 미리 알림 접근 확인 중…"
        Task {
            var missing=[String]()
            for isReminder in [false,true] {
                if !(await outputs.authorize(isReminder)) {missing.append(isReminder ? "미리 알림":"캘린더")}
            }
            if !enabled {
                prefs.screenshotsEnabled=true
                prefs.automationID=UUID().uuidString
                resetSession()
            }
            checking=false
            busy=false
            if !missing.isEmpty {
                issue=missing.joined(separator:" · ")+" 접근이 꺼져 있어요. 설정에서 네모에 전체 접근을 허용하면 보류한 등록을 재시도해요."
            } else {issue=""}
            retryAt.removeAll()
            request(["op":"list"])
        }
    }
    func disableAutomation() {
        prefs.automationID=nil
        setAutoAnalysis(false)
    }
    func retryOutputs() {
        retryAt.removeAll()
        issue=""
        request(["op":"list"])
    }
    private let work=DispatchQueue(label:"nemo.background",qos:.utility)
    private var due=Date.distantPast
    private var replayStamp:String?
    let monitor=ScreenshotMonitor()
    var resolveDirectory:()->URL=ScreenshotLocation.current
    private var since=Date()
    private var scanActive=false
    private var sessionStamps=Set<String>()
    private var started=false
    private var shuttingDown=false
    func prepareForExit(){
        shuttingDown=true
        since=Date()
        started=false
        configureTimer()
        monitor.stop()
    }
    private var watchTimer:Timer?
    var pollingEnabled:Bool {watchTimer?.isValid==true}
    private let accessIssue="스크린샷 저장 위치를 읽을 수 없어요. 시스템 설정 → 개인정보 보호 및 보안 → 파일 및 폴더에서 네모의 접근을 확인하세요."
    var autoAnalysis:Bool {prefs.screenshotsEnabled==true}
    var uncapped:Bool {autoAnalysis && prefs.screenshotsUnlimited==true}
    func setAutoAnalysis(_ value:Bool) {
        prefs.screenshotsEnabled=value
        if !value {prefs.screenshotsUnlimited=false;prefs.automationID=nil;prefs.originalImageConsent=false}
        resetSession()
    }
    func setPaused(_ value:Bool){
        guard value != prefs.paused else {return}
        prefs.paused=value
        sleepingChanged?(value)
        resetSession()
        configureTimer()
    }
    private func resetSession(){
        since=Date()
        prefs.approvedOnce=nil
        replayStamp=nil
        monitor.stop()
        persist()
        refreshMonitor()
        trackingChanged?()
    }
    private func refreshMonitor(){
        guard !shuttingDown,!prefs.paused else {monitor.stop();return}
        monitor.watch(resolveDirectory()) { [weak self] in self?.poll() }
    }
    var awaiting:Bool { !issue.isEmpty || items.contains{!$0.map("draft").isEmpty || ($0.str("status")=="withdrawn" && !$0.map("saved").flag("cancel"))} }
    let testing:Bool
    init(testing:Bool=false){
        self.testing=testing
        if testing {prefs=Preferences();return}
        prefs=(try? JSONDecoder().decode(Preferences.self,from:Data(contentsOf:prefPath))) ?? Preferences()
        outputs.restore(prefs.destinationIDs ?? [:])
        outputs.remember={ [weak self] ids in self?.prefs.destinationIDs=ids; self?.persist() }
        persist()
    }
    func start(recheckLast:Bool=false){
        since=Date()
        if recheckLast {replayStamp=prefs.fileStamps.last}
        // Load existing watches before macOS can pause us for Desktop access.
        // The first idle poll still scans from the launch time above.
        started=true
        configureTimer()
        request(["op":"list"])
    }
    private func configureTimer(){
        watchTimer?.invalidate()
        watchTimer=nil
        guard started,!prefs.paused else {return}
        watchTimer=Timer.scheduledTimer(withTimeInterval:4,repeats:true){[weak self] timer in
            if self==nil {timer.invalidate();return}
            Task{@MainActor in self?.poll()}
        }
    }
    func persist(){
        if testing {return}
        do{ try JSONEncoder().encode(prefs).write(to:prefPath,options:.atomic) }
        catch { issue="저장 폴더 쓰기 권한을 확인해 주세요." }
    }
    func reviewLastOnce(){
        guard !busy,let key=prefs.fileStamps.last else {return}
        prefs.approvedOnce=key
        replayStamp=key
        poll()
    }
    func retryPrevious(){
        guard !busy else{return}
        replayStamp=prefs.deferred?.first
        poll()
    }
    func poll(){
        guard !shuttingDown,!busy,!interacting,!prefs.paused else{return}
        if replayStamp==nil, let pending=items.first(where:readyForWrite) {
            act("saved",pending,automatic:true); return
        }
        if replayStamp==nil,let pending=items.first(where:findingReady) {publish(pending);return}
        if !testing && Date().timeIntervalSince(lastReload)>300 && (!configured || items.contains(where:{!$0.map("draft").isEmpty})) {
            request(["op":"list"]);return
        }
        if startDueLookup() {return}
        let once = replayStamp != nil && prefs.approvedOnce == replayStamp
        guard replayStamp==nil || autoAnalysis || once else {return}
        refreshMonitor()
        guard !scanActive else {return}
        let directory=resolveDirectory()
        let start=since
        let target=replayStamp
        let oldDirectory=target.flatMap { key in
            (prefs.deferredDirectories?[key] ?? prefs.folder).map{URL(fileURLWithPath:$0)}
        }
        let excluded=sessionStamps.union(prefs.fileStamps).union(prefs.deferred ?? [])
        scanActive=true
        work.async {
            let result=Result { () throws -> [ScreenshotFile] in
                let hits=try ScreenshotFile.candidates(in:directory,since:start,excluding:excluded,replay:target)
                if hits.isEmpty, let oldDirectory, oldDirectory.path != directory.path, target != nil {
                    return try ScreenshotFile.candidates(in:oldDirectory,since:start,excluding:excluded,replay:target)
                }
                return hits
            }
            DispatchQueue.main.async {
                self.scanActive=false
                guard !self.busy,!self.interacting,!self.prefs.paused,self.since==start,
                      self.replayStamp==target else {return}
                guard case .success(let picks)=result else {
                    self.issue=self.accessIssue
                    return
                }
                if self.issue==self.accessIssue {self.issue=""}
                if let target {
                    self.replayStamp=nil
                    if once {self.prefs.approvedOnce=nil;self.persist()}
                    if picks.isEmpty {
                        self.prefs.deferred?.removeAll{$0==target}
                        self.prefs.deferredDirectories?.removeValue(forKey:target)
                        self.issue="다시 확인할 캡처가 이동했거나 변경됐어요."
                        self.persist()
                        return
                    }
                }
                guard !picks.isEmpty else {return}
                if !self.autoAnalysis && !once {
                    // Detection alone needs no access to the image contents.
                    let note="스크린샷 \(picks.count)장 감지 · OpenAI 자동 분석이 꺼져 있어요."
                    self.recordReports([["message":note]],stamps:[picks.last!.stamp],localOnly:true)
                    self.sessionStamps.formUnion(picks.map(\.stamp))
                } else {
                    // Never upgrade pre-consent files or deferred/replayed captures to image uploads.
                    let usePicture=self.visualEnabled && target==nil && picks[0].created>=self.visualSince
                    let batch=Array(picks.prefix(while:{!self.visualEnabled || target != nil || ($0.created>=self.visualSince)==usePicture}).prefix(usePicture ? 1:12))
                    self.capture(batch.map(\.url),explicit:false,stamps:batch.map(\.stamp),once:once,replayed:target != nil,visual:usePicture)
                }
            }
        }
    }
    // The 4-second folder scan is silent. Start a real lookup immediately after analysis.
    private func startDueLookup()->Bool {
        guard !shuttingDown,!busy,!prefs.paused,!interacting,replayStamp==nil,configured,
              items.contains(where:{item in
                  let at=(item["due"] as? NSNumber)?.doubleValue ?? 0
                  return canTrack(item) && (at==0 || (Date()>=due && at<=Date().timeIntervalSince1970))
              })
        else {return false}
        due=Date().addingTimeInterval(15)
        request(["op":"tick"])
        return true
    }
    var processing:Bool {busy || scanActive}
    func pickImage(){
        NSApp.activate(ignoringOtherApps:true)
        let panel=NSOpenPanel()
        panel.canChooseDirectories=false
        panel.canChooseFiles=true
        panel.allowedContentTypes=[.png,.jpeg,.heic,.tiff]
        let notice=visualEnabled ? "선택한 이미지 전체와 인식한 글을 가리지 않고 OpenAI에 보냅니다. 파일에 포함된 개인정보도 전송될 수 있어요." : "선택한 이미지에서 민감한 정보를 거른 글만 OpenAI에 보냅니다."
        panel.message=notice+" 수동 분석은 하루 최대 "+limit+"회입니다."
        panel.prompt="OpenAI로 분석"
        if panel.runModal() == .OK, let url=panel.url {capture([url],explicit:true,visual:visualEnabled)}
    }
    func finish(_ data:Map){
        busy=false
        if !data.str("error").isEmpty {issue=data.str("error");badge?(true);return}
        if data["items"] != nil {
            items=data.array("items");configured=data.flag("configured");usesGoogleImages=data.flag("reverse")
            if let id=prefs.lastInterestID,let merged=data.map("merged")[id] as? String {
                prefs.lastInterestID=merged
                persist()
            }
            limit=data.str("limit")
            if !testing && !configured && autoAnalysis {issue="네모 폴더의 .env에 OpenAI 키가 필요해요."}
            badge?(awaiting)
        }
        if !data.str("message").isEmpty {
            hint=data.str("message")
            if hint.contains("조회 실패") { issue=hint }
        }
    }
    var latestSummary:String? {
        guard let id=prefs.lastInterestID,let item=items.first(where:{$0.str("id")==id}) else {
            return prefs.lastCapture
        }
        let state:String
        if item.str("status")=="done" {state="추적 종료"}
        else if !canTrack(item) {state="웹 추적 꺼짐"}
        else if prefs.paused {state="비활성화됨"}
        else {state=trackingRow(item).summary}
        let goal=item.str("nextCheck").isEmpty ? item.str("goal") : item.str("nextCheck")
        return [item.str("title"),state,goal,item.str("note")].filter{!$0.isEmpty}.joined(separator:"\n\n")
    }
    func recordReports(_ reports:[Map],stamps:[String],directory:String?=nil,localOnly:Bool=false){
        prefs.lastWasLocal=localOnly
        prefs.lastInterestID=reports.count==1 ? reports.first?["watchID"] as? String : nil
        // Match results by position, including OCR errors. Never re-bill on each poll.
        var pending=prefs.deferred ?? []
        for (i,key) in stamps.enumerated(){
            pending.removeAll{$0==key}
            prefs.deferredDirectories?.removeValue(forKey:key)
            if i>=reports.count || reports[i].flag("retry") {
                pending.append(key)
                if let directory {
                    if prefs.deferredDirectories==nil {prefs.deferredDirectories=[:]}
                    prefs.deferredDirectories?[key]=directory
                }
            } else if !prefs.fileStamps.contains(key) {
                prefs.fileStamps.append(key)
            }
        }
        prefs.deferred=pending
        sessionStamps.formUnion(stamps)
        if prefs.fileStamps.count>128 {prefs.fileStamps=Array(prefs.fileStamps.suffix(128))}
        let notes=reports.map{$0.str("message")}.filter{!$0.isEmpty}
        prefs.lastCapture=notes.isEmpty ? "분석을 마치지 못했어요." : notes.joined(separator:"\n")
        persist()
    }
    private func capture(_ urls:[URL],explicit:Bool,stamps:[String]=[],once:Bool=false,replayed:Bool=false,visual:Bool=false){
        let approved=autoAnalysis || ((explicit || once) && urls.count==1)
        guard !busy && !prefs.paused && approved else{return}
        let noCap=uncapped && !explicit
        let includeImage=visual && visualEnabled && !replayed && !once
        let captureOp=testing ? "probe" : "capture"
        let session = !explicit && !once && !replayed ? automation : ""
        let test=testEngine
        let batchStart=since
        busy=true;hint="캡처를 분석하는 중…"
        activityLabel=hint
        work.async {
            var req:Map=["op":captureOp,"approved":approved,"uncapped":noCap,"session":session]
            if includeImage {
                req["imageApproved"]=true
                req["frames"]=urls.map(VisualCapture.prepare)
            } else {
                req["texts"]=urls.map{(try? readText($0)) ?? ""}
            }
            // The user may have disabled Nemo while the image was being read.
            guard DispatchQueue.main.sync(execute:{!self.prefs.paused && self.since==batchStart}) else {
                DispatchQueue.main.async {
                    self.busy=false
                    self.finishActivityIfIdle()
                }
                return
            }
            let out=test?(req) ?? execute(req,progress:{event in
                DispatchQueue.main.async {self.receiveProgress(event)}
            })
            DispatchQueue.main.async {
                self.finish(out)
                defer {self.finishActivityIfIdle()}
                self.recordReports(out.array("reports"),stamps:stamps,directory:urls.first?.deletingLastPathComponent().path)
                if out["error"]==nil {self.drain()}
            }
        }
    }
    func drain(){
        guard !shuttingDown,!busy,!prefs.paused,!interacting else {return}
        if let w=items.first(where:readyForWrite) {
            act("saved",w,automatic:true)
        } else if let w=items.first(where:findingReady) {
            publish(w)
        } else {
            _=startDueLookup()
        }
    }
    func request(_ args:Map){
        guard !busy else{return}
        busy=true
        let op=args.str("op")
        var body=args
        body["session"]=automation
        if op=="list" {lastReload=Date()}
        if op=="tick" {hint="관심사 웹 조회 중…";activityLabel=hint}
        else if op=="saved" || op=="findingSaved" {activeWatchID=args.str("id");activityLabel="등록 결과 기록 중…"}
        else if op != "list" {activityLabel="관심사 갱신 중…"}
        let req=body, test=testEngine
        if testing && test==nil {
            precondition(op=="list")
            finish(["items":[Map](),"limit":"3"])
            finishActivityIfIdle()
            if replayStamp != nil {poll()}
            return
        }
        work.async {
            let result=test?(req) ?? execute(req,progress:{event in
                DispatchQueue.main.async {self.receiveProgress(event)}
            })
            DispatchQueue.main.async {
                self.finish(result)
                defer {self.finishActivityIfIdle()}
                if op=="list",result["error"]==nil,!self.shuttingDown {
                    if !self.testing && self.prefs.setupOffered != true && !self.enabled {
                        self.prefs.setupOffered=true
                        self.persist()
                        self.offerSetup?()
                    } else if !self.testing && self.autoAnalysis && !self.visualEnabled &&
                                self.prefs.visualOffered != true && !self.prefs.paused {
                        self.prefs.visualOffered=true
                        self.persist()
                        self.offerVisual?()
                    }
                    if self.replayStamp != nil {self.poll()}
                }
                if op=="findingSaved",result["error"]==nil {
                    self.retryAt.removeValue(forKey:"finding-"+req.str("id"))
                    self.prefs.lastOutput="최근 자동 반영 · 네모의 발견"
                    self.persist()
                }
                if op=="saved",result["error"]==nil {
                    self.retryAt.removeValue(forKey:req.str("id"))
                    self.hint="등록했어요."
                    if req.flag("automatic") {
                        self.prefs.lastOutput="최근 자동 반영 · "+(result.array("items").first(where:{
                            $0.str("id")==req.str("id")
                        })?.map("saved").str("destination")=="reminder" ? "미리 알림":"캘린더")
                        self.persist()
                    }
                }
                if result["error"]==nil {self.drain()}
                if op=="list",self.started,!self.busy {self.refreshMonitor()}
            }
        }
    }
    func act(_ op:String, _ w:Map, extras:Map=[:],automatic:Bool=false){
        var req:Map=["op":op,"id":w.str("id"),"version":w["version"] ?? -1,"stamp":w.str("stamp"),"automatic":automatic,"session":automation]
        req.merge(extras){_,n in n}
        if op=="arm" {due=Date.distantPast}
        if op != "saved" {request(req);return}
        guard !shuttingDown,!busy,!prefs.paused,(!automatic || readyForWrite(w)) else{return}
        let key=w.str("id")
        busy=true
        retryAt[key]=Date().addingTimeInterval(300)
        req["op"]="verify"
        activeWatchID=key
        activityLabel="중복과 등록 조건 확인 중…"
        let verification=req, test=testEngine
        work.async {
            let check=test?(verification) ?? execute(verification)
            DispatchQueue.main.async {
                self.storeVerified(w,verification,check)
            }
        }
    }
    private func storeVerified(_ w:Map,_ verification:Map,_ check:Map){
        let automatic=verification.flag("automatic")
        var req=verification
        if check.flag("duplicate") {busy=false;request(["op":"list"]);return}
        guard check["error"]==nil else {
            issue=check.str("error");busy=false;request(["op":"list"]);return
        }
        Task {
            defer {finishActivityIfIdle()}
            do {
                guard !shuttingDown,!prefs.paused, !automatic || isAutomatic(w) else {
                    retryAt.removeValue(forKey:w.str("id"))
                    busy=false
                    return
                }
                let plan=try OutputPlan(w)
                activityLabel=plan.label+"에 반영 중…"
                if testing {
                    guard let write=testOutput else {throw OutputFailure("테스트 저장소가 없어요.")}
                    req["token"]=try write(plan)
                } else {
                    if !automatic && !outputs.authorized(plan.reminder) {
                        _=await outputs.authorize(plan.reminder)
                    }
                    req["token"]=try await outputs.commit(plan) {
                        !self.shuttingDown && !self.prefs.paused && (!automatic || self.isAutomatic(w))
                    }
                }
                req["op"]="saved"
                busy=false
                request(req)
            } catch {
                busy=false
                issue=(error as? OutputFailure)?.message ?? "네모 목록에 저장하지 못했어요. 기본 계정과 권한을 확인해 주세요."
                badge?(true)
                if let problem=error as? OutputFailure,problem.conflict,automatic {
                    req["op"]="block"
                    request(req)
                } else {drain()}
            }
        }
    }
}

extension Desk {
    private func publish(_ item:Map) {
        guard !busy,!shuttingDown,!prefs.paused,findingReady(item) else {return}
        let id=item.str("id")
        let verify:Map=["id":id,"version":item["version"] ?? -1,"op":"verifyFinding",
                        "session":automation,"stamp":item.map("findingDraft").str("key")]
        busy=true
        activeWatchID=id
        activityLabel="발견 내용 확인 중"
        retryAt["finding-"+id]=Date().addingTimeInterval(300)
        let test=testEngine
        work.async {
            let check=test?(verify) ?? execute(verify)
            DispatchQueue.main.async {self.writeFinding(item,verify,check)}
        }
    }

    private func writeFinding(_ item:Map,_ verify:Map,_ check:Map) {
        Task {
            defer {finishActivityIfIdle()}
            var confirm=verify
            do {
                guard check.flag("verified") else {
                    issue=check.str("error")
                    busy=false
                    request(["op":"list"])
                    return
                }
                guard !shuttingDown,!prefs.paused,canPublish(item) else {busy=false;return}
                let plan=try FindingPlan(item)
                activityLabel=plan.previous.isEmpty ? "발견 저장 중":"발견 갱신 중"
                let result:(String,Bool)
                if testing {
                    guard let save=testFinding else {throw OutputFailure("테스트 저장소가 없어요.")}
                    result=try save(plan)
                } else {
                    result=try await outputs.saveFinding(plan) {
                        !self.shuttingDown && !self.prefs.paused && self.canPublish(item)
                    }
                }
                confirm["op"]="findingSaved"
                confirm["token"]=result.0
                confirm["personal"]=result.1
                busy=false
                request(confirm)
            } catch {
                busy=false
                issue=(error as? OutputFailure)?.message ?? "미리 알림의 발견 목록을 확인해 주세요."
                if (error as? OutputFailure)?.conflict==true {
                    confirm["op"]="findingProtected"
                    request(confirm)
                } else {drain()}
            }
        }
    }

    var tracked:[Map] {items.filter{$0.str("status") != "done" && canTrack($0)}}

    // Called only after the user has confirmed the specific rows and the scope.
    func removeConfirmed(_ rows:[Map],linked:Bool) {
        guard !busy,!shuttingDown,!rows.isEmpty else {return}
        let targets:[Map]=rows.map{["id":$0.str("id"),"version":$0["version"] ?? -1]}
        let request:Map=["op":"checkRemoval","targets":targets,"scope":linked ? "tracking":"records","session":automation]
        busy=true
        activityLabel="삭제할 항목 확인 중"
        let test=testEngine
        work.async {
            let check=test?(request) ?? execute(request)
            DispatchQueue.main.async {
                self.removeVerified(request,check,linked)
            }
        }
    }

    private func removalFailed(_ message:String) {
        busy=false
        finishActivityIfIdle()
        let text=message.isEmpty ? "목록이 바뀌었어요. 다시 확인해 주세요.":message
        if let notify=removalNotice {notify(text)} else {issue=text}
    }

    private func removeVerified(_ request:Map,_ check:Map,_ linked:Bool) {
        let ids=Set(request.array("targets").map{$0.str("id")})
        let outputs=check.map("linked")
        guard !shuttingDown,!check.str("removalStamp").isEmpty,ids==Set(outputs.keys),
              request.str("session")==automation else {removalFailed(check.str("error"));return}
        do {
            var retained=0
            if linked {
                var links=[OwnedLink]()
                for id in ids {
                    guard let entries=outputs[id] as? [Map] else {throw OutputFailure("연결 기록을 확인해 주세요.")}
                    for entry in entries {links.append(try OwnedLink(watch:id,entry:entry))}
                }
                activityLabel="연동 항목 삭제 중"
                if testing {
                    guard let remove=testRemoval else {throw OutputFailure("테스트 저장소가 없어요.")}
                    retained=try remove(links)
                } else {retained=try self.outputs.removeLinked(links)}
            }
            let skipped=retained
            let body=request.merging(["op":"removeRecords","removalStamp":check.str("removalStamp")]) {_,new in new}
            let test=testEngine
            activityLabel="기록 삭제 중"
            work.async {
                let result=test?(body) ?? execute(body)
                DispatchQueue.main.async {
                    guard result["items"] != nil,result["error"]==nil else {
                        self.removalFailed(result.str("error"))
                        return
                    }
                    if ids.contains(self.prefs.lastInterestID ?? "") || result.array("items").isEmpty {
                        self.prefs.lastInterestID=nil
                        self.prefs.lastCapture=nil
                        self.prefs.lastWasLocal=false
                    }
                    self.prefs.lastOutput=nil
                    for id in ids {self.retryAt.removeValue(forKey:id);self.retryAt.removeValue(forKey:"finding-"+id)}
                    self.persist()
                    self.finish(result)
                    self.finishActivityIfIdle()
                    if skipped>0 {self.removalNotice?("직접 수정·완료했거나 연결을 확인할 수 없는 항목 \(skipped)개는 삭제하지 않았어요.")}
                }
            }
        } catch {
            removalFailed((error as? OutputFailure)?.message ?? "삭제하지 못했어요. 연결 상태를 확인해 주세요.")
        }
    }
}
