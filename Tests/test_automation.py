import datetime as dt
import os
from pathlib import Path
import sys
import unittest
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"Core"))
from demo import START
from engine import DB, encode, process
from main import main
from research import public_state
from planning import match_time

AT="2028-06-14 14:00"
TEXT="별빛 방송\n"+AT
URL="https://nemo.example/live"

def answer(**change):
    data=dict(kind="track", title="별빛 방송",goal="공개 방송 시간 확인",reason="누구나 실시간으로 볼 수 있어요.",
              evidence="별빛 방송",schedule=AT,purpose="experience",action="별빛 방송 보기",public=True,certain=True)
    return dict(data,**change)

def report(**change):
    q=AT+" 무료 생중계 시작"
    result=dict(kind="open",ref="star-7",official=True,eligible=True,when="2028-06-14T14:00:00+09:00",
                purpose="experience",action="별빛 방송 보기",reason="무료 공개 생중계예요.",url=URL,quote=q)
    result.update(change)
    quote=result["quote"]
    return result,dict(links=[URL],text=quote,citations={URL:[quote]}),["read_watch","inspect_sources"]

class Automatic(unittest.TestCase):
    def setUp(self):
        self.db=DB(":memory:")
        self.addCleanup(self.db.c.close)
        self.enterContext(patch.dict(os.environ,{},clear=False))
        self.enterContext(patch("main.config",return_value={"OPENAI_API_KEY":"mock"}))
    def call(self,op="list",clock=START,session="a",**extra):
        return main(self.db,dict(op=op,session=session,**extra),clock)
    def capture(self,text=TEXT,session="a",**change):
        with patch("capture.classify",return_value=answer(**change)):
            return self.call("capture",session=session,approved=True,texts=[text],uncapped=True)["items"][0]
    def command(self,w,op,**extra):
        return self.call(op,id=w["id"],version=w["version"],stamp=w.get("stamp",""),automatic=True,**extra)
    def save(self,w):
        self.command(w,"verify")
        return self.command(w,"saved",token="local-only")["items"][0]
    def test_grant_required_and_old_opt_in_not_reused(self):
        w=self.capture(session="")
        self.assertFalse(w["online"])
        with self.assertRaises(ValueError):self.command(w,"verify")
        w=self.capture(TEXT+"!",purpose="start")
        with self.assertRaises(ValueError):self.command(w,"verify",session="b")
        with patch("research.run") as runner:
            self.call("tick",session="")
            self.call("tick",session="b")
            runner.assert_not_called()
    def test_uncertain_or_private_does_not_start_search(self):
        self.assertNotIn("session",self.capture(kind="review"))
        self.assertNotIn("session",self.capture(TEXT+"!",public=False,certain=False))
        with patch("research.run") as run:
            self.call("tick")
            run.assert_not_called()
    def test_clear_capture_single_destination(self):
        for i,(purpose,target) in enumerate([("experience","calendar"),("start","reminder"),("deadline","reminder")]):
            w=self.capture(TEXT+" 안내 "+str(i),purpose=purpose,action="방송"+str(i))
            self.assertEqual(w["draft"]["destination"],target)
            self.assertTrue(w["draft"]["why"])
            self.assertEqual(self.save(w)["status"],"saved")
    def test_attendance_requires_proof_not_public_search(self):
        self.assertNotIn("draft",self.capture(purpose="attendance"))
        w=self.capture(TEXT+"\n예약 확정",purpose="attendance")
        self.assertEqual(w["draft"]["destination"],"calendar")
        self.assertFalse(w["online"])
    def test_missing_or_multiple_dates_still_watches(self):
        for text in ("별빛 방송",TEXT+" 2028-06-18 22:00",TEXT+" 취소",TEXT+" 19:00",TEXT+" PST"):
            w=self.capture(text)
            self.assertTrue(w["online"])
            self.assertNotIn("draft",w)
    def test_date_only_deadline_expires_at_end_of_day(self):
        day="2027-04-01"
        w=self.capture("별빛 방송 접수 마감 "+day,purpose="deadline",schedule=day)
        self.assertEqual(w["draft"]["day"],day)
        self.assertIn("draft",self.call(clock=START.replace(month=4))["items"][0])
        self.assertNotIn("draft",self.call(clock=START.replace(month=4,day=2))["items"][0])
    def test_bad_time_does_not_turn_into_day(self):
        for s in ["2027-02-30","2028-04-05 25:30","2028-04-05 14:78","2028-04-05 14:00 GMT","2028-04-05 ~ 12"]:
            self.assertIsNone(match_time(s,START,"deadline"))
    def test_future_discovery_without_user_action(self):
        w=self.capture("별빛 방송",schedule="",purpose="none")
        with patch("research.run",return_value=report()) as run:
            r=self.call("tick")["items"][0]
            self.assertEqual(r["id"],w["id"])
            self.assertEqual(r["draft"]["destination"],"calendar")
            self.assertEqual(self.save(r)["saved"]["url"],URL)
            self.call("tick",clock=START+dt.timedelta(hours=23))
            self.assertEqual(run.call_count,1)
            self.call("tick",clock=START+dt.timedelta(days=1))
            self.assertEqual(run.call_count,2)
            self.assertNotIn("draft",self.db.all()[0])
    def test_no_evidence_no_write(self):
        for change in [dict(official=False),dict(eligible=False),dict(url="https://unrelated.example"),
                       dict(when="2028-06-14T20:00:00+09:00"),dict(purpose="attendance"),dict(conflict=True),
                       dict(quote="방송 시작일은 추후 안내합니다."),dict(purpose="none")]:
            v,p,c=report(**change)
            w={"status":"waiting","session":"a","history":[],"version":0,"ignored":[]}
            self.assertEqual(process(w,v,START,p,c),"HOLD")
            self.assertNotIn("draft",w)
    def test_unlinked_quote_rejected(self):
        w=self.capture("별빛 방송",schedule="")
        v,p,c=report()
        p["citations"][URL]=["다른 공지"]
        self.assertEqual(process(w,v,START,p,c),"HOLD")
    def test_available_now_idempotent(self):
        w=self.capture("별빛 방송",schedule="")
        evidence=report(purpose="available",when="",available_now=True,quote="공식몰에서 지금 구매 가능")
        with patch("research.run",return_value=evidence):
            w=self.call("tick")["items"][0]
            self.assertEqual(w["draft"]["destination"],"reminder")
            self.save(w)
            self.assertNotIn("draft",self.call("tick",clock=START+dt.timedelta(days=1))["items"][0])
    def test_correction_and_cancellation_stay_linked(self):
        w=self.save(self.capture())
        old=w["saved"]["ref"]
        with patch("research.run",return_value=report(when="2028-06-14T19:00:00+09:00",ref=old,quote="2028-06-14 19:00 방송 시작")):
            w=self.call("tick")["items"][0]
        self.assertEqual(w["status"],"correction")
        self.assertEqual(w["saved"]["token"],"local-only")
        self.save(w)
        with patch("research.run",return_value=report(kind="cancel",ref=old,quote="방송이 취소되었습니다.")):
            w=self.call("tick",clock=START+dt.timedelta(days=1))["items"][0]
        self.assertTrue(w["draft"]["cancel"])
        self.assertEqual(self.save(w)["status"],"withdrawn")
    def test_stop_and_local_edits_block_retries(self):
        w=self.capture()
        w=self.command(w,"block")["items"][0]
        with self.assertRaises(ValueError):self.command(w,"verify")
        self.command(w,"stop")
        with patch("research.run") as run:
            self.call("tick")
            run.assert_not_called()
    def test_duplicate_across_screens(self):
        self.save(self.capture())
        w=self.capture(TEXT+" 또 다른 화면")
        self.assertTrue(self.command(w,"verify")["duplicate"])
        self.assertNotIn("draft",self.db.get(w["id"]))
    def test_local_token_and_history_do_not_leave_device(self):
        w=self.save(self.capture())
        public=encode(public_state(w,START))
        for secret in ("local-only","session","history","evidence","certain","token"):
            self.assertNotIn(secret,public)
    def test_full_capture_budget_never_delays_web_tracking(self):
        self.capture("별빛 방송",schedule="")
        for _ in range(3): self.db.reserve(START,3)
        with patch("research.run",return_value=report()) as run:
            self.assertNotIn("retryAfter",self.call("tick"))
            run.assert_called_once()
            self.call("tick")
            run.assert_called_once()
            self.call("tick",clock=START+dt.timedelta(days=1))
            self.assertEqual(run.call_count,2)

    def test_all_due_watches_checked_today_without_consuming_manual_budget(self):
        for i in range(7):
            self.capture("별빛 방송 "+str(i),title="별빛 방송 "+str(i),schedule="")
        with patch("research.run",return_value=report(kind="hold")) as run:
            for _ in range(9): self.call("tick")
            self.assertEqual(run.call_count,7)
        self.assertEqual(self.db.c.execute("SELECT n FROM web_runs").fetchone()[0],7)
        self.assertTrue(all(w["due"]==START.timestamp()+86400 for w in self.db.all()))
        self.assertEqual([self.db.reserve(START,3) for _ in range(4)],[True,True,True,False])

    def test_hour_in_korean_and_single_range(self):
        self.assertEqual(match_time("2027년 9월 6일 오후 8시",START,"start")["when"],"2027-09-06T20:00:00+09:00")
        self.assertEqual(match_time("2027년 9월 6일 오후 8시 5분",START,"start")["when"],"2027-09-06T20:05:00+09:00")
        self.assertIsNone(match_time("2027년 9월 6일 오후 8시 반",START,"start"))
        text="2027-09-06 14:00~16:00"
        self.assertEqual(match_time(text,START,"attendance")["end"],"2027-09-06T16:00:00+09:00")
        self.assertIsNone(match_time(text,START,"deadline"))
        self.assertIsNone(match_time("2027-09-06 16:00~14:00",START,"experience"))

    def test_real_sdk_shapes_and_adjacent_citation(self):
        from openai.resources.responses.responses import Responses
        from types import SimpleNamespace as N
        from research import search
        from planning import cited
        first="2028-06-10 12:00 다른 생중계 시작"
        second=AT+" 무료 생중계 시작"
        text=first+"[a]"+second+"[b]"
        citations=[N(type="url_citation",url="https://nemo.example/other",start_index=len(first),end_index=len(first)+3),
                   N(type="url_citation",url=URL,start_index=len(text)-3,end_index=len(text))]
        page=N(output_text=text,output=[N(type="message",content=[N(text=text,annotations=citations)])])
        w=self.capture("별빛 방송",schedule="")
        with patch.dict(os.environ,{"OPENAI_API_KEY":"offline-only"}),patch.object(Responses,"create",return_value=page):
            proof=search(public_state(w,START),"mock")
        self.assertTrue(cited(proof,URL,second))
        self.assertFalse(cited(proof,URL,first))
        v,_,tools=report()
        self.assertEqual(process(w,v,START,proof,tools),"ALERT")

    def test_web_day_only_and_non_actionable_restock(self):
        w=self.capture("별빛 방송",schedule="")
        v,p,c=report(quote="제품 설명 페이지입니다.",purpose="available",available_now=True)
        self.assertEqual(process(w,v,START,p,c),"HOLD")
        v,p,c=report(quote="사전 접수 마감 2028-06-14",purpose="deadline",when="2028-06-14")
        self.assertEqual(process(w,v,START,p,c),"ALERT")
        self.assertEqual(w["draft"]["day"],"2028-06-14")

    def test_confirmed_booking_without_public_query(self):
        text="별빛 방송 예약 완료 2028년 4월 5일 14:00~16:00"
        w=self.capture(text,schedule="2028년 4월 5일 14:00~16:00",purpose="attendance")
        self.assertEqual(w["draft"]["end"],"2028-04-05T16:00:00+09:00")
        self.save(w)
        with patch("research.run") as run:
            self.call("tick")
            run.assert_not_called()
