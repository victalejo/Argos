//
//  OfficeFetchScript.swift
//  ArgosCore
//
//  `argos-office-fetch`: lee de WAHA los mensajes nuevos de los chats que escucha la oficina
//  (Argos 3.0, fase 2) y los deja como lote en la bandeja de entrada de la oficina; desde la
//  fase 4 también envía la respuesta de una tarea hecha (`reply`, lo pide la app) y, con una
//  política `trust.reply` firmada por un dispositivo registrado aquí, el acuse de recibo y las
//  respuestas de ese chat sin preguntar (`auto`, por cron). Las respuestas a un correo no las
//  envía: las valida y las deja en la cola de la oficina (`outbox/`), que las envía desde el
//  buzón donde llegó (`argos-office-gmail send`). Corre en el central con el usuario del servidor que llega al contenedor de WAHA (grupo docker),
//  nunca con el de la oficina, que solo puede leer la bandeja. La clave de WAHA se lee del
//  contenedor en cada ronda: no se guarda, no se imprime y no pasa por la línea de comandos.
//  Es Python (como la prueba de concepto, que validó el cursor contra WAHA real) porque
//  habla HTTP y JSON; solo usa la biblioteca estándar.
//

import Foundation

enum OfficeFetchScript {

    /// Súbela con CADA cambio de `source`: la instalación no reescribe la misma versión.
    static let version = "argos-office-fetch 6"
    static let installedRelativePath = ".config/argos/office/bin/argos-office-fetch"

    static let source: String = #"""
#!/usr/bin/env python3
# argos-office-fetch 6
"""Argos office: WhatsApp intake from WAHA and task replies (Argos 3.0).

Runs as the server user that can reach the WAHA container (docker group), never as the
office user. Reads the WAHA API key from the container on each run and never prints, logs
or stores it.

  argos-office-fetch fetch            one round (cron, every 20 minutes)
  argos-office-fetch sessions         WAHA sessions and their state (JSON)
  argos-office-fetch list-chats [N]   id, kind and name of the N most recent chats (JSON, no content)
  argos-office-fetch export-mail      only refresh the mail sources for the office (see below)
  argos-office-fetch reply <task>     send the reply of a done task, or queue it for the office
                                      if it came by mail (stdin: {"draft", "text", "device"});
                                      prints one ARGOS_WORK_REPLY_* line
  argos-office-fetch auto             what the trust.reply policies send without asking (cron,
                                      every 5 minutes); prints ARGOS_OFFICE_AUTO <policies>
                                      <acks> <replies> <failed>
  argos-office-fetch status           the office for the apps (JSON): pause, WhatsApp intake and
                                      the last pass of each office post
  argos-office-fetch pause [device]   pause the office; prints ARGOS_OFFICE_PAUSED
  argos-office-fetch resume           resume it; prints ARGOS_OFFICE_RESUMED

Pause: $(dirname ARGOS_OFFICE_INBOX)/paused. While it exists the office posts (they run as the
office user) neither read mail, propose, draft nor send, and nothing goes out from here either
(auto and reply); the WhatsApp intake keeps reading so nothing is lost. The posts copy their
last status to $(dirname ARGOS_OFFICE_INBOX)/status/, which this user can read.

Replies (asked by the apps over SSH): the destination is the chat and message the task came
from, read from this user's copy of the work log, never from the app or the draft, and only
if that chat is still one the task's project listens to. The draft must be the current one
of its reply cycle (same rules as the apps), each draft is sent at most once (a marker in
state/replies/), and the sent text is recorded as reply.sent with argos-work.

Mail replies (tasks whose source is gmail): this user has no mailbox, so after the same checks
(and that the task's project still reads mail) the reply goes as an order to
$(dirname ARGOS_OFFICE_INBOX)/outbox/<order>.json: the mailbox it came to, the message it
answers, the thread and the text. Only this user can write there and the office group can
read it; the office sends each order once, only to the sender of that message and with the
owner's Gmail signature, and records reply.sent (or reply.failed). The order is recorded
here as reply.queued. Orders older than 3 days are removed.

Policies (trust.reply, policy.set events signed by a device of the owner): only those whose
signature verifies with a key in ~/.config/argos/work/keys/ of THIS user (each device puts
its key there over its own SSH connection; neither the hub nor the office user can write
it), and not removed (policy.removed). For each chat and project the newest one counts:
  ack   its fixed text goes once (marker in state/acks/) to the chat of each task created
        from that chat after the policy and in the last 12 hours, while not done or dropped;
        recorded as reply.acked.
  auto  the current draft of each done task from that chat, written after the policy and in
        the last 12 hours, goes as is with the same checks as reply; recorded as reply.sent
        with "auto": <policy>.
The chat must still be one the task's project listens to. At most 10 messages per run and 3
tries per message; an event the log could not take is kept in state/unrecorded and retried.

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

import base64
import fcntl
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone

VERSION = "argos-office-fetch 6"
BASE = os.path.expanduser("~/.config/argos/office")
SOURCES = os.path.join(BASE, "sources.json")
STATE_DIR = os.path.join(BASE, "state")
CURSOR = os.path.join(STATE_DIR, "whatsapp-cursor.json")
INBOX = os.environ.get("ARGOS_OFFICE_INBOX", "/srv/argos-office/inbox")
STATUS = os.path.join(os.path.dirname(INBOX), "whatsapp-status.json")
MAIL_SOURCES = os.path.join(os.path.dirname(INBOX), "mail-sources.json")
OUTBOX = os.path.join(os.path.dirname(INBOX), "outbox")
PAUSED = os.path.join(os.path.dirname(INBOX), "paused")
STATUS_DIR = os.path.join(os.path.dirname(INBOX), "status")
STATUS_RE = re.compile(r"^([a-z][a-z-]{0,30})-status\.json$")
CONTAINER = os.environ.get("ARGOS_OFFICE_WAHA_CONTAINER", "waha")
WAHA_PORT = os.environ.get("ARGOS_OFFICE_WAHA_PORT", "3000")
WORK = os.path.expanduser("~/.config/argos/bin/argos-work")
EVENTS = os.path.expanduser("~/.config/argos/work/events")
SENT = os.path.join(STATE_DIR, "replies")
ACKS = os.path.join(STATE_DIR, "acks")
TRIES = os.path.join(STATE_DIR, "auto-tries.json")
UNRECORDED = os.path.join(STATE_DIR, "unrecorded")
KEYS = os.path.expanduser("~/.config/argos/work/keys")
REPLY_LIMIT = 4000
ACK_LIMIT = 500
AUTO_HOURS = 12
AUTO_MAX = 10
AUTO_TRIES = 3
KEY_RE = re.compile(r"^[0-9a-f]{16}$")
SIG_RE = re.compile(r"^p256:([0-9a-f]{16}):([A-Za-z0-9+/=]{16,400})$")
ULID_RE = re.compile(r"^[0-9A-HJKMNP-TV-Z]{26}$")
MONTH_RE = re.compile(r"^[0-9]{4}-[01][0-9]$")
TS_RE = re.compile(r"^([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?:\.([0-9]{1,9}))?Z$")
CROCKFORD = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
PAGE = 100
MAX_PAGES = 20
TEXT_LIMIT = 4000
ABOUT_LIMIT = 2000
BACKFILL_HOURS = 24
KEEP_DAYS = 7
OUTBOX_KEEP_DAYS = 3
BATCH = re.compile(r"^wa-[0-9]{8}T[0-9]{6}Z\.json$")
UUID = re.compile(r"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$")
SENDER = re.compile(r"^([a-z0-9._%+-]+)?@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$")
LABEL_BAD = re.compile(r'[\x00-\x1f\x7f"\\]')
GMAIL_ID = re.compile(r"^[A-Za-z0-9_-]{6,128}$")
ADDRESS = re.compile(r"^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$")
ORDER = re.compile(r"^[0-9A-HJKMNP-TV-Z]{26}\.json$")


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
    return f"http://{ip}:{WAHA_PORT}", key


def api(base, key, path, params=None, body=None, timeout=30):
    url = base + path + ("?" + urllib.parse.urlencode(params) if params else "")
    headers = {"X-Api-Key": key, "Accept": "application/json"}
    data = None
    if body is not None:
        data = json.dumps(body).encode("utf-8")
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers, method="POST" if body is not None else "GET")
    with urllib.request.urlopen(req, timeout=timeout) as r:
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
    """Batches older than KEEP_DAYS go away (the proposals stay in the work log), and mail
    orders older than OUTBOX_KEEP_DAYS (the office no longer sends them)."""
    for folder, pattern, days in ((INBOX, BATCH, KEEP_DAYS), (OUTBOX, ORDER, OUTBOX_KEEP_DAYS)):
        limit = time.time() - days * 86400
        try:
            names = os.listdir(folder)
        except FileNotFoundError:
            continue
        for name in names:
            path = os.path.join(folder, name)
            try:
                if pattern.match(name) and os.path.getmtime(path) < limit:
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


# --- Replies ---------------------------------------------------------------------------

class Refused(Exception):
    """A reply that must not go out; the code is for the apps."""


def ts_ms(ts):
    m = TS_RE.match(ts) if isinstance(ts, str) else None
    if not m:
        return None
    whole = datetime.strptime(m.group(1), "%Y-%m-%dT%H:%M:%S").replace(tzinfo=timezone.utc)
    return int(whole.timestamp()) * 1000 + int((m.group(2) or "0")[:3].ljust(3, "0"))


def is_text(value, limit):
    return (isinstance(value, str) and value.strip() != "" and len(value) <= limit
            and not any((ord(c) < 32 and c not in "\n\t") or ord(c) == 127 for c in value))


def read_events(needle=None):
    """Events of this user's work log (only the files that contain needle, if given), in fold
    order (ts, id)."""
    out = []
    try:
        months = sorted(os.listdir(EVENTS))
    except FileNotFoundError:
        return out
    for month in months:
        folder = os.path.join(EVENTS, month)
        if not MONTH_RE.match(month) or not os.path.isdir(folder):
            continue
        for name in os.listdir(folder):
            if not name.endswith(".json"):
                continue
            try:
                with open(os.path.join(folder, name), encoding="utf-8") as f:
                    raw = f.read(70000)
            except (OSError, ValueError):
                continue
            if needle is not None and needle not in raw:
                continue
            try:
                e = json.loads(raw)
            except ValueError:
                continue
            if (isinstance(e, dict) and isinstance(e.get("task"), str) and isinstance(e.get("kind"), str)
                    and isinstance(e.get("id"), str) and ts_ms(e.get("ts")) is not None):
                out.append(e)
    out.sort(key=lambda e: (ts_ms(e["ts"]), e["id"]))
    return out


def task_events(task):
    """Events of one task from this user's work log, in fold order (ts, id)."""
    return [e for e in read_events(task) if e["task"] == task]


def fold_task(events):
    """State, project, source and reply cycle of a task, with the rules of the apps."""
    task = {"created": False, "created_ms": None, "acked": False, "state": "pending", "project": None, "source": None,
            "proposal_account": None}
    reply = {"status": None, "draft": None, "draft_ms": None, "texts": {}}
    for e in events:
        d = e.get("data") if isinstance(e.get("data"), dict) else {}
        k = e["kind"]
        if k in ("task.created", "task.updated"):
            if k == "task.created" and not task["created"]:
                task["created"] = True
                task["created_ms"] = ts_ms(e["ts"])
            if isinstance(d.get("state"), str):
                task["state"] = d["state"]
            if "project" in d:
                p = d["project"]
                if p is None:
                    task["project"] = None
                elif isinstance(p, dict) and isinstance(p.get("id"), str) and UUID.match(p["id"]):
                    task["project"] = p["id"].upper()
            if "source" in d:
                s = d["source"]
                if s is None:
                    task["source"] = None
                elif isinstance(s, dict) and isinstance(s.get("kind"), str):
                    task["source"] = s
        elif k == "reply.requested":
            reply["status"] = "requested"
        elif k == "reply.drafted":
            if is_text(d.get("text"), REPLY_LIMIT) and reply["status"] in (None, "requested", "drafted", "failed"):
                reply["status"] = "drafted"
                reply["draft"] = e["id"]
                reply["draft_ms"] = ts_ms(e["ts"])
                reply["texts"][e["id"]] = d["text"]
        elif k == "reply.dismissed":
            if reply["status"] in (None, "requested", "drafted", "failed"):
                reply["status"] = "dismissed"
        elif k == "reply.queued":
            if is_text(d.get("text"), REPLY_LIMIT):
                reply["status"] = "queued"
        elif k == "reply.failed":
            if reply["status"] == "queued":
                reply["status"] = "failed"
        elif k == "reply.sent":
            if is_text(d.get("text"), REPLY_LIMIT):
                reply["status"] = "sent"
        elif k == "reply.acked":
            task["acked"] = True
        elif k == "proposal.created":
            # Same id as the task: the mailbox of a task accepted by an app that drops it.
            s = d.get("source") if isinstance(d.get("source"), dict) else {}
            if isinstance(s.get("account"), str):
                task["proposal_account"] = s["account"]
    return task, reply


def chat_of(source):
    """The chat a task came from: chat_id or, for older tasks, the one inside the message id."""
    chat = source.get("chat_id")
    if isinstance(chat, str) and chat:
        return chat
    ref = source.get("ref")
    parts = ref.split("_") if isinstance(ref, str) else []
    return parts[1] if len(parts) >= 3 and parts[0] in ("true", "false") else ""


def new_ulid(ms):
    t, x = "", ms
    for _ in range(10):
        t = CROCKFORD[x % 32] + t
        x //= 32
    r, rest = int.from_bytes(os.urandom(10), "big"), ""
    for _ in range(16):
        rest = CROCKFORD[r % 32] + rest
        r //= 32
    return t + rest


def message_id(result):
    """Id of the sent message in WAHA's answer (string or object, depending on the engine)."""
    value = result.get("id") if isinstance(result, dict) else None
    if isinstance(value, dict):
        value = value.get("_serialized") or value.get("id")
    if not isinstance(value, str) and isinstance(result, dict) and isinstance(result.get("key"), dict):
        value = result["key"].get("id")
    value = value if isinstance(value, str) else ""
    return value if 0 < len(value) <= 256 and all(32 < ord(c) < 127 for c in value) else ""


def sync_quietly(wait):
    try:
        p = subprocess.Popen(["sh", WORK, "sync"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                             start_new_session=not wait)
        if wait:  # the app gives up on the answer after 45 s; TERM lets argos-work free its locks
            try:
                p.wait(timeout=15)
            except subprocess.TimeoutExpired:
                p.terminate()
    except OSError:
        pass


def cmd_reply(task):
    if not ULID_RE.match(task):
        raise Refused("bad-task")
    if os.path.exists(PAUSED):
        raise Refused("paused")
    try:
        req = json.loads(sys.stdin.read(65536) or "{}")
    except ValueError:
        raise Refused("bad-request")
    req = req if isinstance(req, dict) else {}
    draft, text = req.get("draft"), req.get("text")
    device = req.get("device") if isinstance(req.get("device"), str) else ""
    if not isinstance(draft, str) or not ULID_RE.match(draft):
        raise Refused("unknown-draft")
    text = text.strip() if isinstance(text, str) else ""
    if not is_text(text, REPLY_LIMIT):
        raise Refused("bad-text")
    os.makedirs(SENT, mode=0o700, exist_ok=True)
    lock = open(os.path.join(STATE_DIR, "reply.lock"), "w")
    fcntl.flock(lock, fcntl.LOCK_EX)
    t, r = fold_task(task_events(task))
    if not t["created"] or t["state"] != "done" or r["draft"] != draft:
        sync_quietly(True)  # what the app wrote may not have come down yet
        t, r = fold_task(task_events(task))
    if not t["created"]:
        raise Refused("unknown-task")
    if t["state"] != "done":
        raise Refused("not-done")
    if r["status"] == "sent":
        raise Refused("already-sent")
    if r["status"] == "queued":
        raise Refused("already-queued")
    if r["status"] == "dismissed":
        raise Refused("dismissed")
    if draft not in r["texts"]:
        raise Refused("unknown-draft")
    if r["draft"] != draft or r["status"] not in ("drafted", "failed"):
        raise Refused("stale-draft")
    source = t["source"] or {}
    if source.get("kind") == "gmail":
        return queue_mail(task, t, draft, text, text != r["texts"][draft].strip(), device, source)
    if source.get("kind") != "whatsapp":
        raise Refused("no-channel")
    chat = chat_of(source)
    session, chats, _ = load_sources()
    if not chat or not any(c["id"] == chat and c["project"] == t["project"] for c in chats):
        raise Refused("chat-not-listened")
    try:
        sent = send_once(os.path.join(SENT, draft), session, chat, source, text)
    except Refused:
        raise
    except Exception as e:  # noqa: BLE001 - not sent: it can be retried
        print(f"ARGOS_WORK_REPLY_FAILED {failure(e)}")
        return 1
    data = {"channel": "whatsapp", "draft": draft, "text": text, "edited": text != r["texts"][draft].strip()}
    if sent:
        data["message"] = sent
    if device and len(device) <= 128 and all(32 < ord(c) < 127 for c in device):
        data["device"] = device
    # Already sent: if the log cannot take it now, the app records the same event.
    line, _ = record(task, "reply.sent", data)
    sync_quietly(False)
    print("ARGOS_WORK_REPLY_SENT " + line)
    return 0


def queue_mail(task, t, draft, text, edited, device, source):
    """Leaves the reply to a mail as an order for the office (see Mail replies) and records
    reply.queued. Everything in the order comes from the log and the sources, not the app."""
    _, _, projects = load_sources()
    mail = (projects.get(t["project"] or "") or {}).get("mail") or {}
    if not (mail.get("senders") or mail.get("labels")):
        raise Refused("mail-not-listened")
    ref, thread = source.get("ref"), source.get("chat_id")
    message = ref[3:] if isinstance(ref, str) and ref.startswith("gm:") else ""
    thread = thread[3:] if isinstance(thread, str) and thread.startswith("gm:") else ""
    account = source.get("account") if isinstance(source.get("account"), str) else t["proposal_account"]
    account = account.strip().lower() if isinstance(account, str) else ""
    if not GMAIL_ID.match(message) or not ADDRESS.match(account):
        raise Refused("no-mailbox")
    order = new_ulid(int(time.time() * 1000))
    # Group-readable for the office. The folder inherits the group and setgid of its parent;
    # a chmod here would drop setgid (this user is not in the office group), so set the umask.
    old_umask = os.umask(0o027)
    try:
        os.makedirs(OUTBOX, mode=0o750, exist_ok=True)
    finally:
        os.umask(old_umask)
    write_atomic(os.path.join(OUTBOX, order + ".json"), {
        "v": 1, "order": order, "task": task, "draft": draft, "project": t["project"], "account": account,
        "message": message, "thread": thread if GMAIL_ID.match(thread) else "", "text": text,
        "at": utcnow().strftime("%Y-%m-%dT%H:%M:%SZ")}, 0o640)
    prune_inbox()
    data = {"channel": "gmail", "draft": draft, "text": text, "edited": edited, "order": order}
    if device and len(device) <= 128 and all(32 < ord(c) < 127 for c in device):
        data["device"] = device
    # Already queued: if the log cannot take it now, the app records the same event.
    line, _ = record(task, "reply.queued", data)
    sync_quietly(False)
    print("ARGOS_WORK_REPLY_QUEUED " + line)
    return 0


def failure(e):
    return f"HTTP {e.code}" if isinstance(e, urllib.error.HTTPError) else type(e).__name__


def send_once(marker, session, chat, source, text):
    """Sends text to the chat, quoting the task's message when it is from that chat, unless the
    marker exists: each draft or acknowledgment goes at most once. Returns WAHA's message id
    ("" if unknown). If the send fails, the marker goes so it can be retried."""
    try:
        fd = os.open(marker, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    except FileExistsError:
        raise Refused("already-sent")
    body = {"session": session, "chatId": chat, "text": text}
    ref = source.get("ref")
    if isinstance(ref, str) and re.match(r"^(true|false)_", ref) and chat_of({"ref": ref}) == chat:
        body["reply_to"] = ref
    try:
        base, key = waha_endpoint()
        sent = message_id(api(base, key, "/api/sendText", body=body, timeout=15))
    except BaseException:
        os.close(fd)
        os.unlink(marker)
        raise
    os.write(fd, (sent or "?").encode())
    os.close(fd)
    return sent


def append_lines(text):
    try:
        r = subprocess.run(["sh", WORK, "append"], input=text, text=True, capture_output=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return False
    m = re.search(r"^ARGOS_WORK_APPENDED [0-9]+ [0-9]+ ([0-9]+)$", r.stdout, re.M)
    return bool(m) and m.group(1) == "0"


def record(task, kind, data):
    """Appends one event by this script to the work log. Returns its line and whether the log
    took it."""
    ms = int(time.time() * 1000)
    eid = new_ulid(ms)
    ts = time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(ms // 1000)) + ".%03dZ" % (ms % 1000)
    event = {"v": 1, "id": eid, "ts": ts, "task": task, "kind": kind,
             "by": {"kind": "script", "id": "argos-office-fetch"}, "data": data}
    line = time.strftime("%Y-%m", time.gmtime(ms // 1000)) + "/" + eid + " " + json.dumps(
        event, ensure_ascii=False, separators=(",", ":"), sort_keys=True)
    return line, append_lines(line + "\n")


def verified(payload, key, signature):
    """ECDSA P-256 + SHA-256 signature of a device registered with this user (openssl)."""
    pem = os.path.join(KEYS, key + ".pem")
    if not os.path.isfile(pem):
        return False
    with tempfile.TemporaryDirectory() as d:
        for name, content in (("p", payload), ("s", signature)):
            with open(os.path.join(d, name), "wb") as f:
                f.write(content)
        try:
            r = subprocess.run(["openssl", "dgst", "-sha256", "-verify", pem, "-signature", os.path.join(d, "s"),
                                os.path.join(d, "p")], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=20)
        except (OSError, subprocess.SubprocessError):
            return False
    return r.returncode == 0 and b"Verified OK" in r.stdout


def iso_ms(text):
    try:
        whole = datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
    except (TypeError, ValueError):
        return None
    return int(whole.timestamp()) * 1000


def reply_policies(events):
    """The trust.reply policies in force, by (project, chat): signed by a device registered with
    this user, not removed, the newest one (same choice as the apps)."""
    found, removed = {}, set()
    for e in events:
        d = e.get("data") if isinstance(e.get("data"), dict) else {}
        if e["kind"] == "policy.removed" and isinstance(d.get("policy"), str):
            removed.add(d["policy"])
        if e["kind"] != "policy.set" or d.get("type") != "trust.reply" or not isinstance(d.get("body"), str):
            continue
        try:
            raw = base64.b64decode(d["body"], validate=True)
            body = json.loads(raw.decode("utf-8")) if len(raw) <= 16384 else None
        except ValueError:
            continue
        if not isinstance(body, dict):
            continue
        pid, chat, ack, key = body.get("policy"), body.get("chat"), body.get("ack"), body.get("key")
        created = iso_ms(body.get("created"))
        sig = SIG_RE.match(e.get("sig") if isinstance(e.get("sig"), str) else "")
        if (body.get("v") != 1 or body.get("type") != "trust.reply" or not isinstance(pid, str)
                or not ULID_RE.match(pid) or d.get("policy") != pid or e["task"] != pid or pid in found
                or not UUID.match(str(body.get("project", ""))) or body.get("source") != "whatsapp"
                or not isinstance(chat, str) or not 0 < len(chat) <= 256 or not isinstance(body.get("auto"), bool)
                or not isinstance(ack, str) or (ack != "" and not is_text(ack, ACK_LIMIT))
                or (not body["auto"] and ack == "") or created is None
                or not isinstance(key, str) or not KEY_RE.match(key) or not sig or sig.group(1) != key):
            continue
        try:
            signature = base64.b64decode(sig.group(2), validate=True)
        except ValueError:
            continue
        if verified(raw, key, signature):
            found[pid] = {"id": pid, "project": body["project"].upper(), "chat": chat, "auto": body["auto"],
                          "ack": ack.strip(), "created": created}
    best = {}
    for p in found.values():
        k = (p["project"], p["chat"])
        if p["id"] not in removed and (k not in best or (p["created"], p["id"]) > (best[k]["created"], best[k]["id"])):
            best[k] = p
    return best


def cmd_auto():
    if os.path.exists(PAUSED):
        print("ARGOS_OFFICE_AUTO_PAUSED")
        return 0
    os.makedirs(SENT, mode=0o700, exist_ok=True)
    os.makedirs(ACKS, mode=0o700, exist_ok=True)
    lock = open(os.path.join(STATE_DIR, "reply.lock"), "w")
    fcntl.flock(lock, fcntl.LOCK_EX)
    try:
        with open(UNRECORDED, encoding="utf-8") as f:
            pending = f.read()
    except FileNotFoundError:
        pending = ""
    if pending and append_lines(pending):
        os.unlink(UNRECORDED)
    events = read_events()
    policies = reply_policies(events)
    acks = replies = failed = 0
    if not policies:
        print(f"ARGOS_OFFICE_AUTO 0 {acks} {replies} {failed}")
        return 0
    session, chats, _ = load_sources()
    listened = {(c["project"], c["id"]) for c in chats}
    tries = read_json(TRIES, {})
    tries = tries if isinstance(tries, dict) else {}
    horizon = int(time.time() * 1000) - AUTO_HOURS * 3600 * 1000
    by_task = {}
    for e in events:
        by_task.setdefault(e["task"], []).append(e)
    jobs = []
    for task in sorted(by_task):
        if not ULID_RE.match(task):
            continue
        t, r = fold_task(by_task[task])
        source = t["source"] or {}
        chat = chat_of(source) if t["created"] and source.get("kind") == "whatsapp" else ""
        p = policies.get((t["project"], chat))
        if not p or (t["project"], chat) not in listened:
            continue
        since = max(p["created"], horizon)
        if (p["ack"] and not t["acked"] and (t["created_ms"] or 0) >= since
                and t["state"] not in ("done", "dropped") and r["status"] != "sent"):
            jobs.append(("ack:" + task, task, "reply.acked", os.path.join(ACKS, task), p["ack"],
                         {"channel": "whatsapp", "text": p["ack"], "policy": p["id"]}, source, chat))
        if (p["auto"] and t["state"] == "done" and r["status"] == "drafted" and r["draft"] in r["texts"]
                and (r["draft_ms"] or 0) >= since):
            text = r["texts"][r["draft"]].strip()
            jobs.append((r["draft"], task, "reply.sent", os.path.join(SENT, r["draft"]), text,
                         {"channel": "whatsapp", "draft": r["draft"], "text": text, "edited": False, "auto": p["id"]},
                         source, chat))
    for key, task, kind, marker, text, data, source, chat in jobs:
        if acks + replies + failed >= AUTO_MAX:
            break
        if tries.get(key, 0) >= AUTO_TRIES or os.path.exists(marker):
            continue
        try:
            sent = send_once(marker, session, chat, source, text)
        except Refused:
            continue
        except Exception:  # noqa: BLE001 - not sent: retried on the next run, up to AUTO_TRIES
            tries[key] = tries.get(key, 0) + 1
            failed += 1
            continue
        if sent:
            data["message"] = sent
        line, ok = record(task, kind, data)
        if not ok:
            with open(UNRECORDED, "a", encoding="utf-8") as f:
                f.write(line + "\n")
        if kind == "reply.acked":
            acks += 1
        else:
            replies += 1
    if failed:
        write_atomic(TRIES, dict(list(tries.items())[-500:]), 0o600)
    if acks or replies:
        sync_quietly(False)
    print(f"ARGOS_OFFICE_AUTO {len(policies)} {acks} {replies} {failed}")
    return 0


def small_json(path, limit=16384):
    """A small JSON object from a file, or None (missing, too big or not an object)."""
    try:
        if os.path.getsize(path) > limit:
            return None
        with open(path, encoding="utf-8") as f:
            value = json.load(f)
    except (OSError, ValueError):
        return None
    return value if isinstance(value, dict) else None


def text_or_none(value, limit):
    return short(value, limit) if isinstance(value, str) else None


def cmd_status():
    out = {"version": VERSION, "now": int(time.time()), "paused": None, "whatsapp": None,
           "status_dir": os.path.isdir(STATUS_DIR) and os.access(STATUS_DIR, os.R_OK | os.X_OK), "posts": {}}
    p = small_json(PAUSED, 4096) if os.path.exists(PAUSED) else None
    if os.path.exists(PAUSED):
        p = p or {}
        out["paused"] = {"at": text_or_none(p.get("at"), 40), "device": text_or_none(p.get("device"), 128)}
    w = small_json(STATUS)
    if w is not None:
        errors = w.get("errors") if isinstance(w.get("errors"), list) else []
        out["whatsapp"] = {"at": text_or_none(w.get("at"), 40), "ok": w.get("ok") is True,
                           "chats": w.get("chats") if isinstance(w.get("chats"), int) else 0,
                           "messages": w.get("messages") if isinstance(w.get("messages"), int) else 0,
                           "errors": [short(e, 300) for e in errors[:5] if isinstance(e, str)]}
    if out["status_dir"]:
        for name in sorted(os.listdir(STATUS_DIR))[:40]:
            m = STATUS_RE.match(name)
            v = small_json(os.path.join(STATUS_DIR, name)) if m else None
            if v is not None:
                out["posts"][m.group(1)] = {"at": text_or_none(v.get("at"), 40), "state": text_or_none(v.get("state"), 40),
                                            "message": text_or_none(v.get("message"), 500)}
    print(json.dumps(out, ensure_ascii=False))
    return 0


def cmd_pause(device):
    if device and not (len(device) <= 128 and all(32 < ord(c) < 127 for c in device)):
        device = ""
    write_atomic(PAUSED, {"at": utcnow().isoformat(), "device": device}, 0o640)
    print("ARGOS_OFFICE_PAUSED")
    return 0


def cmd_resume():
    try:
        os.unlink(PAUSED)
    except FileNotFoundError:
        pass
    print("ARGOS_OFFICE_RESUMED")
    return 0


def main(argv):
    try:
        if len(argv) >= 3 and argv[1] == "reply":
            try:
                return cmd_reply(argv[2])
            except Refused as e:
                print(f"ARGOS_WORK_REPLY_REFUSED {e}")
                return 1
            except Exception as e:  # noqa: BLE001 - the apps wait for one ARGOS_WORK_REPLY_ line
                print(f"ARGOS_WORK_REPLY_FAILED {type(e).__name__}")
                return 1
        if len(argv) >= 2 and argv[1] == "fetch":
            return cmd_fetch()
        if len(argv) >= 2 and argv[1] == "auto":
            return cmd_auto()
        if len(argv) >= 2 and argv[1] == "sessions":
            return cmd_sessions()
        if len(argv) >= 2 and argv[1] == "list-chats":
            return cmd_list_chats(max(1, min(int(argv[2]) if len(argv) > 2 else 200, 1000)))
        if len(argv) >= 2 and argv[1] == "export-mail":
            export_mail(load_sources()[2])
            return 0
        if len(argv) >= 2 and argv[1] == "status":
            return cmd_status()
        if len(argv) >= 2 and argv[1] == "pause":
            return cmd_pause(argv[2] if len(argv) > 2 else "")
        if len(argv) >= 2 and argv[1] == "resume":
            return cmd_resume()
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
