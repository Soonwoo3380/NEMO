"""Run the fictional notices through Deep Agents offline. Do not open .env, a DB or EventKit."""
import datetime as dt
import json
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Core"))
for key in ("LANGCHAIN_TRACING_V2", "LANGCHAIN_TRACING", "LANGSMITH_TRACING"):
    os.environ[key] = "false"
for key in ("OPENAI_API_KEY", "NEMO_GOOGLE_VISION_KEY", "LANGSMITH_API_KEY"):
    os.environ.pop(key, None)


def offline(event, args):
    if event in ("socket.connect", "socket.getaddrinfo", "socket.sendto"):
        raise RuntimeError("Replay is offline")


sys.addaudithook(offline)
from demo import START, notices
from engine import digest, fresh, process, save_event, skip
from research import run


def snapshot(watch):
    return {
        "state": watch["status"],
        "proposed": watch.get("draft", {}).get("when"),
        "saved": watch.get("saved", {}).get("when"),
        "ignored": list(watch["ignored"]),
        "withdrawn": watch.get("withdrawn"),
    }


def play(region, feed, expected):
    watch = fresh("모눈 마켓", region + " 주말 회차의 사전 예약", "local", START)
    rows = []
    for i, notice in enumerate(feed):
        clock = START + dt.timedelta(days=i)
        before = snapshot(watch)
        verdict, proof, tools = run(watch, clock, fixture=notice)
        decision = process(watch, verdict, clock, proof, tools, origin="demo")
        if decision != expected[i] or tools != ["inspect_sources"]:
            raise AssertionError((i + 1, decision, tools))
        reason = watch["note"]
        proposed = snapshot(watch)["proposed"]
        user = None
        if decision == "ALERT":
            user = "승인"
            save_event(watch, digest(watch["draft"]), "simulated", clock)
        elif decision == "UPDATE":
            user = "건너뛰기"
            skip(watch, clock)
        rows.append(dict(step=i + 1, clock=clock.isoformat(), goal=watch["goal"],
                         before=before, notice=notice["title"], evidence=proof["text"],
                         sources=proof["links"], tools=tools, model=verdict["kind"],
                         decision=decision, reason=reason, proposed=proposed,
                         simulated_user=user, after=snapshot(watch)))
    return rows


def replay():
    feed = notices()
    # The submission example uses a reservation reminder for this slot.
    for notice in feed:
        if notice["fields"].get("cancel"):
            notice["fields"]["message"] = "예약이 취소됐어요. 미리 알림에 남겨 둔 예약 안내를 확인해 주세요."
    expected = ["HOLD", "QUIET", "HOLD", "ALERT", "QUIET", "UPDATE", "QUIET", "RETRACT"]
    primary = play("대구", feed, expected)
    # Compare the same input and prior state, changing only the location in the goal.
    compare = [play(region, [feed[3]], [decision])[0]
               for region, decision in (("대구", "ALERT"), ("서울", "QUIET"))]
    if compare[0]["before"] != compare[1]["before"] or compare[0]["evidence"] != compare[1]["evidence"]:
        raise AssertionError("Different inputs")
    if primary[5]["after"]["saved"] != primary[3]["after"]["saved"] or primary[6]["proposed"]:
        raise AssertionError("Rejected edit changed the existing entry")
    return dict(mode="offline", agent="deepagents.create_deep_agent", model="FixtureModel",
                input="Core/demo.py", storage="memory", network=False, eventkit=False,
                sequence=primary, same_notice_different_goal=compare)


if __name__ == "__main__":
    data = json.dumps(replay(), ensure_ascii=False, indent=2) + "\n"
    if sys.argv[1:] == ["--check"]:
        if (ROOT / "evidence/replay.json").read_text(encoding="utf-8") != data:
            raise SystemExit("재현 결과와 보관한 기록이 다릅니다.")
        print("일치 | 공지 8건, 같은 공지에 지역만 바꾼 비교 2건")
    elif len(sys.argv) == 1:
        sys.stdout.write(data)
    else:
        raise SystemExit("usage: python scripts/replay.py [--check]")
