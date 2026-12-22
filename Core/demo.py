import datetime as dt
from engine import KST, fresh, process, digest, save_event, skip
from research import run
from copy import deepcopy

START=dt.datetime(2027,3,1,9,tzinfo=KST)

def notices():
    rows=[
      ("팬 게시판","모눈 마켓이 대구에서 다시 열릴지도 모른대요.",{}),
      ("브랜드 공지","모눈 마켓 서울전 4월 3일 오전 10시 예약 시작.",{"region":"서울"}),
      ("브랜드 공지","모눈 마켓, 이번에는 대구예요. 토요일 회차의 사전 예약 일정은 추후 안내합니다.",{}),
      ("예약처 공지","대구 토요일 회차는 4월 5일 18시에 사전 예약을 시작합니다.",dict(at="2027-04-05T18:00:00+09:00",message="대구 토요일 회차를 찾았어요. 방문 전 사전 예약이 필요해요.")),
      ("예약처 재공지","4월 5일 오후 6시, 대구 토요일 회차 예약 안내를 다시 알려드립니다.",dict(at="2027-04-05T18:00:00+09:00",message="재공지")),
      ("공식 정정","대구 토요일 회차의 사전 예약은 4월 4일 18시로 하루 앞당겨졌습니다.",dict(at="2027-04-04T18:00:00+09:00",message="예약 시작이 하루 앞당겨졌어요. 4월 5일 → 4월 4일")),
      ("신청처 공지","4월 4일 오후 6시 대구 토요일 회차 예약 접수가 예정되어 있습니다.",dict(at="2027-04-04T18:00:00+09:00",message="재공지")),
      ("주최 측","대구 토요일 회차 주최 측 사정으로 예약이 취소됐습니다.",dict(at="2027-04-04T18:00:00+09:00",cancel=True,message="예약이 취소됐어요. 기존 캘린더 일정을 확인해 주세요."))]
    return [dict(title=title,text=text,links=["https://nemo.example/daegu"],
                 fields=dict({"official":i>0,"region":"대구","ref":"grid-daegu-apr",
                              "action":"모눈 마켓 대구 · 토요일 회차 예약 시작"},**opts))
            for i,(title,text,opts) in enumerate(rows)]

def simulate(items=None,subject="모눈 마켓"):
    watch=fresh(subject,"대구 주말 회차의 사전 예약","demo",START)
    frames=[]
    for i,notice in enumerate(items or notices()):
        t=START+dt.timedelta(days=i)
        result,proof,calls=run(watch,t,notice)
        kind=process(watch,result,t,proof,calls,origin="demo")
        frames.append(dict(subject=subject,index=i+1,notice=notice,kind=kind,reason=watch["note"],tools=calls,
                           proposal=deepcopy(watch.get("draft",watch.get("saved",{}))),at=t.isoformat()))
        if kind=="ALERT":
            save_event(watch,digest(watch["draft"]),"fake",t)
        elif kind=="UPDATE":
            skip(watch,t)
    return frames

def capture_fixture(text):
    """Local --check only. Mirrors the structured answer for Demo/calendar.png."""
    import re
    match=re.search(r"2028.04.05 18:00",text)
    return dict(kind="track",title="모눈 마켓 팝업",goal="사전 예약 시작일",
                reason="가상 공지에 사전 예약이 안내돼요.",evidence=text.splitlines()[0][:60],
                schedule=match.group() if match else "")
