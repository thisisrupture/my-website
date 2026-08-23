"""End-to-end exercise of the audit interview against a local schema replica.

Plays a simulated senior subject, so every write path the real app uses gets hit with
the kind of input a real conversation produces — which is where the F1-F8 defects came
from. Costs Anthropic credits and takes minutes; tests/check.py is the fast loop.

    set -a; . ./.env; set +a
    python3 tests/drive_audit.py 10             # fresh company, 10 turns
    python3 tests/drive_audit.py 8 --resume     # 8 more on the last session
"""
import json
import os
import sys
import time
import uuid

import anthropic
import requests

BASE = "http://127.0.0.1:8000"
AUTH = (os.environ["CONSOLE_USER"], os.environ["CONSOLE_PASSWORD"])
client = anthropic.Anthropic(api_key=os.environ["ANTHROPIC_API_KEY"])
MODEL = os.environ.get("ANTHROPIC_MODEL", "claude-sonnet-4-5")

SUBJECT = """You are Alex Mercer, Commercial Director at Northwind Freight, a UK
mid-market logistics firm (about 400 staff). You are being interviewed by a consultant
about how your area works. Answer as a real busy executive would: concrete, specific,
a bit clipped, with real names and numbers. Never mention that you are an AI or that
this is a simulation. Two to five sentences per answer, no bullet lists unless asked
for a list. Invent consistent detail and stick to it.

Facts to stay consistent with:
- Your area is Commercial: new business, account management, pricing/bid desk.
- Your team: Priya Raman (Head of Sales, 6 BDMs), Tom Okafor (Head of Account
  Management, 9 AMs), Dan Whitcombe (Bid Manager, 2 analysts). All report to you.
  You report to the CEO, Helen Voss.
- The main workstream is the tender/bid process: qualification -> pricing -> bid
  writing -> internal sign-off -> submission -> post-decision review.
- Pricing sign-off above 250k annual contract value must go to Finance (Marcus Lyle, CFO).
  Legal terms go to an external firm, Halberd LLP (contact: Sara Nkemdirim).
- It habitually breaks at internal sign-off: bids sit with Finance for days and go out late.
- Systems: Salesforce for pipeline, SharePoint for bid documents, a homegrown
  pricing tool called Quotebook, Teams for everything else.
- AI: two BDMs use ChatGPT for first-draft bid text. Not sanctioned, nobody downstream
  knows. You have opinions about that.
"""


def subject_reply(history):
    msgs = []
    for role, text in history:
        msgs.append({"role": "user" if role == "interviewer" else "assistant",
                     "content": text})
    r = client.messages.create(model=MODEL, max_tokens=400, system=SUBJECT, messages=msgs)
    return "".join(b.text for b in r.content if b.type == "text").strip()


def resume(turns):
    run = json.load(open("/tmp/run.json"))
    org_id, session_id = run["org_id"], run["session_id"]
    s = requests.get(f"{BASE}/api/session/{session_id}").json()
    history = [("interviewer" if m["role"] == "assistant" else "subject", m["content"])
               for m in s["transcript"]]
    history = [h for h in history if not h[1].startswith("Screener for")]
    print(f"resuming {session_id} at {len(history)} messages")
    loop(org_id, session_id, history, turns, subject_reply(history))


def loop(org_id, session_id, history, turns, text):
    total_tools = 0
    for i in range(turns):
        r = requests.post(f"{BASE}/api/session/{session_id}/message",
                          json={"text": text}, timeout=180)
        if r.status_code != 200:
            print("HTTP", r.status_code, r.text[:500]); return
        data = r.json()
        if data.get("error"):
            print("!! TURN ERROR:", data["error"]); return
        q = data["question"]
        caps = data.get("captured") or []
        total_tools += len(caps)
        print(f"\n--- Q{i+1} ---\n{q}")
        for c in caps:
            print(f"    [{c['tool']}] {json.dumps(c['input'])[:160]}")
            print(f"      -> {c['result'][:180]}")
        if data.get("stages"):
            print("    stages:", [f"{d['stage']}:{d['captured']}/{d['items']}"
                                  for d in data["stages"]])
        history.append(("interviewer", q))
        text = subject_reply(history)
        history.append(("subject", text))
        print(f">>> {text[:350]}")
    print("\n=== done. tool calls:", total_tools, "session:", session_id, "org:", org_id)
    with open("/tmp/run.json", "w") as f:
        json.dump({"org_id": org_id, "session_id": session_id}, f)


def main():
    turns = int(sys.argv[1]) if len(sys.argv) > 1 else 18
    if "--resume" in sys.argv:
        return resume(turns)

    org = requests.post(f"{BASE}/api/orgs", json={
        "name": f"Northwind Freight {uuid.uuid4().hex[:5]}", "sector": "Logistics", "domains": [f"northwind-{uuid.uuid4().hex[:5]}.test"],
        "ambition": "Move from haulage contractor to supply-chain partner.",
        "departments": ["Commercial", "Operations", "Finance"]}).json()
    org_id = org["org_id"]
    print("org:", org_id)

    depts = requests.get(f"{BASE}/api/departments", params={"org_id": org_id}).json()
    commercial = next(d["id"] for d in depts if d["name"] == "Commercial")

    inv = requests.post(f"{BASE}/api/console/invite", auth=AUTH, json={
        "org_id": org_id, "person_name": "Alex Mercer",
        "job_title": "Commercial Director", "department_id": commercial,
        "mode": "skeleton", "scope_note": "Opening audit"}).json()
    token = inv["token"]
    print("invite:", token)

    page = requests.get(f"{BASE}/api/invite/{token}").json()
    print("invite page ok, skeleton items:", len(page.get("skeleton") or []))
    sess = requests.post(f"{BASE}/api/invite/{token}/session").json()
    session_id = sess["session_id"]
    print("session:", session_id)

    loop(org_id, session_id, [], turns, "")


main()
