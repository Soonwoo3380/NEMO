import AppKit
import SwiftUI

struct TrackingLink: Identifiable {
    let title:String
    let url:URL
    var id:URL {url}

    init?(_ item:Map) {
        title=item.str("title")
        guard !title.isEmpty,let link=URL(string:item.str("url")),
              link.scheme=="https",link.host?.isEmpty==false,link.user==nil,link.password==nil
        else {return nil}
        url=link
    }
}

// Display snapshot of the same watches the scheduler can actually check.
// The window never receives capture text, history, consent IDs or write tokens.
struct TrackingRow: Identifiable {
    let id:String
    let title:String
    let goal:String
    let note:String
    let highlights:[TrackingLink]
    let nextCheck:String
    let state:String
    let symbol:String
    let needsAttention:Bool
    let due:Date?
    let saved:String

    let working:Bool
    let upcoming:String
    var summary:String {upcoming.isEmpty ? state : state+" · "+upcoming}

    init(_ watch:Map,working label:String?=nil) {
        id=watch.str("id")
        title=watch.str("title")
        goal=watch.str("goal")
        working=label != nil
        highlights=Array(watch.array("highlights").compactMap(TrackingLink.init).prefix(3))
        nextCheck=watch.str("nextCheck")
        let stamp=(watch["due"] as? NSNumber)?.doubleValue ?? 0
        let next=Date(timeIntervalSince1970:stamp)
        due = !working && next>Date() ? next:nil
        if let date=due {
            upcoming="다음 조회  "+fmt(ISO8601DateFormatter().string(from:date))+" KST"
        } else {upcoming=""}
        let draft=watch.map("draft"), output=watch.map("saved")
        let last=watch.array("history").first?.str("kind")
        needsAttention = !watch.str("blocked").isEmpty || last=="ERROR" || watch.str("status")=="hold"
        let hasDetail = !highlights.isEmpty || !nextCheck.isEmpty
        let redundant = hasDetail && !needsAttention && ["FINDING","QUIET","FOUND"].contains(last ?? "")
        note=working || redundant ? "" : watch.str("note")
        if let label {
            state=label; symbol="arrow.triangle.2.circlepath"
        } else if needsAttention {
            state="확인 필요"; symbol="exclamationmark.circle"
        } else if !draft.isEmpty {
            state="등록 대기"; symbol="clock"
        } else {
            state=(due == nil ? "조회 순서 대기":"다음 조회 대기"); symbol="clock"
        }
        if output.isEmpty {
            saved=""
        } else {
            let label=output.str("destination")=="reminder" ? "미리 알림":"캘린더"
            let date=output.str("day").isEmpty ? fmt(output.str("when")):output.str("day")
            saved=(output.flag("cancel") ? "취소 · ":"")+label+"   "+output.str("action")+" · "+date
        }
    }
}

@MainActor
final class TrackingModel:ObservableObject {
    @Published var rows=[TrackingRow]()
    @Published var expanded=Set<String>()
    @Published var paused=false
    @Published var enabled=false
    @Published var activity:String?
    @Published var busy=false
    var remove:((String?)->Void)?

    func reload(_ desk:Desk) {
        paused=desk.prefs.paused
        enabled=desk.enabled
        busy=desk.busy
        rows=desk.tracked.map{desk.trackingRow($0)}
        expanded.formIntersection(rows.map(\.id))
        activity=desk.busy && !paused && desk.activeWatchID==nil ? desk.activityLabel:nil
    }
}

private struct TrackingEntry:View {
    let row:TrackingRow
    let paused:Bool
    let busy:Bool
    let expanded:Bool
    let toggle:()->Void
    let remove:()->Void
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            HStack(alignment:.top,spacing:14) {
                Button(action:toggle) {
                    VStack(alignment:.leading,spacing:7) {
                        HStack(alignment:.firstTextBaseline,spacing:7) {
                            Text(row.title).font(.system(size:15,weight:.semibold)).fixedSize(horizontal:false,vertical:true)
                            Spacer(minLength:8)
                            if row.working && !paused {
                                ProgressView().controlSize(.mini)
                                Text(row.state).font(.system(size:12,weight:.semibold)).foregroundStyle(Color.accentColor)
                            } else {
                                Label(paused ? "일시 정지" : row.state,systemImage:paused ? "pause.circle" : row.symbol)
                                    .font(.system(size:12,weight:.medium))
                                    .foregroundStyle(!paused && row.needsAttention ? Color.orange : .secondary)
                                    .fixedSize()
                            }
                            Image(systemName:expanded ? "chevron.up":"chevron.down")
                                .font(.system(size:10,weight:.semibold)).foregroundStyle(.secondary)
                        }
                        if !paused && !row.upcoming.isEmpty {
                            Text(row.upcoming).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                        if row.nextCheck.isEmpty || !expanded {
                            Text(row.nextCheck.isEmpty ? row.goal : row.nextCheck)
                                .lineSpacing(3).fixedSize(horizontal:false,vertical:true)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? "펼쳐짐":"접힘")
                Button(role:.destructive,action:remove) {
                    Image(systemName:"trash").frame(width:22,height:22).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).disabled(busy)
                .help("추적 및 연동 항목 삭제…").accessibilityLabel(row.title+" 추적 및 연동 항목 삭제")
            }
            if expanded && (!row.highlights.isEmpty || !row.nextCheck.isEmpty || !row.note.isEmpty || !row.saved.isEmpty) {
                VStack(alignment:.leading,spacing:9) {
                    if !row.highlights.isEmpty {
                        Text("최근 소식").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(row.highlights) { news in
                            Link(destination:news.url) {
                                HStack(alignment:.firstTextBaseline,spacing:6) {
                                    Text(verbatim:news.title).fixedSize(horizontal:false,vertical:true)
                                    Image(systemName:"arrow.up.right").font(.caption2)
                                }
                                .multilineTextAlignment(.leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                            .help(news.url.host ?? "공식 출처 열기")
                            .accessibilityHint("공식 출처 열기")
                        }
                    }
                    if !row.nextCheck.isEmpty {
                        if !row.highlights.isEmpty {Divider()}
                        VStack(alignment:.leading,spacing:4) {
                            Text("다음 확인").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text(verbatim:row.nextCheck).fixedSize(horizontal:false,vertical:true)
                        }
                    }
                    if !row.note.isEmpty {
                        Text(verbatim:row.note).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                    if !row.saved.isEmpty {Text(verbatim:row.saved)}
                }
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth:.infinity,alignment:.leading)
                .padding(12)
                .background(Color.primary.opacity(0.05),in:RoundedRectangle(cornerRadius:9))
            }
        }
        .padding(.vertical,16)
    }
}

struct TrackingList:View {
    @ObservedObject var model:TrackingModel
    var body:some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(alignment:.firstTextBaseline,spacing:9) {
                Text("추적 목록").font(.system(size:23,weight:.bold))
                Text("\(model.rows.count)개").font(.system(size:14,weight:.medium,design:.rounded))
                    .foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                if let work=model.activity {
                    ProgressView().controlSize(.small)
                    Text(work).font(.callout).foregroundStyle(Color.accentColor)
                } else if model.paused {
                    Label("비활성화됨",systemImage:"moon.zzz.fill").font(.callout).foregroundStyle(.secondary)
                }
                if !model.rows.isEmpty {
                    Button("전체 삭제…",role:.destructive) {model.remove?(nil)}
                        .controlSize(.small).disabled(model.busy)
                        .help("추적 중인 항목과 연동된 일정 및 미리 알림 삭제")
                }
            }.padding(.horizontal,24).padding(.top,12).padding(.bottom,16)
            Divider()
            if model.rows.isEmpty {
                VStack(spacing:10) {
                    Image(nsImage:StatusGlyph.image(model.paused ? .resting(StatusGlyph.restDuration):.idle(false)))
                        .resizable().frame(width:56,height:42).foregroundStyle(.secondary)
                    Text(model.activity == nil ? "아직 추적하는 관심사가 없어요":"첫 관심사를 확인하고 있어요").font(.headline)
                    Text(model.paused ? "네모를 활성화하면 새 캡처부터 다시 살펴봐요." :
                        model.enabled ? "관심 있는 화면을 캡처하면 여기에서 다음 소식을 확인할 수 있어요." :
                        "자동 추적을 켜거나 관심사에서 웹 추적을 허용해 주세요.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.padding(26).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:0) {
                        ForEach(model.rows) { row in
                            TrackingEntry(row:row,paused:model.paused,busy:model.busy,
                                          expanded:model.expanded.contains(row.id),toggle:{
                                model.expanded.formSymmetricDifference([row.id])
                            }) {model.remove?(row.id)}
                            if row.id != model.rows.last?.id {Divider()}
                        }
                    }.padding(.horizontal,24)
                }
            }
        }
        .frame(minWidth:400,maxWidth:.infinity,minHeight:240,maxHeight:.infinity)
        .background(Color(nsColor:.windowBackgroundColor))
    }
}

@MainActor
final class TrackingWindow {
    let model=TrackingModel()
    private(set) var window:NSWindow?

    func show(_ desk:Desk) {
        model.reload(desk)
        if window==nil {
            let view=NSHostingView(rootView:TrackingList(model:model))
            let w=NSWindow(contentRect:NSRect(x:0,y:0,width:492,height:390),
                           styleMask:[.titled,.closable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
            w.title="네모 · 추적 목록"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent=true
            w.isReleasedWhenClosed=false
            w.isRestorable=false
            w.collectionBehavior = [.moveToActiveSpace,.fullScreenAuxiliary]
            w.contentView=view
            w.contentMinSize=NSSize(width:400,height:240)
            w.center()
            window=w
        }
        if !desk.testing {NSApp.activate(ignoringOtherApps:true)}
        window?.makeKeyAndOrderFront(nil)
    }
}
