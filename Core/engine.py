"""Nemo: local capture policy and versioned action ledger. No network imports here."""
import datetime as dt
import hashlib
import json
import os
import re
import sqlite3
import sys
import unicodedata
import uuid
from pathlib import Path
from zoneinfo import ZoneInfo
from urllib.parse import urlsplit

DEFAULT_MODEL = "gpt-6-luna"
KST = ZoneInfo("Asia/Seoul")

def check_active():
    # Only the menu app launches this worker. Recheck between paid requests,
    # including branches waiting for a free thread after a pause or quit.
    if "--worker" in sys.argv:
        prefs=Path(__file__).resolve().parents[1]/"data/menu.json"
        if os.getppid()==1 or json.loads(prefs.read_text()).get("paused"):
            raise InterruptedError("paused")

def now():
    return dt.datetime.now(KST).replace(microsecond=0)

def encode(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True)

def digest(value):
    return hashlib.sha256(encode(value).encode()).hexdigest()

# The filter reduces exposure, not a guarantee of de-identification.
sensitive = re.compile(r"비밀\s*번호|인증\s*번호|계좌|주민\s*등록|카드\s*번호|이체|의무기록|진단서|송금|거래내역|password|one.time.code|verification code|sk-[a-z0-9_-]{12,}|[\w.+-]+@[\w.-]+\.\w+|(?:\d[ -]*){12,}|01[016789][ -]?\d{3,4}[ -]?\d{4}", re.I)
# Text-only mode checks the full OCR result before truncating.
# Private documents and secrets stay local. Contact fragments on public posters
# can be removed without discarding an otherwise useful announcement.
private_document = re.compile(
    r"비밀\s*번호|인증\s*번호|계좌|주민\s*등록|카드\s*번호|이체|의무기록|진단서|송금|거래내역|"
    r"password|one.time.code|verification code|sk-[a-z0-9_-]{8,}|(?:api[_ -]?key|access[_ -]?token)\s*[:=]|"
    r"예약\s*번호|주문\s*번호|여권\s*번호|입장권\s*확인|비공개\s*(?:대화|메시지)|"
    r"(?<!\d)\d{6}\s*[- ]\s*[1-8]\d{6}(?!\d)|(?:\d[ -]*){12,}",re.I)
contact = re.compile(
    r"(?:https?://|www\.)\S+|[\w.+-]+\s*@\s*[\w.-]+\s*\.\s*[a-z]{2,}|"
    r"(?<!\w)@[\w.]+|(?<!\d)(?:\+?82[ .-]?)?0?(?:1[016789]|2|[3-6]\d|70)[ .-]*\d{3,4}[ .-]*\d{4}(?!\d)|"
    r"[A-Za-z0-9_+/=-]{32,}",re.I)
identifying_line = re.compile(
    r"성명|실명|수령인|받는\s*분|(?:받는|보낸)\s*사람|배송지|상세\s*주소|집\s*주소|"
    r"(?:이름|주소|거주지|생년월일|학번|사번|아이디|회원번호|사용자명|연락처|담당자|name|address|user\s*id)\s*[:：]|"
    r"\d+동\s*\d+호|[가-힣]{2,4}\s*님(?:\s|$|,)|/Users/|[가-힣]+(?:로|길)\s*\d+(?:-\d+)?(?:\s|$)",re.I)

def normalize(text):
    return unicodedata.normalize("NFKC",text).strip()

def unsafe(text):
    return any(rule.search(text) for rule in (private_document,contact,identifying_line,sensitive))

def parse_capture(text):
    """Prepare a text-only capture. Original-image analysis uses its own input path."""
    text=normalize(text)
    if not text or private_document.search(text):
        return ""
    # Remove multi-line email addresses and phone numbers before normalizing lines.
    clean=contact.sub(" ",text)
    lines=[" ".join(l.split()) for l in clean.splitlines() if not identifying_line.search(l)]
    clean="\n".join(filter(None,lines))
    if not clean or unsafe(clean):
        return ""
    return clean[:6000].strip()

def local_date(text, clock):
    """Only explicit future date + time pairs qualify. No guesses about year or timezone."""
    pat=r"(?<!\d)(20\d\d)\s*[년./-]\s*(\d{1,2})\s*[월./-]\s*(\d{1,2})\s*일?\.?\s*(?:\([월화수목금토일]\))?\s*(오전|오후|AM|PM)?\s*(\d{1,2})\s*[:시]\s*(\d{2})(?!\d)"
    pairs=re.findall(pat,normalize(text),re.I)
    if len(pairs)!=1 or re.search("UTC|PST|EST|GMT|취소|미정|연기|마감됨",text,re.I):
        return None
    y,m,d,ap,h,b=pairs[0]
    if ap and not 1<=int(h)<=12:
        return None
    h=int(h)%12+12*(ap.upper() in ("오후","PM")) if ap else int(h)
    try:
        t=dt.datetime(int(y),int(m),int(d),h,int(b),tzinfo=KST)
    except ValueError:
        return None
    if t>clock:
        return t.isoformat()

def weburl(url):
    try:
        p=urlsplit(url)
        return p.scheme=="https" and bool(p.hostname) and not p.username and not p.password and not re.search(r"\s",url)
    except (ValueError,TypeError):
        return False

def fresh(title, goal, key, clock):
    return dict(id=uuid.uuid4().hex, title=title, goal=goal, key=key, status="waiting",
                created=clock.isoformat(), online=False, version=0, ignored=[], history=[],
                note="기기에서 관심사를 찾았어요. 제목과 조건을 확인해 주세요.", due=0)

def log(item,kind,reason,clock,**extra):
    item["version"]+=1
    item["note"]=reason
    item["history"]=[dict(at=clock.isoformat(),kind=kind,reason=reason,**extra)]+item["history"][:39]
    return kind

def process(item, result, clock, proof, tools, *, origin="web"):
    """Convert a single, attributable opportunity into a versioned output."""
    from planning import cited, from_web, same_action, clean
    automatic=bool(item.get("session"))
    def record(kind,reason):
        return log(item,kind,reason,clock,tools=tools,source=origin,links=proof.get("links",[])[:8],
                   evidence=proof.get("text","")[:2200],verdict=result)
    if item["status"]=="done":
        return "QUIET"
    if not isinstance(result,dict):
        raise ValueError("bad verdict")
    kind=result["kind"]
    reason=str(result["reason"])[:240]
    current=item.get("draft")
    if kind=="quiet":
        return record("QUIET",reason)
    if kind=="hold":
        if result.get("conflict") and (current or item.get("saved")):
            item["status"]="hold"
            item.pop("draft",None)
        return record("HOLD",reason)
    if kind not in ("open","cancel"):
        raise ValueError("unsupported verdict")
    url=result.get("url","")
    quote=result.get("quote","").strip()
    if (result.get("official") is not True or url not in proof.get("links",[]) or not weburl(url)
            or len(quote)<4 or quote not in proof["text"]):
        return record("HOLD","공식 링크와 근거를 대조할 수 없어 보류했어요.")
    ref=str(result.get("ref","")).strip()[:100]
    if automatic and (not re.fullmatch(r"[가-힣A-Za-z0-9_-]{1,100}",ref) or not clean(reason,240)
                      or not cited(proof,url,quote) or result.get("conflict") is True):
        return record("HOLD","일정과 연결된 공식 인용 또는 회차를 확인해야 해요.")
    if not ref or (ref in item["ignored"] and not (kind=="cancel" and ref==item.get("saved",{}).get("ref"))):
        return record("QUIET","이번 회차는 건너뛰기로 했어요.")
    if kind=="cancel":
        if item.get("withdrawn")==ref:
            return record("QUIET","이미 취소된 회차예요.")
        if ref not in [v.get("ref") for v in [current or {}, item.get("saved",{})]]:
            return record("QUIET","대상 회차와 다른 취소 안내예요.")
        if automatic and (not re.search("취소|철회|무효|cancelled|canceled",quote,re.I) or not clean(quote,320)):
            return record("HOLD","취소 문구를 확인할 수 없어요.")
        if current and current["ref"]!=ref:
            return record("HOLD","다른 회차의 제안이 있어 확인이 필요해요.")
        item.pop("draft",None)
        item["status"]="withdrawn"
        item["withdrawn"]=ref
        saved=item.get("saved",{})
        if (automatic and saved.get("ref")==ref and saved.get("destination")
                and dt.datetime.fromisoformat(saved["when"])>clock):
            item["draft"]={**{k:v for k,v in saved.items() if k!="token"},
                           "cancel":True,"why":reason,"quote":quote,"url":url}
            item["status"]="correction"
        return record("RETRACT",reason)
    if result.get("eligible") is not True:
        return record("HOLD","대상 조건이 확정되지 않았어요.")
    if ref==item.get("withdrawn") and result.get("reopened") is not True:
        return record("HOLD","취소 이후의 재개 공지가 필요해요.")
    if automatic or "purpose" in result:
        new=from_web(item,result,proof,clock)
        if not new:
            return record("HOLD","인용한 근거에서 정확한 시점과 행동을 확인할 수 없어요.")
        new["ref"]=ref
    else:
        when=dt.datetime.fromisoformat(result["when"])
        if when.tzinfo is None or when<=clock or not result["action"].strip():
            return record("HOLD","미래의 정확한 시각을 확인할 수 없어요.")
        new=dict(ref=ref,when=when.astimezone(KST).isoformat(),action=result["action"].strip()[:120],url=url,quote=quote[:320])
    old=current or item.get("saved",{})
    if old.get("ref")==ref and old.get("destination") and old["destination"]!=new.get("destination"):
        return record("HOLD","기존 항목과 다른 종류로 바뀌어 확인이 필요해요.")
    if any(same_action(p,new) for p in item.get("archive",[])):
        return record("QUIET","이미 처리한 회차예요.")
    if (same_action(old,new) and not result.get("changed") and not old.get("cancel")
            and item["status"] in ("ready","correction","saved")):
        return record("QUIET","이미 전달한 조건과 같아요.")
    if automatic and old and old.get("ref")!=ref and (old.get("when")==new["when"] or result.get("changed") is True):
        return record("HOLD","기존 제안과 같은 회차인지 확인해야 해요.")
    if current and current["ref"]!=ref:
        return record("HOLD","먼저 확인할 일정이 있어요. 다음 검사에서 다시 확인해요.")
    item.pop("blocked",None)
    item["draft"]=new
    item.pop("withdrawn",None)
    item["status"]="correction" if old.get("ref")==ref else "ready"
    return record("UPDATE" if item["status"]=="correction" else "ALERT",reason)

def skip(item,clock):
    item.pop("blocked",None)
    proposal=item.pop("draft",None)
    if proposal:
        item["ignored"].append(proposal["ref"])
    item["status"]="waiting"
    return log(item,"SKIP","이번 제안을 건너뛰었어요. 기존 일정과 할 일은 그대로예요.",clock)

def save_event(item,stamp,token,clock):
    from planning import expire_at
    draft=item.get("draft")
    if not draft or stamp!=digest(draft) or not token or expire_at(draft)<=clock:
        raise ValueError("stale")
    old=item.get("saved")
    if old and old["ref"]!=draft["ref"]:
        if old.get("token"):
            item.setdefault("previousOutputs",[]).append({k:old.get(k,"") for k in ("token","destination","ref")})
        item["archive"]=[{k:v for k,v in old.items() if k in ("ref","when","action","purpose","day")}]+item.get("archive",[])[:31]
    item.pop("blocked",None)
    item["saved"]={**item.pop("draft"),"token":token}
    item["status"]="saved"
    label="미리 알림" if draft.get("destination")=="reminder" else "캘린더"
    if draft.get("cancel"):
        item["status"]="withdrawn"
        return log(item,"CANCELLED",label+"에 취소를 표시하고 알림을 껐어요.",clock)
    return log(item,"SAVED",label+"에 반영했어요. "+draft.get("why",""),clock)

class DB:
    def __init__(self,path):
        self.c=sqlite3.connect(path,timeout=8)
        self.c.execute("PRAGMA secure_delete=ON")
        self.c.executescript("""
        CREATE TABLE IF NOT EXISTS watches(id TEXT PRIMARY KEY,k TEXT UNIQUE,payload TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS runs(day TEXT PRIMARY KEY,n INTEGER);
        CREATE TABLE IF NOT EXISTS web_runs(day TEXT PRIMARY KEY,n INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS uncapped_captures(day TEXT PRIMARY KEY,n INTEGER NOT NULL);
        """)
    def all(self):
        return [json.loads(r[0]) for r in self.c.execute("SELECT payload FROM watches ORDER BY rowid DESC")]
    def get(self,uid):
        r=self.c.execute("SELECT payload FROM watches WHERE id=?",(uid,)).fetchone()
        if not r: raise ValueError("unknown watch")
        return json.loads(r[0])
    def put(self,w):
        with self.c:
            self.c.execute("INSERT INTO watches VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload",(w["id"],w["key"],encode(w)))
    def record_web(self,clock):
        """Count image and tracking lookups without consuming the capture allowance."""
        with self.c:
            self.c.execute("""INSERT INTO web_runs VALUES(?,1)
                ON CONFLICT(day) DO UPDATE SET n=n+1""",(clock.date().isoformat(),))
    def reserve(self,clock,limit):
        with self.c:
            day=clock.date().isoformat()
            if limit is None:
                self.c.execute("""INSERT INTO uncapped_captures VALUES(?,1)
                    ON CONFLICT(day) DO UPDATE SET n=n+1""",(day,))
                return True
            return self.c.execute("""INSERT INTO runs VALUES(?,1) ON CONFLICT(day)
               DO UPDATE SET n=n+1 WHERE n<?""",(day,limit)).rowcount==1
    def contains(self,key):
        return self.c.execute("SELECT 1 FROM watches WHERE k=?",(key,)).fetchone() is not None
