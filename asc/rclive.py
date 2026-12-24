"""Remote control of a running claude, now: asctl types /remote-control into its pane.

One of the two commands asctl types into a running claude (the other: /rename, rename()), and
only when it cannot land anywhere else: claude idle (its session file), its pane not in copy
mode, its prompt empty (read from the screen, `capture-pane -e`). After typing, before Enter:
the prompt shows exactly the command, claude is still idle, and the command menu would take
/remote-control on Enter (waited for up to 3 s: a claude with many commands draws it after the
typed text), or, for /rename, no command menu opened. Claude draws its menu under the input box
(2.1.316) or above it (2.1.318), and a status line or plugins may draw any number of lines on
either side, some changing on their own; so the menu is never looked for at a place: it is the
lines that changed since before typing and are shaped like menu entries, and Enter takes the one
marked ❯. Otherwise what was typed is taken back, only when the prompt holds nothing but that.
Nobody at its tmux session may have typed in the last TYPED_S seconds, nor while asctl types
(its clients' last key; asctl's own keys are not a client's): else nothing is typed, or Enter
not pressed and nothing taken back. A slow claude (a busy host) draws the typed keys late: its
prompt is read once it stopped changing, and while it shows only a start of what asctl typed
(the rest on its way), up to a limit. "Not idle" any more is two looks at its session file 0.3 s
apart (one read while claude writes it is not a change). A claude that went busy, or a slow one,
can take asctl's BSpaces late: their effect is waited for up to TAKE_BACK_S.
On: `/remote-control` alone, never an argument: since Claude Code 2.1.347 `/remote-control
<text>` also sends the text to Claude as a message. claude.ai's title is then claude's own name
(--name at its start, or its last /rename): seen on claude.ai with 2.1.340 and 2.1.353, so no
/rename follows. A question instead of remote control (Claude Code's one-time "Enable Remote
Control", on a machine that never accepted it) is closed with Esc, nothing chosen. Claude Code
logged out answers "… Run /login" (its transcript): said as that, never "check claude.ai".
Off: `/remote-control` opens a dialog (Disconnect this session / Show QR code / Continue,
Continue selected, the session status "waiting"): once that dialog is open at the bottom of
the screen, Up until Disconnect is selected, checked, then Enter (2.1.347's `/remote-control
off` is not typed: an older claude takes "off" as a title). Either way the change is confirmed
from the session file (bridgeSessionId). Seen with Claude Code 2.1.316, 2.1.318, 2.1.340 and
2.1.353.
"""
import glob
import os
import re
import time

from . import live, login, tmuxctl

TYPED_S = 5  # a key at its tmux session this recently: someone is at it, asctl does not type there
TAKE_BACK_S = 15  # how long a take-back waits for its BSpaces to empty the prompt (a busy or slow claude)

ANSI = re.compile(r"\x1b\[[0-9;:?]*[A-Za-z]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)")  # colours; links (OSC 8)
DIM = re.compile(r"\x1b\[2m.*?(?=\x1b\[(?:0|22)?m|$)")  # a placeholder ("Try ...") is dim
RULE = re.compile(r"─{10,}(?: [^─]+ ─*)?")  # the top rule may carry the session's name
TITLE = re.compile(r"[A-Za-z0-9][A-Za-z0-9 ._-]*")
CMD = "/remote-control"
DISCONNECT = "Disconnect this session"
# A command menu's entry: indented (a prompt in the transcript is not), "/name", then nothing or
# its description after two spaces or more; group 1 is the selection mark Enter goes by.
ENTRY = re.compile(r"\s+(?:(❯)\s*)?(/[A-Za-z][\w:.-]*)(?:\s{2,}\S.*)?")


def steady(pane, tries=10, gap=0.15):
    """The pane's screen once two captures in a row match: a capture in the middle of a redraw
    can show half a frame (a quoted Disconnect line without the dialog under it)."""
    scr = screen(pane)
    for _ in range(tries):
        time.sleep(gap)
        nxt = screen(pane)
        if nxt == scr:
            break
        scr = nxt
    return scr


def plain(line):
    return ANSI.sub("", line).replace("\xa0", " ")


def screen(pane):
    return tmuxctl.capture_pane(pane, escapes=True)


def box(lines):
    """The index of the input line of claude's one-line input box, or None: the lowest line that
    starts with ❯ and has a rule right above and right below it. Whatever a status line or
    plugins draw above or below the box (rules too, any number of lines) does not move it."""
    p = [plain(l).strip() for l in lines]
    for i in range(len(p) - 2, 0, -1):
        if p[i].startswith("❯") and RULE.fullmatch(p[i - 1]) and RULE.fullmatch(p[i + 1]):
            return i
    return None


def prompt_text(scr):
    """What is typed in claude's input box, from a capture with escapes: "" when empty (a dim
    placeholder counts as empty), None when the screen does not end with claude's one-line input
    box between two rules (a dialog, a long or wrapped prompt)."""
    lines = scr.rstrip("\n").split("\n")
    i = box(lines)
    if i is None:
        return None
    text = plain(DIM.sub("", lines[i])).strip()
    return text[1:].strip() if text.startswith("❯") else None


def changed(scr, before):
    """The lines of the capture scr (plain) that differ from the capture before of the same pane,
    row by row from the top (a row the other lacks counts as changed), without claude's input
    line: where a menu shows, wherever claude draws it, among what else changed."""
    a, b = scr.rstrip("\n").split("\n"), before.rstrip("\n").split("\n")
    i = box(a)
    return [plain(l).rstrip() for j, l in enumerate(a)
            if j != i and (j >= len(b) or plain(b[j]).rstrip() != plain(l).rstrip())]


def entries(scr, before):
    """A command menu that showed since before: (marked, name, line) for each changed line shaped
    like an entry. Status lines, plugin lines and the transcript are not shaped like one."""
    return [(bool(m.group(1)), m.group(2), l.strip()) for l in changed(scr, before)
            if (m := ENTRY.fullmatch(l))]


def takes(scr, before):
    """The entry Enter would take in a menu that showed since before: the one marked ❯, or the
    only one; None when no menu showed; () when that cannot be told (two marked: one may be a
    quote in claude's answer; several, none marked)."""
    e = entries(scr, before)
    if not e:
        return None
    marked = [x for x in e if x[0]]
    return marked[0] if len(marked) == 1 else e[0] if not marked and len(e) == 1 else ()


def offers_cmd(scr, before):
    """True when the menu that showed since before takes /remote-control itself on Enter."""
    t = takes(scr, before)
    return bool(t) and t[1] == CMD


def offers(pane, before, timeout=3):
    """None once the command menu would take /remote-control on Enter, else why not. A claude with
    many commands (plugins, skills) draws its menu a moment after the typed text, after the screen
    has looked steady: so it is waited for, up to timeout."""
    if wait_for(lambda: offers_cmd(screen(pane), before), timeout):
        return None
    t = takes(steady(pane), before)
    why = "its command menu did not offer /remote-control for Enter"
    if t is None:
        return why + " (no menu showed)"
    return why + (f" (it offered: {t[2][:60]})" if t else " (asctl cannot tell which entry Enter takes)")


def bottom(scr, n=10):
    return [plain(l) for l in scr.splitlines() if l.strip()][-n:]


def selected(scr, label):
    """True when the dialog's line for label (its last one near the bottom: an earlier one is a
    quote in the transcript) carries the selection mark ❯."""
    l = next((l for l in reversed(bottom(scr)) if label in l), "")
    return "❯" in l and l.split("❯", 1)[1].strip().lstrip("0123456789. ").startswith(label)


def marked(scr):
    """The line near the bottom that carries the selection mark ❯ (the dialog's, below any quote of
    it in the transcript), or None."""
    return next((l for l in reversed(bottom(scr)) if "❯" in l), None)


def session(pid):
    return next((s for s in live.read_sessions() if s["pid"] == pid and s["live"]), None)


def status(pid):
    return (session(pid) or {}).get("status")


def left_idle(pid, gap=0.3):
    """Why claude is no longer idle, or None: two looks gap seconds apart, so that a session file
    read once while claude writes it (no status) is not taken for a change; the reason says what
    the second look showed."""
    if status(pid) == "idle":
        return None
    time.sleep(gap)
    now = status(pid)
    if now == "idle":
        return None
    return "claude did not stay idle (" + (f"its status: {now}" if now else "its session file could not be read") + ")"


def dialog_open(pid, scr):
    """The Disconnect dialog, not a quote of it: claude waiting, no input box, at the bottom."""
    return status(pid) == "waiting" and prompt_text(scr) is None and any(DISCONNECT in l for l in bottom(scr))


def asked(pid, pane):
    """A question in place of claude's prompt (claude waiting, no input box): after /remote-control
    for on, Claude Code's one-time "Enable Remote Control" on a machine that never accepted it."""
    return status(pid) == "waiting" and prompt_text(steady(pane)) is None


def guard(s):
    """Why typing into the claude s could go wrong now, or None."""
    now = session(s["pid"])
    if not now:
        return "its claude ended"
    if now["status"] != "idle":
        return f"claude is {now['status']}" if now["status"] != "unknown" else "claude's status is unknown"
    pane = s["pane"]["pane_id"]
    if tmuxctl.pane_in_mode(pane):
        return "its pane is in copy mode"
    t = prompt_text(steady(pane))
    if t is None:
        return "its screen does not show claude's prompt (a dialog or a menu is open?)"
    if t:
        return "something is typed in its prompt"
    return None


def wait_for(cond, timeout, step=0.25):
    end = time.monotonic() + timeout
    while True:
        v = cond()
        if v or time.monotonic() >= end:
            return v
        time.sleep(step)


def settled(pane, quiet=1.5, timeout=5, step=0.15, typed=None):
    """What is typed in the prompt once it has not changed for quiet seconds, or as it is at
    timeout: a slow claude (a busy host) draws keys one by one well after tmux took them, so a
    read in the middle sees a part of them, none yet, or a half-drawn screen (None). typed: what
    asctl just typed there; a prompt that shows a start of it, not all (none of it yet counts too),
    is not taken as stopped (the rest is on its way, however long claude pauses), only timeout
    ends that wait."""
    part = lambda t: typed is not None and t is not None and t != typed and typed.startswith(t)
    t, since, end = prompt_text(screen(pane)), time.monotonic(), time.monotonic() + timeout
    while (time.monotonic() - since < quiet or part(t)) and time.monotonic() < end:
        time.sleep(step)
        nxt = prompt_text(screen(pane))
        if nxt != t:
            t, since = nxt, time.monotonic()
    return t


def typed_in(s, since):
    """Why asctl must not type or press a key in the pane of claude s: a client attached to its
    tmux session had a key at or after second since (epoch), or tmux did not list them; else None."""
    acts = tmuxctl.client_activity(s["pane"]["session"])
    if acts is None:
        return "tmux did not list the clients of its tmux session"
    if any(a >= since for a in acts):
        return "someone typed in its tmux session just now"
    return None


def take_back(pane, cmd, meanwhile):
    """Remove what asctl typed, only when the prompt holds nothing but (a start of) it, read once
    it stopped changing, and meanwhile() (why not: someone else typed) says None. Keys reach
    claude in order, so every key of cmd comes before the BSpaces: len(cmd) of them leave the
    prompt empty however much of cmd a slow claude had drawn, none of it too. A claude that went
    busy, or one slow on a busy host, may take them late: their effect is waited for up to
    TAKE_BACK_S, never pressed again."""
    if tmuxctl.pane_in_mode(pane):
        tmuxctl.send_pane(pane, "-X", "cancel")
    t = prompt_text(steady(pane))
    if t != cmd:
        t = settled(pane)
    if t is not None and cmd.startswith(t):
        if meanwhile():
            return "nothing was sent, but what asctl typed is left in its prompt (someone typed there too); check it"
        tmuxctl.send_pane(pane, *["BSpace"] * len(cmd))
        t = "" if wait_for(lambda: prompt_text(screen(pane)) == "", TAKE_BACK_S) else prompt_text(steady(pane))
    if t == "":
        return "nothing was sent"
    return "nothing was sent, but its prompt now holds " + (repr(t) if t else "something asctl cannot read") + "; check it"


def enter(s, cmd, check):
    """Type cmd into the idle claude s and press Enter, when the screen allows it: None when
    Enter was pressed, else why not (what was typed taken back). check(scr, before): why the
    screen with cmd typed must not take Enter, or None."""
    why = guard(s)
    if why:
        return why
    pid, pane = s["pid"], s["pane"]["pane_id"]
    since = int(time.time()) - TYPED_S
    why = typed_in(s, since)
    if why:
        return why
    before = steady(pane)
    tmuxctl.type_pane(pane, cmd)
    if not wait_for(lambda: prompt_text(screen(pane)) == cmd, 2):
        settled(pane, typed=cmd, timeout=10)  # a slow claude still drawing it: until all of it shows or stops
    scr = steady(pane)
    if prompt_text(scr) != cmd:
        why = "its prompt did not show the command as typed"
    elif tmuxctl.pane_in_mode(pane):
        why = "its pane went into copy mode"
    else:
        why = left_idle(pid) or check(scr, before) or typed_in(s, since)
    if why:
        return why + "; " + take_back(pane, cmd, lambda: typed_in(s, since))
    tmuxctl.send_pane(pane, "Enter")
    return None


def no_menu(scr, before):
    # a menu would take Enter for its own entry; other changes are claude's own (its mode line
    # drops "← 1 agent" once the prompt holds text) or a status line's or plugin's
    return "a command menu opened at its prompt" if entries(scr, before) else None


def rename(s, name, confirm=5):
    """Give the live claude s a new name now with /rename, which claude also sends to its
    claude.ai session (the rc title there): None when done, else why not."""
    if not TITLE.fullmatch(name):
        return "the name has characters asctl does not type (only letters, digits, space, . _ -)"
    # claude's answer, as its transcript records it: the session file alone says nothing when the
    # name is the same (a rename only to send it to claude.ai again), and the screen can hold an
    # older answer (a resumed or branched conversation shows its last turns)
    said = f"<local-command-stdout>Session renamed to: {name}</local-command-stdout>".encode()
    seen = lambda: answers(s["session_id"], said)
    n = seen()
    why = enter(s, f"/rename {name}", no_menu)
    if why:
        return why
    if not wait_for(lambda: seen() > n and (session(s["pid"]) or {}).get("name") == name, confirm):
        return "typed, but claude did not record the new name; check the session"
    return None


def answers(sid, text, tail=1 << 18):
    """How often text is in the end of the conversation's transcript (in every folder that has one)."""
    n = 0
    for path in glob.glob(os.path.expanduser(f"~/.claude/projects/*/{sid}.jsonl")):
        f = live.open_regular(path)
        if f is None:
            continue
        with f:
            f.seek(max(0, os.fstat(f.fileno()).st_size - tail))
            n += f.read(tail).count(text)
    return n


def switch(s, on, confirm=10):
    """Turn remote control of the live claude s on or off now: None when done, else why not. Both
    type /remote-control alone; claude.ai's title is claude's own name (the module's docstring)."""
    pid, pane = s["pid"], s["pane"]["pane_id"]
    # Claude Code logged out answers /remote-control with "Run /login" (asc/login.py), as its
    # transcript records it: counted before typing, so an older answer is not taken for this one
    out = lambda: answers(s["session_id"], login.ANSWER.encode())
    n = out() if on else 0
    why = enter(s, CMD, lambda scr, before: offers(pane, before))
    if why:
        return why
    if on:
        if not wait_for(lambda: (session(pid) or {}).get("rc") or asked(pid, pane) or out() > n, confirm):
            return "typed, but its session file does not show the change yet; check claude.ai"
        if out() > n and not (session(pid) or {}).get("rc"):
            return "Claude Code is logged out (claude answered: Run /login); /login in any claude brings remote control back in all of them"
        if (session(pid) or {}).get("rc"):
            return None
        tmuxctl.send_pane(pane, "Escape")  # its user's question, not asctl's to answer: nothing chosen
        why = "Claude Code asked a question instead (its one-time Enable Remote Control?); "
        if not wait_for(lambda: not asked(pid, pane), 5):
            return why + "Esc did not close it; check the session"
        return why + "closed it, nothing chosen: answer it once in its pane (/remote-control there)"
    if not wait_for(lambda: dialog_open(pid, screen(pane)), 5):
        return "no Disconnect dialog appeared; check the session"
    for _ in range(3):
        scr = steady(pane)
        if not dialog_open(pid, scr) or selected(scr, DISCONNECT):
            break
        was = marked(scr)
        tmuxctl.send_pane(pane, "Up")
        # a slow claude redraws late: the next look only once the mark has moved, never one Up
        # more from a screen that does not show the last one yet (Enter could take another)
        if not wait_for(lambda: marked(steady(pane)) != was, 5):
            tmuxctl.send_pane(pane, "Escape")
            return "its dialog did not show the selection move; closed it"
    scr = steady(pane)
    if not dialog_open(pid, scr):
        return "its dialog closed before Disconnect was chosen; check the session"
    if not selected(scr, DISCONNECT):
        tmuxctl.send_pane(pane, "Escape")  # the dialog is open: Esc closes it, nothing chosen
        return "could not select Disconnect in its dialog; closed it"
    tmuxctl.send_pane(pane, "Enter")
    if not wait_for(lambda: not (session(pid) or {}).get("rc"), confirm):
        return "typed, but its session file does not show the change yet; check claude.ai"
    return None
