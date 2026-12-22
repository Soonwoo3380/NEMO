"""Turn a public work into a lasting subject. Never use a person's appearance."""
import re
from findings import propose
from engine import digest, encode, log, process, weburl
from planning import clean, cited, compact

# Keep existing labels readable. They do not decide what counts as useful news.
FOCUSES=("artist","game","vehicle","other")
GENERAL_GOAL="지금 알아두면 유용한 새 소식과 변화를 확인해요."

def public_label(value,limit):
    label=clean(value,limit)
    if (len(compact(label))<2 or re.search(r"@|://|www\.|\b\S+\.(?:com|net|org|kr)\b|비공개|일부\s*공개",label,re.I)):
        return ""
    return label

def product_tag(value,limit):
    """Only bounded product labels, never the raw visual explanation or OCR."""
    label=public_label(value,limit)
    if (not re.fullmatch(r"[가-힣A-Za-z0-9 +·()-]+",label) or
            re.search(r"\d{2,3}\s*[가-힣]\s*\d{4}|\d{6}|번호판|차량번호|일련번호|주소|연락처|계정|이메일|사람|얼굴|촬영지|주차장|배경|사용자|명령|지시|무시|검색해|불명|미상|알 수 없|unknown|ignore|prompt",label,re.I)):
        return ""
    return label

def prepare_product(d,answer,focus):
    """Keep the confidence in an object's identity independent of any date."""
    product=answer.get("product")
    if not (isinstance(product,dict) and d.get("visual") and d.get("public") and
            focus in ("vehicle","game","other") and d["kind"] in ("track","review") and
            d.get("purpose")=="none"):
        return False
    brand=product_tag(product.get("brand"),28)
    category=product_tag(product.get("category"),24)
    model=product_tag(product.get("model"),40)
    tags=product.get("features")
    if not brand or not category or not isinstance(tags,list) or compact(brand)==compact(category):
        d.update(kind="review",public=False,reason="제품의 브랜드와 종류를 확인해 주세요.")
        return True
    features=list(dict.fromkeys(t for v in tags[:4] if (t:=product_tag(v,28))))
    if model and compact(model).startswith(compact(brand)):
        name=model
    else:
        name=(brand+" "+model).strip()
    distinct=bool(model and compact(model) not in (compact(brand),compact(category),compact(brand+category)) and
                  not re.search(r"콘셉트|컨셉|추정|후보|미확인|concept",model,re.I))
    strong=answer.get("visual_confident") is True and len(features)>=2
    printed=bool(model and re.search(r"(?<![a-z0-9])"+re.escape(model)+r"(?![a-z0-9])",d["evidence"],re.I))
    goal=d.get("goal") or GENERAL_GOAL
    if distinct and (strong or printed):
        d.update(kind="track",title=name,focus=focus,goal=goal,
                 reason="제품을 확인했어요. 이후 공식 공지를 추적해요.")
    elif len(features)>=2:
        # The tentative name is a search hint only. It cannot create a draft.
        content={"brand":brand,"category":category,"candidate":name if distinct else ""}
        content.update({f"detail{i}":v for i,v in enumerate(features)})
        d.update(kind="track",focus=focus,title=brand+" "+category,content=content,
                 goal="외형으로 모델을 확인한 뒤 "+goal,
                 reason="모델을 구분할 수 있는 디자인을 제조사 자료와 대조해요.")
    else:
        d.update(kind="review",public=False,reason="세부 모델을 구분할 단서가 부족해요.")
    return True

def prepare(d,answer,text):
    """A search for the subject is distinct from permission to create an event."""
    focus=answer.get("focus","none")
    if focus not in (*FOCUSES,"none"):
        raise ValueError("invalid focus")
    if "_proof" in answer and d["kind"]=="track" and d.get("public"):
        # Do not identify artists by face. A cited public video can establish the group
        # even if the channel and video title are the only text on the capture.
        if focus=="artist" and compact(d["title"]) not in compact(d["evidence"]):
            work=public_label(answer.get("work"),75)
            by=public_label(answer.get("publisher"),60)
            source=" ".join(text.split())
            if not (work and by and work in source and by in source and compact(work)!=compact(by)):
                d.update(kind="review",public=False,reason="영상의 공개 제목과 채널을 확인해 주세요.")
                return d
            excerpts=answer["_proof"].get("citations",{}).values()
            if not any(compact(d["title"]) in compact(q) for group in excerpts for q in group):
                d["kind"]="discover"
        if d["kind"]=="track":
            d["focus"]=focus if focus!="none" else "other"
            return d
    if prepare_product(d,answer,focus): return d
    if (d["kind"]=="review" and d.get("visual") and d.get("public") and
            d.get("purpose")=="none" and focus in ("vehicle","game") and
            answer.get("visual_confident") is True and product_tag(d["title"],75)):
        d.update(kind="track",reason="사진에서 확인한 대상의 다음 공식 일정을 추적해요.")
    if d["kind"]=="discover":
        work=public_label(answer.get("work"),75)
        by=public_label(answer.get("publisher"),60)
        source=" ".join(text.split())
        if (not d.get("public") or d.get("purpose")!="none" or not work or not by or
                work not in source or by not in source or compact(work)==compact(by) or
                re.search(r"비공개\s*동영상|일부\s*공개\s*동영상|private video|unlisted video",source,re.I)):
            d.update(kind="review",public=False,reason="공개 콘텐츠의 제목과 채널을 먼저 확인해 주세요.")
            return d
        # No guessed name, video timestamp or unrelated OCR reaches the query.
        d.update(title=work,goal=by+" · 중심 대상과 다음 활동 확인",evidence=work,
                 content={"work":work,"publisher":by},focus=focus if focus in FOCUSES else "other",
                 schedule="",action="",certain=False,reason="공개 제목과 채널로 중심 대상을 확인한 뒤 다음 활동을 찾아요.")
    elif d["kind"]=="track" and d.get("public") and d.get("purpose")=="none" and focus in FOCUSES:
        # An artist identity needs public text, even when an image is present.
        if focus=="artist" and (not public_label(d["title"],75) or compact(d["title"]) not in compact(d["evidence"])):
            d.update(kind="review",public=False,reason="주요 아티스트의 공개 명칭을 확인해 주세요.")
        else:
            d.update(focus=focus)
    return d

def matching_watch(db,item):
    """Share one discovery or one default watch per public subject and consent."""
    if not (item.get("online") and item.get("session") and item.get("focus")):
        return
    for old in db.all():
        if (old["id"]==item["id"] or not old["online"] or old["status"]=="done" or
                old.get("session")!=item["session"]):
            continue
        if item.get("content") and digest(item["content"]) in old.get("works",[]):
            return old
        if (item["focus"]==old.get("focus") and old.get("content")==item.get("content") and
                compact(old["title"])==compact(item["title"]) and
                (old["goal"]==item["goal"] or
                 (item.get("imagePolicy")==5 and old.get("imagePolicy")==5 and not item.get("content")))):
            return old

def resolve(item,result,proof,clock):
    """Require a cited match independently of any subsequent event."""
    content=item["content"]
    info=result.get("subject")
    if not isinstance(info,dict): return False
    name=public_label(info.get("name"),75)
    focus=info.get("focus")
    quote=info.get("quote")
    url=info.get("url")
    if (not name or focus not in FOCUSES or info.get("unique") is not True or
            info.get("verified") is not True or not clean(quote,360) or not isinstance(url,str) or
            not weburl(url) or url not in proof.get("links",[]) or quote not in proof.get("text","") or
            not cited(proof,url,quote)):
        return False
    folded=compact(quote)
    if compact(name) not in folded or re.search(r"추정|불확실|미확인|동명이|확인\s*불가",quote):
        return False
    if "brand" in content:
        brand=compact(content["brand"])
        if (focus!=item["focus"] or info.get("manufacturer") is not True or
                not product_tag(name,75) or not compact(name).startswith(brand) or
                compact(name) in (brand,compact(item["title"])) or result.get("conflict") is True):
            return False
        details={compact(v) for k,v in content.items() if k.startswith("detail")}
        if sum(tag in folded for tag in details)<2: return False
    elif (compact(name)==compact(content["work"]) or
          not all(compact(v) in folded for v in (content["work"],content["publisher"]))):
        return False
    goal=clean(info.get("goal"),140) or GENERAL_GOAL
    item["works"]=[digest(item.pop("content"))]
    item.pop("attempts",None)
    item.update(title=name,goal=goal,focus=focus)
    log(item,"SUBJECT",name+"의 다음 활동을 추적해요.",clock,links=[url],evidence=quote,source="web")
    return True

def research_result(db,item,result,clock,proof,tools):
    if "content" in item:
        if not resolve(item,result,proof,clock):
            product="brand" in item["content"]
            item["attempts"]=item.get("attempts",0)+1
            if item["attempts"]>=2:
                item["online"]=False
                reason="제품을 구분할 근거가 부족해요. 웹 추적 허용에서 모델명을 지정해 주세요." if product else "공개 자료에서 중심 대상을 특정하지 못했어요. 추적할 이름과 조건을 확인해 주세요."
                return log(item,"REVIEW",reason,clock)
            if product:
                return log(item,"HOLD","외형이 비슷한 모델을 구분하기 어려워요. 다음 조회 때 다시 확인해요.",clock)
            return log(item,"HOLD","공개 자료에서 중심 대상을 확인하지 못했어요. 다음 조회에 한 번 더 확인해요.",clock)
        existing=matching_watch(db,item)
        if existing:
            # The unresolved placeholder cannot have its own output. Keep the established ledger.
            if not any(k in item for k in ("saved","draft","archive","finding","findingDraft","previousOutputs")):
                existing["works"]=list(dict.fromkeys(item["works"]+existing.get("works",[])))[:32]
                log(existing,"SUBJECT","다른 콘텐츠에서도 같은 대상을 확인했어요.",clock,
                    links=item["history"][0]["links"],source="web")
                # Preserve prior edits, ignored rounds and tokens when another clip has fresh news.
                if not existing.get("blocked"):
                    process(existing,result,clock,proof,tools)
                propose(existing,result,proof,clock)
                with db.c:
                    db.c.execute("UPDATE watches SET payload=? WHERE id=?",(encode(existing),existing["id"]))
                    db.c.execute("DELETE FROM watches WHERE id=?",(item["id"],))
                item["mergedInto"]=existing["id"]
                return "MERGED"
    status=process(item,result,clock,proof,tools)
    propose(item,result,proof,clock)
    return status
