"""asctl: list running agent sessions, favorite them, turn favorites on and off.

  asctl --version                  asc/VERSION, and the release it runs from (or "checkout")
  asctl live                       running claudes: pid, session id, tmux, folder, favorite
  asctl list                       favorites and their state (starting, stopping or restarting
                                   while an On, Off, restart or trust of asctl's runs on it)
  asctl fav REF [--name N] [--whole-session] [--cwd FOLDER] [--launcher PATH]
                                   favorite a running claude (REF: its pid, session id or
                                   tmux pane %N), or a past conversation (REF: its session id)
                                   in the folder it was started in (--cwd: in FOLDER, checked as
                                   for new; needed when that folder is not known or gone)
  asctl new FOLDER --name N [--mode auto|manual|skip] [--rc] [--force-memory] [--launcher PATH]
                                   a new favorite in FOLDER (a path in your home, ~/ too: not
                                   hidden; it and the folders above it yours, writable by no one
                                   else), started as On does, or nothing left
  asctl trust ID                   yes to Claude Code's trust prompt for its folder, where a start
                                   left its claude waiting (asctl never answers it by itself)
  asctl on ID [--force-memory] [--new]
                                   start it: a tmux session NAME-ID in its folder, resumed;
                                   refused when memory is short (asc/memory.py) unless forced,
                                   and when Claude Code deleted its conversation (--new: start a
                                   new one under its name)
  asctl off ID [--force]           end it: claude gets SIGTERM, then its tmux session closes
  asctl rename ID NAME [--restart] a new name (the tmux session too, if it runs); a running
                                   claude, when idle, gets /rename NAME, which claude also sends to
                                   claude.ai as its title (said only when claude's own log of its
                                   remote control confirms it) (--restart: restart it instead)
  asctl restart ID [--outside] [--expect STATE] [--force-memory]
                                   its claude once, in its tmux session, on the same conversation,
                                   only when every claude of it is idle and runs no command or
                                   subagent: off and on again; one that runs outside its tmux
                                   session (a terminal, a Claude Code background session) moved
                                   into it (--outside: only that); two or more holding its
                                   conversation (a Duplicate): all ended, one started; a claude
                                   that ended with its tmux session up: started again in its
                                   pane. --expect on|outside|duplicate|ended: refused unless it
                                   is still in that state (the page's)
  asctl mode ID auto|manual|skip   permission mode when its transcript names none; a start
                                   follows the mode the conversation last ran in, whichever it
                                   is (shift+tab carries over)
  asctl rc ID on|off [--title T] [--next-start]
                                   remote control (and its title, set at a start); a running
                                   claude also now, when idle (asc/rclive.py), unless
                                   --next-start: claude.ai then takes claude's own name
  asctl rc ID renew                a new claude.ai session for its running claude, with its name:
                                   rc off, then on, when idle (the old claude.ai link ends; a
                                   title a moved conversation's claude.ai session kept is replaced)
  asctl resurrect ID on|off        bring it back after a reboot; on turns rc on too, and a
                                   resurrect start always has rc
  asctl note ID TEXT               a note shown with it ("" clears it)
  asctl cwd ID FOLDER              start it in FOLDER from now on (checked as for new; only
                                   while it is off)
  asctl launcher ID PATH|-         run PATH in claude's place, with the arguments claude would get,
                                   at every start of it (on, restart, the watcher's, boot's): a
                                   file in your home, yours, executable, writable by no one else,
                                   in folders of yours only, not named claude, ending in
                                   exec claude "$@"; checked again at each start, which it refuses
                                   (never plain claude instead) when the check fails. - : none.
                                   Only while it is off. Its environment is never read
  asctl forget ID                  drop the favorite; a running session is left alone
  asctl events [ID] [--limit N]    what happened, oldest first (the last 50; 200 kept per favorite)
  asctl watch                      one watcher run (asctl-watch.timer, every 30 s; asc/watch.py)
  asctl auto-restart on|off        whether the watcher starts again a claude ended by a signal
                                   under memory pressure (off: it only logs; the default, but a
                                   first asctl setup turns it on)
  asctl start-limit [60..85|default]
                                   the % of memory used a start may begin under, by 5 (80: the
                                   default); no value: says which
  asctl retention [DAYS|default] [--yes] [--dry-run]
                                   Claude Code's cleanupPeriodDays: how long it keeps a conversation
                                   not used, and its other old files; no value: says which and
                                   where from. DAYS (1..36500) or default: set in your
                                   ~/.claude/settings.json only (the file before kept as
                                   settings.json.asctl-backup). Lowering says what Claude Code's next
                                   cleanup deletes and asks first (--yes: set without asking;
                                   --dry-run: only say)
  asctl boot [--wait S] [--net-wait S]
                                   bring back the favorites with resurrect on that were on, one
                                   at a time past the memory gates (asctl-boot.service; asc/boot.py)
  asctl dash [--socket P] [--idle S]
                                   the dashboard server, on a unix socket (see asc/dash.py)
  asctl tmux-server                asctl-tmux.service's start (only that unit runs it)
  asctl setup [--remove] [--yes]   turn asctl's units on for this user (once, no sudo), or off
                                   again; shows what it will do and asks first (asc/setup.py)
ID is the 4-digit id or the full NAME-ID. With no tmux server running, On starts
asctl-tmux.service, which owns the server: asctl never starts one from its own process (the
server would then be that process's, and restarting the dashboard would end every session).
"""
import contextlib
import datetime
import fcntl
import glob
import json
import os
import re
import signal
import stat
import subprocess
import sys
import tempfile
import time
import uuid

from . import events, live, memory, past, rclive, registry, tmuxctl
from .registry import RegistryError

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
VERSION_RE = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+")


def version():
    """asc/VERSION ("unknown" when it is missing or not N.N.N) and what runs: "(release <id>)"
    from a machine install's release folder (releases/<12 hex>, as install.sh names it), else
    "(checkout)"."""
    try:
        with open(os.path.join(HERE, "asc", "VERSION"), encoding="utf-8") as f:
            v = f.read(64).strip()
    except (OSError, UnicodeDecodeError):
        v = ""
    rel = release(HERE)
    return (v if VERSION_RE.fullmatch(v) else "unknown") + (f" (release {rel})" if rel else " (checkout)")


def release(here):
    """The release id of the code in folder here when it is a machine install's release folder
    (releases/<12 hex>, as install.sh names it), else None (a checkout)."""
    rel = os.path.basename(here)
    return rel if re.fullmatch(r"[0-9a-f]{12}", rel) and os.path.basename(os.path.dirname(here)) == "releases" else None


def out(*a):
    print(*a, flush=True)


def say(kind, e, msg, **extra):
    """Print what was done and log it as an event of the entry e."""
    out(msg)
    events.log(kind, e, msg, **extra)


class ActionFailed(RegistryError):
    """An action that went wrong after it had changed something (logged as failed, not refused)."""


@contextlib.contextmanager
def refusals(e, what):
    """Log an action on e that was refused or failed (the error still goes to the caller)."""
    try:
        yield
    except ActionFailed as x:
        events.log("failed", e, f"{what}: {x}")
        raise
    except RegistryError as x:
        events.log("refused", e, f"{what}: {x}")
        raise
    except Exception as x:
        events.log("failed", e, f"{what}: {type(x).__name__}: {x}")
        raise


# Commands that change a session or a favorite: each is logged when refused or failed (main).
ACTIONS = {"fav", "new", "trust", "on", "off", "rename", "restart", "mode", "rc", "resurrect", "forget", "cwd", "launcher"}


def exit_file(id4):
    d = os.path.join(registry.state_dir(), "exit")
    os.makedirs(d, mode=0o700, exist_ok=True)
    return os.path.join(d, id4)


# What asctl's own action on a favorite is doing, for the page and asctl list to show in place
# of the states it passes through (a claude ending on Off's SIGTERM, a start before its claude is
# up). Only On, Off, a restart and trust write it, with the entry's lock held, once nothing can
# refuse them any more; it counts only while the asctl that wrote it runs (its PID and process
# start) and for MARK_S at most. A claude that ends while no such action runs has none.
MARK_S = 120  # s: past On's 40 s wait for claude (and a tmux server's start), Off's 12, the page's 90
MARK_WORDS = ("starting", "stopping", "restarting")
_MARK = {"id4": None, "word": None, "at": "none"}  # this process's action: none, written, done


def mark_file(id4):
    d = os.path.join(registry.state_dir(), "mark")
    os.makedirs(d, mode=0o700, exist_ok=True)
    return os.path.join(d, id4)


def _proc_start(pid):
    """The start time (/proc) of a running process, or None (gone, or a zombie)."""
    st = live.proc_stat(pid)
    return st[2] if st and st[3] not in ("Z", "X") else None


@contextlib.contextmanager
def action_mark(id4, word):
    """The action (word: one of MARK_WORDS) this process runs on the entry, for its marker
    (mark_now writes it); the marker goes when it ends. Inside another one (a restart's Off and
    On) the outer one's word stays."""
    if _MARK["id4"] is not None:
        yield
        return
    _MARK.update(id4=id4, word=word, at="none")
    try:
        yield
    finally:
        if _MARK["at"] == "written":
            _unmark(id4)
        _MARK.update(id4=None, word=None, at="none")


def marked(word):
    """action_mark around a function whose first argument is the entry's id4."""
    def wrap(f):
        def run(id4, *a, **k):
            with action_mark(id4, word):
                return f(id4, *a, **k)
        run.__name__, run.__doc__ = f.__name__, f.__doc__
        return run
    return wrap


def mark_now(id4):
    """The action can no longer be refused: its marker written, once (never again once done)."""
    if _MARK["id4"] != id4 or _MARK["at"] != "none":
        return
    registry.write_private(mark_file(id4), {"word": _MARK["word"], "pid": os.getpid(),
                                            "start": _proc_start(os.getpid()), "at": time.time()})
    _MARK["at"] = "written"


def mark_done(id4):
    """The claude the action started is up, or waits at a prompt (its state says so): the marker
    goes, before the rest of the action (its claude.ai title)."""
    if _MARK["id4"] == id4 and _MARK["at"] == "written":
        _unmark(id4)
        _MARK["at"] = "done"


def _unmark(id4):
    m = registry.read_private(mark_file(id4))
    if isinstance(m, dict) and m.get("pid") == os.getpid():
        with contextlib.suppress(FileNotFoundError):
            os.unlink(mark_file(id4))


def mark_of(id4):
    """The word of the asctl action running on the entry ("starting", "stopping", "restarting"),
    or "": none, or its marker's asctl ended (a kill leaves the file), or it is past MARK_S."""
    m = registry.read_private(mark_file(id4))
    if not isinstance(m, dict) or m.get("word") not in MARK_WORDS:
        return ""
    pid, at = m.get("pid"), m.get("at")
    if type(pid) is not int or type(at) not in (int, float) or not -5 < time.time() - at <= MARK_S:
        return ""
    if m.get("start") is None or _proc_start(pid) != m.get("start"):
        return ""
    return m["word"]


RC_TITLE_WAIT = 10  # s: claude's log of its remote control confirms a title by then (well under 1 s seen)
TITLE_SENT = b"[bridge] Updating session title: "
TITLE_OK = b"[bridge] Session title updated successfully"


def rc_log(id4):
    """Claude's log of its remote control (--debug=bridge, only those lines), in a folder of
    asctl's own: what claude says of the titles it sends to claude.ai (asctl reads nothing else
    of it). Claude keeps a link "latest" beside it, never read."""
    d = os.path.join(registry.state_dir(), "rc", id4)
    os.makedirs(d, mode=0o700, exist_ok=True)
    return os.path.join(d, "debug.log")


def _log_size(path):
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        return 0
    return st.st_size if stat.S_ISREG(st.st_mode) else 0


def _log_since(path, at):
    """What claude added to its log of its remote control after at bytes (a regular file only,
    never a link followed; at most 1 MB)."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC)
    except OSError:
        return b""
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return b""
        os.lseek(fd, at, os.SEEK_SET)
        return os.read(fd, 1 << 20)
    finally:
        os.close(fd)


def _logs_to(pid, path):
    """Whether claude pid was started with --debug-file path (its own command line)."""
    try:
        with open(f"/proc/{pid}/cmdline", "rb") as f:
            args = f.read().split(b"\0")
    except OSError:
        return False
    return any(a == b"--debug-file" and i + 1 < len(args) and args[i + 1] == os.fsencode(path) for i, a in enumerate(args))


def title_landed(e, s, at, wait=RC_TITLE_WAIT):
    """After a /rename that claude took: "" when claude's log of its remote control shows that
    claude.ai took the title (a title sent, then its success, after at bytes), else why it is not
    known. Claude writes nothing when claude.ai refuses one, and a rename sent to a claude.ai
    session another machine made (a moved conversation) did not stick: so never claimed unseen."""
    if not (rclive.session(s["pid"]) or {}).get("rc"):
        return "its remote control is off"
    path = rc_log(e["id4"])
    if not _logs_to(s["pid"], path):
        return "its claude was started without asctl's log of its remote control (it has one from its next start)"

    def seen():
        new = _log_since(path, at)
        i = new.find(TITLE_SENT)
        return i >= 0 and new.find(TITLE_OK, i) >= 0
    if rclive.wait_for(seen, wait):
        return ""
    return f"claude's log of its remote control shows no success in {wait} s"


def rename_live(e, s, name):
    """/rename NAME in the entry's live claude s (rclive.rename), then whether claude.ai took it
    as its title (title_landed): (why claude did not take the name or None, why the title is not
    confirmed or "" or None when not asked)."""
    at = _log_size(rc_log(e["id4"]))
    why = rclive.rename(s, name)
    if why:
        return why, None
    return None, title_landed(e, s, at)


def title_note(e, title):
    """claude.ai's title after a rename claude took, in words (title: as title_landed's)."""
    if title == "":
        return "its claude.ai title too"
    if title == "its remote control is off":
        return "no claude.ai title (its remote control is off)"
    return (f"its claude.ai title not confirmed: {title} "
            f"(asctl rc {e['id4']} renew gives it a new claude.ai session with that title)")


def last_exit_full(id4):
    """(exit code, time, boot id, pane PID or None) asctl-wrap recorded when the entry's claude
    last ended, or None."""
    p = registry.read_private_text(exit_file(id4))
    try:
        f = p.split()
        pid = int(f[3]) if len(f) > 3 and f[3].isdigit() else None
        return int(f[0]), int(f[1]), f[2] if len(f) > 2 else "", pid
    except (AttributeError, ValueError, IndexError):
        return None


def ended_in_pane(e):
    """The exit record (as last_exit_full) when a person ended the entry's claude in its pane
    (/exit, Ctrl-C: exit 0) in this boot, after its last On, while it is wanted on; else None.
    asctl never ends one with 0 (Off and a restart signal it: 143), nor does a shutdown today;
    a 0 from another boot is still never taken for one, so resurrect cannot stop if a Claude
    Code to come ended with 0 on SIGTERM. On removes the record before it starts claude."""
    on = e.get("last_on")
    if e.get("want_on") is not True or type(on) is not int:
        return None
    ex = last_exit_full(e["id4"])
    if not ex or ex[0] != 0 or not ex[2] or ex[2] != memory.boot_id() or ex[1] <= on:
        return None
    return ex


def off_if_ended_in_pane(e):
    """Off for an entry whose claude a person ended in its pane (ended_in_pane), its lock held:
    want_on cleared and last_off set to when it ended (its tmux session is left as it is), only
    if want_on and last_on are still what e has; logged. e is updated. True when it was done."""
    ex = ended_in_pane(e)
    if not ex:
        return False
    with registry.changing() as data:
        x = data["entries"].get(e["id4"])
        if not x or x.get("want_on") is not True or x.get("last_on") != e.get("last_on"):
            return False
        x["want_on"], x["last_off"] = False, ex[1]
    e.update(want_on=False, last_off=ex[1])
    events.log("off", e, "its claude was ended in its pane (exit 0: /exit or Ctrl-C), not by asctl: "
                         "no longer wanted on")
    return True


def started_exit(e):
    """The exit record of the claude this start ran (or the one its session now shows: state_of):
    written by the asctl-wrap of a pane of the entry's session (the pane PID it records, which it
    keeps), else None. A wrap of the session before (a restart's off) may write its record late,
    after the start removed the old one."""
    ex = last_exit_full(e["id4"])
    if ex and ex[3] is not None and any(p["pane_pid"] == ex[3] for p in tmuxctl.panes(e["tmux"])):
        return ex
    return None


TYPING_S = 120  # a client with a key this recent: someone may be typing in that pane


def pane_free(e, pane, pane_pid):
    """"" when pane %N of the entry's session is the shell asctl-wrap left after claude ended
    (the same PID, which it keeps through exec), running nothing, not scrolled back, with no
    one typing in the session; else why not. Checked before claude runs there again."""
    ps = tmuxctl.panes(e["tmux"], strict=True)
    if ps is None:
        return "tmux did not list its panes"
    p = next((p for p in ps if p["pane_id"] == pane), None)
    if p is None or len(ps) != 1:
        return f"its tmux session is not that one pane any more"
    if p["pane_pid"] != pane_pid:
        return "its pane runs another process than the one asctl started (respawned or swapped)"
    st = live.proc_stat(pane_pid)
    if not st or st[0] not in live.SHELLS:
        return "its pane does not run a shell"
    if live.children_map().get(pane_pid):
        return "its pane's shell runs something"
    if p["in_mode"]:
        return "its pane is in copy mode (someone is reading it)"
    acts = tmuxctl.client_activity(e["tmux"])
    if acts is None:
        return "tmux did not list its clients"
    if any(time.time() - a < TYPING_S for a in acts):
        return f"someone typed in it in the last {TYPING_S // 60} min"
    return ""


def has_transcript(sid):
    """True when claude has written the conversation's transcript, which it does at its first
    message: only then can --resume take it up (claude exits 1 on one it cannot find), and
    --session-id would no longer start it."""
    pattern = os.path.expanduser(f"~/.claude/projects/*/{glob.escape(sid)}.jsonl")
    return any(os.path.isfile(p) for p in glob.glob(pattern))


def conversation_gone(e):
    """True when asctl saw this conversation's transcript (transcript_seen: its session id) and it
    is no longer there: Claude Code's cleanup deleted it (one not used for cleanupPeriodDays), or a
    person did. A start would begin a new, empty conversation under its id, so it is refused."""
    sid = e.get("session_id")
    return bool(sid) and e.get("transcript_seen") == sid and not has_transcript(sid)


# Claude Code's cleanup (read from its own code, 2.1.334): it deletes a transcript once its last
# write (mtime) is older than cleanupPeriodDays, the largest one of its settings (flag, local,
# project, user, managed), 30 when none sets it; a settings file it cannot read pauses it.
KEEP_DEFAULT = 30
WARN_DAYS = 7  # how long before the earliest deletion its warning shows


def keep_parts():
    """cleanupPeriodDays as asctl can read it: {"yours": the user's settings' (None: not set),
    "managed": the largest of the machine's managed settings (managed-settings.json,
    managed-settings.d/*.json; None: none sets it)}. None when one of them cannot be read, or holds
    a value Claude Code refuses (it then pauses its cleanup)."""
    managed = os.environ.get("ASC_CLAUDE_MANAGED", "/etc/claude-code")  # isolation: the tests' own folder
    files = [("your settings", settings_path()),
             ("managed settings", os.path.join(managed, "managed-settings.json"))]
    try:
        files += [("managed settings", p) for p in sorted(glob.glob(os.path.join(glob.escape(managed), "managed-settings.d", "*.json")))]
    except OSError:
        return None
    got = []
    for where, path in files:
        try:
            with os.fdopen(os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_CLOEXEC), "rb") as f:  # a FIFO: not waited on
                d = json.loads(f.read(1 << 20).decode("utf-8"), parse_constant=_no_constant)  # as Claude Code: no NaN
        except FileNotFoundError:
            continue
        except (OSError, ValueError, RecursionError):
            return None
        if not isinstance(d, dict):
            return None
        v = d.get("cleanupPeriodDays")
        if v is None:
            continue
        if type(v) is not int or v < 1:
            return None
        got.append((v, where))
    return {"yours": next((v for v, where in got if where == "your settings"), None),
            "managed": max((v for v, where in got if where == "managed settings"), default=None)}


def keep_days(parts=False):
    """How many days Claude Code keeps a transcript after its last write, as asctl can know it:
    (days, where), the larger of the user's cleanupPeriodDays ("your settings") and the machine's
    managed ones ("managed settings"), else (30, "the default"). A project's own settings can only
    make it longer, so a date from it is the earliest. None when keep_parts() is: no date said."""
    p = keep_parts() if parts is False else parts
    if p is None:
        return None
    got = [(v, where) for where, v in (("your settings", p["yours"]), ("managed settings", p["managed"])) if v is not None]
    return max(got, key=lambda x: x[0]) if got else (KEEP_DEFAULT, "the default")


def keep_of(yours, managed):
    """The period that applies with these values (keep_days' rule), in days."""
    got = [v for v in (yours, managed) if v is not None]
    return max(got) if got else KEEP_DEFAULT


def delete_from(e, keep):
    """The earliest time (epoch s) Claude Code's cleanup may delete this favorite's conversation: its
    transcript's last write (the newest copy, when a folder move left two) + keep (keep_days());
    None with no transcript, or no period known."""
    sid = e.get("session_id")
    p = past._transcript(sid, os.path.expanduser("~")) if keep and sid else None
    try:
        return int(os.stat(p).st_mtime) + keep[0] * 86400 if p else None
    except OSError:
        return None


def gone_why(e):
    return (f"its conversation is gone: Claude Code no longer has its transcript (its cleanup deletes one "
            f"not used for cleanupPeriodDays, 30 by default; or it was deleted by hand). asctl on "
            f"{e['id4']} --new starts a new conversation under the same name; asctl forget {e['id4']} removes it")


# asctl retention: Claude Code's cleanupPeriodDays, shown, and set in the user's settings only
KEEP_MAX = 36500  # days (100 years); a larger value breaks Claude Code's date math
UNKNOWN_KEEP = ("Claude Code's settings (yours or the managed ones) cannot be read, or hold a cleanupPeriodDays "
                "it refuses: its cleanup is paused until they are fixed by hand")


def settings_path():
    return os.path.expanduser("~/.claude/settings.json")


def tilde(path):
    home = os.path.expanduser("~") + os.sep
    return "~/" + path[len(home):] if path.startswith(home) else path


def keep_said(p):
    """asctl retention's line for keep_parts() p (not None)."""
    days, where = keep_days(p)
    s = f"keep conversations: {days} days ({where})"
    if where == "managed settings" and p["yours"] is not None:
        s += f"; your settings say {p['yours']}, which applies only when longer"
    return s + ". Claude Code deletes a conversation not used for this long, and its other old files."


def old_conversations(days):
    """The conversations Claude Code's next cleanup deletes with a period of days: those whose
    transcript (the newest copy) was last written before now - days. (count, favorites' names)"""
    cut, newest = time.time() - days * 86400, {}
    for p in glob.glob(os.path.join(glob.escape(os.path.expanduser("~")), ".claude", "projects", "*", "*.jsonl")):
        sid = os.path.basename(p)[:-6]
        try:
            m = os.lstat(p).st_mtime
        except OSError:
            continue
        if live.UUID_RE.fullmatch(sid):
            newest[sid] = max(newest.get(sid, 0), m)
    old = {sid for sid, m in newest.items() if m < cut}
    return len(old), sorted(e["tmux"] for e in registry.load()["entries"].values() if e.get("session_id") in old)


def lower_said(days):
    """What lowering the period to days deletes, as said before it is done (the page's confirm too)."""
    n, favs = old_conversations(days)
    if n == 0:
        return (f"No conversation is older than {days} days now. From now on Claude Code's cleanup (about once "
                f"a day) deletes one not used for {days} days, and its other old files too.")
    names = ", ".join(favs[:5]) + (f" and {len(favs) - 5} more" if len(favs) > 5 else "")
    return (f"Claude Code's next cleanup (about once a day) deletes {n} conversation{'' if n == 1 else 's'} not "
            f"used in {days} days" + (f", {len(favs)} of them {'a favorite' if len(favs) == 1 else 'favorites'}: "
                                      f"{names}" if favs else "")
            + f". {'It' if n == 1 else 'They'} can't be brought back. Its other old files go too.")


def _pairs(pairs):
    d = {}
    for k, v in pairs:
        if k in d:
            raise ValueError(f"the key {k!r} is there twice")
        d[k] = v
    return d


def _no_constant(c):
    raise ValueError(f"{c} is not JSON")


def write_keep(days):
    """Set (days) or remove (None) cleanupPeriodDays in ~/.claude/settings.json, every other key
    kept, as Claude Code writes it (2-space JSON); a symlink: its target. The file before is kept as
    <name>.asctl-backup; the new one is a temp file (same mode, fsynced) renamed into place, unless
    the file changed meanwhile. Returns the backup's path, or None when nothing had to change."""
    path = settings_path()
    if not os.path.isdir(os.path.dirname(path)):
        raise RegistryError("there is no ~/.claude: Claude Code has not run as you")
    if os.path.islink(path) and not os.path.exists(path):
        raise RegistryError(f"{tilde(path)} is a symlink to nothing: fix it by hand")
    target = os.path.realpath(path)
    lock = os.open(os.path.join(registry.state_dir(), "claude-settings.lock"), os.O_RDWR | os.O_CREAT | os.O_CLOEXEC, 0o600)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX)
        raw, st = _settings_raw(target)
        try:
            data = json.loads(raw.decode("utf-8"), object_pairs_hook=_pairs, parse_constant=_no_constant) if raw is not None else {}
        except (ValueError, RecursionError) as x:
            raise RegistryError(f"{tilde(path)} does not read as JSON ({x}): fix it by hand")
        if not isinstance(data, dict):
            raise RegistryError(f"{tilde(path)} is not a JSON object: fix it by hand")
        if days is None:
            data.pop("cleanupPeriodDays", None)
        else:
            data["cleanupPeriodDays"] = days
        new = (json.dumps(data, indent=2, ensure_ascii=False) + ("\n" if raw is None or raw.endswith(b"\n") else "")).encode("utf-8")
        if new == raw:
            return None
        backup = target + ".asctl-backup"
        try:
            if raw is not None:
                _write_new(backup, raw, 0o600, None)
            _write_new(target, new, stat.S_IMODE(st.st_mode) if st else 0o600, (raw, st))
        except OSError as x:
            raise RegistryError(f"{tilde(path)} could not be written ({x.strerror}): nothing changed")
        return backup if raw is not None else ""
    finally:
        os.close(lock)


def _settings_raw(target):
    """(bytes, stat) of the settings file, or (None, None) when there is none."""
    try:
        fd = os.open(target, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
    except FileNotFoundError:
        return None, None
    except OSError as x:
        raise RegistryError(f"{tilde(target)} cannot be read: {x.strerror}")
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid():
            raise RegistryError(f"{tilde(target)} is not a file of your own: fix it by hand")
        if st.st_size > 1 << 20:
            raise RegistryError(f"{tilde(target)} is over 1 MB: fix it by hand")
        raw = b""
        while chunk := os.read(fd, 1 << 16):
            raw += chunk
        return raw, st
    finally:
        os.close(fd)


def _write_new(path, data, mode, was):
    """Write data to path: a temp file next to it (mode, fsynced), renamed into place, then the
    folder fsynced. was = (bytes, stat) read before: the file must still be just that (None, None:
    still none), else nothing is written. None: no such check (the backup)."""
    d = os.path.dirname(path)
    fd, tmp = tempfile.mkstemp(prefix="." + os.path.basename(path) + ".asctl-", dir=d)
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        if was is not None:
            raw, st = _settings_raw(path)
            if raw != was[0] or (st and (st.st_ino, st.st_mtime_ns) != (was[1].st_ino, was[1].st_mtime_ns)):
                raise RegistryError(f"{tilde(path)} changed while asctl wrote it (Claude Code may have saved it): "
                                    f"nothing changed; try again")
        os.replace(tmp, path)
    except BaseException:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(tmp)
        raise
    dfd = os.open(d, os.O_RDONLY | os.O_CLOEXEC)
    try:
        os.fsync(dfd)
    finally:
        os.close(dfd)


def claude_argv(e, resurrect=False):
    a = [os.environ.get("ASC_CLAUDE", "claude")]  # isolation: no mutant may change this line
    if e.get("launcher"):  # run in claude's place, with claude's arguments (asctl launcher)
        a = [e["launcher"]]
    # by its transcript, not by "started": a claude started (or favorited) before its first
    # message has none, and is started again as new, on the same session id
    a += ["--resume", e["session_id"]] if has_transcript(e["session_id"]) else ["--session-id", e["session_id"]]
    a += ["--name", e["tmux"], "--permission-mode", start_mode(e)]
    if e.get("rc") or (resurrect and e.get("resurrect")):
        a += ["--remote-control", e.get("rc_title") or e["tmux"]]
    # every start (rc may be turned on while it runs): only the lines of its remote control
    return a + ["--debug=bridge", "--debug-file", rc_log(e["id4"])]


# Modes followed from the transcript as claude takes them, every one --permission-mode takes
# ("default" was manual's old name).
FOLLOW = {"auto": "auto", "manual": "manual", "default": "manual", "acceptEdits": "acceptEdits",
          "dontAsk": "dontAsk", "plan": "plan", "bypassPermissions": "bypassPermissions"}
_modes = {}  # transcript path -> ((size, mtime), (mode, time)): the dashboard asks every 5 s


def last_mode_at(sid, tail=2 << 20):
    """(mode, time) the conversation last ran in: the last permissionMode at the end of its
    transcript (claude writes it with each message and on each change), and the time of that
    record or the last timestamped one before it (None if none in the tail); (None, None) when
    none is found."""
    for path in glob.glob(os.path.expanduser(f"~/.claude/projects/*/{sid}.jsonl")):
        f = live.open_regular(path)
        if f is None:
            continue
        with f:
            st = os.fstat(f.fileno())
            key = (st.st_size, st.st_mtime_ns)
            if path in _modes and _modes[path][0] == key:
                return _modes[path][1]
            f.seek(max(0, st.st_size - tail))
            lines = f.read(tail).split(b"\n")
        found, mode, at = False, None, None
        for line in reversed(lines[1:] if st.st_size > tail else lines):  # the first may be cut
            if b'"permissionMode"' not in line and not (found and b'"timestamp"' in line):
                continue
            try:
                r = json.loads(line.decode("utf-8", "replace"))
            except (ValueError, RecursionError):
                continue
            if not isinstance(r, dict):
                continue
            if not found:
                if not isinstance(r.get("permissionMode"), str):
                    continue
                found, mode = True, r["permissionMode"][:40]
            if isinstance(r.get("timestamp"), str):  # a message carries its own
                at = iso_time(r["timestamp"])
                if at is not None:
                    break
        _modes[path] = (key, (mode, at))
        return mode, at
    return None, None


def last_mode(sid):
    return last_mode_at(sid)[0]


def iso_time(t):
    try:
        return int(datetime.datetime.fromisoformat(t.replace("Z", "+00:00")).timestamp())
    except ValueError:
        return None


def mode_now(s):
    """The mode a running claude s is in: the transcript's, unless that was written before this
    claude started (claude writes its mode only with a message), then the one it was started
    with (its --permission-mode)."""
    m, at = last_mode_at(s["session_id"])
    if m is None or (at is not None and s.get("started_at") and at < s["started_at"]):
        a = live._cmdline(s["pid"]).split(" ")
        if "--permission-mode" in a[:-1]:
            return a[a.index("--permission-mode") + 1][:40]
    return m


def start_mode(e):
    """--permission-mode for a start: the mode the conversation last ran in, whichever it is
    (skip and plan too), so a change made inside claude carries over; a mode not known here or
    none found: the favorite's own mode."""
    own = registry.MODES[e.get("mode", "auto")]
    m = last_mode(e["session_id"]) if e.get("started") and e.get("session_id") else None
    return FOLLOW.get(m) or own


def live_in(e, lv=None):
    """The live claude in the entry's own tmux session (holding its session id first)."""
    lv = live.live() if lv is None else lv
    mine = [s for s in lv if s["pane"] and s["pane"]["session"] == e["tmux"]]
    return next((s for s in mine if s["session_id"] == e.get("session_id")), mine[0] if mine else None)


def live_for(e, lv=None):
    """Any live claude of an entry: in its tmux session, else holding its session id anywhere.
    Only for refusing a duplicate start or showing state: never for signalling."""
    lv = live.live() if lv is None else lv
    return live_in(e, lv) or next((s for s in lv if s["session_id"] == e.get("session_id")), None)


# --- commands ---------------------------------------------------------------------------

def cmd_live(args):
    data = registry.load()
    by_sid = {e.get("session_id"): e["id4"] for e in data["entries"].values()}
    lv = live.live()
    if not lv:
        out("no live claude")
    for s in lv:
        where = f"{s['pane']['session']} {s['pane']['pane_id']}" if s["pane"] else "(not in tmux)"
        h = s["host"] or {}  # a background job shown in a claude's pane: that claude's favorite
        fav = by_sid.get(s["session_id"]) or by_sid.get(h.get("session_id")) or "-"
        job = f"  (a background job, shown by claude {h['pid']})" if h else ""
        out(f"{s['pid']:>8}  {s['session_id']}  {s['status']:<7} fav={fav:<4}  {where:<24} {s['cwd']}{job}")
    unknown = [s for s in live.read_sessions() if not s["ok"]]
    if unknown:
        out(f"{len(unknown)} session file(s) in an unknown format: shown nowhere, never acted on")
    return 0


def state_of(e, lv, up_sessions=None):
    s = live_for(e, lv)
    up = tmuxctl.has_session(e["tmux"]) if up_sessions is None else e["tmux"] in up_sessions
    if s and up:
        return "on", s
    if s:
        return "on (outside its tmux session)", s
    if up and awaiting(e):  # its start left its claude at a prompt: which one, as its screen shows now
        return ("waiting for trust" if trust_prompt(tmuxctl.capture(e["tmux"]), e["cwd"]) else "waiting at a prompt"), None
    if up:
        ex = started_exit(e)  # a restart's old pane may write its record late: never shown for the new one
        if ex and ex[0] in (137, 143):
            return f"ended by a signal ({ex[0]}), tmux up", None
        return ("tmux up, claude ended" + (f" ({ex[0]})" if ex else "")), None
    return ("off" if not e.get("want_on") else "off (wanted on)"), None


def cmd_list(args):
    data = registry.load()
    if not data["entries"]:
        out("no favorites (asctl live, then asctl fav)")
    lv, keep = live.live(), keep_days()
    for e in sorted(data["entries"].values(), key=lambda e: e["tmux"]):
        st = mark_of(e["id4"]) or state_of(e, lv)[0]  # an action of asctl's on it: what it does
        flags = ",".join(f for f, on in (("rc", e.get("rc")), ("resurrect", e.get("resurrect"))) if on) or "-"
        at = None if conversation_gone(e) else delete_from(e, keep)
        st += " (conversation deleted)" if conversation_gone(e) else ""
        if at is not None and at - time.time() < WARN_DAYS * 86400:
            st += f" (Claude Code can delete its conversation from {time.strftime('%-d %b', time.localtime(at))})"
        lw = entry_launcher_why(e)
        run = f"  launcher={tilde(str(e['launcher']))}" + (f" (can't be used: {lw})" if lw else "") if e.get("launcher") else ""
        out(f"{e['id4']}  {e['tmux']:<24} {st:<34} mode={e.get('mode', 'auto'):<6} {flags:<12} {e['cwd']}{run}")
    return 0


def cmd_fav(args):
    ref, name, whole = args.ref, args.name, args.whole_session
    lv = live.live()
    s = next((x for x in lv if ref in (str(x["pid"]), x["session_id"], (x["pane"] or {}).get("pane_id"))), None)
    if s and args.cwd is not None:
        raise RegistryError("--cwd is for a past conversation: a running claude's folder is its own")
    given = new_folder(args.cwd) if args.cwd is not None else None
    launcher = launcher_arg(args.launcher) if args.launcher is not None else None
    with registry.changing() as data:
        sid = s["session_id"] if s else ref
        if any(e.get("session_id") == sid for e in data["entries"].values()):
            raise RegistryError(f"session {sid} is already a favorite")
        if s:
            cwd, title, started = s["cwd"], s["name"], True
        else:
            if not live.UUID_RE.fullmatch(ref):
                raise RegistryError(f"no live claude {ref!r}, and it is not a session id")
            got = past.conversation(ref)
            if not got:
                raise RegistryError(f"no conversation {ref} under ~/.claude/projects")
            cwd, title, started = given or got["cwd"], got["title"], True
            if not cwd:
                raise RegistryError(f"the folder conversation {ref} was started in is not known (none in its "
                                    f"transcript matches where Claude Code keeps it): asctl fav {ref} --cwd FOLDER")
            if not os.path.isdir(cwd):
                raise RegistryError(f"conversation {ref} was started in {cwd}, which no longer exists: "
                                    f"asctl fav {ref} --cwd FOLDER")
        name = registry.check_name(name) if name else registry.slug(title or os.path.basename(cwd))
        taken = tmuxctl.sessions()
        id4 = registry.new_id4(data, taken)
        tmux = f"{name}-{id4}"
        if s and s["pane"]:
            owner = next((e for e in data["entries"].values() if e["tmux"] == s["pane"]["session"]), None)
            if owner:
                raise RegistryError(f"this claude runs in {owner['tmux']!r}, the tmux session of favorite "
                                    f"{owner['id4']}; move it to a session of its own first")
            others = [p for p in tmuxctl.panes(s["pane"]["session"]) if p["pane_id"] != s["pane"]["pane_id"]]
            if others and not whole:
                raise RegistryError(f"this claude shares tmux session {s['pane']['session']!r} with {len(others)} "
                                    "other pane(s): Off would close them all. Use --whole-session to accept that, "
                                    "or move the claude to a session of its own")
            if tmuxctl.run("rename-session", "-t", "=" + s["pane"]["session"], tmux).returncode != 0:
                raise RegistryError(f"could not rename tmux session {s['pane']['session']!r} to {tmux!r}")
            out(f"tmux session {s['pane']['session']!r} renamed to {tmux!r}")
        elif tmux in taken:
            raise RegistryError(f"tmux session {tmux!r} exists")
        t = registry.now()
        data["entries"][id4] = {
            "id4": id4, "name": name, "tmux": tmux, "cwd": cwd, "session_id": sid, "lineage": [],
            "started": started, "rc": bool(s and s["rc"]), "rc_title": tmux, "mode": "auto",
            "resurrect": False, "want_on": bool(s), "note": "", "created": t,
            "last_on": t if s else None, "last_off": None,
        }
        if has_transcript(sid):  # a conversation that had its first message (see conversation_gone)
            data["entries"][id4]["transcript_seen"] = sid
        if launcher:  # a running claude's: from its next start
            data["entries"][id4]["launcher"] = launcher
    say("fav", data["entries"][id4], f"favorited {id4} {tmux} ({cwd})" + (f", launcher {tilde(launcher)}" if launcher else ""),
        session=sid)
    return 0


def new_folder(path):
    """The folder of a new favorite, checked: an absolute path (or ~/...), its real path a folder
    in the user's home (not the home itself), no part of it hidden, and the home and every folder
    from it down to this one the user's own and writable by no one else (others not at all, the
    group only when it is the user's own: no one else can swap what claude then runs in). Else
    RegistryError."""
    registry.check_path(path)
    p = os.path.expanduser(path) if path == "~" or path.startswith("~/") else path
    if not os.path.isabs(p):
        raise RegistryError(f"{path!r} is not an absolute path (or ~/...)")
    home, real = os.path.realpath(os.path.expanduser("~")), os.path.realpath(p)
    rel = os.path.relpath(real, home)
    if real == home:
        raise RegistryError("not the home folder itself: a folder in it")
    if rel == ".." or rel.startswith(".." + os.sep):
        raise RegistryError(f"{real} is not in your home folder")
    parts = rel.split(os.sep)
    if any(x.startswith(".") for x in parts):
        raise RegistryError(f"{real} is a hidden folder, or in one")
    if not os.path.isdir(real):
        raise RegistryError(f"{real} is not a folder")
    registry.check_path(real)  # a link's target too: no control or format character shown later
    for i in range(len(parts) + 1):
        d = os.path.join(home, *parts[:i])
        st = os.lstat(d)
        if st.st_uid != os.getuid() or st.st_mode & 0o002 or (st.st_mode & 0o020 and st.st_gid != os.getgid()):
            raise RegistryError(f"{d} is not yours, or others can write to it")
    return real


def _own_folders(real_dir, home):
    """"" when real_dir (a real path) is in home, and home and every folder from it down to
    real_dir are the user's own and writable by no one else (the group only when it is the
    user's own: as new_folder); else why not. Hidden folders count as any other."""
    rel = os.path.relpath(real_dir, home)
    if rel == os.pardir or rel.startswith(os.pardir + os.sep):
        return f"{real_dir} is not in your home folder"
    parts = [] if rel == os.curdir else rel.split(os.sep)
    for n in range(len(parts) + 1):
        d = os.path.join(home, *parts[:n])
        try:
            st = os.lstat(d)
        except OSError as x:
            return f"{d}: {x.strerror}"
        if not stat.S_ISDIR(st.st_mode):
            return f"{d} is not a folder"
        if st.st_uid != os.getuid() or st.st_mode & stat.S_IWOTH or (st.st_mode & stat.S_IWGRP and st.st_gid != os.getgid()):
            return f"{d} is not yours, or others can write to it"
    return ""


def launcher_why(path):
    """"" when path (absolute) may run a favorite's claude in its place (asctl launcher), else why
    not: a file in the user's home, the user's own, executable by them and writable by no one
    else (group or others), every folder from the home down to it and down to a link's own folder
    as _own_folders has it, not named claude (a script by that name runs as a process named
    claude, which asctl would take for one), its path and real path free of control and format
    characters. Checked when set and again at every start; the file is looked at, never read."""
    try:
        registry.check_path(path)
        if not os.path.isabs(path):
            return "not an absolute path (or ~/...)"
        home, real = os.path.realpath(os.path.expanduser("~")), os.path.realpath(path)
        registry.check_path(real)
    except RegistryError:
        return "a path of 1 to 4096 characters, none a control or format character, is needed"
    if "claude" in (os.path.basename(path), os.path.basename(real)):
        return "it is named claude (asctl would take it for a claude while it runs): give it another name"
    why = _own_folders(os.path.realpath(os.path.dirname(path)), home) or _own_folders(os.path.dirname(real), home)
    if why:
        return why
    try:
        st = os.lstat(real)
    except FileNotFoundError:
        return "it does not exist"
    except OSError as x:
        return x.strerror or "it cannot be looked at"
    if not stat.S_ISREG(st.st_mode):
        return "it is not a file"
    if st.st_uid != os.getuid():
        return "it is not yours"
    if st.st_mode & 0o022:
        return "others can write to it"
    if not st.st_mode & 0o100:
        return "it is not executable (chmod u+x)"
    return ""


def launcher_arg(path):
    """A launcher given to asctl launcher, fav or new: an absolute path (or ~/...), kept as given
    (a link stays a link: its target is checked at each start), checked (launcher_why); else
    RegistryError."""
    p = os.path.expanduser(path) if path.startswith("~/") else path
    why = launcher_why(p)
    if why:
        raise RegistryError(f"launcher {path}: {why}")
    return os.path.normpath(p)


def entry_launcher_why(e):
    """Why the entry's launcher cannot be used now ("" when it has none, or it can)."""
    p = e.get("launcher")
    if not p:
        return ""
    return launcher_why(p) if isinstance(p, str) else "not a path"


def launcher_refused(e):
    """Why the entry's launcher stops a start ("" when it has none, or it may run): a start never
    falls back to claude itself."""
    why = entry_launcher_why(e)
    return f"launcher {tilde(str(e['launcher']))}: {why}; nothing was started (asctl launcher {e['id4']} - clears it)" if why else ""


def cmd_new(args):
    cwd = new_folder(args.folder)
    name = registry.check_name(args.name)  # the session's name, given: never made up from the folder
    launcher = launcher_arg(args.launcher) if args.launcher is not None else None
    if not args.force_memory:
        why = memory.gate()
        if why:
            raise RegistryError(f"{why} (asctl new --force-memory starts it anyway)")
    sid = str(uuid.uuid4())
    with registry.changing() as data:
        taken = tmuxctl.sessions()
        id4 = registry.new_id4(data, taken)
        tmux = f"{name}-{id4}"
        if tmux in taken:
            raise RegistryError(f"tmux session {tmux!r} exists")
        t = registry.now()
        data["entries"][id4] = {
            "id4": id4, "name": name, "tmux": tmux, "cwd": cwd, "session_id": sid, "lineage": [],
            "started": False, "rc": args.rc, "rc_title": tmux, "mode": args.mode,
            "resurrect": False, "want_on": False, "note": "", "created": t, "last_on": None, "last_off": None,
        }
        if launcher:
            data["entries"][id4]["launcher"] = launcher
        e = dict(data["entries"][id4])
    say("new", e, f"new session {id4} {tmux} ({cwd})" + (f", launcher {tilde(launcher)}" if launcher else ""), session=sid)
    # all or nothing: a new favorite whose claude did not come up goes again, with its session
    with registry.entry_lock(id4, wait=True):
        try:
            r = _on(id4, args.force_memory, new=True)
        except BaseException:
            _drop_new(e, "its start failed")
            raise
        if r != 0:
            _drop_new(e, "its claude did not come up")
        return r


def _drop_new(e, why):
    """A new favorite that did not start, and its tmux session (claude at a prompt, or the shell
    asctl-wrap left), gone again. Its exit record goes too (harmless if written after: a start
    counts only its own pane's)."""
    tmuxctl.kill_session(e["tmux"])
    with registry.changing() as data:
        data["entries"].pop(e["id4"], None)
    try:
        os.unlink(exit_file(e["id4"]))
    except FileNotFoundError:
        pass
    events.log("forget", e, f"forgot {e['id4']} {e['tmux']}: {why}")


TRUST_NEW = "Trust this folder?"  # 2.1.353's title, then its folder, then TRUST_WHY
TRUST_WHY = "Files here can run code"
TRUST_BAR = "│ "  # before each line of a folder that wraps (one that fits: none)


def _prompt_lines(screen):
    """The folder Claude Code's trust prompt names, and the prompt's lines from its last title on,
    when that is among the last 20 lines on screen; else ("", None). Two layouts: up to 2.1.352
    the folder is the lines from "Accessing workspace:" to the title "Quick safety check: ...";
    from 2.1.353 the title is "Trust this folder?" and the folder the lines from it to the one
    that starts "Files here can run code" ("" without that line): one line when it fits, or each
    line led by "│ " when it wraps (tried on 2.1.354), never a mix. A long path wraps: its lines
    joined. Lines stripped, the empty ones left out (a space at a wrap point is lost: the folder is
    only ever compared with the claude's own, so such a folder is not taken, never another one)."""
    lines = [l.strip() for l in screen.splitlines() if l.strip()]
    q = next((k for k in range(len(lines) - 1, max(len(lines) - 20, 0) - 1, -1)
              if lines[k].startswith("Quick safety check:") or lines[k] == TRUST_NEW), None)
    if q is None:
        return "", None
    if lines[q] == TRUST_NEW:
        w = next((k for k in range(q + 1, len(lines)) if lines[k].startswith(TRUST_WHY)), None)
        f = lines[q + 1:w] if w is not None else []
        if f and all(l.startswith(TRUST_BAR) for l in f):
            return "".join(l[len(TRUST_BAR):] for l in f), lines[q:]
        return (f[0] if len(f) == 1 else ""), lines[q:]
    a = next((k for k in range(q - 1, -1, -1) if lines[k] == "Accessing workspace:"), None)
    return ("" if a is None else "".join(lines[a + 1:q])), lines[q:]


def trust_prompt(screen, cwd):
    """True only for Claude Code's own trust prompt for this folder: its fixed lines, in
    order, as the last lines on screen (a transcript that quotes them does not count), naming
    exactly this folder. Its footer in either case: "enter to confirm" since 2.1.351."""
    folder, rest = _prompt_lines(screen)
    if rest is None:
        return False
    return (any(l.endswith("No, exit") for l in rest) and any(l.endswith("Yes, I trust this folder") for l in rest)
            and rest[-1].lower().startswith("enter to confirm") and folder == cwd)


def _footer(line):
    """Whether a line is a dialog's footer: hints split by "·", one of them "Enter to confirm ..."
    or one that says what Esc does, as "Space to select · Esc to reject all"; in lower case since
    2.1.351, so read in either case. A spinner's "esc to interrupt" (as in "(3s · esc to
    interrupt)") is no dialog's."""
    return any(h.startswith(("enter to confirm", "esc to ")) and not h.startswith("esc to interrupt")
               for h in (p.strip().lower() for p in line.split("·")))


def _dialog(screen):
    """The lines of the dialog Claude Code shows as the last lines on screen (its footer the last
    line, as "Space to select · Esc to reject all": _footer), from the line after the last rule
    above it, within the last 20 lines; else None. Lines stripped, the empty ones left out."""
    lines = [l.strip() for l in screen.splitlines() if l.strip()][-20:]
    if not lines or not _footer(lines[-1]):
        return None
    r = next((k for k in range(len(lines) - 1, -1, -1) if set(lines[k]) == {"─"}), -1)
    return lines[r + 1:] if len(lines) - r > 2 else None  # a title and the footer at least


def prompt_title(screen):
    """The first line of the dialog of Claude Code's on screen (its title, as "New MCP server found
    in this project: x"), cut to 200 characters; "" when none shows."""
    d = _dialog(screen)
    return d[0][:200] if d else ""


MCP_MAX = 1 << 20
# Claude Code's prompts for new MCP servers of the project, as 2.1.319 draws them: for one server
# (Esc: "cancel", the same as "Continue without using this MCP server", wherever the selection is),
MCP_TITLE = "New MCP server found in this project: "
MCP_CHOICES = ("Use this MCP server", "Use this and all future MCP servers in this project",
               "Continue without using this MCP server")
# Its footer: "cancel" as 2.1.319 drew it, "reject" by 2.1.340, in lower case since 2.1.351 (compared
# in lower case).
MCP_FOOTS = ("enter to confirm · esc to cancel", "enter to confirm · esc to reject")
# and for several (Esc: "reject all", whatever is ticked; Enter would take the ticked ones, all at first)
MCP_MANY = re.compile(r"([0-9]{1,4}) new MCP servers found in this project")
MCP_MANY_LINES = ("Select any you wish to enable.", "Enable selected")
MCP_ROW = re.compile(r"(?:❯ )?\[[✔ ]\] (.+)")
MCP_MANY_FOOT = "space to select · esc to reject all"


def mcp_servers(cwd):
    """The names of the MCP servers the folder's .mcp.json declares ("mcpServers"); none when it is
    missing, not a regular file (a FIFO there is never waited on), over MCP_MAX bytes, or not that
    JSON."""
    try:
        with open(os.open(os.path.join(cwd, ".mcp.json"), os.O_RDONLY | os.O_NONBLOCK), "rb") as f:
            st = os.fstat(f.fileno())
            if not stat.S_ISREG(st.st_mode) or st.st_size > MCP_MAX:
                return set()
            servers = json.loads(f.read(MCP_MAX + 1)).get("mcpServers")
    except (OSError, ValueError, AttributeError, RecursionError):
        return set()
    return set(servers) if isinstance(servers, dict) else set()


def mcp_prompt(screen, cwd):
    """The servers (a tuple, in screen order) Claude Code's prompt for new MCP servers of the project
    asks about, when it is the dialog on screen, every line it needs for Esc to mean "none used" in
    place, each server one the folder's .mcp.json declares; else None. For one: the title naming it,
    its three choices, its footer. For several: the title's count the rows listed (a list too long
    to show whole scrolls: not this), no name twice, its fixed lines, its footer."""
    d = _dialog(screen)
    if not d:
        return None
    if d[0].startswith(MCP_TITLE):
        names = [d[0][len(MCP_TITLE):]]
        if not {l.lstrip("❯").strip() for l in d} >= set(MCP_CHOICES) or d[-1].lower() not in MCP_FOOTS:
            return None
    else:
        m = MCP_MANY.fullmatch(d[0])
        names = [r.group(1) for r in map(MCP_ROW.fullmatch, d) if r]
        if (not m or int(m.group(1)) != len(names) or len(set(names)) != len(names)
                or not set(MCP_MANY_LINES) <= set(d) or d[-1].lower() != MCP_MANY_FOOT):
            return None
    return tuple(names) if set(names) <= mcp_servers(cwd) else None


class AtPrompt(RegistryError):
    """Claude Code asks something at start that asctl does not answer: a start leaves its claude
    waiting there. title: the prompt's first line ("trust" for the trust prompt)."""

    def __init__(self, msg, title):
        super().__init__(msg)
        self.title = title


class Untrusted(AtPrompt):
    """Claude Code asks whether to trust the folder: a start leaves its claude waiting there."""

    def __init__(self, cwd):
        super().__init__(f"Claude Code asks whether to trust {cwd}", "trust")


def _stopped_at(e, screen, sure):
    """Untrusted at the trust prompt for the entry's folder; AtPrompt at another dialog of Claude
    Code's, once sure (the same one in two looks running, or as the wait ended); else its title."""
    if trust_prompt(screen, e["cwd"]):
        raise Untrusted(e["cwd"])
    title = prompt_title(screen)
    if title and sure(title):
        raise AtPrompt(f"Claude Code asks: {title!r}", title)
    return title


def wait_started(e, new=False, timeout=40):
    """Wait for the claude of a just-started session: it, or None. Claude Code's trust prompt for
    the entry's folder is never answered here (only asctl trust, on a person's word): Untrusted
    once it shows. new (the start of a favorite just made, or asctl trust after it): its prompt for
    new MCP servers of the folder's .mcp.json is answered Esc, none used (MCP servers off first),
    once a prompt (mcp_no); any other start leaves that prompt, as any other dialog of Claude
    Code's: AtPrompt. Its claude is left waiting at the prompt it stopped at."""
    end = time.time() + timeout
    seen, said = "", set()
    while time.time() < end:
        time.sleep(0.5)
        if not tmuxctl.has_session(e["tmux"]):
            return None
        s = live_in(e)
        if s:
            return s
        if started_exit(e):  # claude ended already
            return None
        screen = tmuxctl.capture(e["tmux"])
        names = mcp_prompt(screen, e["cwd"]) if new else None
        if names is not None and names not in said:
            said.add(names)
            mcp_no(e, names, prompt_title(screen))
            seen = ""
            continue
        prev = seen
        seen = _stopped_at(e, screen, lambda t: t == prev)  # one look could catch it half drawn
    if tmuxctl.has_session(e["tmux"]) and not live_in(e) and not started_exit(e):
        _stopped_at(e, tmuxctl.capture(e["tmux"]), lambda t: True)  # drawn as the wait ended
    return None


def mcp_no(e, names, title):
    """Esc at Claude Code's prompt titled title for the new MCP servers names: none used. Never
    Enter, which takes what is selected or ticked. In the one pane of the entry's session, not in
    copy mode, the prompt checked again there just before; logged. AtPrompt when that is not so
    (nothing pressed), or when the prompt still shows 5 s later."""
    ps = tmuxctl.panes(e["tmux"], strict=True)
    pane = ps[0]["pane_id"] if ps and len(ps) == 1 and not ps[0]["in_mode"] else None
    if pane is None or mcp_prompt(tmuxctl.capture_pane(pane), e["cwd"]) != names:
        raise AtPrompt(f"Claude Code asks: {title!r} (not answered: its session is not that one pane, the "
                       f"pane is in copy mode, or the prompt changed)", title)
    tmuxctl.send_pane(pane, "Escape")
    many = len(names) > 1
    events.log("mcp", e, f"Claude Code asked whether to use MCP server{'s' if many else ''} {', '.join(names)} of "
                         f"{e['cwd']}/.mcp.json: {'none' if many else 'not'} used (Esc; MCP servers off first for a "
                         f"new favorite; /mcp in claude turns one on)")
    end = time.time() + 5  # the prompt goes once claude has the answer
    while time.time() < end:
        if mcp_prompt(tmuxctl.capture_pane(pane), e["cwd"]) != names:
            return
        time.sleep(0.25)
    raise AtPrompt(f"Claude Code asks: {title!r} (still shown 5 s after Esc: the answer was not taken)", title)


def awaiting(e):
    """True while the claude a start left at a prompt of Claude Code's (the trust prompt, or another:
    the mark, awaiting_trust, keeps the name it got for the trust prompt) may still wait there: the
    entry marked by that start, the pane it started claude in still in its session (the same pane
    id and PID: not a session of the same name made since), its claude not ended. (No live claude
    in it is the caller's to check.)"""
    m = e.get("awaiting_trust")
    if not isinstance(m, dict) or started_exit(e):
        return False
    return any(p["pane_id"] == m.get("pane") and p["pane_pid"] == m.get("pane_pid") for p in tmuxctl.panes(e["tmux"]))


def at_trust_prompt(e, lv=None):
    """The pane %N where the entry's claude waits at Claude Code's trust prompt for the entry's
    folder, else None: marked by its start (awaiting), the one pane of its session, no live claude
    in it yet, the prompt the last lines on its screen, the pane not in copy mode (keys would
    scroll it)."""
    if not awaiting(e):
        return None
    ps = tmuxctl.panes(e["tmux"], strict=True)
    if not ps or len(ps) != 1 or live_in(e, lv):
        return None
    return ps[0]["pane_id"] if trust_prompt(tmuxctl.capture_pane(ps[0]["pane_id"]), e["cwd"]) and not ps[0]["in_mode"] else None


def at_start_prompt(e, lv=None):
    """True while the entry's claude waits at the prompt of Claude Code's its start left it at (the
    trust prompt or another): marked by that start (awaiting), the one pane of its session, no live
    claude in it yet, a dialog of Claude Code's the last lines on its screen."""
    if not awaiting(e):
        return False
    ps = tmuxctl.panes(e["tmux"], strict=True)
    if not ps or len(ps) != 1 or live_in(e, lv):
        return False
    return _dialog(tmuxctl.capture_pane(ps[0]["pane_id"])) is not None


YES = "❯ Yes, I trust this folder"


def yes_selected(screen):
    """True when the trust prompt on screen has its Yes selected, and only it: looked for only in
    the prompt's own lines, never in a transcript above it that quotes them."""
    rest = _prompt_lines(screen)[1]
    return rest is not None and [l for l in rest if l.startswith("❯")] == [YES]


def cmd_trust(args):
    e = registry.find(registry.load(), args.id)
    with registry.entry_lock(e["id4"]):
        return _trust(e["id4"])


@marked("starting")
def _trust(id4):
    """Yes to Claude Code's trust prompt for the entry's folder, in the pane where its start left
    claude waiting (at_trust_prompt), then the rest of that start (_came_up). Claude Code selects
    "No, exit" first: Down, the move seen, then Enter. The entry's lock held."""
    e = registry.find(registry.load(), id4)
    try:
        ok = new_folder(e["cwd"]) == e["cwd"]
    except (RegistryError, OSError) as x:
        ok, why = False, str(x)
    else:
        why = f"{e['cwd']} is not its own real path"
    if not ok:
        raise RegistryError(f"asctl trusts only a folder New session would take: {why} "
                            f"(trust it in its pane by hand, if you mean to)")
    pane = at_trust_prompt(e)
    if pane is None:
        raise RegistryError(f"no claude of {e['tmux']} waits at Claude Code's trust prompt for {e['cwd']}"
                            if not awaiting(e) else
                            f"Claude Code's trust prompt for {e['cwd']} does not show in {e['tmux']!r} (its one "
                            f"pane, not in copy mode), or its claude is up already: nothing answered")
    if not yes_selected(tmuxctl.capture_pane(pane)):
        tmuxctl.send_pane(pane, "Down")
        time.sleep(0.5)
    if at_trust_prompt(e) != pane or not yes_selected(tmuxctl.capture_pane(pane)):
        raise ActionFailed("its trust prompt changed while it was answered; Enter not pressed (Down may have been)")
    mark_now(id4)  # trust: from Enter until its claude is up
    tmuxctl.send_pane(pane, "Enter")
    events.log("trusted", e, f"answered Claude Code's trust prompt for {e['cwd']}: yes")
    end = time.time() + 5  # the prompt goes once claude has the answer
    while time.time() < end and trust_prompt(tmuxctl.capture_pane(pane), e["cwd"]):
        time.sleep(0.25)
    mark = e["awaiting_trust"]
    mode, rc = mark.get("mode") if isinstance(mark.get("mode"), str) else "?", mark.get("rc") is True
    new = mark.get("new") is True  # after a new favorite's start: its MCP prompt answered as at that start
    try:
        s = wait_started(e, new)
    except Untrusted:
        raise ActionFailed("its trust prompt still shows: the answer was not taken")
    except AtPrompt as x:  # trusted; Claude Code asks something more
        return _left_waiting(e, mode, rc, x, True, new)
    finally:
        mark_done(id4)  # trusted: its claude is up, at another prompt, or did not come up
    if not s:
        return _not_up(e)
    return _came_up(e, s, mode, rc, False, True)


def cmd_on(args):
    e = registry.find(registry.load(), args.id)
    with registry.entry_lock(e["id4"]):
        return _on(e["id4"], args.force_memory, fresh=args.new)


# systemctl --user start asctl-tmux.service: a second or two, or longer when the user's tmux config
# holds the start (a plugin line). Past this only systemctl is cut: tmux answers, and takes sessions,
# while its config still loads, so the server_pid() after it finds the server; and the start
# itself ends within tmuxctl.start_server's 60 s, before systemd's 90 s start limit.
SYSTEMCTL_S = 30


def ensure_server():
    """The tmux server's PID; with none running, asctl-tmux.service is started first (the
    server-owner rule: the server is that unit's, never this process's)."""
    pid = tmuxctl.server_pid()
    if pid is not None:
        return pid
    cmd = [os.environ.get("ASC_SYSTEMCTL", "systemctl"), "--user", "start", "asctl-tmux.service"]  # isolation: no mutant may change this line
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=SYSTEMCTL_S, stdin=subprocess.DEVNULL)
        why = (r.stderr or r.stdout).strip() if r.returncode != 0 else ""
    except subprocess.TimeoutExpired:
        why = f"no answer in {SYSTEMCTL_S} s"
    except OSError as x:
        why = str(x)
    pid = tmuxctl.server_pid()
    if pid is None:
        raise RegistryError("no tmux server is running, and asctl-tmux.service did not start one"
                            + (f": {why}" if why else ""))
    return pid


@marked("starting")
def _on(id4, force_memory, loud=True, pane=None, pane_pid=None, starting=None, resurrect=False, new=False, again=None, fresh=False):
    """On, with the entry's lock held. pane, pane_pid: a pane %N of the entry's own tmux session
    whose claude ended, and the PID asctl-wrap left there (the watcher's restart): claude runs
    there again in place of its shell (the session and anyone attached stay), after the same
    checks and pane_free just before. starting: called once nothing can refuse any more.
    resurrect: asctl boot's start (with rc when resurrect is on, as claude_argv says). A claude
    that Claude Code asks whether to trust its folder is left waiting at that prompt, the entry
    marked (awaiting_trust): asctl trust answers it. new: the start of a favorite just made (asctl
    new): its prompt for new MCP servers is answered, none used (wait_started). again: the
    command that starts it past the memory gate (asctl on ID --force-memory by default). fresh
    (asctl on --new): a favorite whose conversation is gone (conversation_gone) starts a new one;
    without it, such a start is refused, and with it, any other."""
    e = registry.find(registry.load(), id4)
    if pane is not None:
        server = tmuxctl.server_pid()  # a pane to start in: its server, never a new one
        if server is None:
            raise RegistryError("no tmux server is running")
    else:
        server = ensure_server()
    if pane is None and tmuxctl.has_session(e["tmux"]):
        raise RegistryError(f"tmux session {e['tmux']!r} already exists")
    if pane is not None:
        why = pane_free(e, pane, pane_pid)
        if why:
            raise RegistryError(why)
    if live_for(e):
        raise RegistryError(f"a live claude already holds session {e['session_id']}")
    blockers = live.unreadable_blockers(e["session_id"])
    if blockers:
        raise RegistryError(f"session file(s) asctl cannot read or check may belong to a claude holding this "
                            f"session: {', '.join(blockers)}; on refused")
    if not os.path.isdir(e["cwd"]):
        raise RegistryError(f"folder {e['cwd']} does not exist (asctl cwd {e['id4']} FOLDER gives it another)")
    why = launcher_refused(e)
    if why:
        raise RegistryError(why)
    if conversation_gone(e) != fresh:
        raise RegistryError(gone_why(e) if not fresh else f"--new is only for a favorite whose conversation is gone, "
                            f"and this one's is not (asctl on {e['id4']})")
    if not force_memory:
        why = memory.gate(e.get("rss_kb"))
        if why:
            raise RegistryError(f"{why} ({again or 'asctl on ' + e['id4'] + ' --force-memory'} starts it anyway)")
    mark_now(id4)  # On: past every refusal
    with registry.changing() as data:
        e = registry.find(data, e["id4"])
        e["want_on"], e["last_on"] = True, registry.now()
        argv = claude_argv(e, resurrect)
        if "--resume" in argv:
            e["transcript_seen"] = e["session_id"]
        else:
            e.pop("transcript_seen", None)  # none yet, or gone and started anew (--new)
        e["started"] = True
        e.pop("awaiting_trust", None)
    mode, rc = argv[argv.index("--permission-mode") + 1], "--remote-control" in argv
    for f in (exit_file(e["id4"]), rc_log(e["id4"])):  # each of the claude before (never a link followed)
        try:
            os.unlink(f)
        except FileNotFoundError:
            pass
    wrap = os.path.join(HERE, "bin", "asctl-wrap")
    if starting:
        starting()
    if pane is not None and (tmuxctl.server_pid() != server or pane_free(e, pane, pane_pid)):
        raise ActionFailed(f"its pane changed just before claude would start there; nothing was started "
                           f"(it is marked on)")
    if pane is None:
        r = tmuxctl.new_session(e["tmux"], e["cwd"], [wrap, exit_file(e["id4"])] + argv)
    else:
        r = tmuxctl.respawn(pane, e["cwd"], [wrap, exit_file(e["id4"])] + argv)
    if r.returncode != 0:
        raise ActionFailed(f"tmux {'new-session' if pane is None else 'respawn-pane'} failed: {r.stderr.strip()} "
                           f"(it is marked on)")
    if tmuxctl.server_pid() != server:
        # The server ended between the check and new-session, which then started one of its
        # own under asctl. Close that session: the new server, empty, exits with it. (A respawn
        # never starts a server; a pane %N names nothing on another one: nothing to close.)
        if pane is None:
            tmuxctl.kill_session(e["tmux"])
        raise ActionFailed("the tmux server ended while starting; nothing was started (it is marked on)")
    try:
        s = wait_started(e, new)
    except AtPrompt as x:
        return _left_waiting(e, mode, rc, x, loud, new)
    finally:
        mark_done(id4)  # its claude is up, at a prompt, or did not come up: its state says which
    if not s:
        return _not_up(e)
    return _came_up(e, s, mode, rc, force_memory, loud)


def _left_waiting(e, mode, rc, x, loud, new):
    """A start whose claude Claude Code keeps at a prompt (x: Untrusted, or another AtPrompt): the
    entry marked (awaiting_trust) with the start's mode and rc, whether it was a new favorite's (new:
    for asctl trust after it), its pane as started, and the prompt ("trust", or its title), so the
    watcher leaves it and the page tells; logged; 0."""
    ps = tmuxctl.panes(e["tmux"], strict=True) or []
    p = ps[0] if len(ps) == 1 else {}  # its pane, as started (another since: none, no trust)
    with registry.changing() as data:
        registry.find(data, e["id4"])["awaiting_trust"] = {"since": registry.now(), "mode": mode, "rc": rc,
                                                           "pane": p.get("pane_id"), "pane_pid": p.get("pane_pid"),
                                                           "prompt": x.title, "new": new}
    if isinstance(x, Untrusted):
        kind, msg = "untrusted", (f"{e['tmux']}: its claude waits: Claude Code asks whether to trust {e['cwd']}, not "
                                  f"answered (Trust folder on the page, or asctl trust {e['id4']}; Off closes it)")
    else:
        kind, msg = "prompt", (f"{e['tmux']}: its claude waits: {x}; answer it in its pane (tmux attach -t "
                               f"={e['tmux']}); Off closes it")
    events.log(kind, e, msg)
    if loud:
        out(f"waiting: {msg}")
    return 0


def _not_up(e):
    """A start whose claude did not come up: said on stderr, logged; 1."""
    ex = started_exit(e)
    who = "its launcher or claude" if e.get("launcher") else "claude"  # one that ends before its exec: its own code
    why = f"{who} exited {ex[0]} {max(0, ex[1] - e['last_on'])} s after it started" if ex else (
        "no claude came up" + (f" (launcher {tilde(str(e['launcher']))} must end in exec claude \"$@\")" if e.get("launcher") else ""))
    msg = f"{e['tmux']}: tmux session started, but {why} (see: tmux attach -t ={e['tmux']})"
    # on stderr, as every failure: the page shows it (stdout is for what was done)
    print(f"asctl: {msg}", file=sys.stderr, flush=True)
    events.log("failed", e, msg)
    return 1


def _came_up(e, s, mode, rc, force_memory, loud):
    """The rest of a start once its claude s is up (On, or asctl trust after its prompt): logged,
    the entry's mark gone, the session claude chose followed, the rc title sent; 0."""
    events.log("on", e, f"claude {s['pid']}, session {s['session_id']}" + (" (past the memory gate)" if force_memory else ""),
               mode=mode, rc=rc)
    if e.get("awaiting_trust") is not None:
        with registry.changing() as data:
            registry.find(data, e["id4"]).pop("awaiting_trust", None)
    if s["session_id"] != e["session_id"]:
        with registry.changing() as data:
            x = registry.find(data, e["id4"])
            x["lineage"] = ([x["session_id"]] + x.get("lineage", []))[:5]
            x["session_id"] = s["session_id"]
        events.log("followed", e, f"session {e['session_id']} is now {s['session_id']} (claude chose it at start)")
    if rc and (e.get("rc_title") or e["tmux"]) == e["tmux"]:
        why, title = send_title(e, s, e["tmux"])
        if why:  # claude has the name (--name), its claude.ai session not yet: owed to it
            pending(e["id4"], e["tmux"], title=True)
            say("rc", e, f"{e['tmux']}: its name not sent to claude.ai: {why}")
        elif title:  # sent, and claude took it, but claude.ai's title is not confirmed: said, not sent again
            say("rc", e, f"{e['tmux']}: {title_note(e, title)}")
    if loud:
        out(f"on: {e['tmux']} (claude {s['pid']}, session {s['session_id']})")
    return 0


def send_title(e, s, name, wait=20):
    """/rename NAME once claude's remote control is up: a resumed conversation reconnects to its
    claude.ai session, which keeps its old title, and an old background-job record of claude's
    own can put an old name back at each start; only /rename sends a name to claude.ai. As
    rename_live: (why not typed or taken, why the title is not confirmed)."""
    if not rclive.wait_for(lambda: (rclive.session(s["pid"]) or {}).get("rc"), wait):
        return "its remote control did not come up", None
    if not rclive.wait_for(lambda: rclive.guard(s) is None, 10):
        return rclive.guard(s) or "claude was not ready", None
    return rename_live(e, s, name)


def pending(id4, name, title=False):
    """A name claude has not taken yet: the watcher types /rename once claude is idle. title: one
    its claude.ai session has not taken, although claude has (a restart gives claude its name
    with --name, but --resume reconnects to the claude.ai session, which keeps its title): sent
    all the same."""
    with registry.changing() as data:
        x = data["entries"].get(id4)
        if x and x["tmux"] == name:
            x["rename_pending"] = name
            x["rename_title"] = True if title else None


def cmd_off(args):
    e = registry.find(registry.load(), args.id)
    with registry.entry_lock(e["id4"]):
        return _off(e["id4"], args.force)


@marked("stopping")
def _off(id4, force, loud=True):
    """Off, with the entry's lock held."""
    e = registry.find(registry.load(), id4)
    lv = live.live()
    s = live_in(e, lv)
    up = tmuxctl.has_session(e["tmux"])
    away = None if s else live_for(e, lv)
    if away and live.where(away)["how"] == "background" and away["job"] and not up:
        # Claude Code's own stop: the background session ends, its conversation is kept
        why = outside_busy(away)
        if why:
            raise RegistryError(f"busy: {why} (its claude runs as {live.where(away)['text']})")
        mark_now(id4)  # Off of a background session: Claude Code's own stop
        with registry.changing() as data:
            x = registry.find(data, e["id4"])
            x["want_on"], x["last_off"] = False, registry.now()
        events.log("off", e, end_outside(e, away))
        if loud:
            out(f"off: {e['tmux']} (its background session stopped; the conversation is kept)")
        return 0
    if away:
        raise RegistryError(f"its claude ({away['pid']}) runs outside its tmux session {e['tmux']!r}, in "
                            f"{live.where(away)['text']}; off ends only what runs in {e['tmux']!r}, so nothing "
                            f"was done (end it there, or asctl restart {e['id4']} moves it into "
                            f"{e['tmux']!r} once it is idle)")
    # its claude at the prompt its start left it at (trust, or another) has done nothing yet: not busy
    waiting = up and not s and at_start_prompt(e, lv)
    if up and not force and not waiting:
        why = live.busy_reason(e["tmux"], lv, own_sid=e.get("session_id"))
        if why:
            raise RegistryError(f"busy: {why} (asctl off {e['id4']} --force ends it anyway)")
    mark_now(id4)  # Off: past every refusal
    with registry.changing() as data:
        x = registry.find(data, e["id4"])
        x["want_on"], x["last_off"] = False, registry.now()
        x.pop("awaiting_trust", None)
    if s:
        job, s = (s, s["host"]) if s.get("host") else (None, s)  # the claude in the pane, not its job
        # Checked again just before the signal: the claude may have been moved out meanwhile.
        panes = {p["pane_pid"] for p in tmuxctl.panes(e["tmux"])}
        if not live.alive(s["pid"], s["proc_start"]) or not panes.intersection(live.ancestors(s["pid"])):
            raise ActionFailed(f"claude {s['pid']} changed or left {e['tmux']!r} while checking; nothing signalled "
                               f"(it is marked off)")
        os.kill(s["pid"], signal.SIGTERM)
        for _ in range(100):
            if not live.alive(s["pid"], s["proc_start"]):
                break
            time.sleep(0.1)
        else:
            out(f"claude {s['pid']} still runs 10 s after SIGTERM; closing its tmux session anyway")
        termed = not live.alive(s["pid"], s["proc_start"])
    if up:
        tmuxctl.kill_session(e["tmux"])
    if s and not termed:
        # one past its SIGTERM: closing its session hangs it up, which ends a claude too; one that
        # lives on (stopped, or stuck in the kernel) runs outside tmux: said, never taken for off
        for _ in range(20):
            if not live.alive(s["pid"], s["proc_start"]):
                break
            time.sleep(0.1)
        else:
            raise ActionFailed(f"claude {s['pid']} still runs after SIGTERM and with its tmux session {e['tmux']!r} "
                               f"closed: it runs on outside tmux (it is marked off; end it by hand)")
    if s:
        ended = f"claude {s['pid']} " + ("ended" if termed else "ended once its tmux session closed (not on SIGTERM)")
        if job and live.alive(job["pid"], job["proc_start"]):
            ended += f"; its background job (claude {job['pid']}, session {job['session_id']}) runs on in Claude Code"
            out(ended)
    events.log("off", e, (ended if s else "its claude closed at Claude Code's prompt, not answered" if waiting
                          else "no claude ran") + (", forced" if force else ""))
    if loud:
        out(f"off: {e['tmux']}")
    return 0


# What a restart does, by the state it finds (restart_kind), in words: what --expect names.
KINDS = {"on": "on, its claude in its tmux session", "outside": "running outside its tmux session",
         "duplicate": "two or more claudes hold its conversation", "ended": "claude ended, its tmux session up"}


def copies(e, lv):
    """The live claudes holding the conversation of the entry's claude (live_for), when more
    than one does (a Duplicate, as the page counts them), else []."""
    s = live_for(e, lv)
    same = [x for x in lv if s and x["session_id"] == s["session_id"]]
    return same if len(same) > 1 else []


def restart_kind(e, lv):
    """What asctl restart would do now (a KINDS key), or None: nothing to restart (off, or its
    claude at the prompt its start left it at)."""
    if copies(e, lv):
        return "duplicate"
    st, _ = state_of(e, lv)
    if st == "on":
        return "on"
    if st.startswith("on (outside"):
        return "outside"
    if st.startswith(("ended by a signal", "tmux up")):
        return "ended"
    return None


def copy_where(e, s):
    """Where a claude of the entry runs, in words (its own tmux session, or live.where)."""
    if s["pane"] and s["pane"]["session"] == e["tmux"]:
        return f"its tmux session {e['tmux']}"
    return live.where(s)["text"]


def copy_busy(e, s, lv, kids):
    """Why a claude of the entry is not idle ("" when it is): busy_reason for its tmux session,
    outside_busy elsewhere; a background job shown in a claude's pane is never restarted."""
    if s.get("host"):
        return f"a background job of claude's shown by claude {s['host']['pid']}; end it in Claude Code"
    if s["pane"] and s["pane"]["session"] == e["tmux"]:
        return live.busy_reason(e["tmux"], lv, kids, own_sid=s["session_id"])
    return outside_busy(s, kids)


def pane_again(e):
    """"" when claude may start again in the entry's tmux session, up without its claude: one
    pane, the one its exit record names, free (pane_free); else why not. With the pane %N and the
    PID asctl-wrap left there."""
    ps = tmuxctl.panes(e["tmux"], strict=True)
    if ps is None:
        return "tmux did not list its panes", None, None
    if len(ps) != 1:
        return f"its tmux session has {len(ps)} panes", None, None
    ex = last_exit_full(e["id4"])
    if not ex or ex[3] is None:
        return "no exit record names its pane (its claude was not started there by asctl)", None, None
    return pane_free(e, ps[0]["pane_id"], ex[3]), ps[0]["pane_id"], ex[3]


@marked("restarting")
def _restart(id4, outside=False, expect=None, force_memory=False):
    """Restart, on the same conversation (its session id), only when every claude of it is idle
    and runs nothing: no command, also none in the background, and no subagent. By the state
    it finds (restart_kind): on, off and on again (claude takes up a new name and rc title);
    outside its tmux session, or a Duplicate: each copy ended, then one started in its tmux
    session (_restart_copies); ended with its tmux session up: claude again in its pane
    (_restart_ended). expect: a KINDS key the state must still be (the page's), else refused.
    outside: only a claude outside its tmux session. The entry's lock held."""
    e = registry.find(registry.load(), id4)
    lv = live.live()
    kind = restart_kind(e, lv)
    if expect is not None and kind != expect:
        now = KINDS.get(kind) or state_of(e, lv)[0]
        raise RegistryError(f"it changed since the page showed it: now {now}; nothing was done")
    why = launcher_refused(e)  # before anything is ended: a restart never leaves it off for it
    if why:
        raise RegistryError(why)
    if kind == "duplicate":
        if outside:
            raise RegistryError("two or more claudes hold its conversation: asctl restart without --outside "
                                "ends them all and starts one")
        return _restart_copies(e, lv, copies(e, lv))
    if kind == "ended":
        if outside:
            raise RegistryError(f"no claude of it runs outside {e['tmux']!r}")
        return _restart_ended(e, force_memory)
    s = live_in(e, lv)
    away = None if s else live_for(e, lv)
    if away and not away.get("host"):
        return _restart_copies(e, lv, [away])
    if outside:
        raise RegistryError(f"its claude runs in {e['tmux']!r}, not outside it: nothing to move in" if s
                            else f"no claude of it runs outside {e['tmux']!r}")
    if not s and not away:
        raise RegistryError(f"no claude runs in {e['tmux']!r}")
    s = s or away
    if s.get("host"):
        raise RegistryError(f"its pane shows a background job of claude's (session {s['session_id']}); "
                            f"a restart would not bring it back")
    if s["status"] != "idle":
        raise RegistryError(f"its claude is {'working' if s['status'] == 'busy' else s['status']}")
    why = live.busy_reason(e["tmux"], lv, own_sid=e.get("session_id"))
    if why:
        raise RegistryError(f"busy: {why}")
    _off(id4, False, loud=False)
    try:
        # it was just running, so its memory is there: no memory gate
        return _on(id4, True, loud=False)
    except RegistryError as x:
        raise ActionFailed(f"it is off now, and turning it on again failed: {x}")


def outside_busy(s, kids=None):
    """Why a claude outside its tmux session is not idle, or "": working, waiting, or running a
    command or a subagent (as busy_reason has it for a pane)."""
    if s["status"] != "idle":
        return f"its claude is {'working' if s['status'] == 'busy' else s['status']}"
    t = live.claude_tasks(s, live.children_map() if kids is None else kids)
    return f"claude {t}" if t else ""


def end_outside(e, s, wait_s=15):
    """End the entry's claude that runs outside its tmux session (s, checked idle): a background
    session by Claude Code's own `claude stop JOB` (its conversation kept), anything else by
    SIGTERM, as off does in a pane. It is checked again first (the same process, still holding
    the entry's conversation, still idle, still outside), then waited for until it has ended.
    What happened, in words; RegistryError when nothing was done, ActionFailed after."""
    now = next((x for x in live.live() if x["pid"] == s["pid"]), None)
    if (now is None or now["proc_start"] != s["proc_start"] or now["session_id"] != e.get("session_id")
            or (now["pane"] and now["pane"]["session"] == e["tmux"]) or now.get("host")):
        raise RegistryError(f"claude {s['pid']} changed while checking; nothing was done")
    why = outside_busy(now)
    if why:
        raise RegistryError(f"busy: {why}")
    w = live.where(now)
    if w["how"] == "background" and now["job"]:
        try:
            r = subprocess.run([os.environ.get("ASC_CLAUDE", "claude"), "stop", now["job"]], capture_output=True,  # isolation: no mutant may change this line
                               text=True, timeout=30, stdin=subprocess.DEVNULL)
        except OSError as x:  # no claude to run: nothing done
            raise RegistryError(f"claude stop {now['job']}: {x}")
        except subprocess.TimeoutExpired as x:
            raise ActionFailed(f"claude stop {now['job']}: {x}")
        if r.returncode != 0:
            raise ActionFailed(f"claude stop {now['job']}: {(r.stderr or r.stdout).strip()[:200] or 'failed'}")
        how = f"its background session (job {now['job']}) stopped with claude stop"
    else:
        os.kill(now["pid"], signal.SIGTERM)
        how = f"claude {now['pid']} in {w['text']} ended"
    for _ in range(wait_s * 10):
        if not live.alive(now["pid"], now["proc_start"]):
            return how
        time.sleep(0.1)
    raise ActionFailed(f"claude {now['pid']} in {w['text']} still runs {wait_s} s later; nothing was started")


def _restart_copies(e, lv, cs):
    """Restart of the claudes cs holding the entry's conversation (one outside its tmux
    session, or the copies of a Duplicate): once every one is idle, each is ended (one outside
    by end_outside, one in its tmux session by Off; each checked again just before), then one
    claude starts in its tmux session on the same conversation (claude takes up the transcript
    as the copy that wrote last left it). Its tmux session up without its claude: claude starts
    again in its pane (pane_again), else nothing is done. Nothing is ended unless all of that
    holds; one that cannot be ended stops it, saying what was. The entry's lock held."""
    kids = live.children_map()
    busy = [(s, copy_busy(e, s, lv, kids)) for s in cs]
    busy = [(s, why) for s, why in busy if why]
    if busy:
        if len(cs) == 1:
            raise RegistryError(f"busy: {busy[0][1]} (its claude runs in {copy_where(e, cs[0])})")
        raise RegistryError("busy: " + "; ".join(f"claude {s['pid']} in {copy_where(e, s)}: {why}" for s, why in busy)
                            + "; nothing was done")
    inside = [s for s in cs if s["pane"] and s["pane"]["session"] == e["tmux"]]
    pane = pane_pid = None
    if not inside and tmuxctl.has_session(e["tmux"]):
        why, pane, pane_pid = pane_again(e)
        if why:
            raise RegistryError(f"its claude runs in {copy_where(e, cs[0])}, and tmux session {e['tmux']!r} is up "
                                f"without it, where claude cannot start again ({why}): close that session first")
    ended = []
    mark_now(e["id4"])  # a restart of copies: once every one is idle
    try:
        for s in sorted((s for s in cs if s not in inside), key=lambda s: s["pid"]):  # those outside first
            ended.append(end_outside(e, s))
            events.log("off", e, ended[-1] + ", to start again in its tmux session")
        if inside:
            _off(e["id4"], False, loud=False)
            ended.append(f"its claude in {e['tmux']!r} ended")
    except RegistryError as x:
        if not ended:
            raise
        raise ActionFailed(f"{'; '.join(ended)}; then {x}" + ("" if str(x).endswith("nothing was started") else "; nothing was started"))
    try:
        # it was just running, so its memory is there: no memory gate
        return _on(e["id4"], True, loud=False, pane=pane, pane_pid=pane_pid)
    except RegistryError as x:
        raise ActionFailed(f"{'; '.join(ended)}, and starting it in {e['tmux']!r} failed: {x}")


def _restart_ended(e, force_memory):
    """Restart of a favorite whose claude ended while its tmux session stayed up (any exit: a
    signal, or /exit): claude again in its pane, as the watcher's restart does (pane_again,
    then On's own checks and memory gate), the session and anyone attached kept. The entry's
    lock held."""
    why, pane, pane_pid = pane_again(e)
    if why:
        raise RegistryError(f"claude cannot start again in tmux session {e['tmux']!r}: {why}; nothing was done "
                            f"(Off closes that session, then On starts it)")
    return _on(e["id4"], force_memory, loud=False, pane=pane, pane_pid=pane_pid,
               again=f"asctl restart {e['id4']} --force-memory")


def cmd_restart(args):
    e = registry.find(registry.load(), args.id)
    with registry.entry_lock(e["id4"], wait=True):
        r = _restart(e["id4"], args.outside, args.expect, args.force_memory)
    if r == 0:
        say("restart", e, f"restarted: {e['tmux']} (same conversation)")
    return r


def cmd_rename(args):
    name = registry.check_name(args.name)
    id4 = registry.find(registry.load(), args.id)["id4"]
    with registry.entry_lock(id4, wait=True):
        with registry.changing() as data:
            e = registry.find(data, args.id)
            new = f"{name}-{e['id4']}"
            if new != e["tmux"] and tmuxctl.has_session(new):
                raise RegistryError(f"tmux session {new!r} exists")
            if tmuxctl.has_session(e["tmux"]):
                if tmuxctl.run("rename-session", "-t", "=" + e["tmux"], new).returncode != 0:
                    raise RegistryError(f"could not rename tmux session {e['tmux']!r}")
            if e.get("rc_title") == e["tmux"]:
                e["rc_title"] = new
            old = e["tmux"]
            e["name"], e["tmux"], e["rename_pending"], e["rename_title"] = name, new, None, None
        s = live_in(e)
        if not s or s["name"] == new:
            say("rename", e, f"renamed: {new}", old=old)
        elif not args.restart:
            # /rename: claude takes the name at once and sends it to its claude.ai session (a
            # restart would not: --resume reconnects to that session, which keeps its title)
            why, title = rename_live(e, s, new)
            if why:
                pending(id4, new)
                say("rename", e, f"renamed to {new}; claude's own name not changed now: {why}. "
                                 f"The watcher sends it once claude is idle", old=old)
            else:
                say("rename", e, f"renamed to {new}, claude and {title_note(e, title)}" if title == ""
                    else f"renamed to {new}, claude too; {title_note(e, title)}", old=old)
        else:
            try:
                if _restart(id4) != 0:
                    events.log("rename", e, f"renamed to {new}; the restart did not bring claude back", old=old)
                    return 1
                say("rename", e, f"renamed to {new} and restarted (same conversation)", old=old)
            except RegistryError as x:
                say("rename", e, f"renamed to {new}; not restarted now: {x}. Restart it once idle (asctl restart {id4})", old=old)
    return 0


def cmd_mode(args):
    if args.mode not in registry.MODES:
        raise RegistryError(f"mode must be one of: {', '.join(registry.MODES)}")
    with registry.changing() as data:
        e = registry.find(data, args.id)
        e["mode"] = args.mode
    say("mode", e, f"{e['tmux']}: mode {args.mode} (used when its transcript names none)")
    return 0


def cmd_rc(args):
    if args.state == "renew":
        if args.title is not None or args.next_start:
            raise RegistryError("rc renew takes no --title or --next-start (it uses its title)")
        return _rc_renew(registry.find(registry.load(), args.id)["id4"])
    if args.state not in ("on", "off"):
        raise RegistryError("rc is on, off or renew")
    title = registry.check_title(args.title) if args.title is not None else None
    on = args.state == "on"
    id4 = registry.find(registry.load(), args.id)["id4"]
    with registry.entry_lock(id4, wait=True):  # after a start or stop that is running
        with registry.changing() as data:
            e = registry.find(data, id4)
            e["rc"] = on
            if title is not None:
                e["rc_title"] = title
        head = f"{e['tmux']}: rc {args.state}" + (f", title {e.get('rc_title') or e['tmux']!r}" if on else "")
        s = None if args.next_start else live_in(e)
        if not s:
            say("rc", e, head + " from its next start")
        elif s["rc"] == on:
            say("rc", e, head + (" (live already)" if on else " (not live already)"))
        else:
            why = rclive.switch(s, on)
            say("rc", e, head + (f" from its next start; not changed now: {why}" if why else
                                 (", live now" + live_title(e, s) if on else ", off now")))
    return 0


def live_title(e, s):
    """After rc on now: "" when claude.ai's title is the entry's rc title, else what it is. claude.ai
    takes claude's own name as its title (rclive), and only a start sets another one
    (--remote-control TITLE): /rename would rename claude itself."""
    title = e.get("rc_title") or e["tmux"]
    if s["name"] == title:
        return ""
    now = f"its claude's own name {s['name']!r}" if s["name"] else "a name claude.ai makes up (its claude has none)"
    return f"; claude.ai's title is {now} until its next start, which sets {title!r} (asctl restart {e['id4']})"


def _rc_renew(id4):
    """A new claude.ai session for the entry's running claude, with its title: rc off, then on
    (each as asctl rc does it now: typed only when claude is idle, checked). The claude.ai session
    a conversation keeps across restarts and moves keeps its title, and a rename sent to one
    another machine made did not stick; a new one takes claude's own name as its title (live_title).
    Its old link ends."""
    with registry.entry_lock(id4, wait=True):
        e = registry.find(registry.load(), id4)
        title = e.get("rc_title") or e["tmux"]
        s = live_in(e)
        if not s:
            raise RegistryError(f"{e['tmux']}: no claude of it runs in its tmux session; nothing was done")
        was = (rclive.session(s["pid"]) or {}).get("bridge")
        if not s["rc"] or not was:
            raise RegistryError(f"{e['tmux']}: its remote control is not live; nothing was done (asctl rc {id4} on)")
        why = rclive.switch(s, False)
        if why:
            raise RegistryError(f"{e['tmux']}: rc renew: {why}; nothing was changed")
        why = rclive.switch(s, True)
        if why:
            raise ActionFailed(f"{e['tmux']}: rc renew: its remote control is off now, and turning it on again "
                               f"failed: {why} (asctl rc {id4} on)")
        now = (rclive.session(s["pid"]) or {}).get("bridge")
        if not now or now == was:
            raise ActionFailed(f"{e['tmux']}: rc renew: its remote control is on again, but on the same "
                               f"claude.ai session; check claude.ai")
    note = live_title(e, s)
    say("rc", e, f"{e['tmux']}: rc renewed: a new claude.ai session" + ("" if note else f", title {title!r}")
        + " (the old one ended)" + note)
    return 0


def cmd_resurrect(args):
    if args.state not in ("on", "off"):
        raise RegistryError("resurrect is on or off")
    with registry.changing() as data:
        e = registry.find(data, args.id)
        e["resurrect"] = args.state == "on"
        if e["resurrect"]:
            e["rc"] = True
    say("resurrect", e, f"{e['tmux']}: resurrect {args.state}" + (" (rc on)" if e["resurrect"] else ""))
    return 0


def cmd_note(args):
    note = registry.check_note(args.text)
    with registry.changing() as data:
        e = registry.find(data, args.id)
        e["note"] = note
    out(f"{e['tmux']}: note " + ("cleared" if not note else "set"))
    return 0


def cmd_cwd(args):
    folder = new_folder(args.folder)
    id4 = registry.find(registry.load(), args.id)["id4"]
    with registry.entry_lock(id4, wait=True):  # after a start or stop that is running
        e = registry.find(registry.load(), id4)
        st, _ = state_of(e, live.live())
        if not st.startswith("off"):
            raise RegistryError(f"{e['tmux']} is {st}: its folder changes only while it is off")
        with registry.changing() as data:
            e = registry.find(data, id4)
            was, e["cwd"] = e["cwd"], folder
    say("cwd", e, f"{e['tmux']}: folder {folder} (was {was})")
    return 0


def cmd_launcher(args):
    p = None if args.path == "-" else launcher_arg(args.path)
    id4 = registry.find(registry.load(), args.id)["id4"]
    with registry.entry_lock(id4, wait=True):  # after a start or stop that is running
        e = registry.find(registry.load(), id4)
        now, _ = state_of(e, live.live())
        if not now.startswith("off"):
            raise RegistryError(f"{e['tmux']} is {now}: its launcher changes only while it is off")
        was = e.get("launcher")
        if was == p:
            out(f"{e['tmux']}: launcher {tilde(p) if p else 'none'} already; nothing changed")
            return 0
        with registry.changing() as data:
            e = registry.find(data, id4)
            if p:
                e["launcher"] = p
            else:
                e.pop("launcher", None)
    say("launcher", e, f"{e['tmux']}: launcher {tilde(p) if p else 'none'} (was {tilde(was) if was else 'none'})")
    return 0


def cmd_forget(args):
    id4 = registry.find(registry.load(), args.id)["id4"]
    with registry.entry_lock(id4, wait=True), registry.changing() as data:
        e = registry.find(data, args.id)
        del data["entries"][e["id4"]]
    say("forget", e, f"forgot {e['id4']} {e['tmux']} (anything running was left alone)")
    return 0


def cmd_events(args):
    id4 = registry.find(registry.load(), args.id)["id4"] if args.id else None
    evs = events.read(id4, args.limit)
    if not evs:
        out("no events" + (f" for {id4}" if id4 else ""))
    for r in reversed(evs):
        when = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(r["t"]))
        out(f"{when}  {r.get('by', '?'):<5} {r['kind']:<9} {r.get('tmux') or '-':<24} {r.get('text', '')}")
    return 0


def cmd_watch(args):
    from . import watch
    return watch.run()


def cmd_auto_restart(args):
    if args.state not in ("on", "off"):
        raise RegistryError("auto-restart is on or off")
    with registry.changing() as data:
        data.setdefault("settings", {})["auto_restart"] = args.state == "on"
    events.log("setting", None, f"auto-restart {args.state}")
    out(f"auto-restart {args.state}: " + ("a favorite whose claude was ended by a signal under memory pressure is "
                                          "started again by the watcher, past the memory gates" if args.state == "on"
                                          else "the watcher only logs what it would do"))
    return 0


def cmd_retention(args):
    """Claude Code's cleanupPeriodDays: said; or set in the user's settings (write_keep), asked
    first when that lowers the period that applies (old_conversations: what goes)."""
    p = keep_parts()
    if p is None:
        raise RegistryError(UNKNOWN_KEEP + ("; nothing changed" if args.days is not None else ""))
    if args.days is None:
        out(keep_said(p))
        return 0
    if args.days == "default":
        v = None
    elif re.fullmatch(r"[0-9]{1,5}", args.days) and 1 <= int(args.days) <= KEEP_MAX:
        v = int(args.days)
    else:
        raise RegistryError(f"retention: a number of days from 1 to {KEEP_MAX}, or default")
    old, new = keep_of(p["yours"], p["managed"]), keep_of(v, p["managed"])
    if args.dry_run:
        out(lower_said(new) if new < old else f"keep conversations: {new} days; nothing is deleted sooner")
        return 0
    if new < old and not args.yes:
        said = lower_said(new)
        if not (sys.stdin.isatty() and sys.stdout.isatty()):
            raise RegistryError(f"{said} Nothing changed: asctl retention {args.days} --yes sets it")
        out(said)
        if input(f"Keep conversations {new} days? [y/N] ").strip().lower() not in ("y", "yes"):
            out("nothing changed")
            return 1
    backup = write_keep(v)
    if backup is None:
        out(f"keep conversations: your settings already have {'none' if v is None else v}; nothing changed")
        return 0
    was = "none" if p["yours"] is None else str(p["yours"])
    events.log("setting", None, f"keep conversations: {'default' if v is None else v} in your settings (was {was})")
    out(keep_said(keep_parts() or {"yours": v, "managed": p["managed"]}) + f" Your settings had {was}"
        + (f"; the file before is kept as {tilde(backup)}" if backup else "") + ".")
    return 0


def cmd_start_limit(args):
    """The % used a start may begin under (memory.LIMITS), or default; no value: says which."""
    if args.value is None:
        v = memory.start_limit()
        out(f"start limit: {v}% used" + (" (the default)" if v == 100 - memory.START_PCT else ""))
        return 0
    if args.value == "default":
        v = None
    elif re.fullmatch(r"[0-9]{2}", args.value) and int(args.value) in memory.LIMITS:
        v = int(args.value) if int(args.value) != 100 - memory.START_PCT else None  # the default: not kept
    else:
        raise RegistryError("start limit: " + ", ".join(map(str, memory.LIMITS)) + " (% used) or default")
    with registry.changing() as data:
        s = data.setdefault("settings", {})
        if not isinstance(s, dict):
            s = data["settings"] = {}
        if v is None:
            s.pop("start_limit", None)
        else:
            s["start_limit"] = v
    shown = v if v is not None else 100 - memory.START_PCT
    events.log("setting", None, f"start limit {shown}% used" + (" (the default)" if v is None else ""))
    out(f"start limit: {shown}% used: a start needs {100 - shown}% of memory available")
    return 0


def cmd_boot(args):
    from . import boot
    return boot.run(args.wait, args.net_wait)


def cmd_tmux_server(args):
    """asctl-tmux.service's start (Type=forking): a tmux server kept up with no session, left in
    that unit when this exits. A server already running (the one the old tmux unit started, on
    the day of the switch) is left as it is: the start succeeds and starts no second one."""
    running = tmuxctl.server_pid()
    if running is not None:
        out(f"a tmux server already runs (pid {running}): left as it is, nothing started")
        return 0
    r = tmuxctl.start_server()
    pid = tmuxctl.server_pid()
    if pid is None:
        raise RegistryError(f"tmux start-server failed: {r.stderr.strip() or 'no server came up'}")
    out(f"tmux server {pid} started, kept up with no session (exit-empty off)")
    return 0


def cmd_setup(args):
    from . import setup
    return setup.remove(args.yes) if args.remove else setup.setup(args.yes)


def cmd_dash(args):
    from . import dash
    return dash.serve(args.socket, args.idle)


def main(argv=None):
    import argparse
    p = argparse.ArgumentParser(prog="asctl", description=__doc__.split("\n")[0],
                                formatter_class=argparse.RawDescriptionHelpFormatter, epilog=__doc__)
    p.add_argument("--version", action="version", version=f"asctl {version()}")
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("live").set_defaults(f=cmd_live)
    sub.add_parser("list").set_defaults(f=cmd_list)
    a = sub.add_parser("fav")
    a.add_argument("ref")
    a.add_argument("--name")
    a.add_argument("--whole-session", action="store_true")
    a.add_argument("--cwd", help="a past conversation's folder, when the one it was started in is not known or gone")
    a.add_argument("--launcher", help="run this in claude's place, with claude's arguments (asctl launcher)")
    a.set_defaults(f=cmd_fav)
    a = sub.add_parser("new")
    a.add_argument("folder")
    a.add_argument("--name", required=True)
    a.add_argument("--mode", choices=list(registry.MODES), default="auto")
    a.add_argument("--rc", action="store_true")
    a.add_argument("--force-memory", action="store_true")
    a.add_argument("--launcher", help="run this in claude's place, with claude's arguments (asctl launcher)")
    a.set_defaults(f=cmd_new)
    a = sub.add_parser("trust")
    a.add_argument("id")
    a.set_defaults(f=cmd_trust)
    a = sub.add_parser("on")
    a.add_argument("id")
    a.add_argument("--force-memory", action="store_true")
    a.add_argument("--new", action="store_true", help="its conversation is gone (Claude Code's cleanup): a new one, same name")
    a.set_defaults(f=cmd_on)
    a = sub.add_parser("forget")
    a.add_argument("id")
    a.set_defaults(f=cmd_forget)
    a = sub.add_parser("rc")
    a.add_argument("id")
    a.add_argument("state")
    a.add_argument("--title")
    a.add_argument("--next-start", action="store_true", help="only the setting: never type into a running claude")
    a.set_defaults(f=cmd_rc)
    a = sub.add_parser("resurrect")
    a.add_argument("id")
    a.add_argument("state")
    a.set_defaults(f=cmd_resurrect)
    a = sub.add_parser("note")
    a.add_argument("id")
    a.add_argument("text")
    a.set_defaults(f=cmd_note)
    a = sub.add_parser("cwd")
    a.add_argument("id")
    a.add_argument("folder")
    a.set_defaults(f=cmd_cwd)
    a = sub.add_parser("launcher")
    a.add_argument("id")
    a.add_argument("path", help="a file in your home run in claude's place (it ends in exec claude \"$@\"), or - for none")
    a.set_defaults(f=cmd_launcher)
    a = sub.add_parser("off")
    a.add_argument("id")
    a.add_argument("--force", action="store_true")
    a.set_defaults(f=cmd_off)
    a = sub.add_parser("rename")
    a.add_argument("id")
    a.add_argument("name")
    a.add_argument("--restart", action="store_true", help="restart its claude instead of /rename (a resumed claude.ai session keeps its title)")
    a.set_defaults(f=cmd_rename)
    a = sub.add_parser("restart")
    a.add_argument("id")
    a.add_argument("--outside", action="store_true", help="only a claude outside its tmux session, moved into it")
    a.add_argument("--expect", choices=sorted(KINDS), help="refused unless it is still in this state (the page's)")
    a.add_argument("--force-memory", action="store_true", help="past the memory gate (a claude that ended)")
    a.set_defaults(f=cmd_restart)
    a = sub.add_parser("mode")
    a.add_argument("id")
    a.add_argument("mode")
    a.set_defaults(f=cmd_mode)
    a = sub.add_parser("events")
    a.add_argument("id", nargs="?")
    a.add_argument("--limit", type=int, default=50)
    a.set_defaults(f=cmd_events)
    sub.add_parser("watch").set_defaults(f=cmd_watch)
    a = sub.add_parser("auto-restart")
    a.add_argument("state")
    a.set_defaults(f=cmd_auto_restart)
    a = sub.add_parser("start-limit")
    a.add_argument("value", nargs="?")
    a.set_defaults(f=cmd_start_limit)
    a = sub.add_parser("retention")
    a.add_argument("days", nargs="?")
    a.add_argument("--yes", action="store_true")
    a.add_argument("--dry-run", action="store_true")
    a.set_defaults(f=cmd_retention)
    a = sub.add_parser("boot")
    a.add_argument("--wait", type=int, default=3600, help="give up on memory after this many seconds")
    a.add_argument("--net-wait", type=int, default=120, help="wait this long for claude.ai before the first start")
    a.set_defaults(f=cmd_boot)
    sub.add_parser("tmux-server").set_defaults(f=cmd_tmux_server)
    a = sub.add_parser("setup")
    a.add_argument("--remove", action="store_true", help="turn it off again (favorites and the log are kept)")
    a.add_argument("--yes", action="store_true", help="do not ask")
    a.set_defaults(f=cmd_setup)
    a = sub.add_parser("dash")
    a.add_argument("--socket")
    a.add_argument("--idle", type=int, default=600, help="exit after this many idle seconds (0: never)")
    a.set_defaults(f=cmd_dash)
    args = p.parse_args(argv)
    try:
        if args.cmd not in ACTIONS:
            return args.f(args)
        try:
            e = registry.find(registry.load(), args.id) if args.cmd not in ("fav", "new") else None
        except RegistryError:
            e = None
        with refusals(e, args.cmd + ("" if e or args.cmd in ("fav", "new") else f" {args.id}")):
            return args.f(args)
    except RegistryError as e:
        print(f"asctl: {e}", file=sys.stderr)
        return 1
