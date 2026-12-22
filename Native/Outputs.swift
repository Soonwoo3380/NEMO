import AppKit
import EventKit
import CryptoKit

struct OutputFailure: LocalizedError {
    let message:String
    let conflict:Bool
    init(_ message:String, conflict:Bool=false) {self.message=message; self.conflict=conflict}
    var errorDescription:String? {message}
    static let changed=OutputFailure("사용자가 변경·완료했거나 사라진 항목이에요. 덮어쓰지 않았어요.",conflict:true)
}

struct OutputPlan {
    static let korea=TimeZone(identifier:"Asia/Seoul")!
    let reminder:Bool
    let title:String
    let date:Date
    let dayOnly:Bool
    let alarm:Date?
    let notes:String
    let tag:String
    let previous:String?
    let canceled:Bool
    let expires:Date
    var label:String {reminder ? "미리 알림":"캘린더"}
    let end:Date
    var components:DateComponents {
        var c=Calendar(identifier:.gregorian)
        c.timeZone=Self.korea
        var result=c.dateComponents(dayOnly ? [.year,.month,.day]:[.year,.month,.day,.hour,.minute,.second],from:date)
        result.calendar=c
        result.timeZone=Self.korea
        return result
    }

    init(_ item:Map,now:Date=Date()) throws {
        let p=item.map("draft")
        let old=item.map("saved")
        let kind=p.str("purpose")
        let id=item.str("id"), ref=p.str("ref")
        guard let t=ISO8601DateFormatter().date(from:p.str("when")), !id.isEmpty, !ref.isEmpty,
              !p.str("action").isEmpty else {throw OutputFailure("일정 근거를 확인해 주세요.",conflict:true)}
        reminder=p.str("destination")=="reminder"
        canceled=p.flag("cancel")
        dayOnly = !p.str("day").isEmpty
        let immediate=kind=="available"
        expires=t.addingTimeInterval(dayOnly ? 86400 : (immediate ? 3600:0))
        guard expires>now else {throw OutputFailure("이미 지난 제안이에요.",conflict:true)}
        date=t
        let endTime=ISO8601DateFormatter().date(from:p.str("end"))
        end=dayOnly && !reminder ? t.addingTimeInterval(86400) : (endTime ?? t.addingTimeInterval(3600))
        guard end>t else {throw OutputFailure("종료 시각을 확인해 주세요.",conflict:true)}
        tag=OwnedLink.tag(id,ref)
        previous=old.str("ref")==ref ? old.str("token"):nil
        if canceled && previous==nil {throw OutputFailure.changed}
        title=(canceled ? "[취소] " : "")+p.str("action")
        let stamp=String(item.str("created").prefix(10))
        let source=p.str("url").isEmpty ? "캡처에서 확인" : "공식 안내"
        var lines=[stamp+"에 캡처한 "+item.str("title"),p.str("why")]
        if !p.str("quote").isEmpty {lines.append(source+" · "+p.str("quote"))}
        if !reminder && !dayOnly && endTime==nil {lines.append("종료 시각 미정 · 시작부터 1시간 표시")}
        lines.append(p.str("url"))
        lines.append(tag)
        notes=lines.filter{!$0.isEmpty}.joined(separator:"\n\n")
        if canceled {
            alarm=nil
        } else {
            let suggested:Date
            if immediate {suggested=now.addingTimeInterval(10)}
            else if dayOnly {suggested=t.addingTimeInterval(9*3600)}
            else if kind=="deadline" {suggested=t.addingTimeInterval(-86400)}
            else {suggested=reminder ? t : t.addingTimeInterval(-1800)}
            alarm=suggested>now ? suggested : min(expires,now.addingTimeInterval(10))
        }
    }
}

@MainActor
final class OutputBridge {
    private let store=EKEventStore()
    private var destinations:[String:String]=[:]
    var remember:(([String:String])->Void)?
    func restore(_ ids:[String:String]) {destinations=ids}

    func authorized(_ reminder:Bool)->Bool {
        EKEventStore.authorizationStatus(for:reminder ? .reminder:.event) == .fullAccess
    }
    func authorize(_ reminder:Bool) async -> Bool {
        if authorized(reminder) {return true}
        do {
            if reminder {return try await store.requestFullAccessToReminders()}
            return try await store.requestFullAccessToEvents()
        } catch {return false}
    }

    private func collection(_ reminder:Bool,finding:Bool=false) throws -> EKCalendar {
        let entity:EKEntityType=reminder ? .reminder:.event
        let key=finding ? "finding":(reminder ? "reminder":"calendar")
        let options=store.calendars(for:entity)
        if let id=destinations[key] {
            guard let c=options.first(where:{$0.calendarIdentifier==id}),c.allowsContentModifications else {
                throw OutputFailure("네모 전용 목록을 찾지 못했어요. 계정과 쓰기 권한을 확인해 주세요.")
            }
            return c
        }
        let defaultSource=reminder ? store.defaultCalendarForNewReminders()?.source : store.defaultCalendarForNewEvents?.source
        let local=options.first(where:{$0.source.sourceType == .local && $0.allowsContentModifications})?.source
        guard let source=local ?? defaultSource ?? store.sources.first(where:{$0.sourceType == .local}) else {
            throw OutputFailure("기본 \(reminder ? "미리 알림 목록":"캘린더")을 설정한 다음 다시 시도해 주세요.")
        }
        // Do not write to an existing list just because the user gave it the same name.
        let cal=EKCalendar(for:entity,eventStore:store)
        cal.source=source
        let base=finding ? "네모의 발견":"네모"
        var name=base, suffix=1
        while options.contains(where:{$0.title==name}) {suffix+=1;name="\(base) \(suffix)"}
        cal.title=name
        cal.cgColor=(finding ? NSColor.systemTeal:NSColor.systemOrange).cgColor
        try store.saveCalendar(cal,commit:true)
        destinations[key]=cal.calendarIdentifier
        remember?(destinations)
        return cal
    }
    nonisolated static func digest(_ parts:[String])->String {
        let data=(try? JSONEncoder().encode(parts)) ?? Data()
        return SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
    }
    private func fingerprint(_ item:EKCalendarItem)->String {
        func date(_ d:Date?)->String {d.map{String(Int($0.timeIntervalSince1970))} ?? ""}
        var parts=[item.title ?? "",item.notes ?? "",item.location ?? "",item.url?.absoluteString ?? "",
                   item.calendar.calendarIdentifier,item.timeZone?.identifier ?? ""]
        for a in item.alarms ?? [] {
            parts.append(date(a.absoluteDate)+"|"+String(a.relativeOffset))
        }
        if let e=item as? EKEvent {
            parts += [date(e.startDate),date(e.endDate),String(e.isAllDay)]
        } else if let r=item as? EKReminder {
            parts += [date(r.dueDateComponents?.date),date(r.startDateComponents?.date),String(r.priority),
                      String(r.isCompleted),String(r.dueDateComponents?.hour ?? -1)]
        }
        return Self.digest(parts)
    }
    private func token(_ item:EKCalendarItem)->String {
        item.calendarItemIdentifier+"|"+fingerprint(item)
    }
    private func matching(_ plan:OutputPlan, in cal:EKCalendar) async throws -> EKCalendarItem? {
        if let previous=plan.previous {
            let id=String(previous.prefix(while:{$0 != "|"}))
            guard let original=store.calendarItem(withIdentifier:id),
                  original.calendar.calendarIdentifier==cal.calendarIdentifier,
                  original.notes?.hasSuffix(plan.tag)==true,
                  !original.hasRecurrenceRules, original.attendees?.isEmpty != false,
                  (original as? EKReminder)?.isCompleted != true,
                  token(original)==previous else {throw OutputFailure.changed}
            return original
        }
        let items:[EKCalendarItem]
        if plan.reminder {
            let predicate=store.predicateForReminders(in:[cal])
            let all:[EKReminder]?=await withCheckedContinuation { continuation in
                _=store.fetchReminders(matching:predicate) { list in continuation.resume(returning:list) }
            }
            guard let all else {throw OutputFailure("목록을 불러오지 못해 중복 검사를 보류했어요.")}
            items=all
        } else {
            let predicate=store.predicateForEvents(withStart:plan.date.addingTimeInterval(-365*86400),
                    end:plan.date.addingTimeInterval(365*86400),calendars:[cal])
            items=store.events(matching:predicate)
        }
        // Recover a write that reached EventKit before the local acknowledgement.
        return items.first{$0.notes?.hasSuffix(plan.tag)==true}
    }

    func commit(_ plan:OutputPlan, permitted:()->Bool) async throws -> String {
        guard authorized(plan.reminder) else {
            throw OutputFailure("시스템 설정 → 개인정보 보호 및 보안에서 네모의 \(plan.label) 전체 접근을 허용해 주세요.")
        }
        guard permitted() else {throw OutputFailure("자동 등록을 중단했어요.")}
        store.reset()
        let cal=try collection(plan.reminder)
        let old=try await matching(plan,in:cal)
        guard permitted(), authorized(plan.reminder),plan.expires>Date() else {
            throw OutputFailure("등록 직전 설정 또는 시각이 변경됐어요.")
        }
        if let existing=old,plan.previous==nil {
            let sameTime:Bool
            if let r=existing as? EKReminder {
                sameTime = !r.isCompleted && r.dueDateComponents?.date==plan.date
            } else {sameTime=(existing as? EKEvent)?.startDate==plan.date}
            guard sameTime,existing.title==plan.title,existing.notes==plan.notes else {throw OutputFailure.changed}
            return token(existing)
        }
        let item:EKCalendarItem
        if plan.reminder {
            guard old==nil || old is EKReminder else {throw OutputFailure.changed}
            let r=(old as? EKReminder) ?? EKReminder(eventStore:store)
            if old==nil {r.calendar=cal}
            r.startDateComponents=plan.components
            r.dueDateComponents=plan.components
            item=r
        } else {
            guard old==nil || old is EKEvent else {throw OutputFailure.changed}
            let e=(old as? EKEvent) ?? EKEvent(eventStore:store)
            if old==nil {e.calendar=cal}
            e.isAllDay=plan.dayOnly
            e.timeZone=OutputPlan.korea
            e.startDate=plan.date
            e.endDate=plan.end
            item=e
        }
        item.title=plan.title
        item.notes=plan.notes
        item.alarms=plan.alarm.map{[EKAlarm(absoluteDate:$0)]} ?? []
        do {
            if let r=item as? EKReminder { try store.save(r,commit:true) }
            else if let e=item as? EKEvent { try store.save(e,span:.thisEvent,commit:true) }
        } catch {
            store.reset()
            throw OutputFailure("\(plan.label)에 저장하지 못했어요. 계정과 접근 권한을 확인해 주세요.")
        }
        return token(item)
    }
}

func checkOutputPlans() {
    let clock=ISO8601DateFormatter().date(from:"2027-04-01T12:00:00+09:00")!
    var draft:Map=["destination":"reminder","action":"신청","purpose":"deadline",
                   "when":"2027-04-05T00:00:00+09:00","day":"2027-04-05","ref":"apply"]
    func make() throws -> OutputPlan {
        try OutputPlan(["id":"sample","created":"2027-04-01","title":"봄 학교","draft":draft,
                        "saved":["ref":"apply","token":"test-id"]],now:clock)
    }
    let day=try! make()
    precondition(day.components.hour==nil && day.components.day==5 && day.alarm==day.date.addingTimeInterval(32400))
    draft["purpose"]="release"
    draft["destination"]="calendar"
    let release=try! make()
    precondition(!release.reminder && release.dayOnly && release.end==release.date.addingTimeInterval(86400))
    precondition(release.alarm==release.date.addingTimeInterval(32400) && !release.notes.contains("1시간"))
    draft["purpose"]="deadline"
    draft["destination"]="reminder"
    draft.removeValue(forKey:"day")
    let due=try! make()
    precondition(due.alarm==due.date.addingTimeInterval(-86400))
    draft["cancel"]=true
    let revoked=try! make()
    precondition(revoked.previous=="test-id" && revoked.alarm==nil && revoked.title.hasPrefix("[취소]"))
    draft["when"]="2026-01-01T00:00:00+09:00"
    precondition((try? make())==nil)
    print("all-day, deadline, cancellation without deletion, expiry: OK")
}

extension OutputBridge {
    func saveFinding(_ plan:FindingPlan,permitted:()->Bool) async throws -> (token:String,personal:Bool) {
        guard permitted() else {throw OutputFailure("자동 저장을 중지했어요.")}
        if EKEventStore.authorizationStatus(for:.reminder) == .notDetermined {
            _ = try await store.requestFullAccessToReminders()
        }
        guard authorized(true),permitted() else {
            throw OutputFailure("‘네모의 발견’에 저장하려면 미리 알림 전체 접근을 허용해 주세요.")
        }
        store.reset()
        let cal=try collection(true,finding:true)
        let predicate=store.predicateForReminders(in:[cal])
        let list:[EKReminder]?=await withCheckedContinuation { continuation in
            _=store.fetchReminders(matching:predicate) { continuation.resume(returning:$0) }
        }
        guard let list,authorized(true),permitted() else {throw OutputFailure("발견 목록을 읽지 못해 갱신을 보류했어요.")}
        let matches=list.filter{$0.notes?.contains(plan.tag)==true && !$0.isCompleted}
        let previousID=String(plan.previous.str("token").prefix(while:{$0 != "|"}))
        guard matches.count<=1 else {throw OutputFailure.changed}
        let reminder:EKReminder
        var personal=false
        if let existing=matches.first {
            guard !existing.hasRecurrenceRules,existing.attendees?.isEmpty != false,
                  existing.dueDateComponents==nil,existing.startDateComponents==nil,
                  existing.alarms?.isEmpty != false,existing.calendar.calendarIdentifier==cal.calendarIdentifier
            else {throw OutputFailure.changed}
            let body=existing.notes ?? ""
            // Recover if EventKit succeeded but local acknowledgement was interrupted.
            if body.contains(plan.notes),existing.url==plan.url {
                return (token(existing),plan.previous.flag("personal") || body != plan.notes || existing.title != plan.title)
            }
            guard existing.calendarItemIdentifier==previousID else {throw OutputFailure.changed}
            let patch=try plan.replacement(title:existing.title ?? "",notes:body,url:existing.url)
            personal=patch.personal
            existing.title=patch.title
            existing.notes=patch.notes
            reminder=existing
        } else {
            if !plan.previous.isEmpty {
                // A checked-off item stays completed. A genuinely new finding may start another.
                guard list.contains(where:{$0.calendarItemIdentifier==previousID && $0.isCompleted &&
                                            $0.notes?.contains(plan.tag)==true}) else {throw OutputFailure.changed}
            } else if list.contains(where:{$0.notes?.contains(plan.notes)==true}) {
                throw OutputFailure.changed
            }
            reminder=EKReminder(eventStore:store)
            reminder.calendar=cal
            reminder.title=plan.title
            reminder.notes=plan.notes
        }
        reminder.url=plan.url
        do {try store.save(reminder,commit:true)}
        catch {store.reset();throw OutputFailure("‘네모의 발견’을 저장하지 못했어요. 미리 알림 권한을 확인해 주세요.")}
        // Acknowledge only after reading back this exact linked item.
        let identifier=reminder.calendarItemIdentifier, expectedNotes=reminder.notes, expectedTitle=reminder.title
        let destination=cal.calendarIdentifier
        store.reset()
        guard let saved=store.calendarItem(withIdentifier:identifier) as? EKReminder,
              saved.calendar.calendarIdentifier==destination, saved.url==plan.url,
              saved.title==expectedTitle, saved.notes==expectedNotes, !saved.isCompleted else {
            throw OutputFailure("저장한 발견을 다시 확인하지 못했어요. 잠시 후 확인할게요.")
        }
        return (token(saved),personal)
    }

    /// A single staged EventKit commit. No matching by user-visible title or date.
    func removeLinked(_ links:[OwnedLink]) throws -> Int {
        if links.isEmpty {return 0}
        store.reset()
        defer {store.reset()}
        var removals=[EKCalendarItem]()
        var seen=Set<String>()
        var kept=0
        for link in links {
            guard authorized(link.reminder),let list=destinations[link.destination] else {
                throw OutputFailure("연동 목록과 접근 권한을 확인해 주세요. 추적 기록을 유지했어요.")
            }
            guard let item=store.calendarItem(withIdentifier:link.id) else {kept+=1;continue}
            guard item.calendar.allowsContentModifications else {throw OutputFailure("읽기 전용 목록이 있어 삭제를 중단했어요.")}
            guard link.matches(current:token(item),notes:item.notes ?? "",
                    correctList:item.calendar.calendarIdentifier==list,isReminder:item is EKReminder,
                    safe:!item.hasRecurrenceRules && item.attendees?.isEmpty != false) else {kept+=1;continue}
            if seen.insert(link.id).inserted {removals.append(item)}
        }
        do {
            for item in removals {
                if let r=item as? EKReminder {try store.remove(r,commit:false)}
                else if let event=item as? EKEvent {try store.remove(event,span:.thisEvent,commit:false)}
            }
            if !removals.isEmpty {try store.commit()}
        } catch {
            throw OutputFailure("연동 항목 삭제를 마치지 못했어요. 추적 기록은 유지했어요. 권한을 확인하고 다시 시도하세요.")
        }
        return kept
    }
}
