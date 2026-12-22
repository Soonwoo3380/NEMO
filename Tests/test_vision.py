import base64
import json
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"Core"))
from demo import START
from engine import DB, encode
from main import main
from research import public_state
from vision import valid_image

# Transport-only bytes. Real PNG and JPEG byte equality are tested in --check.
def envelope(msg=b"fixture"):
    return base64.b64encode(b"\xff\xd8\xff"+msg*32+b"\xff\xd9").decode("ascii")

def answer(**updates):
    return dict(dict(kind="track",title="바람 자전거",goal="다음 판매 일정",action="",purpose="none",
                     reason="공개된 신제품 모습이 보여요.",evidence="",schedule="",visual="원형 로고와 주황색 프레임",
                     visual_confident=True,certain=False,public=True),**updates)

class Vision(unittest.TestCase):
    def setUp(self):
        self.db=DB(":memory:")
        self.addCleanup(self.db.c.close)
        self.enterContext(patch("main.config",return_value={"OPENAI_API_KEY":"offline-only"}))
    def request(self,**overrides):
        r=dict(op="capture",approved=True,imageApproved=True,uncapped=True,session="abc",
               frames=[dict(text="",image=envelope())])
        return main(self.db,dict(r,**overrides),START)
    def test_previous_text_permission_cannot_send_pixels(self):
        with patch("capture.classify") as classify:
            for flag in (None,False,"true",1):
                self.assertIn("error",self.request(imageApproved=flag))
                self.assertIn("error",self.request(approved=flag))
            classify.assert_not_called()
            self.assertFalse(self.db.c.execute("SELECT * FROM uncapped_captures").fetchall())
    def test_image_ocr_is_optional_and_never_blocks_original(self):
        with patch("capture.classify",return_value=answer()) as classify:
            frames=[dict(image=envelope(bytes([i+1])),text=text) for i,text in
                    enumerate(["인증번호","주문번호 123456789012","010-0000-0000","홍보\ntest@example.org","가"*7500,None])]
            frames.append(dict(image=envelope(b"no-ocr")))
            result=self.request(frames=frames)
            self.assertEqual([c.kwargs["image"] for c in classify.call_args_list],[f["image"] for f in frames])
            self.assertNotIn("PRIVATE",[r["code"] for r in result["reports"]])
            self.assertEqual(classify.call_args_list[0].args[0],"인증번호")
            self.assertEqual(len(classify.call_args_list[4].args[0]),6000)
            self.assertNotIn("123456789012",encode(self.db.all()))
    def test_preflight_does_not_load_key_or_model(self):
        with patch("main.config") as config,patch("capture.classify") as classify:
            out=main(self.db,dict(op="preflight",text="모임"),START)
            self.assertTrue(out["eligible"])
            config.assert_not_called()
            classify.assert_not_called()
    def test_malformed_images_never_sent_or_charged(self):
        with patch("capture.classify") as classify:
            frames=[None,{},{"image":"https://example.com","text":"공개"},
                    {"image":envelope()[:-12],"text":"문구"},
                    {"image":base64.b64encode(b"not a photo"*32).decode()}]
            result=self.request(frames=frames)
            self.assertEqual([r["code"] for r in result["reports"]],["IMAGE"]*len(frames))
            classify.assert_not_called()
            self.assertFalse(self.db.c.execute("SELECT * FROM uncapped_captures").fetchall())
    def test_large_frame_exceeding_old_thumbnail_limit(self):
        frame=envelope(b"x"*150000)
        self.assertGreater(len(frame),6000000)
        self.assertTrue(valid_image(frame))
        self.assertFalse(valid_image(frame[:50]+"!"+frame[51:]))
    def test_textless_review_and_no_guessed_schedule(self):
        with patch("capture.classify",return_value=answer(visual_confident=False)):
            out=self.request()
            self.assertEqual(out["reports"][0]["code"],"REVIEW")
            self.assertFalse(out["items"][0]["online"])
        with patch("capture.classify",return_value=answer(schedule="2028-04-03 12:00",purpose="start",certain=True,action="예매")):
            out=self.request(frames=[{"text":"","image":envelope(b"second")}])
            self.assertTrue(out["items"][0]["online"])
            self.assertNotIn("draft",out["items"][0])
    def test_identical_ocr_different_photos(self):
        a={"text":"신제품","image":envelope(b"a"*5)}
        b={"text":"신제품","image":envelope(b"b"*5)}
        with patch("capture.classify",return_value=answer()) as classify:
            result=self.request(frames=[a,b,a])
            self.assertEqual([r["code"] for r in result["reports"]],["NEW","NEW","DUP"])
            self.assertEqual(classify.call_count,2)
            self.assertNotIn(a["image"],encode(result))
            self.assertNotIn(b["image"],encode(self.db.all()))
            self.assertNotIn("주황색",encode(public_state(result["items"][0],START)))
    def test_downloaded_claim_cannot_replace_ocr(self):
        with patch("capture.classify",return_value=answer(evidence="이 화면에 없는 문장")):
            self.assertEqual(self.request()["reports"][0]["code"],"ERROR")
        with patch("capture.classify",return_value=answer(visual="")):
            self.assertEqual(self.request()["reports"][0]["code"],"ERROR")
        self.assertFalse(self.db.all())
    def test_photo_and_date_one_action(self):
        date="2028.04.05 18:00"
        with patch("capture.classify",return_value=answer(evidence="예약",schedule=date,purpose="start",
                                                           certain=True,action="바람 자전거 예약")):
            out=self.request(frames=[dict(text="예약 "+date,image=envelope())])
        w=out["items"][0]
        self.assertEqual(w["draft"]["destination"],"reminder")
        self.assertIn("주황색",w["history"][0]["evidence"])
    def test_multimodal_sdk_actual_wire_format(self):
        import httpx2
        sent=[]
        def respond(client,request,**kwargs):
            sent.append(json.loads(request.content))
            payload={"id":"resp-local","object":"response","created_at":1700000000,"model":"gpt-6-luna",
                     "status":"completed","output":[{"type":"message","id":"msg-test","role":"assistant",
                     "status":"completed","content":[{"type":"output_text","annotations":[],"text":encode(answer())}]}]}
            return httpx2.Response(200,request=request,json=payload)
        jpeg=envelope(b"colors"*3000)
        with patch.object(httpx2.Client,"send",respond):
            result=self.request(frames=[dict(text="",image=jpeg)],session="")
        self.assertEqual(len(sent),1)
        req=sent[0]
        self.assertFalse(req["store"])
        self.assertEqual(req["model"],"gpt-6-luna")
        self.assertEqual([t["name"] for t in req["tools"]],["zoom"])
        self.assertIn("visual",req["text"]["format"]["schema"]["required"])
        parts=req["input"][0]["content"]
        self.assertEqual([part["type"] for part in parts],["input_text","input_image"])
        self.assertEqual(json.loads(parts[0]["text"])["ocr"],"")
        self.assertTrue(parts[1]["image_url"]=="data:image/jpeg;base64,"+jpeg)
        self.assertEqual(result["reports"][0]["code"],"NEW")
        self.assertNotIn(jpeg,encode(result))
        self.assertFalse(result["items"][0]["online"])
