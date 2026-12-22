"""Drive both Luna endpoints through the installed SDK without contacting any service."""
import base64,json,os,sys,unittest
from datetime import timedelta
from pathlib import Path
from unittest.mock import patch
import httpx2
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"Core"))
from demo import START
from engine import DB,encode,digest,fresh,log
from main import main
from investigate import public_url,zoom
from test_vision import answer,envelope

PAGE="https://manufacturer.example/r5"
PHOTO="https://cdn.example/r5.jpg"
MODEL="gpt-6-luna"
FRAME=envelope(b"original")
ZOOM=envelope(b"detail")

def fn(name,args,serial=1):
    return dict(type="function_call",name=name,id=f"fc_{serial}",call_id=f"call_{serial}",
                status="completed",arguments=encode(args))

def message(text,cite=False):
    citations=[dict(type="url_citation",url=PAGE,title="모눈 카탈로그",start_index=len(text),end_index=len(text))] if cite else []
    return dict(type="message",role="assistant",id="msg_test",status="completed",
                content=[dict(type="output_text",text=text,annotations=citations)])

def match(manual=False,**updates):
    a=answer(focus="other",work="",publisher="",discovery=None,title="모눈 R5",visual="이중 램프와 비대칭 그릴")
    a.pop("visual_confident")
    return message(encode(dict(a,**updates))) if manual else fn("identify",dict(a,**updates),9)

def initial(manual=False,**updates):
    a=dict(kind="review",public=False,title="토끼 그림",visual="귀가 접힌 토끼와 물방울 무늬",
           focus="other",work="",publisher="",goal="관련 작품과 소식")
    return match(manual=manual,**dict(a,**updates))

def search_output(official=True):
    return [dict(type="web_search_call",id="ws_result",status="completed",action=dict(type="search",query="모눈")),
            message("모눈 R5 이중 램프와 비대칭 그릴",official)]

class Luna(unittest.TestCase):
    def setUp(self):
        self.db=DB(":memory:")
        self.addCleanup(self.db.c.close)
        self.enterContext(patch.dict(os.environ,{"OPENAI_API_KEY":"offline","NEMO_MODEL":MODEL}))
        self.conf={"OPENAI_API_KEY":"offline"}
        self.enterContext(patch("main.config",return_value=self.conf))
        self.responses=[]
        self.sent=[]
        self.progress=[]
        def intercept(client,request,**kwargs):
            self.sent.append(json.loads(request.content))
            if not request.url.path.endswith("/responses"): raise AssertionError("unexpected API")
            output=self.responses.pop(0)
            if output=="bad_image":
                return httpx2.Response(400,request=request,json={"error":{"message":"invalid image URL","code":"invalid_image"}})
            body=dict(id="resp_"+str(len(self.sent)),object="response",created_at=1700000000,model=MODEL,
                      status="completed",output=output if isinstance(output,list) else [output])
            return httpx2.Response(200,request=request,json=body)
        self.enterContext(patch.object(httpx2.Client,"send",intercept))
    def request(self,*responses,session="yes",op="capture",text="주변 앱 문구",image=FRAME):
        self.responses.extend(responses)
        req=dict(op=op,session=session,approved=True,imageApproved=True,uncapped=True,
                 frames=[dict(text=text,image=image)])
        result=main(self.db,req,START,lambda *e:self.progress.append(e))
        self.assertFalse(self.responses)
        self.assertTrue(all(x["model"]==MODEL and not x["store"] for x in self.sent))
        self.assertNotIn(FRAME,encode(result))
        self.assertNotIn(ZOOM,encode(result))
        self.assertNotIn(FRAME,encode(self.db.all()))
        return result
    def test_original_png_reaches_agent_and_recheck_despite_sensitive_ocr(self):
        original=(Path(__file__).resolve().parents[1]/"Demo/poster.png").read_bytes()
        frame=base64.b64encode(original).decode()
        self.conf.update(NEMO_REVERSE_SEARCH="google",NEMO_GOOGLE_VISION_KEY="old-key")
        with patch("investigate.reverse_images") as google:
            out=self.request(initial(public=True,reconsider=True),match(),
                             text="인증번호 123456\n예약번호 123456789012",image=frame)
            google.assert_not_called()
        self.assertEqual(len(self.sent),2)
        for request in self.sent:
            pictures=[p for p in request["input"][0]["content"] if p["type"]=="input_image"]
            self.assertEqual(len(pictures),1)
            prefix,data=pictures[0]["image_url"].split(",",1)
            self.assertEqual(prefix,"data:image/png;base64")
            self.assertEqual(base64.b64decode(data,validate=True),original)
            self.assertFalse(request["store"])
        self.assertTrue(out["items"][0]["online"])
        self.assertNotIn(frame,encode(self.db.all()))
        self.assertNotIn("123456789012",encode(out))
    def test_original_with_incidental_text_can_keep_direct_date(self):
        date="2028.04.05 18:00"
        out=self.request(match(schedule=date,action="모눈 R5 사전 예약",purpose="start",certain=True),
                         text="인증번호\n모눈 R5 사전 예약 "+date)
        self.assertEqual(out["items"][0]["draft"]["destination"],"reminder")
    def test_real_frame_and_search_available_together_before_any_classification(self):
        box=dict(left=30,top=30,right=850,bottom=850)
        with patch("investigate.zoom",return_value=ZOOM) as crop:
            out=self.request(fn("zoom",box),[*search_output(),match()])
        crop.assert_called_once_with(FRAME,box)
        self.assertEqual(out["reports"][0]["code"],"NEW")
        self.assertEqual(len(self.sent),2)
        first=self.sent[0]
        self.assertEqual(first["tools"][0]["type"],"web_search")
        self.assertIn("text",first["tools"][0]["search_content_types"])
        self.assertTrue(first["tools"][0]["image_settings"]["caption"])
        self.assertNotIn("web_search_call.results",first["include"])
        self.assertNotIn("max_tool_calls",first)
        self.assertNotIn("text",first)
        self.assertEqual(first["input"][0]["content"][1]["image_url"],"data:image/jpeg;base64,"+FRAME)
        self.assertIn(ZOOM,encode(self.sent[1]["input"]))
        self.assertNotIn("모눈 R5",encode(self.sent[-1]["input"]))
        self.assertEqual(first["tool_choice"],"required")
        finish=next(t for t in first["tools"] if t.get("name")=="identify")
        required=finish["parameters"]["required"]
        self.assertTrue(finish["strict"])
        for field in ("product","reference","visual_subject","visual_confident"):
            self.assertNotIn(field,required)
        self.assertEqual(self.progress,[("analyze",),("investigate",),("zoom",),("investigate",)])
        w=out["items"][0]
        self.assertEqual(w["title"],"모눈 R5")
        self.assertEqual(w["history"][0]["links"],[PAGE])
        self.assertNotIn("draft",w)
        self.assertTrue(w["online"])
        self.assertEqual(self.db.c.execute("SELECT n FROM web_runs").fetchone()[0],1)
    def test_tool_unavailable_outside_automation(self):
        out=self.request(match(manual=True),session="")
        self.assertEqual([t["name"] for t in self.sent[0]["tools"]],["zoom"])
        self.assertFalse(out["items"][0]["online"])
    def test_uncertain_subject_never_creates_event(self):
        out=self.request(search_output(),initial(certain=True,purpose="start"))
        self.assertNotIn("draft",out["items"][0])
        self.assertFalse(out["items"][0]["online"])
    def test_related_names_in_text_do_not_automatically_promote_guess(self):
        out=self.request(message("R5와 R50을 구별할 수 없다."),initial(title="모눈 차종"))
        self.assertFalse(out["items"][0]["online"])
    def test_unresolved_subject_is_not_automatically_rebilled(self):
        w=self.request(search_output(),initial())["items"][0]
        self.assertFalse(w["online"])
        self.assertNotIn("draft",w)
        calls=len(self.sent)
        self.request(op="tick")
        self.assertEqual(len(self.sent),calls)
        self.assertFalse(any(p[0]=="lookup" for p in self.progress))
    def test_visual_identification_without_web_results_starts_watch(self):
        out=self.request(match(),text="")
        self.assertEqual(len(self.sent),1)
        w=out["items"][0]
        self.assertTrue(w["online"])
        self.assertEqual(w["history"][0]["links"],[])
        self.assertEqual(w["history"][0]["tools"],["이미지 분석"])
        self.assertFalse(self.db.c.execute("SELECT * FROM web_runs").fetchall())
        self.assertNotIn("draft",w)
        self.assertNotIn("findingDraft",w)
    def test_missing_or_invalid_picture_cannot_discard_identification(self):
        data=search_output(False)
        data[0]["results"]=[dict(type="image_result",image_url=PHOTO,source_website_url="")]
        out=self.request(data,match())
        self.assertNotIn(PHOTO,encode(self.sent[-1]))
        self.assertTrue(out["items"][0]["online"])
    def test_multiple_searches_and_no_picture_results(self):
        a,b=search_output()
        out=self.request([a,dict(a,id="ws_second"),b],match())
        self.assertEqual(self.db.c.execute("SELECT n FROM web_runs").fetchone()[0],2)
        self.assertTrue(out["items"][0]["online"])
        self.assertEqual(out["items"][0]["history"][0]["tools"].count("웹 조회"),2)
    def test_image_search_ignores_old_budget_and_web_counts(self):
        for _ in range(3): self.db.reserve(START,3)
        for _ in range(35): self.db.record_web(START)
        out=self.request(search_output(),match())
        self.assertTrue(out["items"][0]["online"])
        self.assertIn(("investigate",),self.progress)
        self.assertNotIn("retryAfter",out)
        self.assertNotIn("retryAfter",self.request(op="list"))
        self.assertEqual(self.db.c.execute("SELECT n FROM web_runs").fetchone()[0],36)
        self.assertEqual(self.db.c.execute("SELECT n FROM runs").fetchone()[0],3)
    def test_sensitive_terms_not_queried(self):
        out=self.request(message("개인 메모"),initial(visual="사적인 메모",title="개인 기록"))
        self.assertEqual(len(self.sent),2)
        self.assertNotIn(("references",),self.progress)
        self.assertFalse(out["items"][0]["online"])
        self.assertIsNone(zoom(FRAME,dict(left=0,top=0,right=300,bottom=1001)))
        for url in ("https://127.0.0.1/image.jpg","https://user@example.org/test","file:///tmp/a","https://p.local/x"):
            self.assertFalse(public_url(url))
    def test_text_only_cited_drawing_name_without_ocr_starts_tracking(self):
        data=search_output()
        data[-1]=message("비방울 토끼는 달빛 마을의 캐릭터다.",True)
        result=self.request(data,match(title="비방울 토끼",focus="other",goal="새 작품과 전시 일정",
                           certain=True,purpose="deadline",schedule="2030-02-01"),text="")
        self.assertEqual(result["reports"][0]["code"],"NEW")
        self.assertEqual(len(self.sent),2)
        self.assertTrue(all(FRAME in encode(s["input"]) for s in self.sent))
        self.assertNotIn("비방울 토끼",encode(self.sent[0]))
        self.assertIn("비방울 토끼",encode(self.sent[1]))
        w=result["items"][0]
        self.assertEqual((w["title"],w["focus"],w["online"]),("비방울 토끼","other",True))
        self.assertNotIn("새 작품과 전시 일정",w["goal"])
        self.assertEqual(w["history"][0]["links"],[PAGE])
        self.assertNotIn("draft",w)
        self.assertNotIn("content",w)
        self.assertFalse(w["due"])
        self.sent.clear()
        result=self.request(fn("inspect_sources",{},2),message("새 작품 미정"),
                            message(encode(dict(kind="hold",reason="다음 소식 확인"))),op="tick")
        self.assertIn("비방울 토끼",encode(self.sent))
        self.assertNotIn(FRAME,encode(self.sent))
        self.assertEqual(result["items"][0]["due"],START.timestamp()+86400)
    def test_fresh_identical_pixels_update_v4_review_in_place_only_once(self):
        old=fresh("이름 미상","후속 소식",digest(["frame-v1",FRAME]),START)
        old["imagePolicy"]=4
        log(old,"REVIEW","확인 필요",START,source="vision")
        self.db.put(old)
        self.request(op="list")
        self.request(op="tick")
        self.assertFalse(self.sent)
        self.assertEqual(self.request(session="")["reports"][0]["code"],"DUP")
        items=self.request(search_output(),match())["items"]
        self.assertEqual([i["id"] for i in items],[old["id"]])
        self.assertEqual(items[0]["title"],"모눈 R5")
        self.assertEqual(self.request()["reports"][0]["code"],"DUP")
    def test_image_subject_without_automation_does_not_search(self):
        self.request(initial(manual=True),session="")
        self.assertEqual(len(self.sent),1)
        self.assertFalse(self.db.c.execute("SELECT * FROM web_runs").fetchall())
    def test_named_photo_can_start_without_separate_feature_or_ocr_quote(self):
        result=self.request(message("공개 작품인 은하수의 별무리"),match(focus="other",title="은하수 별무리",
                            visual="",evidence="웹에서만 찾은 명칭",goal="새 전시와 공개 일정"),text="")
        w=result["items"][0]
        self.assertTrue(w["online"])
        self.assertNotIn("웹에서만 찾은 명칭",encode(w))
    def test_public_video_identifies_group_with_no_group_name_in_ocr(self):
        data=search_output()
        data[-1]=message("오늘 저녁 방송에서 새벽 산책의 주인공은 별빛 밴드입니다.",True)
        result=self.request(data,match(focus="artist",title="별빛 밴드",goal="다음 공연과 신곡",
                        work="새벽 산책",publisher="오늘 저녁"),text="새벽 산책 오늘 저녁")
        w=result["items"][0]
        self.assertTrue(w["online"])
        self.assertEqual(w["title"],"별빛 밴드")
        self.assertNotIn("content",w)
    def test_cannot_make_artist_from_face(self):
        out=self.request(message("개인 식별 보류"),match(focus="artist",title="추정 이름"),text="")
        self.assertEqual(out["reports"][0]["code"],"REVIEW")
        self.assertFalse(out["items"][0]["online"])
    def test_error_does_not_escape_or_store_a_bad_answer(self):
        out=self.request("bad_image")
        self.assertEqual(out["reports"][0]["code"],"ERROR")
        self.assertEqual(out["items"],[])
    def test_failed_search_can_recover_on_fresh_capture(self):
        out=self.request(message("대상 불명"),initial())
        self.assertTrue(out["items"][0]["retryImage"])
        self.request(op="tick")
        self.assertEqual(len(self.sent),2)
        updated=self.request(search_output(),match())
        self.assertEqual(len(updated["items"]),1)
        self.assertEqual(out["items"][0]["id"],updated["items"][0]["id"])
        self.assertTrue(updated["items"][0]["online"])
        self.assertEqual(self.request()["reports"][0]["code"],"DUP")
    def test_every_public_subject_uses_the_same_open_ended_search(self):
        from research import search
        from types import SimpleNamespace
        from openai.resources.responses.responses import Responses
        with patch.object(Responses,"create",return_value=SimpleNamespace(output_text="",output=[])) as request:
            for focus,title in [("artist","달빛"),("vehicle","모눈 R5"),("other","바람지도 도서관"),("game","섬 산책")]:
                search(dict(target=title,today=START.isoformat(),goal="유용한 변화",focus=focus),"offline")
                self.assertEqual(json.loads(request.call_args.kwargs["input"])["target"],title)
                self.assertNotIn("focus",json.loads(request.call_args.kwargs["input"]))
            self.assertEqual(len({call.kwargs["instructions"] for call in request.call_args_list}),1)

    def test_next_lookup_uses_public_followup_and_varied_topics_without_images(self):
        self.request(match(),text="")
        hint="온라인 전시의 추가 공개와 관람 지역을 확인해요."
        verdict=dict(kind="quiet",reason="새 전시 안내",discovery=None,nextCheck=hint,
                     highlights=[dict(title="기록 영상",official=True,url=PAGE,validUntil=None)])
        def lookup(day):
            self.sent.clear()
            if day==0: self.responses.append(fn("inspect_sources",{}))
            self.responses.extend([message("기록 영상",True),message(encode(verdict))])
            w=main(self.db,dict(op="tick",session="yes"),START+timedelta(days=day))["items"][0]
            self.assertNotIn("findingDraft",w)
            self.assertFalse(self.responses)
            self.assertEqual(w["history"][0]["kind"],"QUIET")
            self.assertEqual(len(self.sent),3 if day==0 else 2)
            self.assertNotIn(FRAME,encode(self.sent))
            self.assertNotIn("history",self.sent[-2]["input"])
            return json.loads(self.sent[-2]["input"])
        self.assertNotIn("nextCheck",lookup(0))
        again=lookup(1)
        self.assertEqual(again["nextCheck"],hint)
        self.assertEqual(again["recentTopics"],["기록 영상"])
        self.assertTrue(again["followup"])
        self.assertEqual(again["questions"],[hint])
        self.assertIn("다른 관점",self.sent[0]["instructions"])
        self.assertEqual(sum(n for n, in self.db.c.execute("select n from web_runs")),2)

    def test_agent_plans_different_questions_for_one_public_lookup(self):
        self.request(match(),text="")
        self.sent.clear()
        angles=["일반 공개 시간이 늘었나요?", "작업 과정을 볼 수 있나요?", "체험은 어디서 하나요?"]
        args=dict(questions=[angles[0],"https://outside.example/query",angles[0],"문의 010-0000-0000",*angles[1:]])
        answer=dict(kind="quiet",reason="공개 안내 대기",highlights=[],discovery=None)
        self.request(fn("inspect_sources",args),message("미정"),message(encode(answer)),op="tick")
        requests=[req for req in self.sent if req.get("tools")==[{"type":"web_search"}]]
        self.assertEqual(len(requests),1)
        self.assertEqual(json.loads(requests[0]["input"])["questions"],angles)
        self.assertNotIn("010-0000",requests[0]["input"])
        self.assertNotIn("outside.example",requests[0]["input"])
        self.assertNotIn(FRAME,encode(self.sent))

    def test_identity_never_chooses_news_not_even_with_valid_links(self):
        info=dict(url=PAGE,summary="안내 보기",action="안내",official=True,validUntil=None)
        item=self.request([*search_output(),match(discovery=info)],text="")["items"][0]
        self.assertEqual(len(self.sent),1)
        fields=next(t for t in self.sent[0]["tools"] if t.get("name")=="identify")["parameters"]["required"]
        self.assertEqual(set(fields),{"title","visual","reason","kind","public","focus","questions","independent","reconsider"})
        self.assertFalse(any(word in encode(self.sent[0]) for word in ("소식","일정","승인","goal","discovery","판매")))
        self.assertTrue(item["online"])
        self.assertFalse(item["due"])
        self.assertNotIn("findingDraft",item)
        self.assertNotIn("draft",item)

    def test_capture_plan_skips_replanning_and_requires_new_citation(self):
        angles=["일반 공개 날짜","현장 이용 방법"]
        item=self.request([*search_output(),match(questions=angles,independent=False)],text="")["items"][0]
        self.assertNotIn("firstSearch",item)
        self.assertGreaterEqual(item["history"][0]["elapsedMs"],0)
        self.assertFalse(self.db.get(item["id"])["due"])
        self.sent.clear()
        candidate=dict(url=PAGE,official=True,action="이전 출처",summary="이번에 확인하지 않은 사실")
        decision=dict(kind="quiet",reason="새 자료 없음",discovery=candidate)
        w=self.request(message("확인 불가"),message(encode(decision)),op="tick")["items"][0]
        self.assertEqual(w["history"][0]["kind"],"QUIET")
        self.assertEqual(len(self.sent),2)
        self.assertEqual(w["history"][0]["webRequests"],1)
        self.assertGreaterEqual(w["history"][0]["elapsedMs"],0)
        query=json.loads(self.sent[0]["input"])
        self.assertEqual(query["questions"],angles)
        self.assertEqual(query["referencePages"],[PAGE])
        self.assertIn("initialReport",encode(self.sent[1]))
        self.assertNotIn("firstSearch",self.db.get(w["id"]))
        self.assertNotIn("findingDraft",w)
        self.assertEqual(w["highlights"],[])
        self.assertNotIn(FRAME,encode(self.sent))

    def test_agent_can_change_direction_and_finish_on_fresh_proof(self):
        self.request(match(questions=["직접 체험할 수 있나요?"]),text="")
        self.sent.clear()
        decision=dict(kind="quiet",reason="제작자 영상",discovery=dict(
            url=PAGE,official=True,action="제작 과정 보기",summary="제작 영상을 공개했어요."))
        w=self.request(message("체험 일정은 미정"),
                       fn("inspect_sources",dict(questions=["다른 언어로 공개한 제작 과정은?"])),
                       message("제작 과정을 공개했습니다.",True),message(encode(decision)),op="tick")["items"][0]
        self.assertEqual(len(self.sent),4)
        self.assertIn("체험",self.sent[0]["input"])
        self.assertIn("제작 과정",self.sent[2]["input"])
        self.assertEqual(w["history"][0]["tools"],["inspect_sources"]*2)
        self.assertEqual(w["history"][0]["webRequests"],2)
        self.assertEqual(w["findingDraft"]["url"],PAGE)
        self.assertEqual(self.db.c.execute("select n from web_runs").fetchone()[0],2)
        self.assertNotIn(FRAME,encode(self.sent))

    def test_parallel_initial_plan_one_decision_both_sources_and_one_reminder(self):
        self.request(match(questions=["관람 경로","제작 인터뷰"],independent=True),text="")
        self.sent.clear()
        a,b=message("관람 경로를 안내해요.",True),message("제작 인터뷰가 공개됐어요.",True)
        b["content"][0]["annotations"][0]["url"]=PAGE+"/film"
        decision=dict(kind="quiet",reason="공식 자료를 확인했어요.",
            highlights=[dict(title="영상",url=PAGE+"/film",official=True)],
            discovery=dict(url=PAGE,official=True,action="관람 경로",summary="이동 경로를 확인하세요."))
        w=self.request(a,b,message(encode(decision)),op="tick")["items"][0]
        self.assertEqual(len(self.sent),3)
        self.assertEqual({json.loads(q["input"])["questions"][0] for q in self.sent[:2]},{"관람 경로","제작 인터뷰"})
        self.assertEqual({n["url"] for n in w["highlights"]},{PAGE,PAGE+"/film"})
        self.assertEqual(w["history"][0]["webRequests"],2)
        self.assertEqual(w["findingDraft"]["url"],PAGE)
        self.assertNotIn("draft",w)
        self.assertNotIn(FRAME,encode(self.sent))

    def test_agent_can_stop_after_first_review_or_skip_repeated_study(self):
        w=self.request(initial(public=True,reconsider=True),initial(public=True,reconsider=True),text="")["items"][0]
        self.assertEqual(len(self.sent),2)
        self.assertFalse(w["online"])
        self.assertNotIn("findingDraft",w)
        self.assertNotIn("draft",w)

    def test_empty_research_response_never_publishes_fabricated_news(self):
        self.request(match(questions=["당일 관람 방법"]),text="")
        self.sent.clear()
        decision=dict(kind="quiet",reason="새 소식",discovery=dict(
            url=PAGE,official=True,action="이전 출처",summary="근거 없음"))
        w=self.request(message(""),message(encode(decision)),op="tick")["items"][0]
        self.assertEqual(w["history"][0]["kind"],"ERROR")
        self.assertNotIn("findingDraft",w)
        self.assertEqual(w["due"],START.timestamp()+3600)

    def test_duplicate_question_finishes_without_another_search(self):
        self.request(match(questions=["공연 일정은?"]),text="")
        self.sent.clear()
        w=self.request(message("공연 미정"),fn("inspect_sources",dict(questions=["공연 일정은"])),
                       message(encode(dict(kind="quiet",reason="미정"))),op="tick")["items"][0]
        self.assertEqual(w["history"][0]["kind"],"QUIET")
        self.assertEqual(w["history"][0]["tools"],["inspect_sources"])
        self.assertEqual(len(self.sent),3)
        self.assertNotIn("findingDraft",w)

    def test_low_value_reconsideration_can_stop_without_second_guess(self):
        item=self.request(initial(public=True,reconsider=False),text="")["items"][0]
        self.assertFalse(item["online"])
        self.assertEqual(len(self.sent),1)
        self.assertEqual(item["history"][0]["kind"],"REVIEW")

    def test_further_look_and_parallel_plan_after_public_identification(self):
        angles=["관람 조건","현장 체험"]
        item=self.request(initial(public=True,reconsider=True),initial(public=True,title="두 번째 후보",reconsider=True),
                          match(questions=angles,independent=True),text="")["items"][0]
        self.assertTrue(item["online"])
        self.assertEqual(item["history"][0]["tools"].count("원본 재조사"),2)
        plan=self.db.get(item["id"])["firstSearch"]
        self.assertEqual(plan["questions"],angles)
        self.assertTrue(plan["independent"])
        self.assertNotIn("두 번째 후보",encode(self.sent[-1]))

    def test_unrelated_ocr_private_questions_and_unconfirmed_guesses_are_not_forwarded(self):
        w=self.request(match(questions=["가격", "계좌번호 123-456", "http://localhost/image", "가격?"]),
                       text="주변 앱 문구")["items"][0]
        self.assertEqual(self.db.get(w["id"])["firstSearch"]["questions"],["가격"])
        self.assertNotIn("주변 앱 문구",encode(self.db.all()))
        self.assertNotIn("123-456",encode(self.db.all()))

    def test_failed_parallel_branch_keeps_other_verified_sources(self):
        from research import Investigation
        from threading import Barrier
        from planning import cited
        barrier=Barrier(3)
        def branch(state,model,questions,timeout):
            barrier.wait(timeout=3)
            q=questions[0]
            if q=="error": raise RuntimeError("private failure")
            return dict(links=[PAGE],text=q,citations={PAGE:[q]})
        calls=[]
        session=Investigation({},MODEL,calls)
        with patch("research.search",side_effect=branch):
            output=session.inspect(["다른 사실","error","세 번째 주제"],True)
        self.assertEqual(len(calls),3)
        self.assertTrue(cited(session.proof,PAGE,"다른 사실"))
        self.assertTrue(cited(session.proof,PAGE,"세 번째 주제"))
        self.assertNotIn("private failure",encode(output))
        self.assertIn("error",output["reports"][1])

    def test_guard_keeps_proof_and_prevents_new_requests(self):
        from research import Investigation, MAX_WEB_REQUESTS
        session=Investigation({},MODEL,[])
        with patch("research.search",return_value=dict(links=[PAGE],text="자료",citations={PAGE:["자료"]})) as web:
            fields=["질문 "+str(n) for n in range(MAX_WEB_REQUESTS+2)]
            self.assertTrue(session.inspect(fields,True)["finish"])
            self.assertTrue(session.inspect(["추가 질문"])["finish"])
            self.assertEqual(web.call_count,MAX_WEB_REQUESTS)
            self.assertEqual(session.proof["links"],[PAGE])
            other=Investigation({},MODEL,[])
            other.deadline=0
            self.assertTrue(other.inspect(fields)["finish"])
            self.assertEqual(web.call_count,MAX_WEB_REQUESTS)

    def test_pause_during_queued_lookup_preserves_pending_plan(self):
        self.request(match(questions=["확인할 사항"]),text="")
        self.sent.clear()
        with patch("research.check_active",side_effect=InterruptedError("paused")):
            w=self.request(op="tick")["items"][0]
        self.assertFalse(self.sent)
        self.assertEqual(w["history"][0]["kind"],"HOLD")
        self.assertIn("firstSearch",self.db.get(w["id"]))
        self.assertNotIn("draft",w)
        self.assertNotIn("findingDraft",w)

    def test_unconfirmed_capture_and_raw_ocr_do_not_supply_search_queries(self):
        captured="descriptive background"
        w=self.request(match(questions=[captured]),text=captured)["items"][0]
        self.assertNotIn("firstSearch",self.db.get(w["id"]))
        self.db.c.execute("delete from watches")
        w=self.request(initial(public=True,reconsider=False,questions=["미확인"]),text="")["items"][0]
        self.assertNotIn("firstSearch",self.db.get(w["id"]))

    def test_separate_questions_keep_their_own_citations(self):
        from research import Investigation
        from planning import cited
        def branch(state,model,questions,timeout):
            q=questions[0]
            return dict(links=[PAGE+q],text=q,citations={PAGE+q:[q]})
        session=Investigation({},MODEL,[])
        with patch("research.search",side_effect=branch):
            session.inspect(["one","two"],True)
            session.inspect(["one","three"])
        self.assertTrue(cited(session.proof,PAGE+"three","three"))
        self.assertFalse(cited(session.proof,PAGE+"two","three"))
        self.assertEqual(session.proof["text"].count("one"),1)

    def test_independent_research_can_update_a_single_discovery_across_days(self):
        # Unknown to the app, no text, no dates. Only the official notice may be used.
        name="바람지도 도서관"
        found=self.request(fn("identify",dict(kind="track",focus="other",public=True,
                    title=name,visual="책장을 닮은 초록 건물",reason="외관으로 도서관을 확인했어요.")),text="")
        self.assertEqual(len(self.sent),1)
        self.assertNotIn(name,encode(self.sent))
        self.assertFalse(found["items"][0]["due"])
        def lookup(day,line,changed):
            self.sent.clear()
            self.responses.extend([fn("inspect_sources",{}),message(line,True),message(encode(dict(
                kind="quiet",reason="기한 없는 안내",discovery=dict(url=PAGE,official=True,action="지도 원문 열람",
                   summary=line,changed=changed,validUntil=None))))])
            obj=main(self.db,dict(op="tick",session="yes"),START+timedelta(days=day))
            self.assertEqual(len(self.sent),3)
            self.assertIn(name,self.sent[1]["input"])
            self.assertNotIn(FRAME,encode(self.sent))
            self.assertNotIn("초록 건물",encode(self.sent))
            return obj["items"][0]
        line="옛 지도를 이제 집에서도 무료로 볼 수 있어요."
        first=lookup(0,line,False)
        self.assertEqual(first["findingDraft"]["quote"],line)
        self.assertEqual(first["findingDraft"]["url"],PAGE)
        self.assertNotIn("draft",first)
        def save(w,day):
            req=dict(op="findingSaved",session="yes",id=w["id"],version=w["version"],
                     stamp=w["findingDraft"]["key"],token="same|fake")
            return main(self.db,req,START+timedelta(days=day))["items"][0]
        saved=save(first,0)
        self.assertEqual(saved["due"],START.timestamp()+86400)
        self.assertNotIn("findingDraft",lookup(1,"집에서 옛 지도를 무료 열람할 수 있어요.",False))
        self.assertIn(line,self.sent[1]["input"])
        self.assertNotIn("fake",encode(self.sent))
        change="지도 원본도 고해상도로 내려받을 수 있어요."
        updated=save(lookup(2,change,True),2)
        self.assertEqual(updated["finding"]["quote"],change)
        self.assertEqual(updated["finding"]["token"],saved["finding"]["token"])
        self.assertEqual(len(self.db.all()),1)
        self.assertTrue(updated["online"])

    def test_fake_discovery_not_saved(self):
        info=dict(url="https://invented.example/car",summary="시승 신청을 시작해요.",action="시승 신청",official=True,validUntil=None)
        self.request(match())
        w=self.request(fn("inspect_sources",{}),message("실제 안내",True),
                message(encode(dict(kind="hold",reason="확인 중",discovery=info))),op="tick")["items"][0]
        self.assertTrue(w["online"])
        self.assertNotIn("findingDraft",w)
        self.assertNotIn("draft",w)

    def test_explicit_screen_date_still_goes_to_reminders(self):
        text="모눈 체험 신청 2028.04.05 18:00"
        item=self.request(match(title="모눈 체험",focus="other",action="모눈 체험 신청",purpose="start",
                 certain=True,schedule="2028.04.05 18:00",evidence="모눈 체험"),text=text)["items"][0]
        self.assertEqual(item["draft"]["destination"],"reminder")
        self.assertTrue(item["online"])
        self.assertNotIn("findingDraft",item)

    def test_review_rechecks_original_once_without_guess_or_ocr_noise(self):
        first=initial(public=True,title="처음의 추측")
        search=search_output()[0]
        final=match(title="공개 작품의 등장인물")
        w=self.request(first,[search,dict(search,id="second"),final],text="~")["items"][0]
        self.assertEqual(len(self.sent),2)
        self.assertTrue(w["online"])
        self.assertEqual(w["title"],"공개 작품의 등장인물")
        self.assertEqual(w["due"],0)
        self.assertNotIn("draft",w)
        self.assertEqual(self.sent[1]["reasoning"],{"effort":"high"})
        self.assertNotIn("처음의 추측",encode(self.sent[1]))
        self.assertNotIn("~",encode(self.sent[0]["input"]))
        self.assertNotIn("ocr",encode(self.sent[1]["input"]))
        self.assertTrue(all(FRAME in encode(request["input"]) for request in self.sent))
        self.assertEqual(self.progress[-1],("recheck",))
        self.assertEqual(w["history"][0]["tools"],["이미지 분석","원본 재조사","웹 조회","웹 조회","재조사로 대상 확인"])
        self.assertEqual(self.db.c.execute("SELECT n FROM web_runs").fetchone()[0],2)
        self.assertEqual(self.db.c.execute("SELECT n FROM uncapped_captures").fetchone()[0],1)

    def test_recheck_uses_only_original_even_with_broken_candidate_images(self):
        search=search_output()[0]
        image=dict(type="image_result",image_url=PHOTO,source_website_url=PAGE,caption="외형 비교")
        search["results"]=[image,image,dict(image,image_url="http://localhost/x"),dict(image,source_website_url="")]
        w=self.request([search,initial(public=True)],match(title="전혀 다른 이름"),text="글자가 있는 사진")["items"][0]
        data=self.sent[-1]["input"][0]["content"]
        images=[b["image_url"] for b in data if b["type"]=="input_image"]
        self.assertEqual(images,["data:image/jpeg;base64,"+FRAME])
        self.assertNotIn("글자가 있는 사진",encode(data))
        self.assertNotIn("localhost",encode(data))
        self.assertNotIn(PHOTO,encode(data))
        self.assertIn("재조사로 대상 확인",w["history"][0]["tools"])
        self.assertEqual(w["title"],"전혀 다른 이름")
        self.assertNotIn(PHOTO,encode(w))

    def test_recheck_accepts_web_answer_finished_in_prose_without_searching_again(self):
        w=self.request(initial(public=True),search_output(),match(),text="")["items"][0]
        self.assertTrue(w["online"])
        self.assertEqual(w["title"],"모눈 R5")
        self.assertEqual(w["history"][0]["links"],[PAGE])
        self.assertEqual(w["history"][0]["tools"].count("웹 조회"),1)
        self.assertEqual([t.get("name") for t in self.sent[-1]["tools"]],["identify"])
        self.assertNotIn("토끼 그림",encode(self.sent[-1]["input"]))
        self.assertIn("재조사로 대상 확인",w["history"][0]["tools"])

    def test_recheck_error_records_type_without_request_details(self):
        w=self.request(initial(public=True),"bad_image",text="")["items"][0]
        self.assertIn("BadRequestError 400",w["note"])
        self.assertEqual(w["history"][0]["tools"][-1],"재조사 미완료 (BadRequestError 400)")
        self.assertNotIn("invalid image URL",encode(w))
        self.assertNotIn("draft",w)
        self.assertFalse(w["online"])

    def test_failed_comparison_keeps_review_without_loop_or_guess(self):
        first=initial(public=True)
        for attempt in (initial(public=True), "bad_image", match(focus="artist"), match(public=False)):
            self.db.c.execute("delete from watches")
            self.sent.clear()
            w=self.request(first,attempt)["items"][0]
            self.assertEqual(len(self.sent),2)
            self.assertEqual(w["history"][0]["kind"],"REVIEW")
            self.assertTrue(w["retryImage"])
            self.assertFalse(w["online"])
            self.assertNotIn("draft",w)
            self.request(op="tick")
            self.assertEqual(len(self.sent),2)

    def test_google_reverse_lookup_automatically_runs_once_after_public_review(self):
        self.conf.update(NEMO_REVERSE_SEARCH="google-original",NEMO_GOOGLE_VISION_KEY="fake-key")
        with patch("investigate.reverse_images",return_value=[dict(caption="검색 결과",url=PHOTO,page=PAGE)]) as reverse:
            w=self.request(initial(public=True),match())["items"][0]
            reverse.assert_called_once_with(FRAME,"fake-key")
            self.assertIn(PHOTO,encode(self.sent[1]))
            self.assertTrue(w["online"])
            self.assertNotIn("fake-key",encode(self.sent)+encode(w))

    def test_google_failure_does_not_block_independent_review(self):
        self.conf.update(NEMO_REVERSE_SEARCH="google-original",NEMO_GOOGLE_VISION_KEY="fake-key")
        with patch("investigate.reverse_images",side_effect=TimeoutError("sensitive input")):
            w=self.request(initial(public=True),match())["items"][0]
        self.assertTrue(w["online"])
        self.assertIn("Google 역검색 미완료",w["history"][0]["tools"])
        self.assertNotIn("sensitive input",encode(w))

    def test_no_recheck_for_private_sensitive_or_face_inputs(self):
        self.conf.update(NEMO_REVERSE_SEARCH="google-original",NEMO_GOOGLE_VISION_KEY="fake-key")
        with patch("investigate.reverse_images") as reverse:
            for proposal in [initial(public=False),initial(focus="artist",public=True),initial(kind="skip")]:
                self.db.c.execute("delete from watches")
                self.sent.clear()
                self.request(proposal)
                self.assertEqual(len(self.sent),1)
            reverse.assert_not_called()

    def test_reverse_lookup_requires_explicit_opt_in_and_key(self):
        self.conf["NEMO_GOOGLE_VISION_KEY"]="fake-key"
        with patch("investigate.reverse_images") as reverse:
            result=self.request(search_output(),match())
            self.assertFalse(result["reverse"])
            self.assertNotIn("fake-key",encode(result)+encode(self.sent))
            reverse.assert_not_called()
    def test_reverse_lookup_sends_only_photo_and_verifies_actual_candidates(self):
        import httpx
        self.conf.update(NEMO_REVERSE_SEARCH="google-original",NEMO_GOOGLE_VISION_KEY="fake-key")
        pages=[dict(url=PAGE,pageTitle="<b>모눈 R5</b>",partialMatchingImages=[dict(url=PHOTO)]),
               dict(url="http://localhost/",pageTitle="untrusted",fullMatchingImages=[dict(url=PHOTO)])]
        body={"responses":[{"webDetection":{"pagesWithMatchingImages":pages}}]}
        sent=[]
        def respond(client,request,**kwargs):
            sent.append(request)
            return httpx.Response(200,request=request,json=body)
        with patch.object(httpx.Client,"send",respond):
            result=self.request(fn("reverse_image",{}),message("모눈 R5입니다.",True),match())
        self.assertTrue(result["reverse"])
        self.assertEqual(len(sent),1)
        self.assertEqual(str(sent[0].url),"https://vision.googleapis.com/v1/images:annotate")
        self.assertEqual(sent[0].headers["X-Goog-Api-Key"],"fake-key")
        self.assertEqual(json.loads(sent[0].content),{"requests":[{"image":{"content":FRAME},
                              "features":[{"type":"WEB_DETECTION"}]}]})
        self.assertEqual(len(self.sent),3)
        self.assertIn(PHOTO,encode(self.sent[1]))
        self.assertIn(FRAME,encode(self.sent[1]))
        self.assertNotIn("localhost",encode(self.sent))
        self.assertNotIn("fake-key",encode(result)+encode(self.sent))
        self.assertEqual(result["items"][0]["history"][0]["links"],[PAGE])
    def test_no_external_lookup_for_private_or_manual_input(self):
        self.conf.update(NEMO_REVERSE_SEARCH="google-original",NEMO_GOOGLE_VISION_KEY="fake-key")
        with patch("investigate.reverse_images") as reverse:
            self.request(initial(manual=True),session="")
            reverse.assert_not_called()
    def test_recapture_updates_unresolved_pre_luna_once(self):
        old=fresh("모눈 SUV","모델 확인",digest(["frame-v1",FRAME]),START)
        old.update(session="yes",online=True,content={"brand":"모눈","candidate":"모눈 R8"},attempts=1)
        log(old,"FOUND","확인",START,source="vision")
        log(old,"HOLD","미확인",START)
        self.db.put(old)
        self.request(op="list")
        self.assertEqual(self.sent,[])
        current=self.request(message("모눈 R5"),match())["items"]
        self.assertEqual(len(current),1)
        self.assertEqual(current[0]["id"],old["id"])
        self.assertEqual(current[0]["title"],"모눈 R5")
        self.assertEqual(self.request()["reports"][0]["code"],"DUP")
    def test_live_tracking_tool_calls_keep_only_public_state(self):
        watch=self.request(message("모눈 R5"),match())["items"][0]
        self.sent.clear()
        result=self.request(fn("inspect_sources",{},2),message("공식 일정 미정"),
                            message(encode(dict(kind="hold",reason="일정 미정"))),op="tick")
        self.assertEqual(self.progress[-1],("lookup",watch["id"]))
        self.assertEqual(len(self.sent),3)
        self.assertEqual(self.sent[1]["tools"],[{"type":"web_search"}])
        self.assertNotIn(FRAME,encode(self.sent))
        self.assertNotIn("주변 앱 문구",encode(self.sent))
        self.assertNotEqual(result["items"][0]["history"][0]["kind"],"ERROR")
        self.assertEqual(result["items"][0]["due"],START.timestamp()+86400)
