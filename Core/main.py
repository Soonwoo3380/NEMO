"""One JSON request on stdin. Local menu app is the sole writer."""
import os
import sys
import json
from pathlib import Path
from time import monotonic
from capture import ingest, commit_capture
from vision import google_images_enabled
from findings import acknowledge,remove_records,expired,recent_news
from engine import parse_capture, DB, now, log, skip, save_event, digest, encode, unsafe
from interests import research_result
from planning import expire_at, action_key

ROOT=Path(__file__).resolve().parents[1]
os.umask(0o077)
for name in ("LANGCHAIN_TRACING_V2","LANGCHAIN_TRACING","LANGSMITH_TRACING"):
    os.environ[name]="false"
def config():
    path=ROOT/".env"
    allowed=("OPENAI_API_KEY","NEMO_MODEL","NEMO_DAILY_RUNS","NEMO_REVERSE_SEARCH","NEMO_GOOGLE_VISION_KEY")
    conf={}
    if path.is_file() and not path.is_symlink():
        for line in path.read_text().splitlines():
            k,sep,v=line.strip().partition("=")
            if sep and k in allowed:
                conf[k]=v.strip().strip("'\"")
    return conf

def lookup(db,item,clock,conf,progress):
    """Run the network work without holding a transaction or changing any watch."""
    from research import run
    os.environ["OPENAI_API_KEY"]=conf["OPENAI_API_KEY"]
    os.environ["NEMO_MODEL"]=conf.get("NEMO_MODEL","")
    reply=dict(id=item["id"],version=item["version"],due=item["due"])
    usage=[]
    db.record_web(clock)
    started=monotonic()
    try:
        if progress: progress("lookup",item["id"])
        verdict,proof,calls=run(item,clock,usage=usage)
        reply.update(verdict=verdict,proof=proof,calls=calls)
    except InterruptedError:
        reply["paused"]=True
    except Exception as err:
        reply["failure"]=type(err).__name__
    finally:
        for _ in usage[1:]: db.record_web(clock)
    reply.update(elapsedMs=round(1000*(monotonic()-started)),webRequests=len(usage))
    return reply

def commit_lookup(db,reply,clock,active,merged):
    """Apply only to the selected watch. A late reply cannot undo a merge, stop or edit."""
    item=next((w for w in db.all() if w["id"]==reply["id"]),None)
    if (not item or not active(item) or not item["online"] or item["status"]=="done"
            or (item["version"],item["due"])!=(reply["version"],reply["due"])):
        return "",""
    msg=alert=""
    failure=reply.get("failure")
    item["due"]=clock.timestamp()+86400
    if reply.get("paused"):
        item["due"]=clock.timestamp()
        log(item,"HOLD","일시 정지로 조사를 멈췄어요. 활성화하면 이어서 확인해요.",clock)
    elif not failure:
        try:
            item.pop("firstSearch",None)
            result=research_result(db,item,reply["verdict"],clock,reply["proof"],reply["calls"])
            if result=="MERGED":
                merged[item["id"]]=item["mergedInto"]
                return "",""
            if result in ("ALERT","RETRACT","UPDATE"):
                msg,alert=item["note"],result
        except Exception as err:
            failure=type(err).__name__
    if failure:
        item=db.get(item["id"])
        item["due"]=clock.timestamp()+3600
        msg="조회 실패 · 네트워크, 모델 설정 및 API 한도를 확인하세요."
        log(item,"ERROR",msg,clock,error=failure)
    if item["history"]:
        item["history"][0].update(elapsedMs=reply["elapsedMs"],webRequests=reply["webRequests"])
    db.put(item)
    return msg,alert

def main(db, req, clock, progress=None):
    op=req.get("op","list")
    if op=="preflight":
        # Offline diagnostic. Never read .env or instantiate a model.
        raw=req.get("text","")
        clean=parse_capture(raw)
        return dict(ocr=len(raw),usable=len(clean),eligible=bool(clean))
    msg=""
    alert=""
    conf={} if op in ("demo","probe") else config()
    try: limit=max(1,min(30,int(conf.get("NEMO_DAILY_RUNS") or 3)))
    except ValueError: limit=3
    reports=[]
    session=req.get("session","")
    if not isinstance(session,str) or len(session)>64:
        raise ValueError("자동화 설정을 다시 확인해 주세요.")
    merged={}
    def active(i):
        return not i.get("session") or i["session"]==session
    stage=req.get("stage") is True and op in ("capture","probe","tick")
    if not stage and op in ("list","tick","capture","commitCapture","commitLookup"):
        for w in db.all():
            if w.get("findingDraft") and expired(w["findingDraft"],clock):
                w.pop("findingDraft")
                log(w,"EXPIRED","기한이 지난 발견은 저장하지 않고 다음 소식을 기다려요.",clock)
                db.put(w)
            if w.get("draft") and expire_at(w["draft"])<=clock:
                w.pop("draft")
                w.pop("blocked",None)
                w["status"]="waiting"
                log(w,"EXPIRED","지난 제안은 등록하지 않고 다음 기회를 기다려요.",clock)
                db.put(w)
    if op=="demo":
        from demo import simulate
        return dict(frames=simulate(subject="모눈 마켓"))
    if op in ("capture","probe"):
        if op=="capture" and req.get("approved") is not True:
            return dict(error="캡처 분석 전송이 허용되지 않았어요.")
        fixture=None
        if op=="probe":
            from demo import capture_fixture
            fixture=capture_fixture
        capture_limit=None if req.get("uncapped") is True else limit
        if "frames" in req:
            if req.get("imageApproved") is not True or req.get("approved") is not True:
                return dict(error="캡처 이미지 전송이 허용되지 않았어요.")
            frames=req["frames"]
            if not isinstance(frames,list) or not 1<=len(frames)<=12:
                return dict(error="캡처 이미지 묶음을 확인해 주세요.")
            for frame in frames:
                image=frame.get("image") if isinstance(frame,dict) else None
                if not image:
                    result=dict(code="IMAGE",message="이미지를 읽지 못했어요. 파일 형식과 용량을 확인해 주세요.",retry=True)
                else:
                    result=ingest(db,frame.get("text") or "",clock,conf,capture_limit,fixture=fixture,session=session,
                                  image=image,image_approved=True,progress=progress,stage=stage)
                    if result["code"] in ("NEW","REVIEW","SKIP"):
                        result["message"]="이미지 분석 · "+result["message"]
                reports.append(result)
        else:
            reports=[ingest(db,t,clock,conf,capture_limit,fixture=fixture,session=session,stage=stage) for t in req["texts"][:24]]
        if stage: return dict(reports=reports)
        if reports: msg=reports[-1]["message"]
    elif op=="commitCapture":
        reports=[commit_capture(db,r,session) for r in req["reports"]]
        if reports: msg=reports[-1]["message"]
    elif op in ("checkRemoval","removeRecords"):
        preview=remove_records(db,req,active)
        if preview is not None: return preview
        msg="선택한 기록을 삭제했어요."
    elif op=="list": pass
    elif op=="tick":
        due=[i for i in db.all() if i["online"] and active(i) and i["status"]!="done"
             and i["due"]<=clock.timestamp() and ("id" not in req or req["id"]==i["id"])]
        if due and conf.get("OPENAI_API_KEY"):
            item=min(due,key=lambda x:(x["due"],x["created"]))
            reply=lookup(db,item,clock,conf,progress)
            if stage: return dict(lookup=reply)
            msg,alert=commit_lookup(db,reply,clock,active,merged)
        elif due:
            msg="조회 실패 · 네모의 API 키를 확인하세요."
            if stage: return dict(error=msg)
        elif stage: return dict(lookup={})
    elif op=="commitLookup":
        if req.get("lookup"):
            msg,alert=commit_lookup(db,req["lookup"],clock,active,merged)
    else:
        item=db.get(req["id"])
        if item["version"]!=req["version"]:
            raise ValueError("갱신된 항목입니다. 다시 확인해 주세요.")
        if op in ("verifyFinding","findingSaved","findingProtected"):
            acknowledge(item,req,clock)
            if op=="verifyFinding": return dict(verified=True)
        elif op=="arm":
            if not conf.get("OPENAI_API_KEY"): raise ValueError("네모 폴더의 .env에 OpenAI 키가 필요해요.")
            title=req["title"].strip()[:75]
            goal=req["goal"].strip()[:140]
            if not title or not goal or unsafe(title) or unsafe(goal):
                raise ValueError("개인정보 없이 제목과 목표를 모두 입력하세요.")
            if (title,goal)!=(item["title"],item["goal"]):
                item.pop("draft",None)
                for field in ("content","focus","attempts","works","findingDraft","nextCheck","firstSearch"): item.pop(field,None)
                item["highlights"]=[]
                item["status"]="waiting"
            if session:
                item["session"]=session
            else:
                item.pop("session",None)
            item.pop("blocked",None)
            item.update(title=title,goal=goal,online=True,due=0)
            msg="온라인 추적을 허용했어요. 다음 검사부터 반영됩니다."
            log(item,"ARM",msg,clock)
        elif op=="stop":
            item.update(online=False,status="done")
            item.pop("firstSearch",None)
            item.pop("findingDraft",None)
            item.pop("draft",None)
            log(item,"STOP","추적을 종료했어요.",clock)
        elif op=="skip":
            skip(item,clock)
        elif op in ("verify","saved","block"):
            auto=req.get("automatic") is True
            if auto and (not session or session!=item.get("session") or
                         not item.get("draft",{}).get("destination") or item.get("blocked")):
                raise ValueError("자동 등록 권한을 확인해 주세요.")
            if digest(item.get("draft"))!=req["stamp"] or item["status"] not in ("ready","correction"):
                raise ValueError("기간이 지났거나 변경된 제안이에요.")
            if expire_at(item["draft"])<=clock:
                raise ValueError("이미 지난 시각이에요.")
            if op=="block":
                item["blocked"]=req["stamp"]
                log(item,"BLOCKED","기기 기록을 확인해 주세요. 자동 덮어쓰기를 중단했어요.",clock)
            if op=="verify" and auto and not item["draft"].get("cancel"):
                key=action_key(item["draft"])
                if any(x["id"]!=item["id"] and any(action_key(p)==key for p in [x.get("saved"),*x.get("archive",[])] if p)
                       for x in db.all()):
                    skip(item,clock)
                    log(item,"DUP","다른 관심사에서 이미 등록한 행동이에요.",clock)
                    db.put(item)
                    return dict(duplicate=True)
            if op=="saved":
                save_event(item,req["stamp"],req["token"],clock)
        else:
            raise ValueError("알 수 없는 요청입니다.")
        db.put(item)
    items=db.all()
    for it in items:
        if it.get("draft"):
            it["stamp"]=digest(it["draft"])
        it["history"]=it["history"][:12]
        it["highlights"]=recent_news(it,clock)
        it.pop("archive",None)
        it.pop("previousOutputs",None)
        it.pop("seenFindings",None)
        it.pop("works",None)
        it.pop("firstSearch",None)
        it["active"]=active(it)
    return dict(items=items,alert=alert,message=msg,configured=bool(conf.get("OPENAI_API_KEY")),
                reverse=google_images_enabled(conf),
                limit=str(limit),reports=reports,merged=merged)

def serve(line):
    try:
        req=json.loads(line)
        path=ROOT/"data/nemo.sqlite3"
        db=DB(":memory:" if req.get("op") in ("demo","probe","preflight") else path)
        try:
            def notify(phase,watch=""):
                print(encode(dict(progress=phase,watch=watch)),flush=True)
            out=main(db,req,now(),notify if req.get("streamProgress") is True else None)
        finally:
            db.c.close()
        print(encode(out),flush=True)
    except Exception as e:
        message=str(e) if type(e) is ValueError and any("가"<=c<="힣" for c in str(e)) else "처리 실패 · "+type(e).__name__
        print(encode(dict(error=message)),flush=True)
    finally:
        for key in ("OPENAI_API_KEY","NEMO_MODEL"): os.environ.pop(key,None)

if __name__=="__main__":
    if "--worker" in sys.argv:
        # Keep imports warm for adjacent jobs, never a DB transaction or a request.
        for line in sys.stdin:
            serve(line)
            del line
    else:
        serve(sys.stdin.read())
