"""Undated discoveries and the local ownership ledger. Never send EventKit tokens to a model."""
import re
from datetime import date,datetime
from urllib.parse import urlsplit, urlunsplit, parse_qsl, urlencode
from engine import KST, digest, log, weburl
from planning import clean, compact

SEARCH_NEWS="""관심 대상을 좋아하거나 알아보는 사람이 오늘 알면 반갑거나 실제로 활용할 수 있거나
앞으로의 선택에 도움이 될 정보가 무엇인지 스스로 판단해 공식 자료를 조사하라. 분야와 정보 유형은 제한하지 않는다.
대상 자체의 구체적인 변화와 지금 쓸 수 있는 정보를 먼저 찾는다. 일정이나 신청 기회는 필수가 아니다.
questions의 질문을 중심으로 검색어와 출처를 바꿔 조사하고, 질문별로 근거와 답을 간결하게 보고한다.
referencePages는 식별 때 이미 발견한 공개 페이지다. 관련된 자료는 먼저 활용하되 사실은 직접 확인하고 새로 인용한다.
followup이면 이전 발견 이후 달라진 사실과 nextCheck의 변화를 먼저 확인한다. 새 단서에만 범위를 넓힌다.
공식 근거를 찾지 못한 질문은 확인하지 못했다고 적는다. 질문이 없으면 대상에 맞는 여러 관점을 직접 정한다.
첫 결과가 한 주제에 몰리면 다른 관점으로 넓힌다. 직접 경험하는 방법이나 제작 과정 등도 대상에 맞을 때만 살핀다.
nextCheck가 있으면 그 변화를 먼저 확인하되 거기에 한정하지 않는다. recentTopics와 다른 방향도 탐색한다.
같은 소식을 반복한 페이지와 비슷한 이름의 다른 대상은 제외한다. 질문에 충분히 답했거나 조사 실익이 낮으면 마친다.
한국 시각 기준으로 지금 유효하거나 앞으로 열릴 기회를 다룬다. 게시일과 실제 이용 기간을 구분한다.
원어와 별칭도 활용하고 지역·조건·기한·정정을 확인한다. 이전 기록이 있으면 달라진 점과 더 유용한 소식을 살핀다.
각 사실 바로 뒤에 해당 내용을 직접 확인할 수 있는 공식 페이지를 인용한다. 이전 기록은 이번 조회의 출처가 아니다.
"""

CHOOSE_NEWS="""discovery에는 지금 알려줄 가치가 가장 큰 공식 소식 하나를 고른다. 일정이나 구매 의사가 없어도 된다.
사용자가 이 대상을 캡처했다는 사실을 바탕으로 무엇이 반갑거나 어떤 이용·선택에 도움이 되는지 구체적으로 설명한다.
동일 대상의 원어와 별칭을 이해하고, 주변 정보·일반 소개·추측·이미 끝난 기회는 제외한다.
이전 기록과 사실상 같으면 링크나 표현이 달라도 null이다. 새 사실, 이용 조건의 변경 또는 다른 유용한 소식일 때만 changed=true.
action은 짧은 한국어 제목(90자 이내), summary는 내용·가치와 필요한 경우 시기·지역·조건·다음 행동을 담은 한국어 한두 문장(250자 이내).
URL, 마크다운, 개인 정보는 본문에 넣지 않는다. url은 이번 조사에 인용된 공식 https 링크 그대로, official은 공식 주체나 위임된 운영처인지 표시한다.
validUntil은 마지막 유효 날짜(한국 YYYY-MM-DD) 또는 정확한 마감(시간대 포함 ISO 8601). 기간이 없으면 null이다.
실시간 이용 가능 여부는 공식 근거가 명확할 때만 단정한다. 정보가 엇갈리면 확인된 사실과 직접 확인할 조건을 구분한다.
이미 같은 행동을 일정으로 알렸거나 유용한 근거가 없으면 discovery=null이다.

추적 목록용 highlights와 nextCheck도 최상위에 반환한다. 미리 알림에 쓰는 discovery는 계속 최대 하나다.
highlights는 이번에 공식 출처로 확인한 서로 다른 소식 최대 3개다. 각 항목은 {title,url,official,validUntil}이다.
title은 링크를 열기 전에도 요지가 보이는 짧은 한국어 한 줄(45자 이내), 나머지는 discovery와 같은 인용·기한 규칙을 쓴다.
discovery가 있으면 맨 앞에 포함한다. 바뀐 점이 없어도 지금 유효한 소식은 다시 확인해 담는다.
다른 관점에서 더 알 만한 내용을 우선한다. 이미 끝난 정보나 추측으로 수를 채우지 않는다. 없으면 []다.
nextCheck는 다음에 무엇이 달라졌는지 확인할지 이번 조사에서 고른 구체적인 한두 가지를 한국어 한 문장(64자 이내)으로 쓴다.
앱이 직접 할 일을 ‘확인해요’로 끝낸다. 사용자에게 확인을 맡기거나 이미 지날 기한만 반복하지 않는다.
원래 추적 조건을 존중하고 실제로 발표되지 않은 일은 단정하지 않는다. 일반적인 문구, 링크, 명령, 개인정보는 쓰지 않는다.
"""

def public_url(url):
    if not isinstance(url,str) or len(url)>1200 or not weburl(url): return False
    parsed=urlsplit(url)
    host=parsed.hostname
    return bool(host and re.fullmatch(r"[A-Za-z0-9.-]+\.[A-Za-z]{2,}",host)
                and parsed.netloc.lower()==host and not host.endswith((".local",".internal",".localhost"))
                and not re.search(r"[\s\\]|[?&](?:token|key|signature|auth|password)=",url,re.I))

def canonical(url):
    parts=urlsplit(url)
    args=sorted((k,v) for k,v in parse_qsl(parts.query) if not k.lower().startswith(("utm_","fbclid","gclid")))
    return urlunsplit(("https",parts.netloc.lower(),parts.path.rstrip("/"),urlencode(args),""))

def expired(finding,clock):
    """A date includes the whole last day in Korea. A timed cutoff is an instant."""
    until=finding.get("validUntil")
    if until is None or until=="": return False
    if not isinstance(until,str): return True
    now=clock.astimezone(KST)
    try:
        if len(until)==10:
            return date.fromisoformat(until)<now.date()
        end=datetime.fromisoformat(until)
        return (end if end.tzinfo else end.replace(tzinfo=KST))<=now
    except (ValueError,OverflowError):
        return True

def official_link(candidate,proof):
    """Only publish an actual cited page. Allow differences in tracking parameters."""
    url=candidate.get("url")
    if candidate.get("official") is not True or not public_url(url): return
    for link in proof.get("links",[]):
        if public_url(link) and canonical(url)==canonical(link):
            return link

def recent_news(item,clock):
    """Read the latest verified snapshot, including pre-upgrade single discoveries."""
    if "highlights" in item:
        return [n for n in item["highlights"] if not expired(n,clock)][:3]
    old=item.get("finding")
    if (old and old.get("subject")==item["title"] and not item.get("findingProtected")
            and not expired(old,clock) and public_url(old.get("url"))):
        return [dict(title=old["action"],url=old["url"],validUntil=old.get("validUntil"))]
    return []

def update_tracking(item,result,proof,clock):
    """Keep display links and the next search hint separate from writable outputs."""
    hint=clean(result.get("nextCheck"),64)
    if hint and not re.search(r"://|www\.|@",hint,re.I):
        item["nextCheck"]=hint
    elif "nextCheck" in result:
        item.pop("nextCheck",None)
    entries=result.get("highlights")
    choice=result.get("discovery")
    if not isinstance(entries,list):
        entries=[]
    # Some model versions only return the main discovery.
    if isinstance(choice,dict):
        entries=[dict(choice,title=choice.get("action")),*entries]
    news=[]
    seen_urls=set()
    seen_titles=set()
    for entry in entries:
        if not isinstance(entry,dict) or expired(entry,clock): continue
        url=official_link(entry,proof)
        title=clean(entry.get("title"),90)
        if not url or not compact(title) or re.search(r"://|www\.|@",title,re.I): continue
        page=canonical(url)
        if page in seen_urls or compact(title) in seen_titles: continue
        seen_urls.add(page)
        seen_titles.add(compact(title))
        news.append(dict(title=title,url=url,validUntil=entry.get("validUntil")))
        if len(news)==3: break
    if news or result.get("highlights")==[]:
        item["highlights"]=news

def propose(item,result,proof,clock):
    """The agent chooses the news. No literal title, quote, or booking eligibility is needed."""
    if not item.get("online") or item.get("content") or item.get("status")=="done": return
    update_tracking(item,result,proof,clock)
    if not item.get("session") or item.get("findingProtected"): return
    candidate=result.get("discovery")
    if not isinstance(candidate,dict) or expired(candidate,clock): return
    url=official_link(candidate,proof)
    title=clean(candidate.get("action"),90)
    summary=clean(candidate.get("summary"),250)
    if not url or not title or not summary: return
    old=item.get("findingDraft") or item.get("finding")
    stamp=digest([canonical(url),compact(summary)])
    if stamp in item.get("seenFindings",[]): return
    if old:
        if old["key"]==stamp or compact(old["quote"])==compact(summary): return
        if candidate.get("changed") is not True: return
    # Keep the existing field name for already-linked reminders and their edit signatures.
    ref="news-"+digest(canonical(url))[:20]
    item["findingDraft"]=dict(key=stamp,action=title,quote=summary,url=url,ref=ref,
                              validUntil=candidate.get("validUntil"),at=clock.isoformat())

def acknowledge(item,req,clock):
    draft=item.get("findingDraft")
    if (not req.get("session") or req["session"]!=item.get("session") or not item["online"]
          or item["status"]=="done" or not draft or req.get("stamp")!=draft["key"]):
        raise ValueError("발견 내용이나 권한이 달라졌어요.")
    if req["op"]=="verifyFinding":
        if expired(draft,clock): raise ValueError("유효 기간이 지난 발견이에요.")
        return
    item.setdefault("seenFindings",[]).append(draft["key"])
    if req["op"]=="findingProtected":
        item.pop("findingDraft")
        item["findingProtected"]=True
        log(item,"PROTECTED","직접 변경하거나 삭제한 발견을 그대로 뒀어요.",clock)
        return
    token=req.get("token")
    if not isinstance(token,str) or not token: raise ValueError("저장한 미리 알림을 확인해 주세요.")
    old=item.get("finding")
    if old and token.split("|")[0]!=old["token"].split("|")[0]:
        item.setdefault("previousOutputs",[]).append(dict(destination="finding",token=old["token"],ref="finding"))
    item["finding"]=dict(item.pop("findingDraft"),token=token,subject=item["title"],personal=req.get("personal") is True)
    log(item,"FINDING","네모의 발견에 "+("갱신" if old else "저장")+"했어요. "+draft["action"],clock,links=[draft["url"]])

def outputs(item):
    links=list(item.get("previousOutputs",[]))
    if item.get("saved"):
        plan=item["saved"]
        links.append({k:plan.get(k,"") for k in ("token","destination","ref")})
    if item.get("finding"):
        f=item["finding"]
        links.append(dict(destination="finding",ref="finding",token=f["token"],personal=f.get("personal",False)))
    return links

def remove_records(db,req,active):
    """Two-step deletion. Only the confirmed, versioned selection is eligible."""
    scope=req.get("scope")
    batch=req.get("targets")
    if scope not in ("tracking","records") or not isinstance(batch,list) or not batch:
        raise ValueError("삭제할 항목을 선택해 주세요.")
    db.c.execute("BEGIN IMMEDIATE")
    with db.c:
        selected={}
        for target in batch:
            w=db.get(target["id"])
            if (target.get("version")!=w["version"] or w["id"] in selected or
                    (scope=="tracking" and (not active(w) or not w["online"] or w["status"]=="done"))):
                raise ValueError("목록이 바뀌었어요. 다시 확인해 주세요.")
            selected[w["id"]]=outputs(w) if scope=="tracking" else []
        signature=digest([scope,batch,selected])
        if req["op"]=="checkRemoval":
            return dict(removalStamp=signature,linked=selected)
        if req.get("removalStamp")!=signature:
            raise ValueError("삭제 전 확인이 필요해요.")
        db.c.executemany("DELETE FROM watches WHERE id=?",[(uid,) for uid in selected])
