"""Claude Code's login gone: a claude whose login expired (or reached its time limit) drops its
remote control and writes a line for it in its conversation:
  {"type": "system", "subtype": "informational", "level": "warning", "timestamp": "...",
   "content": "Remote Control disconnected — OAuth token unavailable — run /login to restore Remote Control"}
("Claude.ai login expired" in place of "OAuth token unavailable" seen too; Claude Code 2.1.332 to
2.1.353, 2026-12-24). "/remote-control is active" (subtype bridge_status) and other disconnects
("Remote Control disconnected." when turned off, another device taking it) end it. Each claude does so on its own: that day the lines came one at a time over
six hours, and three running claudes kept their remote control throughout. One /login, in any
claude, brought it back in the others by themselves, with no line for it (two claudes nobody typed
in had it again, their session files too). So asctl only says it (the watcher: one event each way;
the page: one note naming those claudes), and never types anything for it.
A live claude counts when the last line about its remote control near the end of its transcript is
such a "run /login" line, newer than the last login (both to the second), and its session file
shows no remote control now. The last login: when Claude Code last wrote its credentials file, its
modification time only: the file is never opened. /remote-control's answer "… requires a claude.ai
subscription. Run /login …" (ANSWER: what rc on reads, asc/rclive.py) does not count: a claude
with no claude.ai login for another reason says the same.
"""
import datetime
import glob
import json
import os
import re

from . import live

CREDENTIALS = os.path.join("~", ".claude", ".credentials.json")
TAIL = 1 << 20  # how much of a transcript's end a first read takes (_scan: later reads take only what was added)
GONE = re.compile(r"Remote Control disconnected — (.+?) — run /login\b")
ANSWER = "requires a claude.ai subscription. Run /login"
ACTIVE = "/remote-control is active"


def login_at():
    """When Claude Code last wrote its login (its credentials file's modification time, whole seconds),
    or None when there is no such file: only its time is read, never what is in it."""
    try:
        return int(os.stat(os.path.expanduser(CREDENTIALS)).st_mtime)
    except OSError:
        return None


def _when(ts):
    """Whole epoch seconds of a transcript line's timestamp ("2026-12-24T06:09:47.437Z"), or None."""
    if not isinstance(ts, str):
        return None
    try:
        t = datetime.datetime.fromisoformat(ts.replace("Z", "+00:00"))
    except ValueError:
        return None
    return int(t.timestamp()) if t.tzinfo else None


def _scan(f, memo):
    """(last, memo) for an open transcript: last, (time, why) of the last line about remote control
    with a time (why: Claude Code's own words for a "run /login" disconnect, None for any other: on,
    or off for another reason), or None. A claude whose login is gone may go on working for hours
    (that day, 8 MB and more after its line), so no fixed end of the file is enough: memo ({"ino",
    "off", "last"}, from the run before) lets a read go on where the last one stopped, at a line's
    end, reading only what was added; without one (a transcript seen for the first time, or
    replaced, or cut), only its last TAIL bytes are read. A line claude is still writing (no
    newline yet) waits for the next read."""
    st = os.fstat(f.fileno())
    if memo and memo["ino"] == st.st_ino and memo["off"] <= st.st_size:
        off, last = memo["off"], memo["last"]
    else:
        off, last = max(0, st.st_size - TAIL), None
    f.seek(off)
    for raw in f:
        if not raw.endswith(b"\n"):
            break
        off += len(raw)
        if b"Remote Control" not in raw and b"/remote-control" not in raw:
            continue
        try:
            d = json.loads(raw)
        except ValueError:
            continue  # the first line, cut by the seek, or a broken one
        # Claude Code's own lines only, by their subtype: a claude's summary of its work (subtype
        # away_summary) may quote them
        sub = d.get("subtype") if isinstance(d, dict) and d.get("type") == "system" else None
        c = d.get("content") if sub in ("informational", "local_command", "bridge_status") else None
        t = _when(d.get("timestamp")) if isinstance(c, str) else None
        if t is None:
            continue
        m = GONE.match(c) if sub == "informational" else None
        if m:
            last = (t, m.group(1)[:200])
        elif (sub == "bridge_status" and c.startswith(ACTIVE)) or (sub != "bridge_status" and "Remote Control disconnected" in c):
            last = (t, None)
    return last, {"ino": st.st_ino, "off": off, "last": last}


def gone(sid, memos=None, seen=None):
    """(time, why) when the last line about remote control in conversation sid's transcripts (the
    newest of them, when it has one in more than one folder) says its login is gone, else None.
    memos: {path: memo} from the run before (_scan); seen, when given, gets this run's for each path."""
    found = []
    for path in glob.glob(os.path.expanduser(f"~/.claude/projects/*/{glob.escape(sid)}.jsonl")):
        f = live.open_regular(path)
        if f is None:
            continue
        with f:
            x, m = _scan(f, (memos or {}).get(path))
        if seen is not None:
            seen[path] = m
        if x:
            found.append(x)
    last = max(found, key=lambda x: x[0], default=None)
    return last if last and last[1] else None


def state(sessions, memos=None, seen=None):
    """{"since", "why", "claudes": [{"sid", "name", "since"}, ...]} while any live claude among
    sessions (live.read_sessions) shows its login gone (the module's docstring), else None. since:
    the first of them to lose it; why: its words; claudes: the oldest first. Every live claude's
    transcripts are read (memos, seen: gone), those with remote control now too, so that a read
    goes on where it stopped once one loses it."""
    at = login_at()
    out = []
    for s in sessions:
        if not s.get("session_id"):
            continue
        g = gone(s["session_id"], memos, seen)
        if not s.get("rc") and g and (at is None or g[0] > at):
            out.append({"sid": s["session_id"], "name": s.get("name") or "", "since": g[0], "why": g[1]})
    if not out:
        return None
    out.sort(key=lambda x: x["since"])
    return {"since": out[0]["since"], "why": out[0]["why"],
            "claudes": [{"sid": x["sid"], "name": x["name"], "since": x["since"]} for x in out]}


def memos_checked(x):
    """The memos as read back from watch.json, each part checked; a broken one is left out (its
    transcript is then read from its end again)."""
    ok = lambda m: (isinstance(m, dict) and type(m.get("ino")) is int and type(m.get("off")) is int and m["off"] >= 0
                    and (m.get("last") is None or (isinstance(m["last"], list) and len(m["last"]) == 2
                         and type(m["last"][0]) is int and (m["last"][1] is None or isinstance(m["last"][1], str)))))
    return {p: dict(m, last=tuple(m["last"]) if m["last"] else None)
            for p, m in (x.items() if isinstance(x, dict) else ()) if isinstance(p, str) and ok(m)}


def checked(x):
    """A state as read back from watch.json, each part checked (names and words cut to 200
    characters), or None: a broken one decides nothing."""
    ok = lambda c: (isinstance(c, dict) and isinstance(c.get("sid"), str) and isinstance(c.get("name"), str)
                    and type(c.get("since")) is int)
    if not (isinstance(x, dict) and type(x.get("since")) is int and isinstance(x.get("why"), str)
            and isinstance(x.get("claudes"), list) and x["claudes"] and all(ok(c) for c in x["claudes"])):
        return None
    return {"since": x["since"], "why": x["why"][:200],
            "claudes": [{"sid": c["sid"], "name": c["name"][:200], "since": c["since"]} for c in x["claudes"]]}


def cleared(prev, sessions, at=None):
    """prev (a state) without the claudes it no longer holds for: each one with remote control now,
    or no longer live, or that lost it at or before the last login; None when none is left. Reads no
    transcript (the page asks this on every update)."""
    if not prev:
        return None
    at = login_at() if at is None else at
    rc = {s["session_id"]: bool(s.get("rc")) for s in sessions if s.get("session_id")}
    left = [c for c in prev["claudes"] if rc.get(c["sid"]) is False and (at is None or c["since"] > at)]
    if not left:
        return None
    return {"since": left[0]["since"], "why": prev["why"], "claudes": left}
