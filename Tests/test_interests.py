"""Public work → durable subject → future opportunity, with no live account."""
import datetime as dt
import os
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"Core"))
from capture import IMAGE_SCHEMA
from demo import START
from engine import DB,encode
from main import main
from research import public_state
from test_vision import envelope

WORK="멤버들의 겨울 산책"
CHANNEL="모눈 스튜디오"
TEAM="하늘다섯"
CLIP="https://media.example/show"
ANNOUNCEMENT="https://label.example/notice"
PROOF=CHANNEL+"의 "+WORK+" 주인공은 그룹 "+TEAM+"입니다."
RAW="YouTube\n"+WORK+"\n"+CHANNEL+"\n추천 영상 다른 그룹\n2028-06-20 22:00\n비관련 문구"

def capture(**changes):
    d=dict(kind="discover",title=WORK,evidence=WORK,focus="artist",work=WORK,publisher=CHANNEL,
           goal="출연 그룹 활동",purpose="none",schedule="",action="",public=True,certain=False,
           reason="이미 공개된 그룹 영상이에요.",visual="여럿이 출연한 영상",visual_confident=False)
    return dict(d,**changes)

def result(q="",subject=True,**changes):
    info=dict(quote=PROOF,url=CLIP,focus="artist",name=TEAM,verified=True,unique=True,goal="콘서트와 팬미팅 인증·예매, 컴백과 새 영상 공개")
    v=dict(kind="hold",reason="추가 공연의 예매 일정을 기다려요.")
    if subject:v.update(subject=info)
    if q:
        v.update(kind="open",url=ANNOUNCEMENT,quote=q,official=True,eligible=True,
                 purpose="start",when="2028-06-20T20:00:00+09:00",action=TEAM+" 예매",ref="ticket")
    v.update(changes)
    proof=dict(links=[CLIP,ANNOUNCEMENT],text=PROOF+"\n"+q,citations={CLIP:[PROOF],ANNOUNCEMENT:[q]})
    return v,proof,["read_watch","inspect_sources"]

class Interests(unittest.TestCase):
    def setUp(self):
        self.db=DB(":memory:")
        self.addCleanup(self.db.c.close)
        self.enterContext(patch.dict(os.environ,{}))
        self.enterContext(patch("main.config",return_value={"OPENAI_API_KEY":"offline"}))
    def call(self,op,session="consent",day=0,**args):
        return main(self.db,dict(op=op,session=session,**args),START+dt.timedelta(days=day))
    def take(self,raw=RAW,session="consent",**changes):
        with patch("capture.classify",return_value=capture(**changes)):
            return self.call("capture",session,approved=True,uncapped=True,imageApproved=True,
                             frames=[dict(text=raw,image=envelope(raw.encode()))])
    def tick(self,out,day=0):
        with patch("research.run",return_value=out) as run:
            r=self.call("tick",day=day)
            run.assert_called_once()
            return r["items"][0]

    def test_video_with_no_dates_tracks_subject_after_discovery(self):
        self.assertTrue(set(("focus","work","publisher")).issubset(IMAGE_SCHEMA["required"]))
        self.assertEqual(set(IMAGE_SCHEMA["required"]),set(IMAGE_SCHEMA["properties"]))
        self.assertEqual(self.take()["reports"][0]["code"],"NEW")
        w=self.db.all()[0]
        self.assertTrue(w["online"])
        self.assertNotIn("draft",w)
        public=encode(public_state(w,START))
        for banned in ["추천 영상","비관련 문구","2028-06-20","여럿이","consent"]:
            self.assertNotIn(banned,public)
        self.assertIn(CHANNEL,public)
        w=self.tick(result())
        self.assertEqual(w["title"],TEAM)
        self.assertTrue(w["online"])
        self.assertNotIn("draft",w)
        for text in ("콘서트","팬미팅","인증","예매","컴백"):
            self.assertIn(text,w["goal"])
        self.assertNotIn(WORK,encode(public_state(w,START)))
        self.assertEqual(w["history"][1]["links"],[CLIP])
        self.assertEqual(w["due"],(START+dt.timedelta(days=1)).timestamp())
        q=TEAM+" 추가 공연 일반 예매 2028-06-20 20:00"
        w=self.tick(result(q,False),day=1)
        self.assertEqual(w["draft"]["destination"],"reminder")
        self.assertEqual(w["draft"]["url"],ANNOUNCEMENT)

    def test_discovery_and_day_only_release_in_one_lookup(self):
        self.take()
        w=self.tick(result(TEAM+" 음원 발매 2028-06-20",when="2028-06-20",purpose="release",action=TEAM+" 컴백"))
        self.assertEqual(w["draft"]["day"],"2028-06-20")
        self.assertEqual(w["draft"]["destination"],"calendar")
        self.assertEqual(self.db.c.execute("SELECT n FROM web_runs").fetchone()[0],1)

    def test_no_private_unknown_or_made_up_channel_leaves_device(self):
        for i,change in enumerate([{"publisher":"출처 없음"},{"work":"다른 작품"},{"public":False},
                                   {"publisher":"www.sample.com"}]):
            self.assertEqual(self.take(RAW+str(i),**change)["reports"][0]["code"],"REVIEW")
        self.assertEqual(self.take(RAW+"\n일부 공개 동영상")["reports"][0]["code"],"REVIEW")
        self.take(RAW+"수동",session="")
        self.assertTrue(all(not w["online"] for w in self.db.all()))
        with patch("research.run") as runner:
            self.call("tick")
            runner.assert_not_called()

    def test_no_identity_from_unrelated_citation_or_guessed_face(self):
        self.take()
        q=TEAM+" 콘서트 예매 2028-06-20 20:00"
        v,p,c=result(q)
        p["citations"][CLIP]=["유사한 제목"]
        w=self.tick((v,p,c))
        self.assertIn("content",w)
        self.assertNotIn("draft",w)
        v,p,c=result(q)
        v["subject"]["unique"]=False
        w=self.tick((v,p,c),1)
        self.assertNotIn("draft",w)
        self.assertFalse(w["online"])
        self.assertEqual(w["history"][0]["kind"],"REVIEW")

    def test_wrong_event_and_sold_out_are_not_calendar_visits(self):
        self.take()
        for i,(text,purpose) in enumerate([("다른그룹 예매","start"),(TEAM+" 콘서트 개최","experience"),
            (TEAM+" 콘서트 예매 매진","start"),(TEAM+" 티저 공개","release"),(TEAM+" 팬미팅 개최","start")]):
            w=self.tick(result(text+" 2028-06-20 20:00",purpose=purpose),i)
            self.assertNotIn("draft",w)
            self.assertTrue(w["online"])

    def test_public_team_game_and_vehicle_with_no_action(self):
        for name,focus in [(TEAM,"artist"),("별길 대전","game"),("바다 모터스 투어","vehicle")]:
            w=self.take(name,title=name,kind="track",goal="관련 이용 조건과 안내 변경",focus=focus,evidence=name,work="",publisher="",visual_confident=True)["items"][0]
            self.assertEqual(w["goal"],"관련 이용 조건과 안내 변경")
            self.assertTrue(w["online"])
            self.assertNotIn("draft",w)
        r=self.take(TEAM+" 무대",title=TEAM,kind="track",goal="관련 이용 조건과 안내 변경",evidence=TEAM,work="",publisher="",visual_confident=True)
        self.assertEqual(r["reports"][0]["code"],"DUP")
        self.assertEqual(len(self.db.all()),3)

    def test_resolution_respects_subject_specific_goal_without_category_template(self):
        self.take()
        verdict,proof,tools=result()
        verdict["subject"]["goal"]="새로 공개되는 무료 악보와 연습 자료"
        watch=self.tick((verdict,proof,tools))
        self.assertEqual(watch["goal"],"새로 공개되는 무료 악보와 연습 자료")
        self.assertTrue(watch["online"])

    def test_second_video_shares_one_subject(self):
        self.take()
        old=self.tick(result())
        self.assertEqual(self.take(RAW+" 다른 장면")["reports"][0]["code"],"DUP")
        another="한여름의 합주"
        self.take(RAW.replace(WORK,another),work=another,title=another,evidence=another)
        v,p,c=result(TEAM+" 일반 예매 2028-06-20 20:00")
        v["subject"]["quote"]=PROOF.replace(WORK,another)
        p["text"]=p["text"].replace(WORK,another)
        p["citations"][CLIP]=[v["subject"]["quote"]]
        w=self.tick((v,p,c))
        self.assertEqual(w["draft"]["destination"],"reminder")
        self.assertEqual(len(self.db.all()),1)
        self.assertEqual(w["id"],old["id"])

    def test_manual_edit_and_revocation(self):
        w=self.take()["items"][0]
        with patch("research.run") as run:
            self.call("tick",session="")
            run.assert_not_called()
        w=self.call("arm",id=w["id"],version=w["version"],title="다른 게임",goal="다음 업데이트")["items"][0]
        self.assertNotIn("content",w)
        self.assertNotIn("focus",w)
        self.assertNotIn(CHANNEL,encode(public_state(w,START)))


    def test_discovery_transport_only_sends_public_clues_then_subject(self):
        from openai.resources.responses.responses import Responses
        from types import SimpleNamespace as N
        from research import search
        self.take()
        old=public_state(self.db.all()[0],START)
        w=self.tick(result())
        new=public_state(w,START)
        with patch.object(Responses,"create",return_value=N(output_text="",output=[])) as request:
            search(old,"offline")
            search(new,"offline")
            first,second=[call.kwargs["input"] for call in request.call_args_list]
            self.assertIn(CHANNEL,first)
            self.assertIn(WORK,first)
            self.assertNotIn(CHANNEL,second)
            self.assertNotIn(WORK,second)
            self.assertIn(TEAM,second)
            for forbidden in ("비관련 문구","추천 영상","image","여럿이","consent","history"):
                self.assertNotIn(forbidden,first+second)
            self.assertFalse(request.call_args.kwargs["store"])
            self.assertEqual(request.call_args.kwargs["tools"],[{"type":"web_search"}])

    def test_direct_artist_guess_needs_name_in_evidence(self):
        w=self.take(title=TEAM,kind="track",work="",publisher="",visual_confident=True)["items"][0]
        self.assertFalse(w["online"])
        self.assertNotIn("draft",w)

    def test_timed_game_release_and_test_drive(self):
        for i,(focus,name,event,purpose,target) in enumerate([
                ("game","은하 산책","업데이트","release","calendar"),
                ("vehicle","별빛 세단","시승 신청 시작","start","reminder")]):
            self.take(name,title=name,kind="track",goal="관련 이용 조건과 안내 변경",focus=focus,evidence=name,work="",publisher="",visual_confident=True)
            w=self.tick(result(name+" "+event+" 2028-06-20 20:00",False,purpose=purpose,action=name+" "+event))
            self.assertEqual(w["draft"]["destination"],target)

    def test_discovery_does_not_override_a_private_or_skipped_capture(self):
        for i,kind in enumerate(["skip","review"]):
            self.take(RAW+str(i),kind=kind)
        self.assertEqual(len(self.db.all()),1)
        self.assertFalse(self.db.all()[0]["online"])

    def test_past_or_ambiguous_dates_never_assume_a_release(self):
        self.take()
        for i,(day,label) in enumerate([("2026-09-10","컴백"),("2028-09-10","컴백설"),
                                      ("2028-04-21","발매 기념 행사"),("2028-06-12","출시 예상")]):
            w=self.tick(result(TEAM+" "+label+" "+day,purpose="release",when=day),day=i)
            self.assertNotIn("draft",w)
