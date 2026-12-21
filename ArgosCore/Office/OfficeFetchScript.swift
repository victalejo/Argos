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
    static let version = "argos-office-fetch 10"
    static let installedRelativePath = ".config/argos/office/bin/argos-office-fetch"

    static let source: String = #"""
#!/usr/bin/env python3
# argos-office-fetch 10
"""Argos office: WhatsApp intake from WAHA and task replies (Argos 3.0).

Runs as the server user that can reach the WAHA container (docker group), never as the
office user. Reads the WAHA API key from the container on each run and never prints, logs
or stores it.

  argos-office-fetch fetch            one round (cron, every 20 minutes)
  argos-office-fetch sessions         WAHA sessions and their state (JSON)
  argos-office-fetch list-chats [N]   id, kind and name of the N most recent chats (JSON, no content)
  argos-office-fetch export-mail      only refresh the mail and meeting sources for the office (see below)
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
  argos-office-fetch notify           the owner's notices (cron, every 5 minutes); prints
                                      ARGOS_OFFICE_NOTIFY <policy 0|1> <items> <summary 0|1> <failed>
  argos-office-fetch notify-test      a test message to the notices chat; prints
                                      ARGOS_OFFICE_NOTIFY_TEST ok|none|failed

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

Notices (trust.notify, policy.set signed like trust.reply; the newest one not removed counts):
the owner's own chat (a person, never a group), fixed in the signed policy. One message per run
groups what is new since the policy and in the last 24 hours, each item once (a marker in
state/notices/): replies waiting for approval (not those a trust.reply policy sends alone),
blocked tasks, secrets an agent asked for (vault.requested, reported by each node's argos-work)
and office trouble (vault locked, mail login expired, a post failing 3 passes in a row). With
"summary": true, also a summary at 8:00 and 19:00 (Colombia, UTC-5): what came in and got done
since the last one, what is due today and what waits for the owner. Notices carry titles and
links to argos.victalejo.dev (they open the exact screen in Argos), never secrets or message
text. They also go out while the office is paused: they only reach the owner.

Config: ~/.config/argos/office/sources.json, written by the Argos apps:
  {"v": 1,
   "whatsapp": {"session": "default", "chats": [{"id": "...@g.us", "name": "...", "project": "<uuid>",
                                                 "projects": ["<uuid>", "<uuid>"]}]},
   "projects": {"<uuid>": {"name": "...", "node": "...", "about": "...",
                            "mail": {"senders": ["a@b.com", "@b.com"], "labels": ["..."]},
                            "meet": {"attendees": ["a@b.com", "@b.com"], "titles": ["..."]}}}}

A chat can listen for several projects: "project" is the main one (older readers only know
it) and "projects", when present and containing it, the whole list. Each message carries the
main "project" and all of them in "projects"; the reception picks one per proposal.

Writes one batch per round with the new messages to $ARGOS_OFFICE_INBOX/wa-<UTC>.json
(readable by the office group) and only then advances the per-chat cursor, so a crash can
repeat a batch but never lose one (the office dedupes by message id).

Every run (and export-mail) also copies the mail and meeting settings of each project to
$(dirname ARGOS_OFFICE_INBOX)/mail-sources.json for argos-office-gmail and argos-office-meet,
which run as the office user and cannot read this HOME. Senders, labels, attendees and title
words are re-validated here and there: they end up inside a Gmail search or a prompt.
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
from datetime import datetime, timedelta, timezone

VERSION = "argos-office-fetch 10"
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
NOTICES = os.path.join(STATE_DIR, "notices")
NOTIFY_STATE = os.path.join(STATE_DIR, "notify.json")
NOTIFY_STATUS = os.path.join(STATE_DIR, "notify-status.json")
LINKS = "https://argos.victalejo.dev/a/"
NOTIFY_HOURS = 24
NOTIFY_MAX = 8
NOTICE_KEEP_DAYS = 14
SUMMARY_SLOTS = (8, 19)
SUMMARY_GRACE_HOURS = 3
BOGOTA = timezone(timedelta(hours=-5))  # Colombia has no daylight saving time
OWNER_CHAT = re.compile(r"^[1-9][0-9]{6,15}@c\.us$")
REQUEST_RE = re.compile(r"^[A-Za-z][A-Za-z0-9_]{0,63}\.[0-9]{1,10}$")
WEEKDAYS = ("lunes", "martes", "miércoles", "jueves", "viernes", "sábado", "domingo")
POSTS = {"round": "Recepción", "gmail": "Recepción de correo", "meet": "Recepción de reuniones",
         "coord": "Coordinación", "reply": "Comunicación", "gmail-send": "Comunicación"}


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
    """Chats and projects from sources.json; anything malformed is skipped. One entry per chat
    and project it listens for, the main project first."""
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
                "meet": meet_of(value.get("meet")),
            }
    chats = []
    for chat in wa.get("chats") or []:
        if not isinstance(chat, dict) or not isinstance(chat.get("id"), str) or not chat["id"]:
            continue
        project = str(chat.get("project") or "").upper()
        more = [str(p).upper() for p in chat.get("projects") if isinstance(p, str)] \
            if isinstance(chat.get("projects"), list) else []
        # A writer that only knows "project" moved the chat if the list no longer has it.
        ids = [project] + (more if project in more else [])
        for p in dict.fromkeys(ids):
            if p in projects and not any(c["id"] == chat["id"] and c["project"] == p for c in chats):
                chats.append({"id": chat["id"], "name": short(chat.get("name"), 120), "project": p})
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


def meet_of(value):
    """Attendees (addresses or domains) and title words of a project's meetings, as the apps check them."""
    value = value if isinstance(value, dict) else {}
    attendees, titles = [], []
    for a in value.get("attendees") or []:
        a = a.strip().lower() if isinstance(a, str) else ""
        if SENDER.match(a) and a not in attendees:
            attendees.append(a)
    for word in value.get("titles") or []:
        word = word.strip() if isinstance(word, str) else ""
        if word and len(word) <= 100 and not LABEL_BAD.search(word) and word not in titles:
            titles.append(word)
    return {"attendees": attendees[:50], "titles": titles[:20]}


def export_mail(projects):
    """Projects with mail or meeting settings, for the office (group-readable, without the chats)."""
    out = {p: {"name": v["name"], "node": v["node"], "about": v["about"], "mail": v["mail"], "meet": v["meet"]}
           for p, v in projects.items()
           if v["mail"]["senders"] or v["mail"]["labels"] or v["meet"]["attendees"] or v["meet"]["titles"]}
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
        "project": chat["projects"][0],
        "projects": list(chat["projects"]),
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
    session, pairs, projects = load_sources()
    export_mail(projects)
    # WAHA is read once per chat, whatever the number of projects that listen to it.
    chats = {}
    for c in pairs:
        chats.setdefault(c["id"], {"id": c["id"], "name": c["name"], "projects": []})["projects"].append(c["project"])
    chats = list(chats.values())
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
        used = sorted({p for m in messages for p in m["projects"]})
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


def notify_policy(events):
    """The trust.notify policy in force: signed by a device registered with this user, not
    removed, the newest one."""
    found, removed = {}, set()
    for e in events:
        d = e.get("data") if isinstance(e.get("data"), dict) else {}
        if e["kind"] == "policy.removed" and isinstance(d.get("policy"), str):
            removed.add(d["policy"])
        if e["kind"] != "policy.set" or d.get("type") != "trust.notify" or not isinstance(d.get("body"), str):
            continue
        try:
            raw = base64.b64decode(d["body"], validate=True)
            body = json.loads(raw.decode("utf-8")) if len(raw) <= 16384 else None
        except ValueError:
            continue
        if not isinstance(body, dict):
            continue
        pid, chat, key = body.get("policy"), body.get("chat"), body.get("key")
        created = iso_ms(body.get("created"))
        sig = SIG_RE.match(e.get("sig") if isinstance(e.get("sig"), str) else "")
        if (body.get("v") != 1 or body.get("type") != "trust.notify" or not isinstance(pid, str)
                or not ULID_RE.match(pid) or d.get("policy") != pid or e["task"] != pid or pid in found
                or not isinstance(chat, str) or not OWNER_CHAT.match(chat) or not isinstance(body.get("summary"), bool)
                or created is None or not isinstance(key, str) or not KEY_RE.match(key) or not sig
                or sig.group(1) != key):
            continue
        try:
            signature = base64.b64decode(sig.group(2), validate=True)
        except ValueError:
            continue
        if verified(raw, key, signature):
            found[pid] = {"id": pid, "chat": chat, "summary": body["summary"], "created": created}
    live = [p for p in found.values() if p["id"] not in removed]
    return max(live, key=lambda p: (p["created"], p["id"])) if live else None


def notice_fold(events):
    """Tasks and proposals as the notices need them (same rules as the apps)."""
    tasks, proposals, secrets = {}, {}, []
    for e in events:
        d = e.get("data") if isinstance(e.get("data"), dict) else {}
        k, ms = e["kind"], ts_ms(e["ts"])
        if k == "vault.requested":
            if REQUEST_RE.match(str(d.get("request", ""))) and str(d.get("name", "")) == str(d["request"]).split(".")[0]:
                p = d.get("project")
                secrets.append({"id": e["id"], "ms": ms, "request": d["request"], "name": d["name"],
                                "project": p.upper() if isinstance(p, str) and UUID.match(p) else None})
            continue
        if k.startswith("proposal."):
            p = proposals.setdefault(e["task"], {"open": False, "created_ms": None})
            if k == "proposal.created" and p["created_ms"] is None:
                p["open"], p["created_ms"] = True, ms
            elif k in ("proposal.accepted", "proposal.rejected", "proposal.merged", "proposal.resolved"):
                p["open"] = False
            elif k == "proposal.reopened" and p["created_ms"] is not None:
                p["open"] = True
            continue
        t = tasks.setdefault(e["task"], {"created": False, "created_ms": None, "title": "", "state": "pending",
                                         "project": None, "due": None, "source": None, "blocked": None,
                                         "done_ms": None, "reply": None, "draft": None, "draft_ms": None})
        if k in ("task.created", "task.updated"):
            if k == "task.created" and not t["created"]:
                t["created"], t["created_ms"] = True, ms
            if is_text(d.get("title"), 500):
                t["title"] = " ".join(d["title"].split())
            if isinstance(d.get("state"), str) and d["state"] != t["state"]:
                t["state"] = d["state"]
                t["blocked"] = e["id"] if d["state"] == "blocked" else None
                t["done_ms"] = ms if d["state"] == "done" else None
            if "project" in d:
                p = d["project"]
                t["project"] = p["id"].upper() if isinstance(p, dict) and UUID.match(str(p.get("id", ""))) else None
            if "due" in d:
                due = d["due"]
                t["due"] = due.get("day") if isinstance(due, dict) and isinstance(due.get("day"), str) else None
            if "source" in d:
                t["source"] = d["source"] if isinstance(d["source"], dict) else None
        elif k == "reply.requested":
            t["reply"] = "requested"
        elif k == "reply.drafted":
            if is_text(d.get("text"), REPLY_LIMIT) and t["reply"] in (None, "requested", "drafted", "failed"):
                t["reply"], t["draft"], t["draft_ms"] = "drafted", e["id"], ms
        elif k == "reply.dismissed":
            if t["reply"] in (None, "requested", "drafted", "failed"):
                t["reply"] = "dismissed"
        elif k == "reply.queued":
            t["reply"] = "queued"
        elif k == "reply.failed":
            if t["reply"] == "queued":
                t["reply"] = "failed"
        elif k == "reply.sent":
            t["reply"] = "sent"
    return tasks, proposals, secrets


def notice_line(label, text, link):
    return "*%s* %s\n%s%s" % (label, short(text, 200), LINKS, link)


def project_label(projects, pid):
    p = projects.get(pid) if pid else None
    name = p.get("name") if isinstance(p, dict) else None
    return " (%s)" % short(name, 60) if isinstance(name, str) and name.strip() else ""


def link_part(text):
    return urllib.parse.quote(text, safe="")


def office_trouble(state):
    """Office trouble worth a notice: (key, text), with each failing post counted per distinct pass."""
    out, errors = [], state.setdefault("errors", {})
    if not os.path.isdir(STATUS_DIR):
        return out
    seen = set()
    for name in sorted(os.listdir(STATUS_DIR))[:40]:
        m = STATUS_RE.match(name)
        v = small_json(os.path.join(STATUS_DIR, name)) if m else None
        if v is None or m.group(1) not in POSTS:
            continue
        post, st, at = m.group(1), v.get("state"), v.get("at") if isinstance(v.get("at"), str) else ""
        seen.add(post)
        if st == "locked":
            out.append(("locked", "La bóveda de la oficina está bloqueada: las rondas esperan."))
        elif st == "login":
            out.append(("login", "La sesión de claude.ai de la oficina caducó: Gmail y las reuniones esperan."))
        if st == "error":
            e = errors.get(post) if isinstance(errors.get(post), dict) else {"at": "", "n": 0}
            if e.get("at") != at:
                e = {"at": at, "n": int(e.get("n", 0)) + 1}
            errors[post] = e
            if e["n"] >= 3:
                out.append(("error-" + post, "%s falla desde hace varias pasadas." % POSTS[post]))
        else:
            errors.pop(post, None)
    for post in list(errors):
        if post not in seen:
            errors.pop(post, None)
    return out


def notice_items(events, policy, state, now_ms):
    """New items for the owner: (marker, line), oldest first."""
    since = max(policy["created"], now_ms - NOTIFY_HOURS * 3600 * 1000)
    tasks, _, secrets = notice_fold(events)
    _, _, projects = load_sources()
    autos = reply_policies(events)
    items = []
    for task, t in tasks.items():
        if not t["created"] or not ULID_RE.match(task):
            continue
        title = t["title"] or "una tarea"
        where = project_label(projects, t["project"])
        source = t["source"] or {}
        chat = chat_of(source) if source.get("kind") == "whatsapp" else ""
        auto = autos.get((t["project"], chat))
        if (t["reply"] == "drafted" and t["state"] == "done" and (t["draft_ms"] or 0) >= since
                and not (auto and auto["auto"])):
            items.append((t["draft_ms"], "reply-" + t["draft"],
                          notice_line("Respuesta lista:", title + where, "respuesta/" + task)))
        if t["state"] == "blocked" and t["blocked"]:
            ms = ts_ms_of_id(t["blocked"])
            if ms is not None and ms >= since:
                items.append((ms, "blocked-" + t["blocked"], notice_line("Bloqueada:", title + where, "tarea/" + task)))
    for sec in secrets:
        if (sec["ms"] or 0) < since:
            continue
        p = projects.get(sec["project"]) if sec["project"] else None
        node = p.get("node") if isinstance(p, dict) and isinstance(p.get("node"), str) else ""
        node = node if 0 < len(node) <= 64 and all(31 < ord(c) != 127 for c in node) and "/" not in node else ""
        link = "secreto/" + (link_part(node) + "/" if node else "") + sec["request"]
        items.append((sec["ms"], "vault-" + sec["id"],
                      notice_line("Secreto:", sec["name"] + project_label(projects, sec["project"]), link)))
    for key, text in office_trouble(state):
        items.append((now_ms, "office-" + key, notice_line("Oficina:", text, "oficina")))
    items.sort(key=lambda i: (i[0] or 0, i[1]))
    return [(os.path.join(NOTICES, re.sub(r"[^A-Za-z0-9_-]", "_", key)[:80]), line) for _, key, line in items]


def ts_ms_of_id(eid):
    """Milliseconds inside a ULID (the event's own clock)."""
    if not ULID_RE.match(eid or ""):
        return None
    ms = 0
    for c in eid[:10]:
        ms = ms * 32 + CROCKFORD.index(c)
    return ms


def summary_text(events, now_local, since_ms, now_ms):
    tasks, proposals, _ = notice_fold(events)
    autos = reply_policies(events)
    came = {i for i, p in proposals.items() if p["created_ms"] and p["created_ms"] >= since_ms}
    came |= {i for i, t in tasks.items() if t["created_ms"] and t["created_ms"] >= since_ms}
    done = sum(1 for t in tasks.values() if t["created"] and t["state"] == "done" and (t["done_ms"] or 0) >= since_ms)
    today = now_local.strftime("%Y-%m-%d")
    due = sum(1 for t in tasks.values() if t["created"] and t["state"] not in ("done", "dropped") and t["due"] == today)
    waiting = sum(1 for p in proposals.values() if p["open"])
    for t in tasks.values():
        if not t["created"]:
            continue
        source = t["source"] or {}
        auto = autos.get((t["project"], chat_of(source) if source.get("kind") == "whatsapp" else ""))
        if t["state"] in ("blocked", "review"):
            waiting += 1
        elif t["reply"] == "drafted" and t["state"] == "done" and not (auto and auto["auto"]):
            waiting += 1
    head = "Resumen" if now_local.hour < 14 else "Cierre"
    lines = ["*%s del %s %d*" % (head, WEEKDAYS[now_local.weekday()], now_local.day),
             "Entraron %d · se hicieron %d · vencen hoy %d · esperan tu respuesta %d" % (len(came), done, due, waiting)]
    if os.path.exists(PAUSED):
        lines.append("La oficina está en pausa.")
    lines.append(LINKS + "hoy")
    return "\n".join(lines)


def send_notice(policy, text):
    session, _, _ = load_sources()
    base, key = waha_endpoint()
    return message_id(api(base, key, "/api/sendText", body={"session": session, "chatId": policy["chat"], "text": text},
                          timeout=15))


def notify_status(state, message, sent):
    old = small_json(NOTIFY_STATUS) or {}
    out = {"at": utcnow().isoformat(), "state": state, "message": message,
           "sent": utcnow().isoformat() if sent else text_or_none(old.get("sent"), 40)}
    write_atomic(NOTIFY_STATUS, out, 0o600)


def notify_now():
    """Now, in seconds; ARGOS_OFFICE_NOTIFY_NOW (epoch seconds) replaces it in the tests."""
    value = os.environ.get("ARGOS_OFFICE_NOTIFY_NOW", "")
    return int(value) if value.isdigit() else time.time()


def cmd_notify():
    os.makedirs(NOTICES, mode=0o700, exist_ok=True)
    lock = open(os.path.join(STATE_DIR, "notify.lock"), "w")
    fcntl.flock(lock, fcntl.LOCK_EX)
    events = read_events()
    policy = notify_policy(events)
    if policy is None:
        print("ARGOS_OFFICE_NOTIFY 0 0 0 0")
        return 0
    state = read_json(NOTIFY_STATE, {})
    state = state if isinstance(state, dict) else {}
    now = notify_now()
    now_ms = int(now * 1000)
    items = notice_items(events, policy, state, now_ms)
    fresh = [(m, line) for m, line in items if not os.path.exists(m)]
    sent_items = summary = failed = 0
    if fresh:
        shown = fresh[:NOTIFY_MAX]
        n = len(fresh)
        head = "*Te necesita 1 cosa*" if n == 1 else "*Te necesitan %d cosas*" % n
        text = "\n\n".join([head] + [line for _, line in shown])
        if n > len(shown):
            text += "\n\nY %d más en la Bandeja:\n%sbandeja" % (n - len(shown), LINKS)
        try:
            send_notice(policy, text)
            for m, _ in fresh:
                with open(m, "w") as f:
                    f.write(str(now_ms))
            sent_items = n
        except Exception as e:  # noqa: BLE001 - retried on the next run
            failed += 1
            notify_status("error", "no se pudo enviar: " + type(e).__name__, False)
    # Office trouble that went away can be notified again if it comes back.
    current = {m for m, _ in items}
    for name in os.listdir(NOTICES):
        path = os.path.join(NOTICES, name)
        if name.startswith("office-") and path not in current:
            os.unlink(path)
        elif os.path.getmtime(path) < now - NOTICE_KEEP_DAYS * 86400:
            os.unlink(path)
    if policy["summary"]:
        now_local = datetime.fromtimestamp(now, BOGOTA)
        for hour in SUMMARY_SLOTS:
            slot = now_local.replace(hour=hour, minute=0, second=0, microsecond=0)
            tag = slot.strftime("%Y-%m-%dT%H")
            if not slot <= now_local < slot + timedelta(hours=SUMMARY_GRACE_HOURS) or state.get("summary") == tag:
                continue
            last = state.get("summary_ms") if isinstance(state.get("summary_ms"), int) else 0
            since = max(last, now_ms - NOTIFY_HOURS * 3600 * 1000, policy["created"])
            try:
                send_notice(policy, summary_text(events, now_local, since, now_ms))
                state["summary"], state["summary_ms"] = tag, now_ms
                summary = 1
            except Exception as e:  # noqa: BLE001 - retried on the next run while in its window
                failed += 1
                notify_status("error", "no se pudo enviar el resumen: " + type(e).__name__, False)
    write_atomic(NOTIFY_STATE, state, 0o600)
    if not failed:
        notify_status("ok", "", bool(sent_items or summary))
    print(f"ARGOS_OFFICE_NOTIFY 1 {sent_items} {summary} {failed}")
    return 0


def cmd_notify_test():
    policy = notify_policy(read_events())
    if policy is None:
        sync_quietly(True)
        policy = notify_policy(read_events())
    if policy is None:
        print("ARGOS_OFFICE_NOTIFY_TEST none")
        return 1
    text = ("*Argos · avisos*\nListo: los avisos de tu oficina llegarán a este chat.\n%shoy\n\n"
            "Este chat solo avisa. Lo que respondas aquí no llega a la oficina: las acciones se hacen en Argos." % LINKS)
    try:
        send_notice(policy, text)
    except Exception as e:  # noqa: BLE001 - the app shows that it failed
        notify_status("error", "no se pudo enviar la prueba: " + type(e).__name__, False)
        print("ARGOS_OFFICE_NOTIFY_TEST failed")
        return 1
    notify_status("ok", "", True)
    print("ARGOS_OFFICE_NOTIFY_TEST ok")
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
        if len(argv) >= 2 and argv[1] == "notify":
            return cmd_notify()
        if len(argv) >= 2 and argv[1] == "notify-test":
            return cmd_notify_test()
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
