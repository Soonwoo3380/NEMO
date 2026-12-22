"""Offline tests for the parallel worker boundary and the single watch writer."""
import json
import os
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"Core"))
from demo import START
from engine import DB, encode
from main import main
from native_fixture import burst_classify, burst_lookup
from test_vision import envelope


class Parallel(unittest.TestCase):
    def setUp(self):
        self.db=DB(":memory:")
        self.addCleanup(self.db.c.close)
        self.enterContext(patch.dict(os.environ,{}))
        self.enterContext(patch("main.config",return_value={"OPENAI_API_KEY":"test"}))

    def send(self,op,session="offline-burst",**fields):
        result=main(self.db,dict(op=op,session=session,**fields),START)
        return json.loads(encode(result))

    def identify(self,n,subject=None):
        with patch("capture.classify",side_effect=burst_classify(subject or n)):
            return self.send("capture",stage=True,approved=True,imageApproved=True,
                             frames=[dict(image=envelope(bytes([n])),text="")])

    def add(self,n):
        return self.send("commitCapture",**self.identify(n))["reports"][0]["watchID"]

    def test_capture_finish_order_and_duplicate(self):
        a=self.identify(1)
        b=self.identify(2)
        self.assertFalse(self.db.all())
        self.assertNotIn(envelope(bytes([1])),encode(a))
        self.send("commitCapture",**b)
        self.send("commitCapture",**a)
        self.assertEqual(self.send("commitCapture",**a)["reports"][0]["code"],"DUP")
        self.assertEqual(len(self.db.all()),2)
        self.assertEqual(self.db.c.execute("select n from runs").fetchone()[0],2)

    def test_distinct_pictures_of_same_subject_share_one_watch(self):
        a,b=self.identify(1),self.identify(2,subject=1)
        first=self.send("commitCapture",**a)["reports"][0]
        duplicate=self.send("commitCapture",**b)["reports"][0]
        self.assertEqual(duplicate["code"],"DUP")
        self.assertEqual(duplicate["watchID"],first["watchID"])
        self.assertEqual(len(self.db.all()),1)

    def test_revoked_capture_session_cannot_publish(self):
        prepared=self.identify(1)
        with self.assertRaises(ValueError):
            self.send("commitCapture",session="new",**prepared)
        self.assertFalse(self.db.all())

    def test_targeted_lookups_reversed_and_duplicated(self):
        a,b=self.add(1),self.add(2)
        with patch("research.run",side_effect=burst_lookup) as run:
            first=self.send("tick",id=a,stage=True)
            second=self.send("tick",id=b,stage=True)
            self.assertEqual([c.args[0]["id"] for c in run.call_args_list],[a,b])
        self.assertTrue(all(w["due"]==0 for w in self.db.all()))
        self.send("commitLookup",**second)
        prior=self.db.get(b)
        self.send("commitLookup",**first)
        self.send("commitLookup",**second)
        self.assertEqual(prior,self.db.get(b))
        self.assertEqual(prior["draft"]["destination"],"calendar")
        self.assertEqual(self.db.get(a)["draft"]["destination"],"reminder")
        self.assertTrue(all(w["findingDraft"] and w["due"]>START.timestamp() for w in self.db.all()))
        self.assertEqual(self.db.c.execute("select n from web_runs").fetchone()[0],2)

    def test_stale_or_unauthorized_reply_cannot_resurrect_watch(self):
        a=self.add(1)
        with patch("research.run",side_effect=burst_lookup) as run:
            self.assertEqual(self.send("tick",session="",id=a,stage=True),{"lookup":{}})
            self.assertEqual(self.send("tick",id="unknown",stage=True),{"lookup":{}})
            run.assert_not_called()
            result=self.send("tick",id=a,stage=True)
        self.send("commitLookup",session="different",**result)
        self.assertEqual(self.db.get(a)["due"],0)
        self.send("stop",id=a,version=self.db.get(a)["version"])
        stopped=self.db.get(a)
        self.send("commitLookup",**result)
        self.assertEqual(self.db.get(a),stopped)
        self.assertFalse(stopped["online"])

    def test_sibling_failure_and_pause_do_not_cancel_success(self):
        a,b,c=(self.add(i) for i in (1,2,3))
        with patch("research.run",side_effect=RuntimeError("private detail")):
            failed=self.send("tick",id=a,stage=True)
        with patch("research.run",side_effect=InterruptedError()):
            paused=self.send("tick",id=b,stage=True)
        with patch("research.run",side_effect=burst_lookup):
            ok=self.send("tick",id=c,stage=True)
        for reply in (ok,failed,paused):
            self.send("commitLookup",**reply)
        self.assertNotIn("private detail",encode(failed))
        self.assertEqual(self.db.get(a)["due"],START.timestamp()+3600)
        self.assertEqual(self.db.get(b)["due"],START.timestamp())
        self.assertTrue(self.db.get(c)["findingDraft"])
