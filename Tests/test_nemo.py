import datetime as dt
import json
import os
from pathlib import Path
import sys
import tempfile
os.environ["LANGSMITH_TRACING"]="false"
os.environ["LANGCHAIN_TRACING_V2"]="false"
import unittest
from unittest.mock import patch
from types import SimpleNamespace as NS
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"Core"))
from engine import DB, digest, encode, fresh, process, parse_capture, local_date, save_event, skip
from main import main
from capture import ingest
from demo import capture_fixture
from demo import START, notices, simulate
from research import replay_policy, run
from research import public_state

class Input(unittest.TestCase):
    def test_safety(self):
        for line in ("주민등록번호","계좌 안내","010-0000-0000","x@example.com","예약 번호","인증번호"):
            self.assertNotIn(line,parse_capture("공연\n"+line))
        self.assertEqual(parse_capture("저녁 뭐 먹지"),"저녁 뭐 먹지")
    def test_goal(self):
        for line in ["한낮 전시","코스모스 게임 출시","청년 농부 모집","푸른섬 신규 공지"]:
            self.assertEqual(parse_capture(line),line)
    def test_date(self):
        self.assertEqual(local_date("2027년 4월 5일 (월) 오후 6시 00분",START),"2027-04-05T18:00:00+09:00")
        self.assertEqual(local_date("2027.04.05 18:00",START),"2027-04-05T18:00:00+09:00")
    def test_unclear(self):
        for a in ("2026.04.01 11:00","2027.02.30 12:00","내일 3시","2027.04.05 18:00 UTC","2027.04.05 10:00 취소","2027.04.05 18:00 / 2027.04.06 18:00"):
            self.assertIsNone(local_date(a,START))
    def test_no_raw(self):
        db=DB(":memory:")
        self.addCleanup(db.c.close)
        ingest(db,"초록 팝업\n가상 추가 정보",START,{},3,fixture=capture_fixture)
        self.assertNotIn("가상 추가 정보",encode(db.all()))
    def test_restart_and_duplicate(self):
        with tempfile.TemporaryDirectory() as d:
            path=Path(d)/"test.sqlite"
            db=DB(path)
            self.assertEqual(ingest(db,"커피 마켓 2028/04/05 18:00",START,{},3,fixture=capture_fixture)["code"],"NEW")
            db.c.close()
            db=DB(path)
            self.assertEqual(ingest(db,"커피 마켓 2028/04/05 18:00",START,{},3,fixture=capture_fixture)["code"],"DUP")
            self.assertEqual(len(db.all()),1)
            self.assertEqual(db.all()[0]["status"],"ready")
            db.c.close()
    def test_limit(self):
        db=DB(":memory:")
        self.addCleanup(db.c.close)
        self.assertEqual([db.reserve(START,2) for _ in range(3)],[True,True,False])
        self.assertTrue(db.reserve(START+dt.timedelta(days=1),2))

class Flow(unittest.TestCase):
    def setUp(self):
        self.db=DB(":memory:")
        self.addCleanup(self.db.c.close)
        self.item=fresh("달빛 전시","대구 주말 회차","1",START)
    def evaluate(self,i,**overrides):
        data=notices()[i]
        decision=replay_policy(public_state(self.item,START),data)
        decision.update(overrides)
        return process(self.item,decision,START,data,["test"])
    def test_hold_non_official(self):
        self.assertEqual(self.evaluate(0),"HOLD")
    def test_personal(self):
        self.assertEqual(self.evaluate(1),"QUIET")
        self.item["goal"]="서울 토요일"
        self.assertEqual(self.evaluate(3),"QUIET")
    def test_new_unrelated_url(self):
        self.assertEqual(self.evaluate(3,url="https://fake.example"),"HOLD")
        self.assertEqual(self.evaluate(3,quote="unrelated"),"HOLD")
        self.assertEqual(self.evaluate(3,official=False),"HOLD")
        self.assertNotIn("draft",self.item)
    def test_stale_approval(self):
        self.assertEqual(self.evaluate(3),"ALERT")
        stamp=digest(self.item["draft"])
        self.assertEqual(self.evaluate(5),"UPDATE")
        with self.assertRaises(ValueError):
            save_event(self.item,stamp,"calendar",START)
    def test_edit_rejection(self):
        self.evaluate(3)
        save_event(self.item,digest(self.item["draft"]),"original",START)
        self.evaluate(5)
        skip(self.item,START)
        self.assertEqual(self.evaluate(6),"QUIET")
        self.assertEqual(self.item["saved"]["token"],"original")
        self.assertNotIn("draft",self.item)
    def test_cancellation_of_saved_overrides_rejected_edit(self):
        self.evaluate(3)
        save_event(self.item,digest(self.item["draft"]),"original",START)
        self.evaluate(5)
        skip(self.item,START)
        self.assertEqual(self.evaluate(7),"RETRACT")
        self.assertEqual(self.evaluate(7),"QUIET")
        self.assertEqual(self.item["saved"]["token"],"original")
    def test_skip_daily_without_approval(self):
        self.db.put(self.item)
        with patch("main.config",return_value={}):
            with self.assertRaises(ValueError):
                main(self.db,dict(op="arm",id=self.item["id"],version=0,title="전시",goal="대구 주말"),START)
        self.assertFalse(self.db.all()[0]["online"])
    def test_retraction(self):
        self.evaluate(3)
        self.assertEqual(self.evaluate(7),"RETRACT")
        self.assertNotIn("draft",self.item)
        self.assertEqual(self.evaluate(3),"HOLD")
    def test_conflict(self):
        self.evaluate(3)
        self.evaluate(5,kind="hold",conflict=True)
        self.assertNotIn("draft",self.item)
    def test_reject_and_repeat(self):
        self.evaluate(3)
        skip(self.item,START)
        self.assertEqual(self.evaluate(3),"QUIET")
    def test_stale_after_stop(self):
        self.evaluate(3)
        self.db.put(self.item)
        req=dict(id=self.item["id"],version=self.item["version"])
        main(self.db,dict(req,op="stop"),START)
        with self.assertRaises(ValueError):main(self.db,dict(req,op="verify"),START)
        self.assertFalse(self.db.all()[0]["online"])
    def test_handoff(self):
        self.evaluate(3)
        self.db.put(self.item)
        r=main(self.db,{},START)["items"][0]
        args=dict(id=r["id"],version=r["version"],stamp=r["stamp"])
        main(self.db,dict(args,op="verify"),START)
        self.assertEqual(main(self.db,dict(args,op="saved",token="local"),START)["items"][0]["status"],"saved")
    def test_no_network_default(self):
        self.db.put(self.item)
        with patch("main.config",return_value={"OPENAI_API_KEY":"unused"}),patch("research.run") as api:
            main(self.db,{"op":"tick"},START)
            api.assert_not_called()
    def test_failing_search(self):
        self.item["online"]=True
        self.db.put(self.item)
        with patch.dict(os.environ,{},clear=False),patch("main.config",return_value={"OPENAI_API_KEY":"unused"}),patch("research.run",side_effect=TimeoutError):
            result=main(self.db,{"op":"tick"},START)["items"][0]
            self.assertEqual(result["history"][0]["kind"],"ERROR")
            self.assertFalse(result.get("draft"))
            self.assertGreater(result["due"],START.timestamp())
    def test_fixture_sdk(self):
        seq=simulate()
        self.assertEqual([r["kind"] for r in seq],["HOLD","QUIET","HOLD","ALERT","QUIET","UPDATE","QUIET","RETRACT"])
        self.assertTrue(all(r["tools"]==["inspect_sources"] for r in seq))
    def test_simulated_openai_boundary(self):
        from langchain_core.messages import AIMessage,ToolMessage
        from langchain_core.outputs import ChatGeneration,ChatResult
        from openai.resources.responses.responses import Responses
        from langchain_openai import ChatOpenAI
        fixture=notices()[3]
        answer=replay_policy(public_state(self.item,START),fixture)
        web=NS(output_text=fixture["text"],output=[NS(type="message",content=[NS(annotations=[
             NS(type="url_citation",url=fixture["links"][0])])])])
        def generate(model,messages,**kwargs):
            count=len([m for m in messages if isinstance(m,ToolMessage)])
            options=[t["function"]["name"] for t in kwargs["tools"]]
            self.assertEqual(set(options),{"inspect_sources"})
            msg=AIMessage(content=encode(answer)) if count==1 else AIMessage(content="",tool_calls=[
                dict(name="inspect_sources",args={},id=str(count))])
            return ChatResult(generations=[ChatGeneration(message=msg)])
        with patch.dict(os.environ,{"OPENAI_API_KEY":"inert-test-value"}),patch.object(ChatOpenAI,"_generate",generate),patch.object(Responses,"create",return_value=web) as lookup:
            result,proof,calls=run(self.item,START)
            self.assertEqual(lookup.call_count,1)
            self.assertEqual(process(self.item,result,START,proof,calls),"ALERT")
            self.assertEqual(calls,["inspect_sources"])
