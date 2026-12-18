#!/usr/bin/env python3
"""Argos 3.0 PoC: pull new WhatsApp messages from WAHA into the office inbox.

Runs as the server user that can reach the WAHA container (docker group), never as
argos-office. Reads the WAHA API key from the container's environment on each run and
never prints, logs or stores it.

  waha-fetch.py fetch            one round (cron, every 20 min)
  waha-fetch.py list-chats [N]   ids, kind and names of the N most recent chats (no content)

Config: ~/argos-office-poc/chats.json
  {"session": "victalejo", "backfill_hours": 24,
   "chats": [{"id": "1203...@g.us", "name": "SIEMBRA BI", "project": "siembra"}]}

Writes one batch per round with new messages to $INBOX/wa-<UTC>.json (group-readable by
argos-office) and only then advances the per-chat cursor, so a crash can repeat a batch
but never lose one (the office dedupes by message id).
"""

import fcntl
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
from datetime import datetime, timezone

HOME = os.path.expanduser("~/argos-office-poc")
CONFIG = os.path.join(HOME, "chats.json")
STATE_DIR = os.path.join(HOME, "state")
CURSOR = os.path.join(STATE_DIR, "cursor.json")
INBOX = os.environ.get("ARGOS_OFFICE_INBOX", "/srv/argos-office-poc/inbox")
STATUS = os.path.join(os.path.dirname(INBOX), "fetch-status.json")
CONTAINER = "waha"
PAGE = 100
MAX_PAGES = 20
TEXT_LIMIT = 4000


def utcnow():
    return datetime.now(timezone.utc)


def write_atomic(path, data, mode):
    d = os.path.dirname(path)
    fd, tmp = tempfile.mkstemp(dir=d, prefix=".tmp-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=1)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except FileNotFoundError:
            pass
        raise


def waha_endpoint():
    """(base_url, api_key) from the running container. The key stays in memory."""
    env = subprocess.run(
        ["docker", "inspect", "-f", "{{json .Config.Env}}", CONTAINER],
        check=True, capture_output=True, text=True, timeout=20).stdout
    key = next((e.split("=", 1)[1] for e in json.loads(env) if e.startswith("WAHA_API_KEY=")), "")
    nets = subprocess.run(
        ["docker", "inspect", "-f", "{{json .NetworkSettings.Networks}}", CONTAINER],
        check=True, capture_output=True, text=True, timeout=20).stdout
    ip = next((n.get("IPAddress") for n in json.loads(nets).values() if n.get("IPAddress")), "")
    if not key or not ip:
        raise RuntimeError("WAHA container has no API key or IP")
    return f"http://{ip}:3000", key


def api(base, key, path, params=None):
    url = base + path + ("?" + urllib.parse.urlencode(params) if params else "")
    req = urllib.request.Request(url, headers={"X-Api-Key": key, "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)


def text_of(m):
    body = m.get("body") or ""
    if not body and m.get("hasMedia"):
        media = m.get("media") or {}
        body = media.get("caption") or ""
    return body[:TEXT_LIMIT]


def sender_of(m):
    data = m.get("_data") or {}
    info = data.get("Info") or {}
    return (info.get("PushName") or data.get("notifyName") or data.get("pushName")
            or m.get("participant") or m.get("from") or "")


def normalize(m, chat):
    reply = m.get("replyTo") or None
    media = m.get("media") or {}
    ts = int(m.get("timestamp") or 0)
    return {
        "id": m.get("id"),
        "ts": ts,
        "time": datetime.fromtimestamp(ts, timezone.utc).isoformat(),
        "chat_id": chat["id"],
        "chat": chat.get("name", ""),
        "project": chat.get("project", ""),
        "from_me": bool(m.get("fromMe")),
        "sender": "yo" if m.get("fromMe") else sender_of(m),
        "text": text_of(m),
        "media": media.get("mimetype") if m.get("hasMedia") else None,
        "reply_to": ({"id": reply.get("id"), "text": (reply.get("body") or "")[:300]}
                     if isinstance(reply, dict) else None),
    }


def fetch_chat(base, key, session, chat, cur, since):
    gte = cur["ts"] if cur else since
    seen_at_ts = set(cur.get("ids", [])) if cur else set()
    out = []
    path = f"/api/{urllib.parse.quote(session)}/chats/{urllib.parse.quote(chat['id'])}/messages"
    for page in range(MAX_PAGES):
        batch = api(base, key, path, {
            "limit": PAGE, "offset": page * PAGE, "downloadMedia": "false",
            "sortBy": "timestamp", "sortOrder": "asc", "filter.timestamp.gte": gte,
        })
        for m in batch:
            ts = int(m.get("timestamp") or 0)
            if ts < gte or (cur and ts == cur["ts"] and m.get("id") in seen_at_ts):
                continue
            out.append(normalize(m, chat))
        if len(batch) < PAGE:
            break
    out.sort(key=lambda x: (x["ts"], x["id"] or ""))
    if out:
        top = out[-1]["ts"]
        ids = [x["id"] for x in out if x["ts"] == top]
        if cur and cur["ts"] == top:
            ids = sorted(set(ids) | seen_at_ts)
        new_cur = {"ts": top, "ids": ids}
    else:
        new_cur = cur or {"ts": since, "ids": []}
    return out, new_cur


def cmd_fetch():
    os.makedirs(STATE_DIR, mode=0o700, exist_ok=True)
    lock = open(os.path.join(STATE_DIR, "lock"), "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return 0
    with open(CONFIG, encoding="utf-8") as f:
        cfg = json.load(f)
    chats = cfg.get("chats") or []
    session = cfg.get("session", "default")
    since = int(time.time() - float(cfg.get("backfill_hours", 24)) * 3600)
    cursor = {}
    if os.path.exists(CURSOR):
        with open(CURSOR, encoding="utf-8") as f:
            cursor = json.load(f)
    status = {"at": utcnow().isoformat(), "ok": True, "chats": len(chats), "messages": 0,
              "batch": None, "errors": []}
    if not chats:
        status.update(ok=False, errors=["chats.json has no chats"])
        write_atomic(STATUS, status, 0o640)
        return 0
    try:
        base, key = waha_endpoint()
        state = api(base, key, f"/api/sessions/{urllib.parse.quote(session)}").get("status")
        if state != "WORKING":
            raise RuntimeError(f"WAHA session {session} is {state}")
    except Exception as e:  # noqa: BLE001 - reported in the status file
        status.update(ok=False, errors=[f"waha: {type(e).__name__}: {e}"])
        write_atomic(STATUS, status, 0o640)
        print(status["errors"][0], file=sys.stderr)
        return 1
    messages, new_cursor = [], dict(cursor)
    for chat in chats:
        try:
            got, cur = fetch_chat(base, key, session, chat, cursor.get(chat["id"]), since)
        except Exception as e:  # noqa: BLE001 - one bad chat must not block the rest
            status["errors"].append(f"{chat.get('name') or chat['id']}: {type(e).__name__}: {e}")
            continue
        messages.extend(got)
        new_cursor[chat["id"]] = cur
    if messages:
        messages.sort(key=lambda x: (x["ts"], x["chat_id"], x["id"] or ""))
        name = "wa-" + utcnow().strftime("%Y%m%dT%H%M%SZ") + ".json"
        write_atomic(os.path.join(INBOX, name), {
            "source": "whatsapp", "session": session, "fetched_at": utcnow().isoformat(),
            "messages": messages}, 0o640)
        status["batch"] = name
    write_atomic(CURSOR, new_cursor, 0o600)
    status["messages"] = len(messages)
    status["ok"] = not status["errors"]
    write_atomic(STATUS, status, 0o640)
    for err in status["errors"]:
        print(err, file=sys.stderr)
    return 0 if status["ok"] else 1


def cmd_list_chats(n):
    with open(CONFIG, encoding="utf-8") as f:
        session = json.load(f).get("session", "default")
    base, key = waha_endpoint()
    chats = api(base, key, f"/api/{urllib.parse.quote(session)}/chats", {
        "limit": n, "sortBy": "conversationTimestamp", "sortOrder": "desc"})
    for c in chats:
        cid = c.get("id") if isinstance(c.get("id"), str) else (c.get("id") or {}).get("_serialized", "")
        kind = "grupo" if cid.endswith("@g.us") else "contacto"
        print(f"{cid}\t{kind}\t{c.get('name') or ''}")
    return 0


def main(argv):
    if len(argv) >= 2 and argv[1] == "fetch":
        return cmd_fetch()
    if len(argv) >= 2 and argv[1] == "list-chats":
        return cmd_list_chats(int(argv[2]) if len(argv) > 2 else 100)
    print(__doc__, file=sys.stderr)
    return 64


if __name__ == "__main__":
    sys.exit(main(sys.argv))
