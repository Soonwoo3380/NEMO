import AppKit
import EventKit

// The first launch offers automation. All other controls live in the status menu.
@MainActor
final class NemoMenu: NSObject, NSMenuDelegate {
    let desk: Desk
    let menu = NSMenu(title: "네모")
    let tracking=TrackingWindow()
    private var handlers: [ObjectIdentifier: () -> Void] = [:]

    init(_ desk: Desk) {
        self.desk = desk
        super.init()
        menu.delegate = self
        desk.trackingChanged={ [weak self] in
            guard let self,self.tracking.window?.isVisible==true else {return}
            self.tracking.model.reload(self.desk)
        }
        tracking.model.remove={ [weak self] id in
            guard let self else {return}
            let targets=self.desk.tracked.filter{id==nil || $0.str("id")==id}
            self.confirmRemoval(targets,linked:true,all:id==nil)
        }
        desk.removalNotice={ [weak self] message in self?.show("삭제 결과",message) }
        desk.offerVisual={ [weak self] in self?.offerVisual() }
        desk.offerSetup={ [weak self] in self?.offerSetup() }
        rebuild()
    }

    func menuNeedsUpdate(_ menu: NSMenu) { rebuild() }
    func menuWillOpen(_ menu: NSMenu) { desk.interacting = true }
    func menuDidClose(_ menu: NSMenu) { desk.interacting = false }

    @discardableResult
    private func add(_ menu: NSMenu, _ text: String, enabled: Bool = true,
                     _ handler: (() -> Void)? = nil) -> NSMenuItem {
        let row = NSMenuItem(title: text, action: handler == nil ? nil : #selector(choose(_:)), keyEquivalent: "")
        menu.autoenablesItems = false
        row.isEnabled = enabled && handler != nil
        if let handler {
            row.target = self
            handlers[ObjectIdentifier(row)] = handler
        }
        menu.addItem(row)
        return row
    }

    private func submenu(_ parent: NSMenu, _ label: String) -> NSMenu {
        let row = add(parent, label)
        let list = NSMenu(title: label)
        row.submenu = list
        row.isEnabled = true
        return list
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard let action = handlers[ObjectIdentifier(sender)] else { return }
        desk.interacting = true
        defer { desk.interacting = false }
        action()
    }

    func rebuild() {
        handlers.removeAll()
        menu.removeAllItems()
        let d = desk
        if !d.issue.isEmpty {
            add(menu, "문제 확인…") { [weak self] in
                self?.show("네모", d.issue)
                d.issue = ""
                d.badge?(d.awaiting)
            }.toolTip = d.issue
            menu.addItem(.separator())
        }
        if !d.enabled {
            add(menu,"자동 추적 및 등록 시작…",enabled:!d.busy) { [weak self] in self?.offerSetup() }
        }
        let reports = submenu(menu,"관심사")
        add(reports,"추적 목록") { [weak self] in self?.tracking.show(d) }
        reports.addItem(.separator())
        add(reports, "이미지 열기…", enabled: !d.busy && !d.prefs.paused) { d.pickImage() }
        if d.enabled {
            add(reports,"자동 추적 및 등록 중지…",enabled:!d.busy) { [weak self] in
                if self?.ask("자동화를 중지할까요?","새 캡처 분석과 자동으로 시작한 웹 추적·등록을 중지합니다. 기존 일정과 할 일은 남습니다. 다시 켜면 새 캡처부터 적용합니다.","중지")==true {d.disableAutomation()}
            }
        } else {
            let auto=add(reports,"OpenAI 자동 분석",enabled:!d.busy) { [weak self] in
                if d.autoAnalysis { d.setAutoAnalysis(false);return }
                let note="네모가 실행 중일 때 Mac이 새로 저장하는 스크린샷을 자동 감지합니다. 기기에서 민감 정보를 거른 뒤 글자를 OpenAI에 전송합니다. 가림이 누락될 수 있어요. 캡처 분석은 하루 최대 \(d.limit)회이고 웹 조회는 횟수 제한 없이 별도 과금될 수 있어요."
                if self?.ask("캡처를 자동 분석할까요?",note,"허용")==true {d.setAutoAnalysis(true)}
            }
            auto.state=d.autoAnalysis ? .on : .off
            auto.toolTip="macOS 스크린샷 저장 위치를 자동으로 따라갑니다."
        }
        if d.autoAnalysis {
            let visual=add(reports,"이미지 함께 분석",enabled:!d.busy) { [weak self] in
                if d.visualEnabled {d.setVisual(false)} else {self?.offerVisual()}
            }
            visual.state=d.visualEnabled ? .on : .off
            visual.toolTip="새 스크린샷 전체를 가리지 않고 OpenAI에 보냅니다."
            let unlimited=add(reports,"자동 분석 횟수 제한 해제",enabled:!d.busy) { [weak self] in
                if d.uncapped {d.prefs.screenshotsUnlimited=false}
                else {
                    let note="Mac에서 새로 저장한 스크린샷마다 OpenAI 유료 분석을 요청합니다. 하루 횟수와 비용의 상한이 없어져요. 웹 조회도 횟수 제한 없이 별도로 과금될 수 있어요."
                    guard self?.ask("자동 분석 한도를 해제할까요?",note,"해제")==true else {return}
                    d.prefs.screenshotsUnlimited=true
                }
                d.persist()
            }
            unlimited.state=d.uncapped ? .on : .off
        }
        if !d.prefs.fileStamps.isEmpty && (d.prefs.lastCapture==nil || d.prefs.lastWasLocal==true) {
            add(reports,"최근 캡처 한 번 분석…",enabled:!d.busy && !d.prefs.paused) { [weak self] in
                let note="마지막으로 감지한 한 장의 글을 기기에서 검사한 뒤 OpenAI에 보냅니다. 개인정보 가림은 누락될 수 있고 유료 분석 1회가 발생할 수 있습니다. 자동 분석 설정은 바뀌지 않습니다."
                if self?.ask("기존 캡처 한 장을 다시 볼까요?",note,"한 번 분석")==true {d.reviewLastOnce()}
            }
        }
        if d.busy && !d.prefs.paused { add(reports, d.activityLabel ?? "처리 중…") }
        if let last=d.prefs.lastOutput {add(reports,last)}
        if let summary=d.latestSummary {
            add(reports,"최근 캡처 결과…") { [weak self] in self?.show("최근 캡처 결과",summary) }.toolTip=summary
        }
        if let count=d.prefs.deferred?.count,count>0 {
            add(reports,"보류한 캡처 재시도 (\(count))",enabled:!d.busy && !d.prefs.paused && d.autoAnalysis) {d.retryPrevious()}
        }
        if !d.items.isEmpty {
            reports.addItem(.separator())
            add(reports,"관심사 기록 전체 삭제…",enabled:!d.busy) { [weak self] in
                self?.confirmRemoval(d.items,linked:false,all:true)
            }
            reports.addItem(.separator())
            for item in d.items { makeWatch(item, in: reports) }
        }
        add(menu, d.prefs.paused ? "활성화" : "비활성화") {
            d.setPaused(!d.prefs.paused)
        }.toolTip = d.prefs.paused ? "새 캡처부터 감지하고 기존 관심사의 조회를 재개해요." :
            "네모를 켜둔 채 캡처 감지, 웹 조회, 자동 등록을 쉬어요. 이미 전송된 요청은 끝날 수 있어요."
        for reminder in [false,true] {
            let label=reminder ? "미리 알림":"캘린더"
            let key=reminder ? "reminder":"calendar"
            let count=d.items.filter{$0.map("saved").str("destination")==key && !$0.map("saved").flag("cancel")}.count
            let list=submenu(menu,label)
            let granted=d.outputs.authorized(reminder)
            add(list,granted ? "전체 접근 허용됨": "권한 확인 필요")
            add(list,"최근 등록 기록이 있는 관심사 \(count)개")
            if reminder {add(list,"네모의 발견 · \(d.items.filter{!$0.map("finding").isEmpty}.count)개")}
            add(list,label+" 열기") {
                if let app=NSWorkspace.shared.urlForApplication(withBundleIdentifier:reminder ? "com.apple.reminders":"com.apple.iCal") {
                    NSWorkspace.shared.open(app)
                }
            }
            if !d.enabled {
                add(list,"자동 추적 및 등록 시작…",enabled:!d.busy) { [weak self] in self?.offerSetup() }
            } else if !granted {
                add(list,"접근 허용…",enabled:!d.busy) {
                    let status=EKEventStore.authorizationStatus(for:reminder ? .reminder:.event)
                    if status == .notDetermined {d.enableAutomation()}
                    else if let url=URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_"+(reminder ? "Reminders":"Calendars")) {NSWorkspace.shared.open(url)}
                }
            }
            if d.enabled && d.items.contains(where:{(d.autoCandidate($0) && $0.map("draft").str("destination")==key) || (reminder && d.canPublish($0))}) {
                add(list,"보류한 등록 재시도",enabled:!d.busy && !d.prefs.paused) {d.retryOutputs()}
            }
        }
        menu.addItem(.separator())
        add(menu, "네모 종료") { NSApp.terminate(nil) }.keyEquivalent = "q"
    }

    private var usageNotice:String {
        let analysis=desk.uncapped ? "자동 분석에는 일일 한도가 없고 수동 분석은 하루 최대 \(desk.limit)회예요." : "캡처 분석은 하루 최대 \(desk.limit)회예요."
        return analysis+" 캡처 조사와 정기 웹 조회 과정에서 여러 번 검색하고 추가 비용이 들 수 있어요."
    }

    private var imageSearchNotice:String {
        desk.usesGoogleImages ? "유사 이미지 검색을 위해 원본 이미지를 Google Cloud Vision에도 전송해요." : "자동 추적 중 대상을 알아보지 못하면 OpenAI가 원본을 다시 보고 웹에서 확인해요."
    }

    func offerVisual() {
        let d=desk
        guard !d.busy,d.autoAnalysis,!d.visualEnabled else {return}
        d.interacting=true
        defer {d.interacting=false}
        let alert=makeAlert("새 캡처를 원본으로 분석할까요?", """
        허용한 뒤 Mac에 새로 저장하는 스크린샷마다 이미지 전체와 인식한 글을 OpenAI에 보내요. \(imageSearchNotice)

        원본에 포함된 얼굴, 비밀번호, 대화, 파일 정보도 그대로 전송돼요. 민감한 화면을 찍기 전에는 네모를 비활성화하세요. \(usageNotice)

        기존 캡처는 다시 보내지 않아요. 관심사 → 이미지 함께 분석에서 언제든 끌 수 있어요.
        """)
        alert.addButton(withTitle:"원본 이미지 허용")
        alert.addButton(withTitle:"글만 분석").keyEquivalent="\u{1b}"
        NSApp.activate(ignoringOtherApps:true)
        d.setVisual(alert.runModal() == .alertFirstButtonReturn)
    }

    func offerSetup() {
        let d=desk
        guard !d.busy,!d.enabled else {return}
        d.interacting=true
        defer {d.interacting=false}
        let message="""
        새 스크린샷에서 관심사를 찾고, 명확한 공개 대상은 웹에서 주기적으로 확인해요. 공개 영상은 제목과 채널로 주인공의 다음 활동을 찾아요. 공식 발매일, 참석이 확정된 일정과 공개 생중계는 캘린더에, 예매·마감은 미리 알림에 이유와 함께 저장해요. 지금 유용한 공식 안내는 미리 알림의 ‘네모의 발견’에 날짜 없이 저장하고 새 정보가 있을 때 갱신해요. 정정과 취소는 네모가 만든 항목에만 반영해요.

        두 앱에서 전체 접근을 한 번씩 요청해요. 전용 목록은 기기에 우선 만들고, 로컬 목록이 없으면 기본 계정을 사용해 동기화될 수 있어요.

        추적할 제목·조건, 이전 제안 일부가 OpenAI로 전송돼요. ‘글만 허용’을 선택하면 기기에서 민감한 정보를 거른 글만 보내요. \(usageNotice)

        관심사 메뉴에서 언제든 중지할 수 있어요.
        """
        let alert=makeAlert("캡처한 관심사를 알아서 챙길까요?",message+"\n\n원본을 허용하면 새 스크린샷 전체와 인식한 글을 OpenAI에 보내요. 얼굴, 비밀번호, 대화와 파일 정보도 그대로 전송돼요. 민감한 화면을 찍기 전에는 네모를 비활성화하세요. \(imageSearchNotice)")
        alert.addButton(withTitle:"원본 이미지와 글 허용")
        alert.addButton(withTitle:"글만 허용")
        alert.addButton(withTitle:"취소").keyEquivalent="\u{1b}"
        NSApp.activate(ignoringOtherApps:true)
        let result=alert.runModal()
        if result == .alertFirstButtonReturn || result == .alertSecondButtonReturn {
            d.prefs.visualOffered=true
            d.prefs.originalImageConsent=result == .alertFirstButtonReturn
            d.enableAutomation()
        }
    }

    private func makeWatch(_ w: Map, in parent: NSMenu) {
        let d = desk
        let s = w.str("status")
        let p = w.map("draft")
        let title = w.str("title")
        let name = String(title.prefix(28)) + (title.count > 28 ? "…" : "")
        let list = submenu(parent, (p.isEmpty ? "" : "●  ") + name)
        if !w.str("goal").isEmpty {
            let goal=w.str("nextCheck").isEmpty ? w.str("goal") : w.str("nextCheck")
            add(list,"확인할 내용…") { [weak self] in self?.show(title,goal+"\n\n"+w.str("note")) }.toolTip=goal
        }
        let finding=w.map("finding")
        if !finding.isEmpty,let url=URL(string:finding.str("url")),url.scheme=="https" {
            add(list,"네모의 발견 열기") {NSWorkspace.shared.open(url)}.toolTip=finding.str("action")
        }
        let saved=w.map("saved")
        if !saved.isEmpty {
            let output=saved.str("destination")=="reminder" ? "미리 알림":"캘린더"
            let caption=saved.flag("cancel") ? "취소 반영" : "등록됨"
            add(list,output+" · "+caption+"…") { [weak self] in
                self?.show(saved.str("action"),[self?.timing(saved) ?? "",saved.str("why"),saved.str("quote"),saved.str("url")].filter{!$0.isEmpty}.joined(separator:"\n\n"))
            }
            if let url=URL(string:saved.str("url")),url.scheme=="https" {
                add(list,"등록 근거 열기"){NSWorkspace.shared.open(url)}
            }
        }
        if s == "withdrawn" && !saved.flag("cancel") { add(list,"취소 공지 · 기존 항목 확인 필요") }
        if !w.str("blocked").isEmpty {add(list,"직접 수정 또는 완료한 항목 확인 필요")}
        if d.canTrack(w) && d.prefs.paused { add(list,"비활성화 중 · 조회 일시 정지") }
        else if d.canTrack(w) {
            add(list,d.trackingRow(w).summary)
        } else if s != "done" {add(list,"웹 추적 꺼짐")}
        if s == "done" { add(list,"추적 종료됨") }
        if !p.isEmpty {
            let target=p.str("destination")=="reminder" ? "미리 알림":"캘린더"
            add(list,timing(p))
            if d.autoCandidate(w) {
                add(list,target+" 자동 반영 대기")
                add(list,"지금 다시 시도",enabled:!d.busy && !d.prefs.paused) {d.retryOutputs()}
            } else {
                add(list,target+(s=="correction" ? " 수정…":"에 추가…"),enabled:!d.busy && !d.prefs.paused) { [weak self] in
                    let message=[p.str("action"),self?.timing(p) ?? "",p.str("why"),p.str("quote"),"네모 전용 목록에 저장합니다. 로컬 목록이 없으면 기본 계정으로 동기화될 수 있어요."].filter{!$0.isEmpty}.joined(separator:"\n\n")
                    if self?.ask("반영할까요?",message,"반영")==true {d.act("saved",w)}
                }
            }
            if let url=URL(string:p.str("url")), url.scheme=="https" {
                add(list,"출처 열기") { NSWorkspace.shared.open(url) }.toolTip = url.host
            }
            add(list,"이번엔 패스",enabled: !d.busy) { d.act("skip",w) }
            list.addItem(.separator())
        }
        if s != "done" {
            add(list, d.canTrack(w) ? "웹 추적 조건 변경…" : "웹 추적 허용…", enabled: !d.busy) { [weak self] in self?.arm(w) }
            add(list, "추적 종료", enabled: !d.busy) { d.act("stop",w) }
        }
        let records = submenu(list, "판단 기록")
        for h in w.array("history") {
            let child = submenu(records, fmt(h.str("at"))+"  ·  "+String(h.str("reason").prefix(20)))
            add(child, "내용 보기…") { [weak self] in
                let tools = (h["tools"] as? [String] ?? []).filter{$0 != "inspect_sources"}.joined(separator:" → ")
                var timing=""
                if let ms=h["elapsedMs"] as? NSNumber {
                    let duration=String(format:"%.1f초",ms.doubleValue/1000)
                    if let requests=h["webRequests"] as? NSNumber {
                        timing="소식 조사 "+duration+" · 웹 요청 \(requests.intValue)회"
                    } else {timing="캡처 분석 "+duration}
                }
                self?.show(title,[h.str("reason"),timing,tools,String(h.str("evidence").prefix(420))].filter{!$0.isEmpty}.joined(separator:"\n\n"))
            }
            for link in h["links"] as? [String] ?? [] {
                if let url=URL(string:link), url.scheme=="https" {
                    add(child,url.host ?? "원문 열기"){ NSWorkspace.shared.open(url) }.toolTip=link
                }
            }
        }
        add(list, "기록 삭제…",enabled: !d.busy) { [weak self] in
            self?.confirmRemoval([w],linked:false,all:false)
        }
    }

    var testConfirm:((NSAlert)->Bool)?
    private func confirmRemoval(_ rows:[Map],linked:Bool,all:Bool) {
        guard !desk.busy,!rows.isEmpty else {return}
        let name=all ? (linked ? "추적 목록":"관심사 기록")+" \(rows.count)개 전체" : "‘"+rows[0].str("title")+"’"
        let detail=linked
            ? "추적과 기록을 삭제하고, 네모가 연결한 캘린더 일정과 미리 알림(네모의 발견 포함)도 삭제합니다. 직접 수정·완료한 항목과 원본 캡처는 유지합니다."
            : "선택한 관심사의 추적을 중단하고 네모의 기록을 지웁니다. 캘린더 일정과 미리 알림, 원본 캡처는 유지됩니다. 연동 항목까지 지우려면 추적 목록에서 삭제하세요."
        let alert=makeAlert(name+" 삭제할까요?",detail+"\n\n이 작업은 되돌릴 수 없습니다.")
        alert.alertStyle = .warning
        let cancel=alert.addButton(withTitle:"취소")
        cancel.keyEquivalent="\r"
        let remove=alert.addButton(withTitle:linked ? "연동 항목까지 삭제":"기록만 삭제")
        remove.hasDestructiveAction=true
        alert.window.defaultButtonCell=cancel.cell as? NSButtonCell
        let previous=desk.interacting
        desk.interacting=true
        defer {desk.interacting=previous}
        if desk.testing {
            guard testConfirm?(alert)==true else {return}
        } else {
            NSApp.activate(ignoringOtherApps:true)
            guard alert.runModal() == .alertSecondButtonReturn else {return}
        }
        desk.removeConfirmed(rows,linked:linked)
    }

    private func timing(_ p:Map)->String {
        if p.str("purpose")=="available" {return "지금 가능"}
        return p.str("day").isEmpty ? fmt(p.str("when"))+" KST":p.str("day")+(p.str("destination")=="calendar" ? " · 종일":" · 시간 미지정")
    }
    func makeAlert(_ title:String,_ message:String) -> NSAlert {
        let alert=NSAlert()
        alert.icon=StatusGlyph.dialogIcon()
        alert.messageText=title
        alert.informativeText=message
        return alert
    }

    private func show(_ title:String,_ message:String) {
        let alert=makeAlert(title,message)
        alert.addButton(withTitle:"확인")
        NSApp.activate(ignoringOtherApps:true)
        alert.runModal()
    }

    private func ask(_ title:String,_ message:String,_ confirm:String, fields:[NSTextField]=[]) -> Bool {
        let alert=makeAlert(title,message)
        alert.addButton(withTitle:confirm)
        alert.addButton(withTitle:"취소").keyEquivalent="\u{1b}"
        if !fields.isEmpty {
            let content=NSView(frame:NSRect(x:0,y:0,width:300,height:64))
            for (i, field) in fields.enumerated() {
                field.frame=NSRect(x:0,y:34-i*32,width:300,height:24)
                content.addSubview(field)
            }
            alert.accessoryView=content
            alert.window.initialFirstResponder=fields.first
        }
        NSApp.activate(ignoringOtherApps:true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func arm(_ w:Map) {
        let target=NSTextField(string:w.str("title"))
        target.placeholderString="공개 가능한 관심 대상"
        let goal=NSTextField(string:w.str("goal"))
        goal.placeholderString="기다리는 조건"
        let description="제목과 조건, 이전 제안·거절 정보 일부를 OpenAI로 보냅니다. 이 관심사를 정기 조회할 때는 이미지를 보내지 않아요.\n\n웹 조회는 일일 횟수 제한 없이 과금될 수 있어요. 조사에 필요한 검색을 동시에 진행하거나, 새 단서에 따라 추가로 검색할 수 있어요. 조건을 바꾸면 기존 제안이 만료됩니다."
        let auto=desk.enabled ? "\n\n이후 확인된 일정과 할 일도 자동 등록합니다.":""
        if ask("이 관심사의 웹 추적을 허용할까요?",description+auto,"허용",fields:[target,goal]) {
            desk.act("arm",w,extras:["title":target.stringValue,"goal":goal.stringValue])
        }
    }
}
