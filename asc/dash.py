"""asctl dash: the dashboard server, for one Linux user and one Tailscale login.

It listens only on a unix socket, $XDG_RUNTIME_DIR/asctl/dash.sock (the folder 0700, the
socket 0600), or on the socket systemd passes it (asctl-dash.socket): on a shared machine any
local user could reach a localhost port and forge the login header, while only this user and
root (tailscaled, for `tailscale serve unix:...`) can open the socket.

Only root and the Tailscale operator can change what `tailscale serve` puts on a port, so
while another user is the operator (`tailscale set --operator=NAME`), they could mount a page
of theirs on this origin and drive this one: every request is then refused (fail closed: also
when the setting cannot be read). Clear it with `sudo tailscale set --operator=`.

Every request must carry exactly one Tailscale-User-Login equal to the configured login, and
exactly one X-Forwarded-Host equal to the configured host (tailscale serve passes the
browser's Host there, and sends Host: localhost to a unix socket; Host must be that or the
configured host), and come from another machine: the last X-Forwarded-For
entry (the one tailscale serve adds; a client can put its own before it) must not be one of
this machine's addresses. tailscaled tags a request with the login of the device it comes
from, so without that check any local user, or an agent of theirs, could ask this machine's
own serve port and be taken for the owner. Anything else gets 403. Every action is a POST with the
page's token and a matching Origin. Actions run `asctl` itself (an argument list, no shell),
so they take the same locks and checks as the CLI. From the web the permission mode can be
set only to auto or manual; skip is set only with `asctl mode ID skip` (a favorite already in
skip still starts with it).

Config, ~/.config/agent-session-control/dash.json (it and its folder yours and writable only by
you, or the server refuses to start):
  {"login": "<your Tailscale login>", "host": "<MagicDNS name>:<port>", "prefix": "/user"}
host is what the browser sends as Host (and, after https://, as Origin): with the port when
it is not 443.
prefix (optional) is the path `tailscale serve --set-path` mounts this user's dashboard on.
Give each user's dashboard an origin of its own (its own serve port or host): paths of one
host:port share one browser origin, so a page under another user's path could read this
page's token and post actions with this login (the Origin header has no path).
The app is named after the machine, the first label of host (as serve-dash names itself), so
dashboards on several machines tell apart: "<machine> · Agent Session Control" in the tab, the
app's window and what a reader such as serve-dash lists; on the home screen, which a phone cuts
to about 11 characters, the machine first with thin spaces round the dot. show_user (optional,
true or false) adds this account, for two users' dashboards on one machine: "<account>@<machine>
· Agent Session Control", the home screen's label "<machine> · <account>". It is then in the
manifest and the refusal page too, which are served without a login: any device on the tailnet
that reaches the port reads the account. A phone shows a new name once the app is added to it
again. The page always shows "<account>@<host>" under its heading (after login only). A "name"
(asctl 1.7.0 and before) is no longer used: ignored, and said in the log and the page.
The server exits after --idle seconds without an allowed request (systemd starts it again on
the next), once no action is running; on SIGTERM it waits up to 100 s for running actions and the
requests it took. The page token is kept in the socket's folder (0600), so a page left open
still works after a restart.

A new release: run from a machine install (releases/<12 hex>) on the socket systemd passes, the
server looks each second where install.sh's current link points. Once that is another whole
release, and no action runs, it takes no new request, answers the ones it took and exits:
systemd starts it again from the new release at the next request (one sent meanwhile waits on
systemd's socket). The page, which carries the version of the server that sent it, then loads
again (asc/web/app.js). From a checkout, or without systemd's socket, it keeps its code until
it next starts.
"""
import fcntl
import hmac
import html
import http.server
import ipaddress
import json
import os
import pwd
import re
import secrets
import signal
import socket
import socketserver
import stat
import subprocess
import sys
import threading
import time
import urllib.parse

from . import boot, cli, events, icons, live, login, memory, past, registry, setup, tmuxctl
from .registry import RegistryError

WEB = os.path.join(os.path.dirname(os.path.abspath(__file__)), "web")
VERSION = cli.version()  # this server's own code, kept until it exits (for a new release too: serve())
STATIC = {"/app.js": "application/javascript", "/splash.js": "application/javascript", "/app.css": "text/css"}
MAX_BODY = 4096
WEB_MODES = ("auto", "manual")
# img-src data: for the iPhone startup image, which the page draws on a canvas (app.js).
CSP = ("default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; "
       "frame-ancestors 'none'; base-uri 'none'; form-action 'none'")

# --- the installable app (PWA) --------------------------------------------------------------
# Icons are drawn by asc/icons.py. ICON_VER is in every icon URL and in the app's id:
# browsers cache icons by URL, and Android builds the installed app once per id, so a new icon
# reaches a phone only through a new id (a reinstall). Bump it whenever an icon file changes.
ICON_VER = "1"
# The app's name: the machine first, then TITLE (with show_user, the account too). The patterns
# keep both parts plain text; the name is escaped wherever it goes all the same.
TITLE = "Agent Session Control"
MACHINE_RE = re.compile(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?")  # one DNS label
ACCOUNT_RE = re.compile(r"[a-z_][a-z0-9_.-]{0,31}")  # a login name as useradd takes it
DOT, THIN_DOT = " \u00b7 ", "\u2009\u00b7\u2009"  # the home screen's: thin spaces, as a phone cuts its label


def machine(host):
    """The machine's name in dash.json's host (its MagicDNS name, maybe with a port): its first
    label, in lower case. "" for an IP address or a host that is not a DNS name."""
    h = host.lower().partition(":")[0]  # an IPv6 address ("[fd7a:...") is no DNS label below
    if re.fullmatch(r"[0-9.]+", h):  # an IPv4 address
        return ""
    first = h.split(".", 1)[0]
    return first if MACHINE_RE.fullmatch(first) else ""


def account():
    """This user's login name, when it is a plain one (else "")."""
    try:
        name = pwd.getpwuid(os.getuid()).pw_name
    except KeyError:
        return ""
    return name if ACCOUNT_RE.fullmatch(name) else ""


def app_names(host, user=""):
    """(the app's name, its home screen's label): "<machine> · TITLE", and the same with thin
    spaces; with user, "<user>@<machine> · TITLE" and "<machine> · <user>". A part that is ""
    (no machine in host, no plain account) is left out."""
    m = machine(host)
    who = "@".join(p for p in (user, m) if p)
    parts = [p for p in (m, user) if p]
    if len(parts) < 2:
        parts.append(TITLE)
    return (who + DOT + TITLE if who else TITLE), THIN_DOT.join(parts)


def manifest(title, label):
    """The web manifest, with the app's name and its home screen's label. Its URLs are relative
    to it, so the app works under a prefix too."""
    return json.dumps({
        # name: a zero-width space, as Android prints it under the icon on its launch screen, which
        # cannot be turned off; short_name labels the launcher. x_title: the full name, for readers
        # that list serve ports and are refused the page (serve-dash reads it first); browsers ignore it.
        "name": "\u200b", "short_name": label, "x_title": title,
        "id": f"asctl?v={ICON_VER}", "start_url": f"./?v={ICON_VER}", "scope": "./", "display": "standalone",
        "background_color": "#ffffff", "theme_color": "#ffffff",
        "icons": [{"src": f"icon-{n}.png?v={ICON_VER}", "sizes": f"{n}x{n}", "type": "image/png"} for n in (192, 512)]
        + [{"src": f"icon-maskable-{n}.png?v={ICON_VER}", "sizes": f"{n}x{n}", "type": "image/png", "purpose": "maskable"}
           for n in (192, 512)]})
# A worker makes the app installable. This one passes every request to the network and never
# caches: the sessions must always be live.
SW = """self.addEventListener('install', e => self.skipWaiting());
self.addEventListener('activate', e => e.waitUntil(self.clients.claim()));
self.addEventListener('fetch', e => { e.respondWith(fetch(e.request)); });
"""
# Served before the login check, by exact path only: the install checks fetch these outside the
# page, and a 403 there turns the install into a plain bookmark. Nothing in them is private
# (the manifest's name has the machine, which the address already says; the account only with
# show_user, which its owner turns on).
PUBLIC = {"/manifest.json": "application/manifest+json", "/sw.js": "application/javascript",
          "/favicon.svg": "image/svg+xml", **{"/" + n: "image/png" for n in icons.ICONS}}
# The page's refusal: its title and tab icon only, as every page has them (a reader such as
# serve-dash, which fetches pages from this machine and so is always refused, shows them).
# Nothing else: no token, no data, not why it was refused.
def refused_page(title):
    return (f'<!doctype html><html lang="en"><head><meta charset="utf-8">'
            f'<meta name="viewport" content="width=device-width, initial-scale=1">'
            f'<title>{html.escape(title)}</title>'
            f'<link rel="icon" type="image/svg+xml" href="favicon.svg?v={ICON_VER}">'
            f'<link rel="icon" type="image/png" sizes="512x512" href="favicon-512.png?v={ICON_VER}">'
            f'</head><body><p>Not allowed.</p></body></html>')


def page(text, token, title, label):
    """index.html filled in: the page token, the icon version, the server's version, the app's
    name and its home screen's label (escaped)."""
    return (text.replace("@TOKEN@", token).replace("@V@", ICON_VER).replace("@VERSION@", html.escape(VERSION))
            .replace("@LABEL@", html.escape(label)).replace("@TITLE@", html.escape(title)))


def config_path():
    base = os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config")
    return os.path.join(base, "agent-session-control", "dash.json")


def _private(path, st):
    """The config decides who gets in: like sshd's StrictModes, refuse it (or its folder) when
    another user owns it or others can write it, since they could put their login in it."""
    if st.st_uid != os.getuid() or st.st_mode & 0o022:
        raise RegistryError(f"{path} decides who may use the dashboard, so it must be yours and "
                            f"writable only by you (chmod go-w {path})")


def load_config():
    p = config_path()
    try:
        with open(p, encoding="utf-8") as f:
            _private(p, os.fstat(f.fileno()))
            # the folder of the file itself (a symlinked config is checked where it lives)
            d = os.path.dirname(os.path.realpath(p))
            _private(d, os.stat(d))
            c = json.load(f)
    except FileNotFoundError:
        raise RegistryError(f"no {p}: it names the one Tailscale login and host allowed in "
                            '({"login": "<your Tailscale login>", "host": "<this machine\'s MagicDNS name>"})')
    except ValueError as e:
        raise RegistryError(f"{p} is not valid JSON ({e})")
    if not isinstance(c, dict) or not all(isinstance(c.get(k), str) and c[k] for k in ("login", "host")):
        raise RegistryError(f"{p} needs \"login\" and \"host\" (non-empty strings)")
    prefix = c.get("prefix") or ""
    if prefix and (not isinstance(prefix, str) or not prefix.startswith("/") or prefix.endswith("/")):
        raise RegistryError(f"{p}: prefix must start with / and not end with one (e.g. \"/user\")")
    show_user = c.get("show_user", False)
    if not isinstance(show_user, bool):
        raise RegistryError(f"{p}: show_user must be true or false")
    # "name" (1.7.0 and before) is ignored, never refused: an install that had one keeps working
    return {"login": c["login"], "host": c["host"], "prefix": prefix, "show_user": show_user, "old_name": "name" in c}


def default_socket():
    run = os.environ.get("XDG_RUNTIME_DIR")
    if not run:
        raise RegistryError("XDG_RUNTIME_DIR is not set; pass --socket PATH")
    return os.path.join(run, "asctl", "dash.sock")


def _private_dir(d):
    """Create d as 0700, or check an existing one is ours and 0700 (never loosen or chown)."""
    os.makedirs(d, mode=0o700, exist_ok=True)
    st = os.lstat(d)
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid() or stat.S_IMODE(st.st_mode) != 0o700:
        raise RegistryError(f"{d} must be a folder owned by you with mode 0700")


# --- who may ask --------------------------------------------------------------------------

_local = {"at": 0.0, "ips": None}


def local_addresses():
    """This machine's own addresses (every interface, tailscale0 too), cached 30 s; None when
    they cannot be read (then every request is refused)."""
    now = time.monotonic()
    if _local["ips"] is not None and now - _local["at"] < 30:
        return _local["ips"]
    try:
        r = subprocess.run(["ip", "-j", "addr", "show"], capture_output=True, text=True, timeout=5)
        ips = {ipaddress.ip_address(a["local"]) for i in json.loads(r.stdout)
               for a in i.get("addr_info", []) if "local" in a}
    except (OSError, ValueError, subprocess.SubprocessError, KeyError, TypeError):
        ips = None
    _local.update(at=now, ips=ips)
    return ips


_operator = {"at": 0.0, "ok": False}


def serve_is_ours():
    """True when no user but this one can change tailscale serve: the Tailscale operator is
    unset or this user (cached 30 s; False when it cannot be read)."""
    now = time.monotonic()
    if now - _operator["at"] < 30:
        return _operator["ok"]
    try:
        r = subprocess.run(["tailscale", "debug", "prefs"], capture_output=True, text=True, timeout=5,
                           stdin=subprocess.DEVNULL)
        op = json.loads(r.stdout).get("OperatorUser") if r.returncode == 0 else None
        ok = r.returncode == 0 and op in (None, "", pwd.getpwuid(os.getuid()).pw_name)
    except (OSError, ValueError, AttributeError, KeyError, subprocess.SubprocessError):
        ok = False
    if not ok:
        sys.stderr.write("asctl dash: refusing requests: another user is the Tailscale operator, "
                         "or it cannot be read (sudo tailscale set --operator=)\n")
    _operator.update(at=now, ok=ok)
    return ok


def remote_client(headers):
    """True when the client tailscale serve names is another machine."""
    xff = headers.get_all("X-Forwarded-For") or []
    if len(xff) != 1:
        return False
    try:
        ip = ipaddress.ip_address(xff[0].split(",")[-1].strip())
    except ValueError:
        return False
    if ip.version == 6 and ip.ipv4_mapped:
        ip = ip.ipv4_mapped
    ips = local_addresses()
    return ips is not None and not ip.is_loopback and not ip.is_unspecified and ip not in ips


# --- what the page shows -------------------------------------------------------------------

# Login users' uids (login.defs' UID_MIN to UID_MAX): not system users (below), nor a user
# namespace's (rootless containers run as subuids, 100000 and up), nor nobody (65534).
USERS = range(1000, 60001)


def users_kb(procs, me):
    """Other login users' memory, estimated: their processes' anonymous memory ((uid, kB) pairs;
    their PSS cannot be read), not this user's nor system users' or a user namespace's."""
    return sum(kb for uid, kb in procs if uid != me and uid in USERS)


def by_whom(used, mine, users):
    """(other users', the system's) kB of what is in use (used) besides this user's (mine): other
    users' estimate at most the rest, the system the rest of it; neither below 0."""
    rest = max(0, used - mine)
    return min(users, rest), rest - min(users, rest)


def top_processes(mem, n=5):
    """This user's n biggest processes in RAM (name and size only: command lines can hold paths and
    arguments), all of this user's together (mine_kb), and the rest of the memory in use in two
    totals with no names (R7): other login users' (users_kb, an estimate: users_kb()), and the
    system's (system_kb: root and services, containers, the kernel, tmpfs and what other users
    share). What is in use is total less available, as the memory card shows; the three add up
    to it, and none is below 0. Swap the same way (swap): this user's n biggest in it (their fair
    share, SwapPss), all of this user's, other login users' (their VmSwap: an estimate) and the
    system's (the rest: swapped tmpfs and shared memory too) of the swap in use (total less free)."""
    me, mine, swapped, others = os.getuid(), [], [], []
    for d in os.listdir("/proc"):
        if not d.isdigit():
            continue
        try:
            own = os.stat(f"/proc/{d}").st_uid == me
        except OSError:
            continue
        if not own:
            um = live.uid_mem_kb(int(d))
            if um:
                others.append(um)
            continue
        kb, sw = live.pss_swap_kb(int(d))
        st = live.proc_stat(int(d))
        if st and kb:
            mine.append({"name": st[0], "mem_kb": kb})
        if st and sw:
            swapped.append({"name": st[0], "swap_kb": sw})
    mine.sort(key=lambda p: p["mem_kb"], reverse=True)
    swapped.sort(key=lambda p: p["swap_kb"], reverse=True)
    total, swap_total = sum(p["mem_kb"] for p in mine), sum(p["swap_kb"] for p in swapped)
    users, system = by_whom(mem["total_kb"] - mem["avail_kb"], total, users_kb([(u, a) for u, a, _ in others], me))
    swap_users, swap_system = by_whom(mem["swap_total_kb"] - mem["swap_free_kb"], swap_total,
                                      users_kb([(u, s) for u, _, s in others], me))
    return {"mine": mine[:n], "mine_kb": total, "users_kb": users, "system_kb": system,
            "swap": {"mine": swapped[:n], "mine_kb": swap_total, "users_kb": swap_users, "system_kb": swap_system}}


def boot_status():
    """What asctl boot still brings back after this boot ({"todo": [id4, ...], "why": ...}), or
    None when it is not running: done, from an earlier boot, or boot.lock not held (it holds it
    as long as it runs, whatever ended it)."""
    d = registry.state_dir()
    b = registry.read_private(os.path.join(d, boot.STATUS))
    if not isinstance(b, dict) or b.get("done") is not False or b.get("boot") != memory.boot_id():
        return None
    todo, why = b.get("todo"), b.get("why")
    if not isinstance(todo, list) or not isinstance(why, str):
        return None
    if not flock_held(os.path.join(d, "boot.lock")):
        return None
    return {"todo": [i for i in todo if isinstance(i, str) and registry.ID4_RE.fullmatch(i)], "why": why[:300]}


def flock_held(path):
    """True when someone holds an flock on path, read from /proc/locks: never taken here, as even
    a moment's shared lock could make an asctl boot starting then refuse to run."""
    try:
        st = os.lstat(path)
        with open("/proc/locks", encoding="ascii", errors="replace") as f:
            rows = f.read().splitlines()
    except OSError:
        return False
    dev = f"{os.major(st.st_dev):02x}:{os.minor(st.st_dev):02x}:{st.st_ino}"
    for row in rows:
        w = row.split()
        if len(w) >= 6 and w[1] == "FLOCK" and w[5] == dev:
            return True
        if len(w) >= 7 and w[1] == "->" and w[2] == "FLOCK" and w[6] == dev:  # a waiter
            return True
    return False


def events_version():
    """The event log's size and change time: the page reloads an open sheet's history only when
    this moves."""
    try:
        st = os.stat(events.path())
        return f"{st.st_size}:{st.st_mtime_ns}"
    except OSError:
        return ""


def watch_at():
    """When the watcher's last run began, or None (it never ran)."""
    w = registry.read_private(os.path.join(registry.state_dir(), "watch.json"))
    t = w.get("at") if isinstance(w, dict) else None
    return t if type(t) is int and t > 0 else None


def logout(sessions):
    """The claudes that show Claude Code's login gone, as the watcher last saw them (asc/login.py:
    {"since", "why", "claudes"}), or None; without each one that has remote control again, ended,
    or lost it before a new login, at once, not at the watcher's next run."""
    w = registry.read_private(os.path.join(registry.state_dir(), "watch.json"))
    return login.cleared(login.checked(w.get("logout") if isinstance(w, dict) else None), sessions)


_setup = {"at": -1e9, "ok": None}


def set_up():
    """True when asctl setup has run for this user (asctl-boot.service and asctl-watch.timer
    enabled), False when not, None when the user manager does not say. Cached 60 s."""
    now = time.monotonic()
    if now - _setup["at"] < 60:
        return _setup["ok"]
    ok = True
    for unit in ("asctl-boot.service", "asctl-watch.timer"):
        try:
            r = subprocess.run([os.environ.get("ASC_SYSTEMCTL", "systemctl"), "--user", "is-enabled", unit],  # isolation: no mutant may change this line
                               capture_output=True, text=True, timeout=5, stdin=subprocess.DEVNULL)
            word = r.stdout.strip()
        except (OSError, subprocess.SubprocessError):
            word = ""
        if word not in ("enabled", "enabled-runtime", "disabled", "not-found", "masked", "static", "linked"):
            ok = None  # no answer, or one that is not about the unit (no user manager)
            break
        if word not in ("enabled", "enabled-runtime"):
            ok = False
    _setup.update(at=now, ok=ok)
    return ok


_snap = threading.Lock()


def snapshot():
    with _snap:  # one at a time: many open pages never mean many /proc walks and tmux calls
        try:
            return _snapshot()
        except tmuxctl.NoAnswer as x:  # made again with no tmux call: what tmux would say is not known
            return _snapshot(str(x))


def _snapshot(tmux_error=""):
    data = registry.load()
    pane_list = [] if tmux_error else tmuxctl.panes()
    seen = live.live(pane_list=pane_list)  # with no tmux answer: no panes known, so none shown
    lv = [] if tmux_error else seen
    up = set() if tmux_error else set(tmuxctl.sessions())
    kids = live.children_map()
    by_session = {}
    for p in pane_list:
        by_session.setdefault(p["session"], []).append(p)
    count = {}
    for s in lv:
        count[s["session_id"]] = count.get(s["session_id"], 0) + 1
        # an idle claude (or one in a ! shell) that still runs a command or a subagent is working
        s["task"] = live.claude_tasks(s, kids) if s["status"] in ("idle", "shell") else ""
    shown = lambda s: ("busy", None) if s["task"] else (s["status"], s["status_at"])  # status, since
    favs, fav_sids, fav_tmux = [], set(), set()
    parts = cli.keep_parts()
    lens, keep = past.lengths(registry.state_dir()), cli.keep_days(parts)
    for e in sorted(data["entries"].values(), key=lambda e: e["tmux"]):
        st, s = ("unknown", None) if tmux_error else cli.state_of(e, lv, up)
        if s and count.get(s["session_id"], 0) > 1:
            st = "duplicate"
        panes = by_session.get(e["tmux"], [])
        fav_sids.add(e.get("session_id"))
        fav_sids.update(e.get("lineage", []))
        fav_tmux.add(e["tmux"])
        favs.append({
            "id4": e["id4"], "name": e["name"], "tmux": e["tmux"], "cwd": e["cwd"],
            "session_id": e.get("session_id"), "rc": bool(e.get("rc")), "rc_title": e.get("rc_title") or "",
            "rc_live": bool(s and s["rc"]), "claude_name": s["name"] if s else "",  # its name since it started
            "claude_name_kept": bool(s and s["peer_name"]),  # one a restart does not change
            "mode": e.get("mode", "auto"), "resurrect": bool(e.get("resurrect")),
            # the mode claude runs in now (else last ran in), and what a start would use
            "mode_used": cli.mode_now(s) if s else cli.last_mode(e["session_id"]) if e.get("session_id") else None,
            "mode_next": cli.start_mode(e),
            "note": e.get("note") or "",
            # what runs in claude's place (asctl launcher; None: claude itself), and why it cannot
            # now ("": it can): looked at, never read
            "launcher": e.get("launcher") or None, "launcher_why": cli.entry_launcher_why(e),
            "last_on": e.get("last_on"), "last_off": e.get("last_off"), "state": st,
            # an On, Off, restart or trust of asctl's running on it (cli.mark_of): shown in place of state
            "mark": "" if tmux_error else cli.mark_of(e["id4"]),
            # what Claude Code asks, while its start left its claude at a prompt other than trust
            "prompt": cli.prompt_title(tmuxctl.capture(e["tmux"])) if st == "waiting at a prompt" else "",
            "pid": s["pid"] if s else None, "status": shown(s)[0] if s else None, "task": s["task"] if s else "",
            "waiting_for": s["waiting_for"] if s else "", "status_at": shown(s)[1] if s else None,
            "busy": live.busy_reason(e["tmux"], lv, kids, panes, e.get("session_id")) if e["tmux"] in up else "",
            # its claude runs outside its tmux session: where (live.where), and why a restart
            # into tmux would wait ("" once idle)
            "outside": dict(live.where(s), busy=cli.outside_busy(s, kids)) if st.startswith("on (outside") else None,
            # a Duplicate: each claude holding its conversation, where it runs and why a restart
            # would wait ("" once idle)
            "copies": [{"pid": x["pid"], "where": cli.copy_where(e, x), "busy": cli.copy_busy(e, x, lv, kids)}
                       for x in lv if x["session_id"] == s["session_id"]] if st == "duplicate" else None,
            # its claude ended, its tmux session up: why claude cannot start again in its pane ("": it can)
            "again": cli.pane_again(e)[0] if st.startswith(("ended by a signal", "tmux up")) else None,
            "claudes": sum(1 for x in lv if x["pane"] and x["pane"]["session"] == e["tmux"]),
            "mem_kb": sum(live.tree_mem_kb(p["pane_pid"], kids) for p in panes)
                      + (live.tree_mem_kb(s["pid"], kids) if s and s["host"] else 0),  # a job runs outside the pane
            # its conversation's length as the watcher last counted it (None until then)
            "conv_lines": lens.get(e.get("session_id"), {}).get("lines"),
            "conv_bytes": lens.get(e.get("session_id"), {}).get("bytes"),
            # its conversation deleted by Claude Code's cleanup (a start refused), else the earliest
            # time it may be (None: no transcript, or the period not known)
            "gone": cli.conversation_gone(e),
            "delete_at": None if cli.conversation_gone(e) else cli.delete_from(e, keep),
        })
    # a claude with a made-up name (folder-NN) goes by its conversation's title, as the Claude apps list it
    active = [{"pid": s["pid"], "session_id": s["session_id"], "claude_name": s["name"], "cwd": s["cwd"],
               "name": (s["derived"] or not s["name"]) and past.title(s["session_id"]) or s["name"],
               "status": shown(s)[0], "waiting_for": s["waiting_for"], "status_at": shown(s)[1], "task": s["task"],
               "tmux": s["pane"]["session"] if s["pane"] else None,
               "pane": s["pane"]["pane_id"] if s["pane"] else None,
               "duplicate": count.get(s["session_id"], 0) > 1}
              for s in lv if s["session_id"] not in fav_sids and not (s["pane"] and s["pane"]["session"] in fav_tmux)]
    unknown = sum(1 for s in live.read_sessions() if not s["ok"])
    settings = data.get("settings") if isinstance(data.get("settings"), dict) else {}
    mem = memory.meminfo()
    return {"time": int(time.time()), "memory": mem, "top": top_processes(mem),
            "server": None if tmux_error else bool(pane_list) or tmuxctl.server_running(),
            "tmux_error": tmux_error,
            "favorites": favs, "active": active, "unknown_files": unknown,
            "boot": boot_status(), "watch_at": watch_at(), "setup": set_up(), "linger": setup.linger_on(), "events_v": events_version(),
            # the claudes that lost remote control with Claude Code's login, until a /login (None:
            # none); the session files as the watcher reads them (not live.live's, which shows a
            # parked claude's job in its place)
            "logout": logout([s for s in live.read_sessions() if s["live"]]),
            "version": VERSION,
            # Claude Code's cleanupPeriodDays as asctl knows it (cli.keep_days; None: not known), and
            # the user's and the managed settings' own (None: not set)
            "keep": {"days": keep[0], "where": keep[1], "yours": parts["yours"], "managed": parts["managed"]} if keep else None,
            "settings": {"auto_restart": settings.get("auto_restart") is True,
                         "start_limit": memory.start_limit(settings)},
            "on": sum(1 for f in favs if f["state"] == "on")}, fav_sids | {s["session_id"] for s in seen}


# --- actions -------------------------------------------------------------------------------

def action_argv(a):
    """The asctl arguments for one action from the page, or a RegistryError."""
    if not isinstance(a, dict):
        raise RegistryError("the body must be a JSON object")
    kind, id4 = a.get("action"), a.get("id")
    if kind == "auto_restart":
        if not isinstance(a.get("on"), bool):
            raise RegistryError("auto_restart needs on: true or false")
        return ["auto-restart", "on" if a["on"] else "off"]
    if kind == "start_limit":
        if type(a.get("pct")) is not int or a["pct"] not in memory.LIMITS:
            raise RegistryError("start_limit needs pct: one of " + ", ".join(map(str, memory.LIMITS)))
        return ["start-limit", str(a["pct"])]
    if kind == "retention":  # Claude Code's cleanupPeriodDays in the user's settings (asctl retention)
        d = a.get("days")
        if d != "default" and not (type(d) is int and 1 <= d <= cli.KEEP_MAX):
            raise RegistryError(f"retention needs days: 1 to {cli.KEEP_MAX}, or \"default\"")
        # dry_run: what lowering deletes, for the page's confirm; yes: sent once that was confirmed
        return (["retention", str(d)] + (["--dry-run"] if a.get("dry_run") is True else [])
                + (["--yes"] if a.get("yes") is True else []))
    if kind == "fav":
        ref = a.get("ref")
        if not isinstance(ref, str) or not (live.UUID_RE.fullmatch(ref) or re.fullmatch(r"[0-9]{1,10}", ref)):
            raise RegistryError("fav needs ref: a session id or a pid")
        argv = ["fav", ref]
        if a.get("name") is not None:
            argv += ["--name", registry.check_name(_text(a["name"]))]
        return argv + (["--whole-session"] if a.get("whole_session") is True else [])
    if kind == "new":
        # the folder pasted on the page; asctl new checks it (a folder of the user's own, in the
        # home, not hidden), and never answers Claude Code's trust prompt (the action trust does)
        path = registry.check_path(a.get("path"))
        if not isinstance(a.get("name"), str) or not a["name"]:
            raise RegistryError("new needs name: the session's name")
        argv = ["new", "--name", registry.check_name(a["name"])]
        if a.get("mode", "auto") != "auto":  # the page has no mode switch for a new session
            raise RegistryError("from the page a new session starts in auto mode; another mode with asctl new --mode")
        argv += ["--mode", "auto"]
        for k in ("rc", "force_memory"):
            if not isinstance(a.get(k, False), bool):
                raise RegistryError(f"{k} needs true or false")
            if a.get(k):
                argv.append("--" + k.replace("_", "-"))
        return argv + ["--", path]
    if not isinstance(id4, str) or not registry.ID4_RE.fullmatch(id4):
        raise RegistryError("id must be a favorite's 4-digit id")
    # The page names the entry it shows: a page out of date (a rename, an id forgotten and drawn
    # again) never acts on another session.
    e = registry.find(registry.load(), id4)
    if a.get("tmux") != e["tmux"]:
        raise RegistryError(f"this page is out of date ({id4} is now {e['tmux']}); reload it")
    # asctl gets the full NAME-ID, so an id forgotten and drawn again meanwhile finds nothing.
    ref = e["tmux"]
    if kind == "on":
        # Past the memory gate only from a manual On the user confirmed (never automatic).
        return (["on", ref] + (["--force-memory"] if a.get("force_memory") is True else [])
                + (["--new"] if a.get("new") is True else []))  # its conversation gone: a new one
    if kind == "off":
        return ["off", ref] + (["--force"] if a.get("force") is True else [])
    if kind == "forget":
        return ["forget", ref]
    if kind == "trust":  # sent after the page's own warning was confirmed; the folder is asctl's
        return ["trust", ref]
    if kind == "restart":  # Restart in tmux, for the state the page showed (never a claude idle in its tmux session)
        if a.get("expect") not in ("outside", "duplicate", "ended"):
            raise RegistryError("restart from the page needs expect: outside, duplicate or ended")
        return ["restart", ref, "--expect", a["expect"]] + (["--force-memory"] if a.get("force_memory") is True else [])
    if kind == "rename":
        return ["rename", ref, registry.check_name(_text(a.get("name")))]
    if kind == "mode":
        if a.get("mode") not in WEB_MODES:
            raise RegistryError("from the page the mode can be auto or manual; skip only with asctl mode ID skip")
        return ["mode", ref, a["mode"]]
    if kind == "rc_renew":  # New claude.ai session: rc off and on (asctl checks claude is idle)
        return ["rc", ref, "renew"]
    if kind in ("rc", "resurrect"):
        if not isinstance(a.get("on"), bool):
            raise RegistryError(f"{kind} needs on: true or false")
        argv = [kind, ref, "on" if a["on"] else "off"]
        if kind == "rc" and a.get("title") is not None:
            argv += ["--title", registry.check_title(a["title"])]
        if kind == "rc" and a.get("next_start") is not None:  # the page shows it not on: never type into a claude
            if not isinstance(a["next_start"], bool):
                raise RegistryError("rc next_start is true or false")
            if a["next_start"]:
                argv.append("--next-start")
        return argv
    raise RegistryError(f"unknown action {kind!r}")


def _text(v):
    return v if isinstance(v, str) else ""


def run_asctl(argv):
    r = subprocess.run([os.path.join(cli.HERE, "bin", "asctl")] + argv, capture_output=True, text=True,
                       timeout=90, stdin=subprocess.DEVNULL, env=dict(os.environ, ASC_BY="page"))
    return r.returncode == 0, r.stdout.strip(), r.stderr.strip()


# --- the server ----------------------------------------------------------------------------

class Handler(http.server.BaseHTTPRequestHandler):
    server_version = "asctl"
    sys_version = ""
    protocol_version = "HTTP/1.1"
    timeout = 30  # a slow or idle client is dropped (one thread each)

    def log_message(self, fmt, *args):
        sys.stderr.write("asctl dash: " + (fmt % args) + "\n")

    def address_string(self):
        return "unix"

    def _send(self, code, body, ctype="application/json", extra=(), cache="no-store"):
        if isinstance(body, (dict, list)):
            body = json.dumps(body)
        if isinstance(body, str):
            body = body.encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", ctype + ("; charset=utf-8" if ctype.startswith(("text/", "application/j")) else ""))
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", cache)
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Content-Security-Policy", CSP)
        # One request per connection: bytes left unread (a refused request's body) can never
        # be taken as a next request, which a proxy reusing connections could smuggle in.
        self.send_header("Connection", "close")
        self.close_connection = True
        for k, v in extra:
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def _refusal(self):
        """Why this request is refused, or "" (logged, never sent: the client learns only 403)."""
        cfg = self.server.cfg
        logins = self.headers.get_all("Tailscale-User-Login") or []
        hosts = self.headers.get_all("Host") or []
        fwd = self.headers.get_all("X-Forwarded-Host") or []
        if not (len(logins) == 1 and logins[0] == cfg["login"]):
            return f"login ({len(logins)} login header(s), not the configured one)"
        if not (len(fwd) == 1 and fwd[0] == cfg["host"] and len(hosts) == 1 and hosts[0] in ("localhost", cfg["host"])):
            return f"host (X-Forwarded-Host {[h[:100] for h in fwd]!r}, Host {[h[:100] for h in hosts]!r})"
        if not remote_client(self.headers):
            return "the client is this machine, or no usable X-Forwarded-For"
        if not serve_is_ours():
            return "another user is the Tailscale operator, or it cannot be read"
        return ""

    def _path(self):
        """The request path below the prefix, or None when it is not under it."""
        path = urllib.parse.urlsplit(self.path).path
        prefix = self.server.cfg["prefix"]
        if not prefix:
            return path
        if path == prefix:
            return ""
        return path[len(prefix):] if path.startswith(prefix + "/") else None

    def _begin(self):
        why = self._refusal()
        if why:
            self.log_message("refused: %s", why)
            if self.command in ("GET", "HEAD") and self._path() == "/":
                self._send(403, self.server.refused, "text/html")
            else:
                self._send(403, {"error": "forbidden"})
            return None
        self.server.touch()  # only allowed requests keep the server from its idle exit
        if self.headers.get_all("Transfer-Encoding") or (
                self.command != "POST" and (self.headers.get("Content-Length") or "0") != "0"):
            self._send(400, {"error": "no chunked bodies, and no body on GET or HEAD"})
            return None
        path = self._path()
        if path is None:
            self._send(404, {"error": "not found"})
        return path

    def _public(self, path):
        """Answer a public PWA file; False when this request is not one (it then goes through
        every check like any other)."""
        if path not in PUBLIC or self.headers.get_all("Transfer-Encoding") or (
                self.headers.get("Content-Length") or "0") != "0":
            return False
        if path == "/manifest.json":
            self._send(200, self.server.manifest, PUBLIC[path])
        elif path == "/sw.js":
            self._send(200, SW, PUBLIC[path])
        elif path == "/favicon.svg":
            with open(os.path.join(WEB, "favicon.svg"), "rb") as f:
                self._send(200, f.read(), PUBLIC[path], cache="public, max-age=86400")
        else:
            self._send(200, icons.icon(path[1:]), PUBLIC[path], cache="public, max-age=86400")
        return True

    def do_GET(self):
        if self._public(self._path()):
            return
        path = self._begin()
        if path is None:
            return
        if path == "":
            return self._send(301, "", "text/plain", [("Location", self.server.cfg["prefix"] + "/")])
        if path == "/":
            with open(os.path.join(WEB, "index.html"), encoding="utf-8") as f:
                text = page(f.read(), self.server.token, self.server.title, self.server.label)
            return self._send(200, text, "text/html")
        if path in STATIC:
            with open(os.path.join(WEB, path[1:]), "rb") as f:
                return self._send(200, f.read(), STATIC[path])
        if path == "/api/state":
            state, _ = snapshot()
            # account: under the heading (this page only); old_name: a "name" in dash.json, ignored
            return self._send(200, dict(state, login=self.server.cfg["login"], home=os.path.expanduser("~"),
                                        account=self.server.account, old_name=self.server.cfg["old_name"]))
        if path == "/api/events":
            q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query).get("id", [None])[0]
            if q is not None and not registry.ID4_RE.fullmatch(q):
                return self._send(400, {"error": "id must be a 4-digit id"})
            return self._send(200, {"events": events.read(q), "keep": events.KEEP_PER})
        if path == "/api/past":
            q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query).get("q", [""])[0]
            _, exclude = snapshot()
            return self._send(200, {"past": past.search(q, exclude)})
        self._send(404, {"error": "not found"})

    do_HEAD = do_GET

    def do_POST(self):
        path = self._begin()
        if path is None:
            return
        if path != "/api/action":
            return self._send(404, {"error": "not found"})
        origins = self.headers.get_all("Origin") or []
        token = self.headers.get("X-Asctl-Token", "")
        if (origins != ["https://" + self.server.cfg["host"]]
                or not hmac.compare_digest(token.encode("utf-8", "replace"), self.server.token.encode())):
            return self._send(403, {"error": "bad origin or token (reload the page)"})
        if not (self.headers.get("Content-Type") or "").startswith("application/json"):
            return self._send(415, {"error": "JSON only"})
        try:
            n = int(self.headers.get("Content-Length") or "-1")
        except ValueError:
            n = -1
        if not 0 <= n <= MAX_BODY:
            self.close_connection = True
            return self._send(413, {"error": f"the body must be 0 to {MAX_BODY} bytes"})
        try:
            argv = action_argv(json.loads(self.rfile.read(n) or b"null"))
        except ValueError:
            return self._send(400, {"error": "the body is not JSON"})
        except RegistryError as e:
            return self._send(400, {"error": str(e)})
        with self.server.actions:
            self.server.running += 1
        try:  # counted until the answer is sent: a stop waiting for actions must not cut it off
            try:
                ok, out, err = run_asctl(argv)
            except subprocess.TimeoutExpired:
                return self._send(504, {"error": "asctl took over 90 s"})
            self._send(200 if ok else 409, {"ok": ok, "out": out, "error": err.removeprefix("asctl: ")})
        finally:
            with self.server.actions:
                self.server.running -= 1
                self.server.actions.notify_all()


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    address_family = socket.AF_UNIX
    daemon_threads = True

    def __init__(self, cfg, token, sock=None, path=None):
        self.cfg, self.token, self.last = cfg, token, time.monotonic()
        self.account = account()
        self.title, self.label = app_names(cfg["host"], self.account if cfg["show_user"] else "")
        self.manifest, self.refused = manifest(self.title, self.label), refused_page(self.title)
        self.actions, self.running, self.taken = threading.Condition(), 0, 0
        socketserver.TCPServer.__init__(self, path, Handler, bind_and_activate=sock is None)
        if sock is not None:
            self.socket.close()
            self.socket = sock

    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = "asctl", 0

    def touch(self):
        self.last = time.monotonic()

    # Every request taken, counted from before its thread starts until it ends: an exit waits for
    # them (a page load cut off by an exit would fail in the browser, while one not yet taken
    # waits on systemd's socket for the next server).
    def process_request(self, request, client_address):
        with self.actions:
            self.taken += 1
        try:
            super().process_request(request, client_address)
        except BaseException:
            self._done()
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self._done()  # its thread ends

    def _done(self):
        with self.actions:
            self.taken -= 1
            self.actions.notify_all()

    def wait_actions(self, timeout):
        """Until no action runs and every request taken is answered, at most timeout s."""
        with self.actions:
            self.actions.wait_for(lambda: self.running == 0 and self.taken == 0, timeout)


def release_moved(here):
    """The id of the release install.sh's current link points at, when it is another whole one
    than here (a machine install's release folder, as bin/asctl gives it: links resolved): a
    release folder beside it with bin/asctl. Else None (no current link, one that points
    elsewhere or at this release)."""
    releases = os.path.dirname(here)
    new = os.path.realpath(os.path.join(os.path.dirname(releases), "current"))
    if (new == here or os.path.dirname(new) != releases or not cli.release(new)
            or not os.path.isfile(os.path.join(new, "bin", "asctl"))):
        return None
    return os.path.basename(new)


def systemd_socket():
    """The socket systemd passed (LISTEN_FDS), or None."""
    if os.environ.get("LISTEN_PID") != str(os.getpid()) or os.environ.get("LISTEN_FDS") != "1":
        return None
    for k in ("LISTEN_PID", "LISTEN_FDS", "LISTEN_FDNAMES"):
        os.environ.pop(k, None)
    s = socket.socket(fileno=3)
    path = s.getsockname() if s.family == socket.AF_UNIX else None
    if not isinstance(path, str) or not path.startswith("/"):
        raise RegistryError("the socket systemd passed is not a unix socket with a path")
    _private_dir(os.path.dirname(path))
    if stat.S_IMODE(os.stat(path).st_mode) & 0o022:  # connecting needs write permission
        raise RegistryError(f"{path} is open to other users (SocketMode=0600)")
    return s


def _answers(path):
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(2)
    try:
        s.connect(path)
        return True
    except OSError:
        return False
    finally:
        s.close()


def load_token(d):
    """The page token kept in d/token (0600), made on first use."""
    p = os.path.join(d, "token")
    try:
        fd = os.open(p, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    except FileExistsError:
        f = live.open_regular(p)
        if f is None:
            raise RegistryError(f"{p} is not a regular file")
        with f:
            st = os.fstat(f.fileno())
            t = f.read(256).decode("ascii", "replace").strip()
        if st.st_uid != os.getuid() or stat.S_IMODE(st.st_mode) != 0o600 or len(t) < 40:
            raise RegistryError(f"{p} must be yours, mode 0600, holding a token; remove it to make a new one")
        return t
    t = secrets.token_urlsafe(32)
    with os.fdopen(fd, "w") as f:
        f.write(t + "\n")
    return t


def serve(sock_path=None, idle=600):
    cfg = load_config()
    if cfg["old_name"]:
        print("asctl dash: dash.json's \"name\" is no longer used (the app is named after the machine; "
              "\"show_user\": true adds your account): remove it", file=sys.stderr, flush=True)
    sock = systemd_socket()
    sock_path = sock_path or (sock.getsockname() if sock else default_socket())
    d = os.path.dirname(sock_path)
    _private_dir(d)
    # One server per folder: held while it runs, so two starting together cannot both decide
    # a socket is stale and remove each other's.
    lock = os.open(os.path.join(d, "dash.lock"), os.O_RDWR | os.O_CREAT | os.O_CLOEXEC, 0o600)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        raise RegistryError(f"another asctl dash runs on {d}")
    token = load_token(d)
    if sock is None:
        try:
            if stat.S_ISSOCK(os.lstat(sock_path).st_mode):
                if _answers(sock_path):
                    raise RegistryError(f"{sock_path} is in use (another asctl dash, or asctl-dash.socket)")
                os.unlink(sock_path)  # stale: nothing listens on it
        except FileNotFoundError:
            pass
        old = os.umask(0o177)
        try:
            srv = Server(cfg, token, path=sock_path)
        except OSError as e:
            raise RegistryError(f"cannot listen on {sock_path}: {e}")
        finally:
            os.umask(old)
        mine = os.lstat(sock_path).st_ino
        print(f"asctl dash: on {sock_path} for {cfg['login']}", file=sys.stderr, flush=True)
    else:
        srv = Server(cfg, token, sock=sock)
    # SIGTERM (systemctl stop) ends the loop like the idle exit, so the socket file is removed.
    signal.signal(signal.SIGTERM, lambda *_: threading.Thread(target=srv.shutdown, daemon=True).start())
    # A new release is followed only from systemd's socket: it holds the requests that come while
    # this server exits and starts the next; without it the dashboard would be gone.
    follow = sock is not None and cli.release(cli.HERE) is not None
    if idle or follow:
        def watch():
            while True:
                if not srv.running:
                    if idle and time.monotonic() - srv.last >= idle:
                        break
                    new = release_moved(cli.HERE) if follow else None
                    if new:
                        print(f"asctl dash: release {new} installed: exiting, the next request starts it",
                              file=sys.stderr, flush=True)
                        break
                time.sleep(1)
            srv.shutdown()
        threading.Thread(target=watch, daemon=True).start()
    try:
        srv.serve_forever(poll_interval=0.5)
    finally:
        srv.wait_actions(100)  # an asctl on or off half done would leave its entry half changed
        srv.server_close()
        if sock is None:
            try:
                if os.lstat(sock_path).st_ino == mine:  # never another instance's socket
                    os.unlink(sock_path)
            except FileNotFoundError:
                pass
    return 0
