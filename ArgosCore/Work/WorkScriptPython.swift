//
//  WorkScriptPython.swift
//  ArgosCore
//
//  Piezas de Python que comparten los verbos `runs` y `launch` de `argos-work` (se pegan tal
//  cual en sus heredocs): el plegado de las tareas del log y las repeticiones. Son el espejo de
//  `WorkFold` y `WorkRecurrence` en la app; los tests de paridad ejecutan este mismo texto y lo
//  comparan con el Swift. El nodo las usa para crear la siguiente repetición de una recurrente
//  que él da por hecha y para saber cuándo toca lanzar una repetición de confianza.
//

import Foundation

enum WorkScriptPython {

    /// Repeticiones: `parse_recurrence`, `recurrence_value`, `day_matches`, `next_after`,
    /// `slot_epoch`. Necesita `zoneinfo` (Python 3.9+); sin él no hay repeticiones.
    static let recurrence = #"""
import calendar as _cal
from datetime import date as _date, datetime as _dt, timedelta as _td
try:
    from zoneinfo import ZoneInfo as _Zone
except ImportError:
    _Zone = None

WEEKDAYS = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat']


def zone(name):
    if not isinstance(name, str) or not name or _Zone is None:
        return None
    try:
        return _Zone(name)
    except Exception:
        return None


def parse_clock(text):
    if not isinstance(text, str) or len(text) != 5 or text[2] != ':' or not (text[:2] + text[3:]).isdigit():
        return None
    h, m = int(text[:2]), int(text[3:])
    return (h, m) if h <= 23 and m <= 59 else None


# {'rule','time','tz'} del log -> (tipo, dias, hora, minuto, zona) o None, como WorkRecurrence.
def parse_recurrence(value):
    if not isinstance(value, dict):
        return None
    rule, clock, tz = value.get('rule'), parse_clock(value.get('time')), value.get('tz')
    if not isinstance(rule, str) or clock is None or zone(tz) is None:
        return None
    if rule == 'daily':
        kind, arg = 'daily', None
    elif rule.startswith('weekly:'):
        names = [n for n in rule[7:].split(',') if n]
        if not names or any(n not in WEEKDAYS for n in names):
            return None
        kind, arg = 'weekly', frozenset(WEEKDAYS.index(n) + 1 for n in names)
    elif rule.startswith('monthly:') and rule[8:].isdigit() and 1 <= int(rule[8:]) <= 31:
        kind, arg = 'monthly', int(rule[8:])
    else:
        return None
    return (kind, arg, clock[0], clock[1], tz)


def recurrence_value(r):
    if r[0] == 'daily':
        rule = 'daily'
    elif r[0] == 'weekly':
        rule = 'weekly:' + ','.join(WEEKDAYS[d - 1] for d in sorted(r[1]))
    else:
        rule = 'monthly:%d' % r[1]
    return {'rule': rule, 'time': '%02d:%02d' % (r[2], r[3]), 'tz': r[4]}


def day_matches(r, day):
    if r[0] == 'daily':
        return True
    if r[0] == 'weekly':
        return day.isoweekday() % 7 + 1 in r[1]
    return day.day == min(r[1], _cal.monthrange(day.year, day.month)[1])


# Siguiente vez estrictamente posterior a `now` (epoch): ('AAAA-MM-DD', epoch) o None.
def next_after(r, now):
    z = zone(r[4])
    if z is None:
        return None
    start = _dt.fromtimestamp(now, z).date()
    for offset in range(401):
        day = start + _td(days=offset)
        if not day_matches(r, day):
            continue
        at = _dt(day.year, day.month, day.day, r[2], r[3], tzinfo=z).timestamp()
        if at > now:
            return day.isoformat(), at
    return None


# Hora de vencimiento ({'day','time','tz'}) en epoch; None sin hora o con datos malos.
def slot_epoch(due):
    if not isinstance(due, dict) or not isinstance(due.get('day'), str):
        return None
    clock, z = parse_clock(due.get('time')), zone(due.get('tz'))
    if clock is None or z is None:
        return None
    try:
        day = _date.fromisoformat(due['day'])
    except ValueError:
        return None
    return _dt(day.year, day.month, day.day, clock[0], clock[1], tzinfo=z).timestamp()
"""#

    /// Plegado de las tareas (`fold_tasks(W)` y `content_of(t)`), como `WorkFold`: los eventos
    /// por `(ts, id)` y, por campo, gana el último válido. Usa `recurrence` (pegar antes).
    static let fold = #"""
STATES = ('pending', 'running', 'blocked', 'review', 'done', 'dropped')
PRIORITIES = ('low', 'normal', 'high')
UUIDANY = re.compile(r'^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$')


def ts_key(ts):
    ts = str(ts)
    return ts[:-1] + '.000Z' if re.match(r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$', ts) else ts


def is_line(v, limit):
    return (isinstance(v, str) and v.strip() != '' and len(v) <= limit
            and not any(ord(c) < 32 or ord(c) == 127 for c in v))


def is_text(v, limit):
    return (isinstance(v, str) and v.strip() != '' and len(v) <= limit
            and not any((ord(c) < 32 and c not in '\n\t') or ord(c) == 127 for c in v))


def is_day(text):
    try:
        return isinstance(text, str) and len(text) == 10 and _date.fromisoformat(text).isoformat() == text
    except ValueError:
        return False


def fold_project(v):
    if not isinstance(v, dict) or not isinstance(v.get('id'), str) or not UUIDANY.match(v['id']):
        return None
    if not is_line(v.get('node'), 64) or not is_line(v.get('name'), 120):
        return None
    return {'id': v['id'].upper(), 'node': v['node'], 'name': v['name']}


def fold_due(v):
    if not isinstance(v, dict) or not is_day(v.get('day')) or zone(v.get('tz')) is None:
        return None
    t = v.get('time')
    if t is not None and parse_clock(t) is None:
        return None
    return {'day': v['day'], 'time': t, 'tz': v['tz']}


def fold_source(v):
    if not isinstance(v, dict) or not is_line(v.get('kind'), 32):
        return None
    out = {'kind': v['kind']}
    for k, limit in (('ref', 256), ('from', 120), ('chat', 120)):
        x = v.get(k)
        if x is None:
            continue
        if not is_line(x, limit):
            return None
        out[k] = x
    q = v.get('quote')
    if q is not None:
        if not is_text(q, 600):
            return None
        out['quote'] = q
    return out


def fold_tasks(w):
    evs = []
    for path in glob.glob(os.path.join(w, 'events', '*', '*.json')):
        try:
            with open(path, 'rb') as f:
                ev = json.loads(f.read(70000).decode('utf-8'))
        except (OSError, ValueError):
            continue
        if (not isinstance(ev, dict) or ev.get('kind') not in ('task.created', 'task.updated')
                or not isinstance(ev.get('task'), str) or not isinstance(ev.get('data'), dict)):
            continue
        evs.append((ts_key(ev.get('ts', '')), str(ev.get('id', '')), ev))
    evs.sort(key=lambda e: (e[0], e[1]))
    out = {}
    for _, _, ev in evs:
        t = out.setdefault(ev['task'], {'created': False, 'title': None, 'notes': '', 'project': None,
                                        'state': 'pending', 'priority': None, 'due': None, 'recurrence': None,
                                        'assignee': 'me', 'source': None})
        if ev['kind'] == 'task.created':
            t['created'] = True
        d = ev['data']
        if is_line(d.get('title'), 300):
            t['title'] = d['title']
        if 'notes' in d:
            if d['notes'] is None:
                t['notes'] = ''
            elif isinstance(d['notes'], str) and (d['notes'] == '' or is_text(d['notes'], 20000)):
                t['notes'] = d['notes']
        if d.get('state') in STATES:
            t['state'] = d['state']
        if d.get('assignee') in ('me', 'agent'):
            t['assignee'] = d['assignee']
        for k, parse in (('project', fold_project), ('due', fold_due), ('recurrence', parse_recurrence),
                         ('source', fold_source), ('priority', lambda x: x if x in PRIORITIES else None)):
            if k in d:
                if d[k] is None:
                    t[k] = None
                else:
                    parsed = parse(d[k])
                    if parsed is not None:
                        t[k] = parsed
    return out


# Huella del titulo y las notas, como WorkTaskTrust.content(of:).
def content_of(t):
    return hashlib.sha256(((t.get('title') or '') + '\0' + (t.get('notes') or '')).encode('utf-8')).hexdigest()
"""#
}
