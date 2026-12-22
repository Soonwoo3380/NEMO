"""Photograph-only product tracking. No network, private captures or personal accounts."""
import os,sys,unittest
from datetime import timedelta
from pathlib import Path
from unittest.mock import patch
from types import SimpleNamespace
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"Core"))
from engine import DB,encode,digest,fresh,log
from main import main
from demo import START
from research import public_state,search
from capture import IMAGE_SCHEMA
from test_vision import envelope,answer

CAR=dict(brand="모눈",category="SUV",model="R5",features=["이중 램프","비대칭 그릴"])
NAME="모눈 R5"
URL="https://manufacturer.example/r5"
LINE=NAME+" 이중 램프와 비대칭 그릴"
NOTICE=NAME+" 시승 신청 시작 2028-06-20 20:00"

def lookup(quote=LINE,**overrides):
    subject=dict(name=NAME,focus="vehicle",verified=True,unique=True,manufacturer=True,quote=quote,url=URL)
    subject.update(overrides)
    result=dict(kind="open",reason="시승 신청을 시작해요.",subject=subject,official=True,eligible=True,
                ref="drive-2028",action=NAME+" 시승 신청",quote=NOTICE,url=URL,when="2028-06-20T20:00:00+09:00",purpose="start")
    proof=dict(text=quote+"\n"+NOTICE,citations={URL:[quote,NOTICE]},links=[URL])
    return result,proof,["read_watch","inspect_sources"]

class ProductPhotos(unittest.TestCase):
    def setUp(self):
        self.db=DB(":memory:")
        self.addCleanup(self.db.c.close)
        self.enterContext(patch.dict(os.environ,{"OPENAI_API_KEY":"offline"}))
        self.enterContext(patch("main.config",return_value={"OPENAI_API_KEY":"offline"}))
    def take(self,text="",image=None,session="ok",**change):
        data=answer(focus="vehicle",work="",publisher="",product=CAR,kind="review",title="모눈 SUV",goal="시승과 사후 지원 소식",
                    visual="화면 부수 정보",visual_confident=False,reason="화면에 차명 또는 일정이 없어요.")
        data.update(change)
        with patch("capture.classify",return_value=data):
            return main(self.db,dict(op="capture",approved=True,imageApproved=True,uncapped=True,session=session,
                    frames=[dict(text=text,image=image or envelope())]),START)
    def tick(self,outcome,days=0):
        with patch("research.run",return_value=outcome) as runner:
            out=main(self.db,dict(op="tick",session="ok"),START+timedelta(days=days))
            runner.assert_called_once()
        return out["items"][0]
    def test_photo_no_date_no_text(self):
        self.assertNotIn("product",IMAGE_SCHEMA["required"])
        w=self.take(visual_confident=True)["items"][0]
        self.assertTrue(w["online"])
        self.assertEqual(w["title"],NAME)
        self.assertIn("시승",w["goal"])
        self.assertNotIn("draft",w)
        self.assertNotIn("content",w)
    def test_matching_caption_or_unrelated_caption(self):
        w=self.take(text=NAME,evidence=NAME)["items"][0]
        self.assertEqual(w["title"],NAME)
        self.assertTrue(w["online"])
        w=self.take(text="메뉴 2028-06-04 09:00",image=envelope(b"different"),visual_confident=True)["reports"][0]
        self.assertEqual(w["code"],"DUP")
    def test_model_number_is_not_an_hour(self):
        from planning import match_time
        for word in ("시승","시작","시리즈"):
            day=NAME+" "+word+" 2028-06-20"
            self.assertEqual(match_time(day,START,"start")["day"],"2028-06-20")
            self.assertEqual(match_time(day+" 오후 5시부터",START,"start")["when"],"2028-06-20T17:00:00+09:00")
        self.assertIsNone(match_time("2028-06-20 5시 반",START,"start"))
    def test_candidate_needs_independent_matching_source(self):
        w=self.take()["items"][0]
        self.assertTrue(w["online"])
        self.assertEqual(w["title"],"모눈 SUV")
        self.assertNotIn("draft",w)
        w=self.tick(lookup())
        self.assertEqual(w["title"],NAME)
        self.assertEqual(w["draft"]["destination"],"reminder")
        self.assertNotIn("content",w)
    def test_empty_model_can_resolve_without_ocr(self):
        w=self.take(product=dict(CAR,model=""))["items"][0]
        self.assertTrue(w["online"])
        self.assertEqual(w["content"]["candidate"],"")
        self.assertEqual(self.tick(lookup())["title"],NAME)
    def test_uncited_shared_or_conflicting_details_cannot_write(self):
        self.take()
        for i,outcome in enumerate([lookup(quote=NAME+" 이중 램프"),lookup(unique=False)]):
            w=self.tick(outcome,i)
            self.assertNotIn("draft",w)
            self.assertIn("content",w)
        self.assertFalse(w["online"])
    def test_unverified_source_cannot_commit(self):
        self.take()
        self.assertNotIn("draft",self.tick(lookup(manufacturer=False)))
        result,proof,calls=lookup()
        proof["citations"][URL]=[NOTICE]
        self.assertNotIn("draft",self.tick((result,proof,calls),1))
    def test_no_public_query_for_private_or_unapproved_or_skip(self):
        for i,change in enumerate([dict(public=False),dict(session=""),dict(kind="skip"),
                                   dict(product=dict(CAR,features=["번호판","촬영지"]))]):
            self.take(image=envelope(bytes([i])),**change)
        self.assertFalse(any(w["online"] for w in self.db.all()))
        with patch("research.run") as runner:
            main(self.db,dict(op="tick",session="ok"),START)
            runner.assert_not_called()
    def test_no_image_or_background_in_public_lookup(self):
        from openai.resources.responses.responses import Responses
        w=self.take(text="쇼핑 목록",product=dict(CAR,features=CAR["features"]+["번호판","123가4567"]))["items"][0]
        with patch.object(Responses,"create",return_value=SimpleNamespace(output_text="",output=[])) as req:
            search(public_state(w,START),"offline")
            sent=req.call_args.kwargs["input"]
            for forbidden in ["쇼핑 목록","화면 부수 정보","123가4567","번호판",envelope()]:
                self.assertNotIn(forbidden,sent)
            self.assertIn("비대칭 그릴",sent)
            self.assertIn("이중 램프",sent)
    def test_same_pixels_after_update_retries_old_review_only_on_new_capture(self):
        old=fresh("모눈 SUV","모델명 확인",digest(["frame-v1",envelope()]),START)
        log(old,"REVIEW","모델 불명",START,source="vision")
        self.db.put(old)
        self.assertEqual(self.take(session="")["reports"][0]["code"],"DUP")
        self.assertEqual(self.take()["reports"][0]["code"],"NEW")
        self.assertEqual(self.take()["reports"][0]["code"],"DUP")
        self.assertEqual(self.db.get(old["id"]),old)
    def test_textless_product_outside_vehicles(self):
        w=self.take(focus="other",product=dict(brand="바다",category="카메라",model="Q4",
                     features=["이중 다이얼","원형 렌즈"]),visual_confident=True)["items"][0]
        self.assertEqual(w["title"],"바다 Q4")
        self.assertTrue(w["online"])
