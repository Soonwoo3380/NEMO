import Foundation

/// Only the text between our own known boundaries is replaced. A user may
/// rename a reminder or append private notes without sending them to the agent.
struct FindingPlan {
    let title:String
    let notes:String
    let url:URL
    let previous:Map
    let tag:String
    let subject:String

    static func title(_ subject:String,_ f:Map)->String {
        let action=f.str("action")
        return action.localizedCaseInsensitiveContains(subject) ? action : subject+" · "+action
    }

    static func notes(_ f:Map,tag:String)->String {
        f.str("quote")+"\n\n마지막 업데이트  "+fmt(f.str("at"))+" KST\n"+tag
    }

    init(_ watch:Map) throws {
        let f=watch.map("findingDraft")
        subject=watch.str("title")
        guard !watch.str("id").isEmpty,!subject.isEmpty,!f.str("action").isEmpty,!f.str("quote").isEmpty,
              !f.str("key").isEmpty,ISO8601DateFormatter().date(from:f.str("at")) != nil,
              let link=URL(string:f.str("url")),link.scheme=="https",link.host != nil,link.user==nil,link.password==nil
        else {throw OutputFailure("발견의 공식 링크와 내용을 확인해 주세요.",conflict:true)}
        previous=watch.map("finding")
        url=link
        tag=OwnedLink.tag(watch.str("id"),"finding")
        title=Self.title(subject,f)
        notes=Self.notes(f,tag:tag)
    }

    func replacement(title current:String,notes body:String,url link:URL?) throws -> (title:String,notes:String,personal:Bool) {
        let oldNotes=Self.notes(previous,tag:tag)
        let oldTitle=Self.title(previous.str("subject").isEmpty ? subject:previous.str("subject"),previous)
        let pieces=body.components(separatedBy:oldNotes)
        guard !previous.isEmpty,pieces.count==2,link?.absoluteString==previous.str("url") else {throw OutputFailure.changed}
        let personal=previous.flag("personal") || current != oldTitle || body != oldNotes
        return (current==oldTitle ? title:current,pieces[0]+notes+pieces[1],personal)
    }
}

struct OwnedLink {
    let id:String
    let destination:String
    let token:String
    let tag:String
    let personal:Bool
    var reminder:Bool {destination != "calendar"}
    static func tag(_ id:String,_ ref:String)->String {
        "네모 · "+String(OutputBridge.digest([id,ref]).prefix(12))
    }
    init(watch:String,entry:Map) throws {
        token=entry.str("token")
        id=String(token.prefix(while:{$0 != "|"}))
        personal=entry.flag("personal")
        destination=entry.str("destination")
        guard !watch.isEmpty,!id.isEmpty,token.contains("|"),!entry.str("ref").isEmpty,
              ["finding","reminder","calendar"].contains(destination) else {
            throw OutputFailure("연결 정보를 확인할 수 없어 삭제하지 않았어요.")
        }
        tag=Self.tag(watch,entry.str("ref"))
    }
    func matches(current:String,notes:String,correctList:Bool,isReminder:Bool,safe:Bool)->Bool {
        !personal && safe && correctList && reminder==isReminder && token==current && notes.hasSuffix(tag)
    }
}
