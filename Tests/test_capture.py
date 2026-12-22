import sys, os, unittest, json
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"Core"))
from main import main
from capture import ingest, classify, validated
from demo import START
from engine import DB, encode, parse_capture

def verdict(**kw):
    d=dict(kind="track", title="하늘섬 새 소식", goal="다음 회차 공지가 올라오는 시점",
           reason="새 회차를 기다리는 안내입니다.",evidence="하늘섬",schedule="")
    return dict(d,**kw)

class CaptureTests(unittest.TestCase):
    text="하늘섬\n신규 공지\n다음 회차는 추후 이곳에서 만나요"
    def setUp(self):
        self.db=DB(":memory:")
        self.addCleanup(self.db.c.close)
        self.conf={"OPENAI_API_KEY":"unused","NEMO_DAILY_RUNS":"3"}
    def check(self,t):
        return ingest(self.db,t,START,self.conf,3)
    def test_direct_context_and_duplicate(self):
        with patch("capture.classify",return_value=verdict()) as agent:
            self.assertEqual(self.check(self.text)["code"],"NEW")
            self.assertEqual(self.check(self.text)["code"],"DUP")
            agent.assert_called_once_with(self.text,START,self.conf)
        item=self.db.all()[0]
        self.assertFalse(item["online"])
        self.assertNotIn("draft",item)
        self.assertEqual(item["history"][0]["source"],"agent")
        self.assertNotIn("다음 회차는 추후",encode(item))
    def test_non_interest_decided_by_agent_not_pattern(self):
        with patch("capture.classify",return_value=verdict(kind="skip",reason="이미 끝난 일이에요.")) as agent:
            self.assertEqual(self.check("예매 완료")["code"],"SKIP")
            self.assertEqual(agent.call_count,1)
        self.assertEqual(self.db.all(),[])
    def test_redacted_before_model(self):
        for private in ["abc@example.com","010-0000-0000","https://example.org/?user=abc","성명: 가상사람","주소: 모의로 32"]:
            self.assertEqual(parse_capture(self.text+"\n"+private),self.text)
        with patch("capture.classify",return_value=verdict()) as agent:
            self.check(self.text+"\nabc@example.com\n010-0000-0000")
            self.assertEqual(agent.call_args.args[0],self.text)
    def test_no_billing_for_sensitive_or_empty(self):
        with patch("capture.classify") as agent:
            for text in ["가"*6010+"비밀번호","", "인증번호\n하늘섬", "가상 계좌", "a@example.net","카드번호", "010-0000-0000"]:
                self.assertIn(self.check(text)["code"],("PRIVATE","OCR"))
            agent.assert_not_called()
            self.assertFalse(self.db.c.execute("SELECT n FROM runs").fetchall())
    def test_invalid_response_cannot_create_or_leak(self):
        for answer in [verdict(evidence="달나라"), verdict(goal="abc@example.org"),{"kind":"x"},None]:
            with patch("capture.classify",return_value=answer):
                out=ingest(self.db,self.text,START,self.conf,10)
                self.assertEqual(out["code"],"ERROR")
                self.assertTrue(out["retry"])
        self.assertFalse(self.db.all())
    def test_deferred_and_budget(self):
        with patch("capture.classify",side_effect=TimeoutError("private data")) as model:
            self.assertEqual(ingest(self.db,self.text,START,{},3)["code"],"KEY")
            out=ingest(self.db,self.text,START,self.conf,1)
            self.assertEqual(out["code"],"ERROR")
            self.assertNotIn("private data",encode(out))
            self.assertEqual(ingest(self.db,self.text,START,self.conf,1)["code"],"LIMIT")
            self.assertEqual(model.call_count,1)
    def test_evidence_and_time(self):
        for i,(kind,quoted,ok) in enumerate([("review","2028.04.05 14:00",False),
                                             ("track","2028.04.05 10:00",False),
                                             ("track","2028.04.05 14:00",True)]):
            t=self.text+str(i)+"\n2028.04.05 14:00"
            with patch("capture.classify",return_value=verdict(kind=kind,schedule=quoted)):
                self.check(t)
            self.assertEqual("draft" in self.db.all()[0],ok)
    def test_same_restrictions_for_manual_and_automatic(self):
        for explicit in [False,True]:
            with patch("main.config",return_value=self.conf),patch("capture.classify",return_value=verdict()) as agent:
                out=main(self.db,dict(op="capture",approved=True,texts=[self.text+str(explicit),"비밀번호",""],explicit=explicit),START)
                self.assertEqual([r["code"] for r in out["reports"]],["NEW","PRIVATE","OCR"])
                agent.assert_called_once()
    def test_sdk_is_single_read_only_call(self):
        from langchain_openai import ChatOpenAI
        from langchain_core.messages import AIMessage
        from langchain_core.outputs import ChatGeneration, ChatResult
        observed=[]
        def generate(model,messages,**kwargs):
            observed.append(messages)
            self.assertNotIn("tools",kwargs)
            self.assertEqual(kwargs["response_format"]["type"],"json_schema")
            self.assertEqual(json.loads(messages[-1].content)["ocr"],self.text)
            return ChatResult(generations=[ChatGeneration(message=AIMessage(content=encode(verdict())))])
        with patch.object(ChatOpenAI,"_generate",generate):
            self.assertEqual(classify(self.text,START,self.conf),verdict())
        self.assertEqual(len(observed),1)
    def test_transport_has_only_sanitized_ocr_and_no_tools(self):
        import httpx2 as httpx
        requests=[]
        def intercept(client,request,**kwargs):
            requests.append(request)
            payload={"id":"chatcmpl-test","model":"gpt-6-luna","object":"chat.completion","created":1700000000,
                     "choices":[{"index":0,"finish_reason":"stop","message":{"role":"assistant","content":encode(verdict())}}]}
            return httpx.Response(200,request=request,json=payload)
        with patch.object(httpx.Client,"send",intercept):
            out=self.check(self.text+"\n가상주소@example.org\n010-0000-0000\nhttps://example.net/private-token")
        self.assertEqual(len(requests),1)
        req=requests[0]
        payload=json.loads(req.content)
        self.assertEqual(req.url.host,"api.openai.com")
        self.assertIs(payload["store"],False)
        self.assertEqual(payload["model"],"gpt-6-luna")
        self.assertNotIn("tools",payload)
        self.assertEqual(json.loads(payload["messages"][-1]["content"])["ocr"],self.text)
        self.assertFalse(any(x in encode(payload) for x in ("@example.org","010-0000","private-token","/Users/","image_url")))
        self.assertEqual(out["code"],"NEW")
    def test_older_clients_never_trigger_unapproved_network(self):
        with patch("main.config",return_value=self.conf),patch("capture.classify") as agent:
            for state in (None,False,1,"yes"):
                out=main(self.db,dict(op="capture",texts=[self.text],approved=state),START)
                self.assertIn("error",out)
            agent.assert_not_called()
            self.assertFalse(self.db.c.execute("SELECT n FROM runs").fetchall())
    def test_preflight_stays_offline(self):
        with patch("main.config") as config,patch("capture.classify") as agent:
            out=main(self.db,dict(op="preflight",text=self.text),START)
            self.assertEqual(out,dict(ocr=len(self.text),usable=len(self.text),eligible=True))
            agent.assert_not_called()
            config.assert_not_called()
            self.assertFalse(self.db.all())
    def test_uncapped_captures_still_count_each_request_and_preserve_manual_limit(self):
        with patch("main.config",return_value=self.conf),patch("capture.classify",return_value=verdict()) as agent:
            self.assertTrue(self.db.reserve(START,1))
            ts=[self.text+str(i) for i in range(5)]
            out=main(self.db,dict(op="capture",approved=True,uncapped=True,texts=ts+[ts[0],"비밀번호"]),START)
            self.assertEqual([r["code"] for r in out["reports"]],["NEW"]*5+["DUP","PRIVATE"])
            self.assertEqual(agent.call_count,5)
            self.assertFalse(self.db.reserve(START,1))
            self.assertEqual(self.db.c.execute("SELECT n FROM uncapped_captures").fetchone()[0],5)
            self.assertEqual(self.db.c.execute("SELECT n FROM runs").fetchone()[0],1)
