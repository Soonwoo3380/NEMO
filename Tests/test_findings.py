import os,sys,unittest
from datetime import timedelta
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"Core"))
from demo import START
from engine import DB,digest,encode,fresh,log,save_event
from main import main
from findings import outputs
from research import public_state
from test_automation import report

URL="https://nemo.example/video"
LINE="별빛 방송의 새 무대 영상을 공식 채널에서 공개했습니다."

def news(**changes):
    data=dict(url=URL,summary=LINE,official=True,action="공식 무대 영상 보기",changed=False,validUntil=None)
    return dict(data,**changes)

def result(update,dated=False):
    if dated:
        verdict,proof,tools=report(quote="별빛 방송 2028-06-14 14:00 무료 생중계 시작")
    else:
        verdict,proof,tools=dict(kind="hold",reason="일정 발표 대기"),dict(text="",citations={},links=[]),["read_watch","inspect_sources"]
    if update:
        quote=update["summary"]
        verdict["discovery"]=update
        proof["text"]+="\n"+quote
        proof["citations"][update["url"]]=[quote]
        proof["links"].append(update["url"])
    return verdict,proof,tools

class Findings(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.dict(os.environ,{}))
        self.enterContext(patch("main.config",return_value={"OPENAI_API_KEY":"offline"}))
        self.db=DB(":memory:")
        self.addCleanup(self.db.c.close)
        self.watch=self.seed("별빛 방송")
        self.day=0
    def seed(self,title,online=True):
        w=fresh(title,"방송 소식",digest(title),START)
        w.update(session="allowed",focus="artist",online=online)
        self.db.put(w)
        return w
    def command(self,op,**kw):
        return main(self.db,dict(dict(op=op,session="allowed"),**kw),START+timedelta(days=self.day))
    def tick(self,response):
        self.day+=1
        with patch("research.run",return_value=response) as mock:
            w=self.command("tick")["items"][0]
            mock.assert_called_once()
        return w
    def write(self,w,op="findingSaved",**kw):
        args=dict(id=w["id"],version=w["version"],stamp=w["findingDraft"]["key"],token="same-id|checksum")
        return self.command(op,**dict(args,**kw))
    def test_three_distinct_links_but_only_one_linked_reminder(self):
        verdict,proof,calls=result(news())
        hint="추가 좌석과 온라인 중계 지역을 확인해요."
        verdict.update(nextCheck=hint,highlights=[
            dict(title="무대 영상",url=URL+"?utm_campaign=duplicate",official=True),
            dict(title="지역별 중계",url=URL+"/1",official=True),
            dict(title="지역별  중계",url=URL+"/2",official=True),
            dict(title="제작진 인터뷰",url=URL+"/3",official=True),
            dict(title="추가 소식",url=URL+"/4",official=True)])
        proof["links"]+=[URL+"/"+str(i) for i in range(1,5)]
        w=self.tick((verdict,proof,calls))
        titles=["공식 무대 영상 보기","지역별 중계","제작진 인터뷰"]
        self.assertEqual([n["title"] for n in w["highlights"]],titles)
        self.assertNotIn("draft",w)
        saved=self.write(w)["items"][0]
        self.assertEqual(len(outputs(saved)),1)
        self.assertEqual(saved["finding"]["url"],URL)
        self.assertEqual(self.command("list")["items"][0]["nextCheck"],hint)
        state=public_state(saved,START)
        self.assertEqual(state["recentTopics"],titles)
        self.assertEqual(state["nextCheck"],hint)
        self.assertEqual(state["goal"],"방송 소식")
        self.assertNotIn("checksum",encode(state))
    def test_highlight_without_discovery_and_invalid_candidates(self):
        verdict,proof,calls=result(None)
        link=dict(title="야외 무대 오시는 길",url=URL,official=True,validUntil="2027-03-02")
        proof["links"]=[URL,"https://localhost/test",URL+"?key=secret"]
        verdict.update(highlights=[None,"bad",dict(link,official=False),dict(link,url=URL+"/fake"),
            dict(link,validUntil="2027-03-01"),dict(link,url="https://localhost/test"),
            dict(link,url=URL+"?key=secret"),dict(link,title="문의 010-0000-0000"),link],
            nextCheck="문의 010-0000-0000")
        w=self.tick((verdict,proof,calls))
        self.assertEqual([n["url"] for n in w["highlights"]],[URL])
        self.assertNotIn("nextCheck",w)
        self.assertNotIn("findingDraft",w)
        self.assertNotIn("draft",w)
        self.day+=1
        self.assertEqual(self.command("list")["items"][0]["highlights"],[])
        self.assertNotIn("recentTopics",public_state(w,START+timedelta(days=self.day)))
    def test_older_finding_fallback_and_cleared_on_new_subject(self):
        saved=self.write(self.tick(result(news())))["items"][0]
        old=self.db.get(saved["id"])
        old.pop("highlights",None)
        self.db.put(old)
        self.assertEqual(self.command("list")["items"][0]["highlights"][0]["url"],URL)
        old["nextCheck"]="중계 시작 시간을 확인해요."
        self.db.put(old)
        new=self.command("arm",id=old["id"],version=old["version"],title="다른 대상",goal="새 주제")["items"][0]
        self.assertEqual(new["highlights"],[])
        self.assertNotIn("nextCheck",new)
        self.assertNotIn("recentTopics",public_state(new,START))
        self.assertNotIn("previousDiscovery",public_state(new,START))
    def test_current_snapshot_replaces_old_links_without_another_reminder(self):
        saved=self.write(self.tick(result(news())))["items"][0]
        verdict,proof,calls=result(None)
        proof["links"]=[URL+"/b"]
        verdict.update(highlights=[dict(title="관람 안내",url=URL+"/b",official=True)],
                       nextCheck="온라인 상영 권역을 확인해요.")
        w=self.tick((verdict,proof,calls))
        self.assertEqual([n["title"] for n in w["highlights"]],["관람 안내"])
        self.assertEqual(w["finding"],saved["finding"])
        self.assertNotIn("findingDraft",w)
        verdict["highlights"]=[]
        self.assertEqual(self.tick((verdict,proof,calls))["highlights"],[])
    def test_finding_independent_of_dated_output_and_previous_not_private(self):
        w=self.tick(result(news(),dated=True))
        self.assertEqual(w["draft"]["destination"],"calendar")
        self.assertNotIn("when",w["findingDraft"])
        self.assertTrue(self.write(w,"verifyFinding")["verified"])
        saved=self.write(w)["items"][0]
        self.assertEqual(saved["draft"],w["draft"])
        self.assertEqual(saved["finding"]["url"],URL)
        public=public_state(saved,START)
        self.assertEqual(public["previousDiscovery"]["quote"],LINE)
        self.assertNotIn("checksum",encode(public))
    def test_hold_can_save_and_quiet_keeps_timestamp(self):
        w=self.tick(result(news()))
        self.assertNotIn("draft",w)
        first=self.write(w)["items"][0]["finding"]
        for change in (None,news(),news(url=URL+"?utm_source=another",summary=LINE+" 다시 보기")):
            check=self.tick(result(change))
            self.assertEqual(check["finding"],first)
            self.assertNotIn("findingDraft",check)
    def test_new_url_alone_cannot_replace_existing_discovery(self):
        first=self.write(self.tick(result(news())))["items"][0]["finding"]
        w=self.tick(result(news(url="https://site.example/elsewhere",summary="공식 영상 재안내",changed=False)))
        self.assertEqual(w["finding"],first)
        self.assertNotIn("findingDraft",w)

    def test_new_content_updates_one_and_old_does_not_return(self):
        self.write(self.tick(result(news())))
        w=self.tick(result(news(summary="별빛 방송 신곡 공식 뮤직비디오를 공개했어요.",changed=True)))
        self.assertIn("findingDraft",w)
        updated=self.write(w,token="same-id|updated")["items"][0]
        self.assertEqual(len(outputs(updated)),1)
        self.assertNotIn("findingDraft",self.tick(result(news(changed=True))))
    def test_protect_changed_or_deleted_reminder(self):
        self.write(self.tick(result(news())))
        w=self.tick(result(news(summary="별빛 방송 라이브 영상을 공개했어요.",changed=True)))
        kept=self.write(w,op="findingProtected")["items"][0]
        self.assertEqual(kept["finding"]["quote"],LINE)
        self.assertNotIn("findingDraft",self.tick(result(news(summary="별빛 방송 예고 영상이 나왔어요.",changed=True))))
    def test_completed_keeps_previous_link_after_new_finding(self):
        self.write(self.tick(result(news())))
        w=self.tick(result(news(summary="별빛 방송 라이브 영상을 공개했어요.",changed=True)))
        self.write(w,token="new-id|valid")
        links=outputs(self.db.get(w["id"]))
        self.assertEqual({k["token"] for k in links},{"same-id|checksum","new-id|valid"})
    def test_no_untrusted_or_invented_link(self):
        disconnected=result(news())
        disconnected[1]["links"]=[]
        for data in [disconnected,result(news(url="http://unsafe.example")),result(news(official=False)),
                     result(news(url="https://127.0.0.1/x")),result(news(url=URL+"?token=private"))]:
            self.assertNotIn("findingDraft",self.tick(data))
    def test_alias_summary_and_no_eligibility_required(self):
        self.watch["title"]="별빛 방송(星光, Star)"
        self.db.put(self.watch)
        content="다음 주부터 등장 캐릭터가 교대해요. 방문 전 입장권을 확인하세요."
        verdict,proof,calls=result(news(summary=content))
        proof["text"]="An official announcement in another language."
        proof["citations"]={URL:[proof["text"]]}
        verdict.update(conflict=True,eligible=False,kind="hold")
        item=self.tick((verdict,proof,calls))
        self.assertEqual(item["findingDraft"]["quote"],content)
        self.assertEqual(item["findingDraft"]["url"],URL)
        self.assertNotIn("draft",item)
    def test_ended_event_skipped(self):
        self.assertNotIn("findingDraft",self.tick(result(news(validUntil="2027-03-01"))))
    def test_ends_today_is_inclusive_and_draft_expires_before_delivery(self):
        item=self.tick(result(news(validUntil="2027-03-02")))
        self.assertTrue(self.write(item,"verifyFinding")["verified"])
        self.day+=1
        with self.assertRaises(ValueError): self.write(item,"verifyFinding")
        self.assertNotIn("findingDraft",self.command("list")["items"][0])
    def test_open_event_or_upcoming_event_despite_negative_word(self):
        w=self.tick(result(news(summary="지난 회차는 매진됐지만 오늘부터 추가 신청이 열려요.",
                                validUntil="2027-03-10")))
        self.assertEqual(w["findingDraft"]["validUntil"],"2027-03-10")
    def test_timed_cutoff_in_korea(self):
        self.assertNotIn("findingDraft",self.tick(result(news(validUntil="2027-03-02T00:00:00+00:00"))))
        w=self.tick(result(news(validUntil="2027-03-03T09:01:00+09:00")))
        self.assertIn("findingDraft",w)
    def test_no_deadline_or_exact_title_for_software_update(self):
        w=self.tick(result(news(action="새 버전 받기",summary="이제 오프라인에서도 재생할 수 있어요.")))
        self.assertIn("findingDraft",w)
        self.assertNotIn("draft",w)
    def test_canonical_link_and_later_sources_are_usable(self):
        verdict,proof,calls=result(news(url=URL+"?utm_source=openai"))
        proof["links"]=["https://other.example/"+str(i) for i in range(12)]+[URL]
        w=self.tick((verdict,proof,calls))
        self.assertEqual(w["findingDraft"]["url"],URL)
    def test_cannot_publish_under_new_consent_or_after_edit(self):
        w=self.tick(result(news()))
        for change in [dict(session="revoked"),dict(stamp="old"),dict(version=-1)]:
            with self.assertRaises(ValueError): self.write(w,**change)
        stopped=self.command("stop",id=w["id"],version=w["version"])["items"][0]
        self.assertNotIn("findingDraft",stopped)
    def test_an_unverified_product_cannot_publish(self):
        self.watch["content"]={"brand":"테스트"}
        self.db.put(self.watch)
        self.assertNotIn("findingDraft",self.tick(result(news())))
    def select(self,*rows,scope="tracking"):
        return dict(scope=scope,targets=[dict(id=w["id"],version=w["version"]) for w in rows])
    def test_batch_deletion_includes_older_writes_and_excludes_inactive(self):
        w=self.tick(result(news(),dated=True))
        self.write(w)
        w=self.db.get(w["id"])
        save_event(w,digest(w["draft"]),"calendar|value",START)
        w["draft"]=dict(w["saved"],ref="new",destination="reminder")
        save_event(w,digest(w["draft"]),"reminder|value",START)
        self.db.put(w)
        other=self.seed("다른 대상")
        inactive=self.seed("종료된 대상",False)
        with self.assertRaises(ValueError): self.command("checkRemoval",**self.select(w,inactive))
        args=self.select(w,other)
        check=self.command("checkRemoval",**args)
        self.assertEqual({x["destination"] for x in check["linked"][w["id"]]}, {"reminder","calendar","finding"})
        self.assertEqual(len(self.db.all()),3)
        self.command("removeRecords",**args,removalStamp=check["removalStamp"])
        self.assertEqual(self.db.all(),[inactive])
    def test_cancel_stale_and_scope_change_do_not_remove_anything(self):
        other=self.seed("두 번째")
        args=self.select(self.watch,other)
        check=self.command("checkRemoval",**args)
        with self.assertRaises(ValueError): self.command("removeRecords",**args)
        with self.assertRaises(ValueError): self.command("removeRecords",**dict(args,scope="records"),removalStamp=check["removalStamp"])
        log(other,"HOLD","수정됨",START)
        self.db.put(other)
        with self.assertRaises(ValueError): self.command("removeRecords",**args,removalStamp=check["removalStamp"])
        self.assertEqual(len(self.db.all()),2)
    def test_records_only_excludes_apple_tokens(self):
        w=self.write(self.tick(result(news())))["items"][0]
        other=self.seed("유지")
        args=self.select(w,scope="records")
        before=self.command("checkRemoval",**args)
        self.assertEqual(before["linked"],{w["id"]:[]})
        self.command("removeRecords",**args,removalStamp=before["removalStamp"])
        self.assertEqual(self.db.all(),[other])
