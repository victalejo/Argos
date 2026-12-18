//
//  OfficeFetchScript.swift
//  ArgosCore
//
//  `argos-office-fetch`: lee de WAHA los mensajes nuevos de los chats que escucha la oficina
//  (Argos 3.0, fase 2) y los deja como lote en la bandeja de entrada de la oficina. Corre en
//  el central con el usuario del servidor que llega al contenedor de WAHA (grupo docker),
//  nunca con el de la oficina, que solo puede leer la bandeja. La clave de WAHA se lee del
//  contenedor en cada ronda: no se guarda, no se imprime y no pasa por la línea de comandos.
//  Es Python (como la prueba de concepto, que validó el cursor contra WAHA real) porque
//  habla HTTP y JSON; solo usa la biblioteca estándar.
//

import Foundation

enum OfficeFetchScript {

    /// Súbela con CADA cambio de `source`: la instalación no reescribe la misma versión.
    static let version = "argos-office-fetch 2"
    static let installedRelativePath = ".config/argos/office/bin/argos-office-fetch"

    static let source: String = #"""
#!/usr/bin/env python3
# argos-office-fetch 1
"""Argos office: WhatsApp intake from WAHA (Argos 3.0).

Runs as the server user that can reach the WAHA container (docker group), never as the
office user. Reads the WAHA API key from the container on each run and never prints, logs
or stores it.

  argos-office-fetch fetch            one round (cron, every 20 minutes)
  argos-office-fetch sessions         WAHA sessions and their state (JSON)
  argos-office-fetch list-chats [N]   id, kind and name of the N most recent chats (JSON, no content)
  argos-office-fetch export-mail      only refresh the mail sources for the office (see below)

Config: ~/.config/argos/office/sources.json, written by the Argos apps:
  {"v": 1,
   "whatsapp": {"session": "default", "chats": [{"id": "...@g.us", "name": "...", "project": "<uuid>"}]},
   "projects": {"<uuid>": {"name": "...", "node": "...", "about": "...",
                            "mail": {"senders": ["a@b.com", "@b.com"], "labels": ["..."]}}}}

Writes one batch per round with the new messages to $ARGOS_OFFICE_INBOX/wa-<UTC>.json
(readable by the office group) and only then advances the per-chat cursor, so a crash can
repeat a batch but never lose one (the office dedupes by message id).

Every run (and export-mail) also copies the mail settings of each project to
$(dirname ARGOS_OFFICE_INBOX)/mail-sources.json for argos-office-gmail, which runs as the
office user and cannot read this HOME. Senders and labels are re-validated here and there:
they end up inside a Gmail search.
"""

import fcntl
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
from datetime import datetime, timezone

VERSION = "argos-office-fetch 2"
BASE = os.path.expanduser("~/.config/argos/office")
SOURCES = os.path.join(BASE, "sources.json")
STATE_DIR = os.path.join(BASE, "state")
CURSOR = os.path.join(STATE_DIR, "whatsapp-cursor.json")
INBOX = os.environ.get("ARGOS_OFFICE_INBOX", "/srv/argos-office/inbox")
STATUS = os.path.join(os.path.dirname(INBOX), "whatsapp-status.json")
MAIL_SOURCES = os.path.join(os.path.dirname(INBOX), "mail-sources.json")
CONTAINER = os.environ.get("ARGOS_OFFICE_WAHA_CONTAINER", "waha")
PAGE = 100
MAX_PAGES = 20
TEXT_LIMIT = 4000
ABOUT_LIMIT = 2000
BACKFILL_HOURS = 24
KEEP_DAYS = 7
BATCH = re.compile(r"^wa-[0-9]{8}T[0-9]{6}Z\.json$")
UUID = re.compile(r"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$")
SENDER = re.compile(r"^([a-z0-9._%+-]+)?@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$")
LABEL_BAD = re.compile(r'[\x00-\x1f\x7f"\\]')


def utcnow():
    return datetime.now(timezone.utc)


def write_atomic(path, data, mode):
    d = os.path.dirname(path)
    os.makedirs(d, exist_ok=True)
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


def read_json(path, default):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except FileNotFoundError:
        return default


def short(value, limit):
    return value[:limit] if isinstance(value, str) else ""


def load_sources():
    """Chats and projects from sources.json; anything malformed is skipped."""
    raw = read_json(SOURCES, {})
    raw = raw if isinstance(raw, dict) else {}
    wa = raw.get("whatsapp") if isinstance(raw.get("whatsapp"), dict) else {}
    projects = {}
    for key, value in (raw.get("projects") or {}).items():
        if UUID.match(str(key)) and isinstance(value, dict) and short(value.get("name"), 120).strip():
            projects[str(key).upper()] = {
                "name": short(value.get("name"), 120),
                "node": short(value.get("node"), 64),
                "about": short(value.get("about"), ABOUT_LIMIT),
                "mail": mail_of(value.get("mail")),
            }
    chats = []
    for chat in wa.get("chats") or []:
        if not isinstance(chat, dict) or not isinstance(chat.get("id"), str) or not chat["id"]:
            continue
        project = str(chat.get("project") or "").upper()
        if project in projects:
            chats.append({"id": chat["id"], "name": short(chat.get("name"), 120), "project": project})
    session = wa.get("session") if isinstance(wa.get("session"), str) and wa.get("session") else "default"
    return session, chats, projects


def mail_of(value):
    """Senders and labels of a project, with the same rules as the apps."""
    value = value if isinstance(value, dict) else {}
    senders, labels = [], []
    for s in value.get("senders") or []:
        s = s.strip().lower() if isinstance(s, str) else ""
        if SENDER.match(s) and s not in senders:
            senders.append(s)
    for label in value.get("labels") or []:
        label = label.strip() if isinstance(label, str) else ""
        if label and len(label) <= 100 and not LABEL_BAD.search(label) and label not in labels:
            labels.append(label)
    return {"senders": senders[:50], "labels": labels[:20]}


def export_mail(projects):
    """Projects with mail settings, for the office (group-readable, without the chats)."""
    out = {p: {"name": v["name"], "node": v["node"], "about": v["about"], "mail": v["mail"]}
           for p, v in projects.items() if v["mail"]["senders"] or v["mail"]["labels"]}
    try:
        write_atomic(MAIL_SOURCES, {"v": 1, "at": utcnow().isoformat(), "projects": out}, 0o640)
    except OSError as e:
        print(f"mail-sources: {type(e).__name__}: {e}", file=sys.stderr)


def batch_projects(projects, used):
    return {p: {k: projects[p][k] for k in ("name", "node", "about")} for p in used}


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
        "chat": chat["name"],
        "project": chat["project"],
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


def prune_inbox():
    """Batches older than KEEP_DAYS go away (the proposals stay in the work log)."""
    limit = time.time() - KEEP_DAYS * 86400
    try:
        names = os.listdir(INBOX)
    except FileNotFoundError:
        return
    for name in names:
        path = os.path.join(INBOX, name)
        if BATCH.match(name) and os.path.getmtime(path) < limit:
            try:
                os.unlink(path)
            except OSError:
                pass


def cmd_fetch():
    os.makedirs(STATE_DIR, mode=0o700, exist_ok=True)
    lock = open(os.path.join(STATE_DIR, "whatsapp.lock"), "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return 0
    session, chats, projects = load_sources()
    export_mail(projects)
    since = int(time.time() - BACKFILL_HOURS * 3600)
    cursor = read_json(CURSOR, {})
    status = {"at": utcnow().isoformat(), "version": VERSION, "ok": True, "chats": len(chats),
              "messages": 0, "batch": None, "errors": []}
    if not chats:
        write_atomic(STATUS, status, 0o640)
        prune_inbox()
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
            status["errors"].append(f"{chat['name'] or chat['id']}: {type(e).__name__}: {e}")
            continue
        messages.extend(got)
        new_cursor[chat["id"]] = cur
    if messages:
        messages.sort(key=lambda x: (x["ts"], x["chat_id"], x["id"] or ""))
        used = sorted({m["project"] for m in messages})
        name = "wa-" + utcnow().strftime("%Y%m%dT%H%M%SZ") + ".json"
        write_atomic(os.path.join(INBOX, name), {
            "source": "whatsapp", "session": session, "fetched_at": utcnow().isoformat(),
            "projects": batch_projects(projects, used), "messages": messages}, 0o640)
        status["batch"] = name
    write_atomic(CURSOR, new_cursor, 0o600)
    status["messages"] = len(messages)
    status["ok"] = not status["errors"]
    write_atomic(STATUS, status, 0o640)
    prune_inbox()
    for err in status["errors"]:
        print(err, file=sys.stderr)
    return 0 if status["ok"] else 1


def cmd_sessions():
    base, key = waha_endpoint()
    sessions = api(base, key, "/api/sessions", {"all": "true"})
    print(json.dumps({"sessions": [{"name": s.get("name") or "", "status": s.get("status") or ""}
                                   for s in sessions if isinstance(s, dict)]}, ensure_ascii=False))
    return 0


def cmd_list_chats(n):
    session, _, _ = load_sources()
    base, key = waha_endpoint()
    chats = api(base, key, f"/api/{urllib.parse.quote(session)}/chats", {
        "limit": n, "sortBy": "conversationTimestamp", "sortOrder": "desc"})
    out = []
    for c in chats:
        cid = c.get("id") if isinstance(c.get("id"), str) else (c.get("id") or {}).get("_serialized", "")
        if not cid:
            continue
        out.append({"id": cid, "kind": "group" if cid.endswith("@g.us") else "contact",
                    "name": short(c.get("name"), 120)})
    print(json.dumps({"session": session, "chats": out}, ensure_ascii=False))
    return 0


def main(argv):
    try:
        if len(argv) >= 2 and argv[1] == "fetch":
            return cmd_fetch()
        if len(argv) >= 2 and argv[1] == "sessions":
            return cmd_sessions()
        if len(argv) >= 2 and argv[1] == "list-chats":
            return cmd_list_chats(max(1, min(int(argv[2]) if len(argv) > 2 else 200, 1000)))
        if len(argv) >= 2 and argv[1] == "export-mail":
            export_mail(load_sources()[2])
            return 0
        if len(argv) >= 2 and argv[1] == "version":
            print(VERSION)
            return 0
    except Exception as e:  # noqa: BLE001 - the apps show the message
        print(f"argos-office-fetch: {type(e).__name__}: {e}", file=sys.stderr)
        return 1
    print(__doc__, file=sys.stderr)
    return 64


if __name__ == "__main__":
    sys.exit(main(sys.argv))

"""#
}
